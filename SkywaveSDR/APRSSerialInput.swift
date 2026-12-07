import Combine
import Foundation

/// Cancellation and freshness are checked synchronously at the final worker
/// boundary, including after dequeue but before any serial bytes are written.
private final class SerialPacketWriteGrant: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var started = false
    let deadline: ContinuousClock.Instant
    let position: APRSPositionFix?
    let maximumAge: TimeInterval
    init(deadline: ContinuousClock.Instant, position: APRSPositionFix?, maximumAge: TimeInterval) {
        self.deadline = deadline; self.position = position; self.maximumAge = maximumAge
    }
    func cancel() { lock.withLock { if !started { cancelled = true } } }
    func begin() -> Bool {
        lock.withLock {
            guard !cancelled, !started, ContinuousClock.now < deadline,
                  position?.problem(at: .now, maximumAge: maximumAge, movement: maximumAge <= 30) == nil else { return false }
            started = true; return true
        }
    }
}

/// Historical radio read-back, never a live frequency inferred from APRS packets.
struct APRSRadioFrequency: Equatable, Sendable {
    let hertz: UInt32
    let bandLabel: String
    let readAt: Date
}

/// A display-only report; USB packet reception never reserves an SDR.
struct APRSSerialActivity: Equatable, Sendable {
    let receiverName: String
    let source: APRSInputSource
    let isConnected: Bool
    let status: String
    let packetCount: Int
    var lastReadFrequency: APRSRadioFrequency? = nil
    var kenwoodPortID: String? = nil
    var packetConnection: KenwoodPacketConnection? = nil

    var title: String { "APRS reception · \(receiverName) · " + (packetConnection.map { "\($0.band.label) · \(source == .kiss ? "KISS" : "APRS output")" } ?? (source == .kiss ? "KISS" : "APRS output")) }
}

