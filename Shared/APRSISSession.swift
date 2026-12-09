import Combine
import Foundation

/// A reviewed route belongs to one verified socket, never a later reconnect.
struct APRSISSendContext: Equatable, Sendable {
    let connection: UUID
    let callsign: String
    fileprivate init(connection: UUID, callsign: String) {
        self.connection = connection; self.callsign = callsign
    }
}

private final class APRSISSendCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func cancel() { lock.withLock { cancelled = true } }
    var isCancelled: Bool { lock.withLock { cancelled } }
}

/// One explicitly started Internet session. It owns no RF sender,
/// message inbox or saved-history replay path. Its app service owns its lifetime.
@MainActor final class APRSISSession: ObservableObject {
    enum Phase: String, Codable, Sendable {
        case stopped, connecting, awaitingBanner, loggingIn, connected, reconnecting, attention
    }
    static let handshakeTimeout: TimeInterval = 20
    static let livenessTimeout: TimeInterval = 180
    static let retryDelays: [TimeInterval] = [2, 4, 8, 16, 30]
    static let maximumPendingPackets = 16

    @Published private(set) var phase = Phase.stopped
    @Published private(set) var status = "APRS-IS stopped."
    @Published private(set) var loginStatus = "Not connected"
    @Published private(set) var authenticationStatus = APRSISAuthenticationStatus.receiveOnly
    @Published private(set) var serverIdentity = ""
    /// The requested filter, not a claim that a server has acknowledged it.
    @Published private(set) var filterText = ""
    @Published private(set) var packetCount = 0
    @Published private(set) var totalPacketCount = 0
    @Published private(set) var receivedByteCount = 0
    @Published private(set) var lastPacketAt: Date?
    @Published private(set) var lastBytesAt: Date?
    @Published private(set) var lastLineAt: Date?
    @Published private(set) var lastCommentAt: Date?
    @Published private(set) var reconnectAttempt = 0
    @Published private(set) var rejectedLineCount = 0
    @Published private(set) var nextRetryAt: Date?
    private(set) var configuration: APRSISConfiguration?
    var onPacket: ((APRSPacket) -> Void)?

    var connected: Bool { phase == .connected }
    /// Local authorization and the matching server response are both required.
    var transmitReady: Bool {
        connected && configuration?.accessMode == .transmit && authenticationStatus == .transmitReady
    }
    var socketOpen: Bool { [.awaitingBanner, .loggingIn, .connected].contains(phase) }
    var running: Bool { ![.stopped, .attention].contains(phase) }

    private let transportFactory: @MainActor () -> any APRSISTransport
    private let now: () -> Date
    private let automaticMonitoring: Bool
    private var transport: (any APRSISTransport)?
    private var monitor: Task<Void, Never>?
    private var generation = UUID()
    private var framer = APRSISLineFramer()
    private var handshakeBeganAt: Date?
    private var version = ""
    private var passcode: APRSISPasscode?
    private var loginSubscription: APRSISSubscription?
    private var submittedSubscription: APRSISSubscription?
    private var writingSubscription = false
    private var loginWriteCompleted = false
    @MainActor private final class PendingPacket {
        let id: UUID
        let packet: APRSISOutboundPacket
        let context: APRSISSendContext
        let deadline: ContinuousClock.Instant?
        let cancellation: APRSISSendCancellation
        let continuation: CheckedContinuation<Void, any Error>
        var handedToTransport = false
        init(id: UUID, packet: APRSISOutboundPacket, context: APRSISSendContext,
             deadline: ContinuousClock.Instant?, cancellation: APRSISSendCancellation,
             continuation: CheckedContinuation<Void, any Error>) {
            self.id = id; self.packet = packet; self.context = context; self.deadline = deadline
            self.cancellation = cancellation; self.continuation = continuation
        }
    }
    private var pendingPackets: [UUID: PendingPacket] = [:]
    private var packetOrder: [UUID] = []
    private var activePacket: UUID?
    private var lastPacketSubmission: ContinuousClock.Instant?
    private let minimumPacketInterval: Duration
    private let packetNow: () -> ContinuousClock.Instant

