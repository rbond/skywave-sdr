import Combine
import Foundation

/// One explicitly started, receive-only Internet session. It owns no RF sender,
/// message inbox or saved-history replay path. Its app service owns its lifetime.
@MainActor final class APRSISSession: ObservableObject {
    enum Phase: String, Codable, Sendable {
        case stopped, connecting, awaitingBanner, loggingIn, connected, reconnecting, attention
    }
    static let handshakeTimeout: TimeInterval = 20
    static let livenessTimeout: TimeInterval = 180
    static let retryDelays: [TimeInterval] = [2, 4, 8, 16, 30]

    @Published private(set) var phase = Phase.stopped
    @Published private(set) var status = "APRS-IS stopped."
    @Published private(set) var loginStatus = "Not connected"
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
    private var loginSubscription: APRSISSubscription?
    private var submittedSubscription: APRSISSubscription?
    private var writingSubscription = false

    init(transportFactory: @escaping @MainActor () -> any APRSISTransport = { APRSISNativeTransport() },
         now: @escaping () -> Date = { .now }, automaticMonitoring: Bool = true) {
        self.transportFactory = transportFactory; self.now = now; self.automaticMonitoring = automaticMonitoring
    }

    deinit { monitor?.cancel() }

    func start(configuration: APRSISConfiguration, version: String) throws {
        let validated = try configuration.validated()
        _ = try validated.loginLine(version: version)
        stop()
        self.configuration = validated; self.version = version
        filterText = validated.subscription.filterText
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
        _ = try configuration.loginLine(version: version)
        self.configuration = configuration; filterText = validated.filterText
        submitPendingSubscription()
    }

    /// Stop, app suspension and quitting invalidate callbacks, pending controls
    /// and reconnect deadlines. A later Start is always explicit.
    func stop(reason: String = "APRS-IS stopped. Saved observations are retained.") {
        closeTransport()
        monitor?.cancel(); monitor = nil
        configuration = nil; handshakeBeganAt = nil; nextRetryAt = nil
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
        phase = .connecting; status = "Connecting to \(configuration.host):\(configuration.port)…"
        let token = generation
        let connection = transportFactory(); transport = connection
        connection.onEvent = { [weak self] event in self?.receive(event, token: token) }
        connection.start(host: configuration.host, port: configuration.port)
    }

    private func closeTransport() {
        generation = UUID()
        let previous = transport; transport = nil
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
            phase = .loggingIn; loginStatus = "Waiting for receive-only login response"
            status = "Server identified · logging in receive only."
            loginSubscription = configuration.subscription
            transport.login(configuration: configuration, version: version) { [weak self] error in
                guard let self, self.generation == token, self.running, let error else { return }
                self.fail("APRS-IS login could not be submitted: \(Self.bounded(error, 200))", at: self.now())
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
            fail("The APRS-IS server did not accept the receive-only login.", at: date, retry: false); return
        }
        if let server = words.firstIndex(where: { $0.lowercased() == "server" }), server + 1 < words.count {
            serverIdentity = Self.bounded(String(words[server + 1]), 80)
        }
        // A server reporting verified never opens a transmission path in Skywave.
        loginStatus = verification == "unverified" ? "Read only · unverified login" : "Read only · server reported verified"
        phase = .connected; status = "Receiving APRS-IS · read only."
        handshakeBeganAt = nil; submittedSubscription = loginSubscription
        submitPendingSubscription()
    }

    private func submitPendingSubscription() {
        guard connected, !writingSubscription, let configuration, let transport,
              configuration.subscription != submittedSubscription else { return }
        let token = generation, subscription = configuration.subscription
        writingSubscription = true
        transport.updateSubscription(subscription) { [weak self] error in
            guard let self, self.generation == token, self.connected else { return }
            self.writingSubscription = false
            if let error { self.fail("The APRS-IS filter could not be submitted: \(Self.bounded(error, 200))", at: self.now()); return }
            self.submittedSubscription = subscription
            self.submitPendingSubscription()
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