/// Owns a packet connection independently of RadioSession and its two SDR allocations.
@MainActor
final class APRSSerialInput: ObservableObject {
    @Published private(set) var ports: [SerialPacketPort] = []
    @Published private(set) var isRunning = false
    @Published private(set) var isConnected = false
    @Published private(set) var status = "Connect a USB radio and select its serial port."
    @Published private(set) var packetCount = 0
    @Published private(set) var lastPacketAt: Date?
    private(set) var connectionPacketCount = 0
    // Health polls these counters once per second; byte fragments must not
    // trigger a full Map/Desk redraw on every serial read.
    private(set) var lastBytesAt: Date?
    private(set) var receivedByteCount = 0
    @Published private(set) var reconnectAttempt = 0
    @Published private(set) var transmitEnabled = false
    @Published private(set) var transmittedPackets = 0
    @Published private(set) var packetConnection: KenwoodPacketConnection?
    @Published private(set) var activity: APRSSerialActivity?
    var isKenwoodSession: Bool { activityReceiver?.isKenwood == true }
    var activePortID: String? { activityReceiver?.id }
    var canTransmit: Bool { isRunning && isConnected && transmitEnabled }
    // A sender captured by a schedule/message belongs to exactly this USB connection.
    private var transmissionSession = UUID()
    private var initialPacketConnection: KenwoodPacketConnection?
    var transmissionIdentity: UUID { transmissionSession }
    func packetSetupSummary(callsign: String, path: String) -> APRSSetupSummary {
        var summary = APRSSetupSummary(callsign: callsign, path: path, transport: "Mac → USB radio",
            connected: isConnected, transmitAccess: canTransmit ? "KISS transmit enabled" : "Receive only / no current writer",
            packetMode: activity?.source == .kiss ? "KISS · selected connection" : "APRS output · selected connection")
        if let connection = packetConnection {
            summary.band = connection.band.label
            summary.frequencyHz = UInt64(connection.frequency)
            summary.modem = connection.speed.label
            summary.packetMode = "\(connection.mode.label) · verified at Start"
            summary.power = connection.power?.label
            summary.readAt = connection.verifiedAt
            summary.settingsSource = "Kenwood settings verified at Start on this USB connection"
            summary.note = "Change packet settings through the existing Stop → Configure/Apply → Start workflow. Opening this summary does not read or change the radio."
        }
        return summary
    }
    func connectionHealth(inbox: APRSMessageInbox) -> APRSConnectionHealth {
        .init(transport: "Mac → USB radio", phase: isConnected ? .connected : isRunning ? (reconnectAttempt > 0 ? .recovering : .connecting) : .stopped,
            lastBytesAt: lastBytesAt, packetCount: connectionPacketCount,
            lastPacketAt: connectionPacketCount > 0 ? lastPacketAt : nil,
            waitingMessages: inbox.records.filter { $0.delivery == .waiting }.count, peerReceipt: inbox.peerReceipt)
    }
    func packetSender() -> APRSPacketSender? {
        guard canTransmit else { return nil }
        let token = transmissionSession
        return { [weak self] frame in
            guard let self, self.canTransmit, self.transmissionSession == token else {
                throw APRSOperationError.invalid("The KISS connection changed. Start the beacon or message again on the current connection.")
            }
            try await self.sendAX25(frame)
        }
    }
    func transmitRoute(callsign: String, path: String) -> APRSTransmitRoute? {
        guard let receiver = activityReceiver else { return nil }
        return .init(via: .init(kind: receiver.isKenwood ? .kenwoodUSB : .usbTNC),
            callsign: callsign, path: path, connection: transmissionIdentity)
    }
    func positionBeaconSender() -> APRSPositionPacketSender? {
        guard canTransmit else { return nil }
        let token = transmissionSession
        return { [weak self] packet, position, maximumAge in
            guard let self, self.canTransmit, self.transmissionSession == token,
                  (1...120).contains(maximumAge), position.source != .manual,
                  position.problem(at: .now, maximumAge: maximumAge, movement: maximumAge <= 30) == nil else {
                throw APRSOperationError.invalid("The position, connection or transmit permission changed.")
            }
            try await self.sendAX25(packet.ax25, position: position, maximumAge: maximumAge)
        }
    }
    private var task: Task<Void, Never>?
    private var run: UUID?
    private let discover: @Sendable () -> [SerialPacketPort]
    private let connect: @Sendable (SerialPacketPort, Int, Bool) throws -> any SerialPacketTransport
    private let verify: @Sendable (any SerialPacketTransport, APRSInputSource) async throws -> KenwoodSettings
    private let retryDelay: Duration
    private let maximumReconnects: Int
    private let transmissionLifetime: Duration
    private struct Transmission: Sendable {
        let id: UUID
        let frame: [UInt8]
        let completion: CheckedContinuation<Void, Error>
        let deadline: ContinuousClock.Instant
        let grant: SerialPacketWriteGrant
    }
    private var outgoing: [Transmission] = []
    private var onDisconnect: (@MainActor () -> Void)?
    private var activityReceiver: (id: String, name: String, source: APRSInputSource, supportsReadback: Bool, isKenwood: Bool)?
    private var monitoredUseID: UUID?
    private var frequencyReadbacks: [String: APRSRadioFrequency] = [:]

    func rememberFrequency(_ frequency: APRSRadioFrequency?, for portID: String) {
        frequencyReadbacks[portID] = frequency
        publishActivity()
    }

    private func publishActivity() {
        guard isRunning, let receiver = activityReceiver else {
            activity = nil; KenwoodUseMonitor.shared.end(monitoredUseID); monitoredUseID = nil; return
        }
        if receiver.supportsReadback, let run {
            monitoredUseID = run
            KenwoodUseMonitor.shared.begin(id: run, portID: receiver.id, owner: receiver.source == .kiss ? .kiss : .aprs,
                                          stop: { [weak self] in self?.stop() })
            KenwoodUseMonitor.shared.update(run, phase: isConnected ? .connected : .starting)
        }
        activity = APRSSerialActivity(receiverName: receiver.name, source: receiver.source,
                                     isConnected: isConnected, status: status, packetCount: packetCount,
                                     lastReadFrequency: receiver.supportsReadback ? frequencyReadbacks[receiver.id] : nil,
                                     kenwoodPortID: receiver.supportsReadback ? receiver.id : nil, packetConnection: packetConnection)
    }