    init(transportFactory: @escaping @MainActor () -> any APRSISTransport = { APRSISNativeTransport() },
         now: @escaping () -> Date = { .now }, automaticMonitoring: Bool = true,
         minimumPacketInterval: Duration = .seconds(1),
         packetNow: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.transportFactory = transportFactory; self.now = now; self.automaticMonitoring = automaticMonitoring
        self.minimumPacketInterval = max(.zero, minimumPacketInterval); self.packetNow = packetNow
    }

    deinit { monitor?.cancel() }

    func start(configuration: APRSISConfiguration, version: String, passcode: APRSISPasscode? = nil) throws {
        let validated = try configuration.validated()
        _ = try validated.loginLine(version: version, passcode: passcode)
        stop()
        self.configuration = validated; self.version = version
        self.passcode = validated.accessMode == .transmit ? passcode : nil
        filterText = try validated.effectiveSubscription.filterText
        totalPacketCount = 0; reconnectAttempt = 0
        beginAttempt(at: now())
        startMonitor()
    }

    /// A valid filter change never writes a station position or APRS packet.
    /// Changes made during login are sent after its matching response arrives.
    func updateSubscription(_ subscription: APRSISSubscription) throws {
        let validated = try subscription.validated()
        guard var configuration else {
            throw APRSISConfigurationError.invalid("Start APRS-IS before changing its live subscription.")
        }
        configuration.subscription = validated
        _ = try configuration.loginLine(version: version, passcode: passcode)
        let effectiveFilter = try configuration.effectiveSubscription.filterText
        self.configuration = configuration; filterText = effectiveFilter
        submitPendingSubscription()
        pumpPackets()
    }

    func transmitContext() throws -> APRSISSendContext {
        guard transmitReady, let configuration else { throw APRSISTransmitError.notAuthorized }
        return .init(connection: generation, callsign: configuration.callsign)
    }