    init(discover: @escaping @Sendable () -> [SerialPacketPort] = { SerialPacketPort.discover() },
         connect: @escaping @Sendable (SerialPacketPort, Int, Bool) throws -> any SerialPacketTransport = { try SerialPacketConnection(port: $0, baud: $1, allowWrites: $2) },
         verify: @escaping @Sendable (any SerialPacketTransport, APRSInputSource) async throws -> KenwoodSettings = { transport, source in
             try await KenwoodControlSession(transport: transport).verifyPacketInput(mode: source == .kiss ? .kiss : .aprs)
         },
         retryDelay: Duration = .seconds(2), maximumReconnects: Int = 5, transmissionLifetime: Duration = .seconds(30)) {
        self.discover = discover
        self.connect = connect
        self.verify = verify
        self.retryDelay = retryDelay
        self.maximumReconnects = maximumReconnects
        self.transmissionLifetime = transmissionLifetime
    }

    deinit {
        task?.cancel()
        for request in outgoing { request.completion.resume(throwing: CancellationError()) }
    }

    func refreshPorts() { ports = discover() }

    func start(portID: String, source: APRSInputSource, baud: Int, allowTransmit: Bool = false,
               onDisconnect: @escaping @MainActor () -> Void = {},
               onPacket: @escaping @MainActor (APRSPacket) -> Void) {
        guard !isRunning, source != .sdr, source != .kenwoodBluetooth, source != .radtel else { return }
        guard !KenwoodUseMonitor.shared.isShuttingDown else {
            status = "Skywave is quitting; wait for radio restoration to finish."
            return
        }
        guard let port = ports.first(where: { $0.id == portID }) else {
            status = "Select a connected USB serial port first."
            return
        }
        if port.supportsKenwoodSetup, let blocker = KenwoodUseMonitor.shared.startBlocker(for: portID) {
            status = blocker
            return
        }
        let token = UUID()
        run = token
        self.onDisconnect = onDisconnect
        activityReceiver = (port.id, port.name, source, port.supportsKenwoodSetup, port.isKenwood)
        isRunning = true
        isConnected = false
        packetCount = 0
        connectionPacketCount = 0
        receivedByteCount = 0; lastBytesAt = nil; reconnectAttempt = 0
        packetConnection = nil
        initialPacketConnection = nil
        lastPacketAt = nil
        transmitEnabled = source == .kiss && allowTransmit
        transmittedPackets = 0
        status = port.supportsKenwoodSetup ? "Verifying Kenwood data band and packet settings…" : "Connecting to the USB radio…"
        publishActivity()
        SkywaveLog.event(.receiver, "APRS USB input started (\(source.rawValue), \(transmitEnabled ? "KISS transmit enabled" : "receive only")).")
        let discover = discover, connect = connect, retryDelay = retryDelay, maximumReconnects = maximumReconnects
        let verify = verify
        // PC verification writes control queries, even on a receive-only session.
        // RF packet writes remain separately gated by canTransmit.
        let writable = transmitEnabled || port.supportsKenwoodSetup
        task = Task.detached(priority: .utility) { [weak self] in
            var failures = 0
            while !Task.isCancelled {
                do {
                    // Resolve the same device identity again; a replug can change /dev/cu.*.
                    guard let port = discover().first(where: { $0.id == portID }) else { throw SerialPacketError.unavailable }
                    let connection = try connect(port, baud, writable)
                    defer { connection.close() }
                    guard !Task.isCancelled else { return }
                    let settings = port.supportsKenwoodSetup ? try await verify(connection, source) : nil
                    try Task.checkCancellation()
                    try await self?.connected(token: token, settings: settings)
                    var parser = APRSPacketInput(source: source)
                    while !Task.isCancelled {
                        if let request = await self?.nextTransmission(token: token) {
                            guard request.grant.begin() else {
                                request.completion.resume(throwing: APRSOperationError.invalid("Queued packet cancelled or its position expired before submission."))
                                continue
                            }
                            do {
                                try Task.checkCancellation()
                                try connection.write(request.frame)
                                request.completion.resume()
                                await self?.transmitted(token: token)
                            } catch {
                                request.completion.resume(throwing: error)
                                throw error
                            }
                        }
                        if let bytes = try connection.read() {
                            failures = 0
                            await self?.recordBytes(bytes.count, token: token)
                            let packets = parser.append(bytes, at: .now)
                            if !packets.isEmpty { await self?.deliver(packets, token: token, onPacket: onPacket) }
                        }
                    }
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    failures += 1
                    let detail = (error as? SerialPacketError)?.diagnostic ?? "connection error"
                    let message = error.localizedDescription
                    let retry = failures <= maximumReconnects && !(error is KenwoodPacketVerificationError)
                    await self?.failed(message: message, diagnostic: detail, attempt: failures,
                                       retry: retry, configuration: error is KenwoodPacketVerificationError, token: token)
                    guard retry else { return }
                    do { try await Task.sleep(for: retryDelay) } catch { return }
                }
            }
        }
    }

    func stop() {
        guard isRunning else { return }
        let worker = task
        let useID = monitoredUseID
        monitoredUseID = nil
        KenwoodUseMonitor.shared.update(useID, phase: .stopping)
        run = nil
        task?.cancel()
        task = nil
        isRunning = false
        isConnected = false
        packetConnection = nil
        transmitEnabled = false
        failOutgoing()
        onDisconnect?()
        onDisconnect = nil
        status = "USB packet reception stopped."
        activityReceiver = nil
        publishActivity()
        if let useID {
            Task {
                await worker?.value
                KenwoodUseMonitor.shared.end(useID)
            }
        }
        SkywaveLog.event(.receiver, "APRS USB input stopped.")
    }

    func stopAndWait() async {
        let worker = task
        let useID = monitoredUseID
        stop()
        await worker?.value
        KenwoodUseMonitor.shared.end(useID)
    }

    private func connected(token: UUID, settings: KenwoodSettings?) throws {
        guard run == token else { return }
        if let settings {
            let verified = try KenwoodPacketConnection(settings: settings, expected: activityReceiver?.source == .kiss ? .kiss : .aprs)
            if let initial = initialPacketConnection,
               initial.band != verified.band || initial.frequency != verified.frequency || initial.speed != verified.speed || initial.power != verified.power || initial.mode != verified.mode {
                throw KenwoodPacketVerificationError.configuration("The packet band or settings changed after disconnection. Stop, review the configuration, and start a new connection.")
            }
            packetConnection = verified
            if initialPacketConnection == nil { initialPacketConnection = verified }
            if let portID = activityReceiver?.id { KenwoodBandMonitor.shared.record(settings, for: portID) }
        }
        transmissionSession = UUID()
        connectionPacketCount = 0; lastBytesAt = nil
        reconnectAttempt = 0
        isConnected = true
        status = packetConnection.map { "\($0.summary) · waiting for APRS packets." } ?? "USB radio connected · waiting for APRS packets."
        publishActivity()
        SkywaveLog.event(.receiver, "APRS USB connection opened (\(transmitEnabled ? "KISS transmit enabled" : "receive only")).")
    }

    private func deliver(_ packets: [APRSPacket], token: UUID,
                         onPacket: @MainActor (APRSPacket) -> Void) {
        guard run == token else { return }
        packetCount += packets.count
        connectionPacketCount += packets.count
        lastPacketAt = packets.last?.time
        status = packetConnection.map { "Receiving APRS · \($0.summary)" } ?? "Receiving APRS packets over USB."
        publishActivity()
        let source = APRSReceiveSource(kind: activityReceiver?.isKenwood == true ? .kenwoodUSB : .usbTNC)
        for packet in packets { onPacket(packet.received(on: source)) }
    }