    /// Waits for actual transport submission, not recipient acknowledgement.
    /// Pending packets never survive a stop, identity change or reconnect.
    func send(_ packet: APRSISOutboundPacket, context: APRSISSendContext,
              deadline: ContinuousClock.Instant? = nil) async throws {
        try validate(context, source: packet.source)
        guard !Task.isCancelled else { throw APRSISTransmitError.cancelledBeforeSubmission }
        guard deadline.map({ ContinuousClock.now < $0 }) ?? true else { throw APRSISTransmitError.expiredBeforeSubmission }
        guard pendingPackets.count < Self.maximumPendingPackets else { throw APRSISTransmitError.queueFull }
        let id = UUID(), cancellation = APRSISSendCancellation()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                guard !cancellation.isCancelled else {
                    continuation.resume(throwing: APRSISTransmitError.cancelledBeforeSubmission); return
                }
                pendingPackets[id] = PendingPacket(id: id, packet: packet, context: context, deadline: deadline,
                    cancellation: cancellation, continuation: continuation)
                packetOrder.append(id); pumpPackets()
            }
        } onCancel: {
            cancellation.cancel()
            Task { @MainActor [weak self] in self?.cancelPacket(id) }
        }
    }

    private func validate(_ context: APRSISSendContext, source: String) throws {
        guard context.connection == generation else { throw APRSISTransmitError.staleConnection }
        guard transmitReady, let configuration else { throw APRSISTransmitError.notAuthorized }
        guard context.callsign == configuration.callsign, source == context.callsign else { throw APRSISTransmitError.sourceMismatch }
    }

    private func pumpPackets() {
        // A blocked control write must not keep an expired review or a
        // cancelled task waiting indefinitely while keepalives still arrive.
        for request in Array(pendingPackets.values) where !request.handedToTransport {
            if request.cancellation.isCancelled {
                finishPacket(request.id, result: .failure(.cancelledBeforeSubmission), continueSending: false)
            } else if let deadline = request.deadline, ContinuousClock.now >= deadline {
                finishPacket(request.id, result: .failure(.expiredBeforeSubmission), continueSending: false)
            }
        }
        guard transmitReady, loginWriteCompleted, !writingSubscription, activePacket == nil, let transport else { return }
        if configuration?.subscription != submittedSubscription { submitPendingSubscription(); return }
        while let id = packetOrder.first {
            guard let request = pendingPackets[id] else { packetOrder.removeFirst(); continue }
            if request.cancellation.isCancelled {
                finishPacket(id, result: .failure(.cancelledBeforeSubmission), continueSending: false); continue
            }
            if let deadline = request.deadline, ContinuousClock.now >= deadline {
                finishPacket(id, result: .failure(.expiredBeforeSubmission), continueSending: false); continue
            }
            do { try validate(request.context, source: request.packet.source) }
            catch {
                finishPacket(id, result: .failure((error as? APRSISTransmitError) ?? .notAuthorized), continueSending: false); continue
            }
            let current = packetNow()
            if let lastPacketSubmission, current < lastPacketSubmission.advanced(by: minimumPacketInterval) { return }
            packetOrder.removeFirst(); activePacket = id; request.handedToTransport = true
            lastPacketSubmission = current
            transport.send(request.packet, requestID: id, deadline: request.deadline) { [weak self] result in
                self?.finishPacket(id, result: result)
            }
            return
        }
    }

    private func finishPacket(_ id: UUID, result: Result<Void, APRSISTransmitError>, continueSending: Bool = true) {
        guard let request = pendingPackets.removeValue(forKey: id) else { return }
        packetOrder.removeAll { $0 == id }
        if activePacket == id { activePacket = nil }
        switch result {
        case .success:
            if request.cancellation.isCancelled { request.continuation.resume(throwing: APRSISTransmitError.submissionUncertain) }
            else if request.context.connection == generation, transmitReady { request.continuation.resume() }
            else { request.continuation.resume(throwing: APRSISTransmitError.submissionUncertain) }
        case .failure(let error): request.continuation.resume(throwing: error)
        }
        if case .failure(.submissionUncertain) = result,
           request.context.connection == generation, !request.cancellation.isCancelled {
            fail("The APRS-IS packet submission ended unexpectedly; its delivery is unknown.", at: now())
            return
        }
        if continueSending { submitPendingSubscription(); pumpPackets() }
    }

    private func cancelPacket(_ id: UUID) {
        guard let request = pendingPackets[id] else { return }
        if request.handedToTransport { transport?.cancelSend(id) }
        if pendingPackets[id] != nil {
            finishPacket(id, result: .failure(request.handedToTransport ? .submissionUncertain : .cancelledBeforeSubmission))
        }
    }

    /// Stop, app suspension and quitting invalidate callbacks, pending controls
    /// and reconnect deadlines. A later Start is always explicit.
    func stop(reason: String = "APRS-IS stopped. Saved observations are retained.") {
        closeTransport()
        monitor?.cancel(); monitor = nil
        configuration = nil; passcode = nil; handshakeBeganAt = nil; nextRetryAt = nil
        phase = .stopped; status = reason; loginStatus = "Not connected"
    }

    /// Also used with an injected clock by deterministic, network-free tests.
    func checkTimeouts(at date: Date? = nil) {
        let date = date ?? now()
        guard date.timeIntervalSince1970.isFinite, running else { return }
        if phase == .reconnecting {
            if let nextRetryAt, date >= nextRetryAt { beginAttempt(at: date) }
            return
        }
        if phase == .connected {
            if let lastLineAt, date.timeIntervalSince(lastLineAt) >= Self.livenessTimeout {
                fail("No complete APRS-IS line arrived within three minutes.", at: date)
            }
            pumpPackets()
        } else if let handshakeBeganAt, date.timeIntervalSince(handshakeBeganAt) >= Self.handshakeTimeout {
            fail("The APRS-IS server connection or login timed out.", at: date)
        }
    }

    private func startMonitor() {
        guard automaticMonitoring else { return }
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard let self, self.running else { return }
                self.checkTimeouts()
            }
        }
    }

    private func beginAttempt(at date: Date) {
        guard let configuration else { return }
        closeTransport()
        handshakeBeganAt = date; nextRetryAt = nil
        packetCount = 0; receivedByteCount = 0; rejectedLineCount = 0
        lastPacketAt = nil; lastBytesAt = nil; lastLineAt = nil; lastCommentAt = nil
        serverIdentity = ""; loginStatus = "Waiting for TCP connection"
        authenticationStatus = configuration.accessMode == .transmit ? .verifying : .receiveOnly
        phase = .connecting; status = "Connecting to \(configuration.host):\(configuration.port)…"
        let token = generation
        let connection = transportFactory(); transport = connection
        connection.onEvent = { [weak self] event in self?.receive(event, token: token) }
        connection.start(host: configuration.host, port: configuration.port)
    }

    private func closeTransport() {
        generation = UUID()
        authenticationStatus = .receiveOnly
        let previous = transport; transport = nil
        loginWriteCompleted = false
        for request in Array(pendingPackets.values) {
            if request.handedToTransport { previous?.cancelSend(request.id) }
            if pendingPackets[request.id] != nil {
                finishPacket(request.id, result: .failure(request.handedToTransport ? .submissionUncertain : .cancelledBeforeSubmission), continueSending: false)
            }
        }
        activePacket = nil; packetOrder.removeAll(); lastPacketSubmission = nil
        previous?.onEvent = nil; previous?.cancel()
        framer = APRSISLineFramer(); loginSubscription = nil; submittedSubscription = nil; writingSubscription = false
    }

    private func receive(_ event: APRSISTransportEvent, token: UUID) {
        guard token == generation, running else { return }
        let date = now()
        switch event {
        case .ready:
            guard phase == .connecting else { return }
            phase = .awaitingBanner; loginStatus = "Waiting for server identification"
            status = "TCP open · waiting for APRS-IS server identification."
        case .closed(let reason):
            fail(reason.map { "APRS-IS connection ended: \(Self.bounded($0, 200))" } ?? "The APRS-IS server closed its connection.", at: date)
        case .bytes(let data):
            guard socketOpen, !data.isEmpty else { return }
            lastBytesAt = date; receivedByteCount = min(1_000_000_000, receivedByteCount + data.count)
            for output in framer.append(data) {
                guard generation == token, running else { return }
                switch output {
                case .rejected: rejectLine()
                case .line(let bytes): handleLine(bytes, at: date, token: token)
                }
            }
        }
    }

    private func handleLine(_ bytes: Data, at date: Date, token: UUID) {
        // Invalid UTF-8 is counted and withheld; silently replacing bytes would
        // corrupt raw APRS data. ASCII Mic-E control bytes remain unchanged.
        guard let line = String(data: bytes, encoding: .utf8) else { rejectLine(); return }
        lastLineAt = date
        if line.first == "#" {
            lastCommentAt = date
            handleComment(String(line.dropFirst()).trimmingCharacters(in: .whitespaces), at: date, token: token)
            return
        }
        guard connected, let packet = Self.packet(line, at: date) else { rejectLine(); return }
        packetCount = min(1_000_000_000, packetCount + 1)
        totalPacketCount = min(1_000_000_000, totalPacketCount + 1)
        lastPacketAt = date
        onPacket?(packet.received(on: .init(kind: .aprsIS)))
    }

    private func handleComment(_ text: String, at date: Date, token: UUID) {
        let words = text.split(whereSeparator: { $0 == " " || $0 == "\t" })
        let isLogin = words.first?.lowercased() == "logresp"
        if phase == .awaitingBanner {
            guard !isLogin, words.count >= 2, let configuration, let transport else { rejectLine(); return }
            serverIdentity = Self.bounded(text, 160)
            phase = .loggingIn
            loginStatus = configuration.accessMode == .transmit ? "Waiting for verified login response" : "Waiting for receive-only login response"
            status = configuration.accessMode == .transmit ? "Server identified · checking APRS-IS passcode." : "Server identified · logging in receive only."
            loginSubscription = configuration.subscription
            transport.login(configuration: configuration, version: version, passcode: passcode) { [weak self] error in
                guard let self, self.generation == token, self.running else { return }
                if let error {
                    self.fail("APRS-IS login could not be submitted: \(Self.bounded(error, 200))", at: self.now())
                } else {
                    self.loginWriteCompleted = true; self.submitPendingSubscription(); self.pumpPackets()
                }
            }
            return
        }
        guard isLogin else { return }
        guard phase == .loggingIn, words.count >= 3, let configuration,
              let responseCall = try? APRSISCallsign.normalized(String(words[1])), responseCall == configuration.callsign else {
            fail("The APRS-IS server returned an unexpected login identity.", at: date, retry: false); return
        }
        let verification = words[2].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ","))
        guard verification == "unverified" || verification == "verified" else {
            fail("The APRS-IS server did not accept the login.", at: date, retry: false); return
        }
        if let server = words.firstIndex(where: { $0.lowercased() == "server" }), server + 1 < words.count {
            serverIdentity = Self.bounded(String(words[server + 1]), 80)
        }
        if configuration.accessMode == .transmit {
            if verification == "verified", passcode != nil {
                authenticationStatus = .transmitReady
                loginStatus = "Transmit Ready · verified login"
                status = "Receiving APRS-IS · transmit login verified."
            } else {
                authenticationStatus = .passcodeRejected
                loginStatus = "Passcode Rejected · receiving only"
                status = "Receiving APRS-IS · passcode rejected. Disconnect to change your passcode or select Receive Only."
            }
        } else {
            // A server reporting verified never overrides the user's choice.
            authenticationStatus = .receiveOnly
            loginStatus = verification == "unverified" ? "Read only · unverified login" : "Read only · server reported verified"
            status = "Receiving APRS-IS · read only."
        }
        phase = .connected
        handshakeBeganAt = nil; submittedSubscription = loginSubscription
        submitPendingSubscription()
        pumpPackets()
    }

    private func submitPendingSubscription() {
        guard connected, loginWriteCompleted, !writingSubscription, activePacket == nil, let configuration, let transport,
              configuration.subscription != submittedSubscription else { return }
        let token = generation, subscription = configuration.subscription
        guard let effective = try? configuration.effectiveSubscription else {
            fail("The APRS-IS subscription or station identity is invalid.", at: now(), retry: false); return
        }
        writingSubscription = true
        transport.updateSubscription(effective) { [weak self] error in
            guard let self, self.generation == token, self.connected else { return }
            self.writingSubscription = false
            if let error { self.fail("The APRS-IS filter could not be submitted: \(Self.bounded(error, 200))", at: self.now()); return }
            self.submittedSubscription = subscription
            self.submitPendingSubscription()
            self.pumpPackets()
        }
    }

    private func fail(_ reason: String, at date: Date, retry: Bool = true) {
        closeTransport()
        handshakeBeganAt = nil; loginStatus = "Not connected"
        if retry, configuration != nil, reconnectAttempt < Self.retryDelays.count {
            let delay = Self.retryDelays[reconnectAttempt]
            reconnectAttempt += 1; nextRetryAt = date.addingTimeInterval(delay)
            phase = .reconnecting; status = "\(reason) Reconnect \(reconnectAttempt)/\(Self.retryDelays.count) in \(Int(delay)) seconds."
        } else {
            nextRetryAt = nil; phase = .attention
            passcode = nil
            status = retry ? "\(reason) Reconnect attempts exhausted; start APRS-IS again when ready." : reason
            monitor?.cancel(); monitor = nil
        }
    }

    private func rejectLine() { rejectedLineCount = min(1_000_000_000, rejectedLineCount + 1) }

    private static func bounded(_ text: String, _ limit: Int) -> String {
        String(text.unicodeScalars.filter { $0.value >= 32 && $0.value != 127 }.prefix(limit))
    }

    private static func packet(_ line: String, at date: Date) -> APRSPacket? {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        let header = line[..<colon].split(separator: ">", omittingEmptySubsequences: false)
        guard header.count == 2, (try? APRSISCallsign.normalized(String(header[0]))) != nil else { return nil }
        let route = header[1].split(separator: ",", omittingEmptySubsequences: false)
        guard let destination = route.first, route.count <= 17,
              (try? APRSISCallsign.normalized(String(destination), minimumBaseLength: 1)) != nil else { return nil }
        let path = route.dropFirst().map(String.init)
        let reception = APRSRouteHeader(source: String(header[0]), destination: String(destination), path: path)
        guard reception.valid else { return nil }
        return APRSPacket(tnc2: line, time: date)
    }
}