    private func recordBytes(_ count: Int, token: UUID) {
        guard run == token, count > 0 else { return }
        lastBytesAt = .now
        receivedByteCount = min(1_000_000_000, receivedByteCount + count)
    }

    private func failed(message: String, diagnostic: String, attempt: Int, retry: Bool, configuration: Bool, token: UUID) {
        guard run == token else { return }
        reconnectAttempt = attempt
        isConnected = false
        packetConnection = nil
        failOutgoing()
        onDisconnect?()
        SkywaveLog.event(.receiver, "APRS USB connection failed (\(diagnostic)); \(retry ? "reconnect \(attempt)/\(maximumReconnects)" : "retries exhausted").", level: .error)
        status = retry ? "\(message) Reconnecting (\(attempt)/\(maximumReconnects))…" : configuration ? message : "\(message) Reconnect attempts exhausted. Refresh ports and start again."
        if !retry {
            run = nil
            isRunning = false
            transmitEnabled = false
            task = nil
            onDisconnect = nil
            activityReceiver = nil
        }
        publishActivity()
    }

    /// Encodes only a KISS data frame; this API cannot send TNC configuration commands.
    func sendAX25(_ frame: [UInt8], position: APRSPositionFix? = nil, maximumAge: TimeInterval = 120) async throws {
        guard canTransmit else { throw APRSOperationError.invalid("Connect KISS TNC with Enable APRS transmit selected first.") }
        guard frame.count <= 512, APRSPacket(ax25: frame, time: .now) != nil else {
            throw APRSOperationError.invalid("Invalid APRS AX.25 frame.")
        }
        guard outgoing.count < 16 else { throw APRSOperationError.invalid("The TNC transmit queue is full. Try again shortly.") }
        let id = UUID()
        var deadline = ContinuousClock.now.advanced(by: transmissionLifetime)
        if let position {
            if let problem = position.problem(at: .now, maximumAge: maximumAge, movement: maximumAge <= 30) { throw APRSOperationError.invalid(problem) }
            let remaining = max(0,maximumAge-Date.now.timeIntervalSince(position.timestamp))
            deadline = min(deadline, ContinuousClock.now.advanced(by: .seconds(min(10,remaining))))
        }
        let grant = SerialPacketWriteGrant(deadline: deadline, position: position, maximumAge: maximumAge)
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { completion in
                outgoing.append(Transmission(id: id, frame: KISSFrame.data(frame), completion: completion,
                                             deadline: grant.deadline, grant: grant))
            }
        } onCancel: {
            grant.cancel()
            Task { @MainActor [weak self] in self?.cancelTransmission(id) }
        }
    }

    private func nextTransmission(token: UUID) -> Transmission? {
        guard run == token, canTransmit else { return nil }
        while !outgoing.isEmpty {
            let request = outgoing.removeFirst()
            if ContinuousClock.now < request.deadline { return request }
            request.completion.resume(throwing: APRSOperationError.invalid("The queued packet expired. Send it again if still needed."))
        }
        return nil
    }

    private func transmitted(token: UUID) {
        guard run == token else { return }
        transmittedPackets += 1
        SkywaveLog.event(.receiver, "APRS KISS packet handed to the TNC.")
    }

    private func cancelTransmission(_ id: UUID) {
        if let index = outgoing.firstIndex(where: { $0.id == id }) {
            let request = outgoing.remove(at: index); request.grant.cancel(); request.completion.resume(throwing: CancellationError())
        }
    }

    private func failOutgoing() {
        let requests = outgoing
        outgoing.removeAll()
        for request in requests { request.grant.cancel(); request.completion.resume(throwing: APRSOperationError.invalid("The USB connection closed before the packet was handed to the TNC.")) }
    }
}
