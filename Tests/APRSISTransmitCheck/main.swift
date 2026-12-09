import Foundation

@MainActor private final class TestClock {
    var date = Date(timeIntervalSince1970: 1_800_000_000)
    var instant = ContinuousClock.now
    func advance(_ duration: Duration) {
        instant = instant.advanced(by: duration)
        let parts = duration.components
        date = date.addingTimeInterval(Double(parts.seconds) + Double(parts.attoseconds) / 1e18)
    }
}

@MainActor private final class PacketTransport: APRSISTransport {
    var onEvent: ((APRSISTransportEvent) -> Void)?
    var loginCompletions: [@MainActor @Sendable (String?) -> Void] = []
    var filterCompletions: [@MainActor @Sendable (String?) -> Void] = []
    var packetCompletions: [UUID: @MainActor @Sendable (Result<Void, APRSISTransmitError>) -> Void] = [:]
    var packetIDs: [UUID] = []
    var logins: [String] = []
    var filters: [String] = []
    var packets: [APRSISOutboundPacket] = []
    var autoLogin = true, autoFilter = true, autoPacket = true
    var cancellationIsQueued = false
    var cancellations = 0
    func start(host: String, port: UInt16) {}
    func login(configuration: APRSISConfiguration, version: String,
               completion: @escaping @MainActor @Sendable (String?) -> Void) {
        login(configuration: configuration, version: version, passcode: nil, completion: completion)
    }
    func login(configuration: APRSISConfiguration, version: String, passcode: APRSISPasscode?,
               completion: @escaping @MainActor @Sendable (String?) -> Void) {
        do {
            logins.append(try configuration.loginLine(version: version, passcode: passcode))
            if autoLogin { completion(nil) } else { loginCompletions.append(completion) }
        } catch { completion(error.localizedDescription) }
    }
    func updateSubscription(_ subscription: APRSISSubscription,
                            completion: @escaping @MainActor @Sendable (String?) -> Void) {
        filters.append(try! subscription.controlLine())
        if autoFilter { completion(nil) } else { filterCompletions.append(completion) }
    }
    func send(_ packet: APRSISOutboundPacket, requestID: UUID, deadline: ContinuousClock.Instant?,
              completion: @escaping @MainActor @Sendable (Result<Void, APRSISTransmitError>) -> Void) {
        packets.append(packet); packetIDs.append(requestID)
        if autoPacket { completion(.success(())) } else { packetCompletions[requestID] = completion }
    }
    func cancelSend(_ requestID: UUID) {
        packetCompletions.removeValue(forKey: requestID)?(.failure(cancellationIsQueued ? .cancelledBeforeSubmission : .submissionUncertain))
    }
    func cancel() {
        cancellations += 1
        let callbacks = packetCompletions.values; packetCompletions.removeAll()
        for completion in callbacks { completion(.failure(.submissionUncertain)) }
    }
    func line(_ text: String) { onEvent?(.bytes(Data((text + "\r\n").utf8))) }
    func identify() { onEvent?(.ready); line("# aprsc transmit-QA") }
    func accept(_ response: String = "verified") { line("# logresp N0QA-IS \(response), server TX-QA") }
    func finishPacket(_ id: UUID, _ result: Result<Void, APRSISTransmitError> = .success(())) {
        packetCompletions.removeValue(forKey: id)?(result)
    }
}

@MainActor private final class Fixture {
    let clock = TestClock()
    var wires: [PacketTransport] = []
    let interval: Duration
    init(interval: Duration = .zero) { self.interval = interval }
    lazy var session = APRSISSession(transportFactory: { [unowned self] in
        let wire = PacketTransport(); wires.append(wire); return wire
    }, now: { [unowned self] in clock.date }, automaticMonitoring: false,
        minimumPacketInterval: interval, packetNow: { [unowned self] in clock.instant })
    var wire: PacketTransport { wires.last! }
    func start(mode: APRSISAccessMode = .transmit) throws {
        let config = APRSISConfiguration(callsign: "N0QA-IS", subscription: .init(callsigns: ["N0PEER"]), accessMode: mode)
        try session.start(configuration: config, version: "transmit-QA", passcode: mode == .transmit ? APRSISPasscode("12345") : nil)
    }
    func ready(mode: APRSISAccessMode = .transmit, response: String = "verified") throws {
        try start(mode: mode); wire.identify(); wire.accept(response)
    }
}

@MainActor private final class Attempt {
    var result: Result<Void, any Error>?
    var task: Task<Void, Never>?
    func launch(_ session: APRSISSession, _ packet: APRSISOutboundPacket, _ context: APRSISSendContext,
                deadline: ContinuousClock.Instant? = nil) {
        task = Task {
            do { try await session.send(packet, context: context, deadline: deadline); result = .success(()) }
            catch { result = .failure(error) }
        }
    }
    var error: APRSISTransmitError? { if case .failure(let error) = result { return error as? APRSISTransmitError }; return nil }
    var succeeded: Bool { if case .success = result { return true }; return false }
}

@main @MainActor struct APRSISTransmitChecks {
    static func main() async throws {
        var checks = 0
        func check(_ value: Bool, _ message: String) { precondition(value, message); checks += 1 }
        func rejects(_ message: String, _ operation: () throws -> Void) {
            do { try operation(); preconditionFailure(message) } catch { checks += 1 }
        }
        func wait(_ message: String, _ predicate: () -> Bool) async throws {
            let end = ContinuousClock.now.advanced(by: .seconds(2))
            while !predicate() { precondition(ContinuousClock.now < end, message); try await Task.sleep(for: .milliseconds(1)) }
        }
        let beacon = try APRSISOutboundPacket.beacon(from: "n0qa-is", latitude: 33.75, longitude: -84.4,
            symbol: "/>", comment: "Skywave")
        check(beacon.source == "N0QA-IS" && beacon.kind == .beacon && beacon.body == "=3345.00N/08424.00W>Skywave", "Internet beacon encodes exact coordinates and messaging capability")
        check(beacon.tnc2 == "N0QA-IS>APRS,TCPIP*:=3345.00N/08424.00W>Skywave" && beacon.line == beacon.tnc2 + "\r\n", "Originated Internet header has only TCPIP* and one CRLF")
        check(beacon.bytes == Data(beacon.line.utf8) && beacon.bytes.count <= 512, "Packet bytes are the bounded TNC2 line")
        for symbol in ["\\&", "A&", "9#", "/["] {
            let packet = try APRSISOutboundPacket.beacon(from: "N0QA-7", latitude: 0, longitude: 0, symbol: symbol, comment: "", messagingCapable: false)
            check(APRSPacket(tnc2: packet.tnc2)?.symbol == symbol && packet.body.first == "!", "Full primary/alternate/overlay symbols round trip independently of RF choices")
        }
        let boundary = try APRSISOutboundPacket.beacon(from: "N0QA", latitude: 89.999999, longitude: -179.999999, symbol: "/-", comment: String(repeating: "x", count: 43))
        check(boundary.body.contains("9000.00N/18000.00W-"), "Rounded coordinate boundaries remain canonical")
        for invalidSymbol in [">", "//>", "a#", " /", "é"] {
            rejects("Incomplete or invalid symbol is refused") { _ = try APRSISOutboundPacket.beacon(from: "N0QA", latitude: 0, longitude: 0, symbol: invalidSymbol, comment: "") }
        }
        for badCoordinate in [Double.nan, .infinity, 91] {
            rejects("Nonfinite/out-of-range beacon coordinate is refused") { _ = try APRSISOutboundPacket.beacon(from: "N0QA", latitude: badCoordinate, longitude: 0, symbol: "/>", comment: "") }
        }
        for badComment in [String(repeating: "x", count: 44), "x\r\n#filter b/BAD", "café"] {
            rejects("Oversized, injected or nonASCII beacon comment is refused") { _ = try APRSISOutboundPacket.beacon(from: "N0QA", latitude: 0, longitude: 0, symbol: "/>", comment: badComment) }
        }
        let message = try APRSISOutboundPacket.message(from: "N0QA-IS", to: "n0peer-9", text: "Hello", identifier: "A1")
        check(message.kind == .message && message.body == ":N0PEER-9 :Hello{A1", "Addressed message uses padded nine-character addressee and identifier")
        let alpha = try APRSISOutboundPacket.message(from: "N0QA-7", to: "KM4YSC-IS", text: String(repeating: "x", count: 67), identifier: "12345")
        check(alpha.body.hasPrefix(":KM4YSC-IS:") && alpha.bytes.count <= 512, "Maximum-length Internet recipient and message fit the wire limit")
        let ack = try APRSISOutboundPacket.acknowledgement(from: "N0QA-IS", to: "N0PEER-9", identifier: "A1")
        check(ack.kind == .acknowledgement && ack.body == ":N0PEER-9 :ackA1", "Acknowledgement uses the Internet envelope with no RF address conversion")
        for text in ["", "   ", String(repeating: "x", count: 68), "bad{", "bad|", "bad~", "bad\n", "café"] {
            rejects("Invalid message text cannot become data or commands") { _ = try APRSISOutboundPacket.message(from: "N0QA-IS", to: "N0PEER", text: text, identifier: "A1") }
        }
        for identifier in ["", "123456", "A1}", "A 1", "A\r\n", "é"] {
            rejects("Invalid message identifier is refused") { _ = try APRSISOutboundPacket.message(from: "N0QA-IS", to: "N0PEER", text: "Hi", identifier: identifier) }
            rejects("Invalid acknowledgement identifier is refused") { _ = try APRSISOutboundPacket.acknowledgement(from: "N0QA-IS", to: "N0PEER", identifier: identifier) }
        }
        for recipient in ["ALL", "QST", "CQ", "BLN1", "N0QA-IS", "N0PEER\r\nBAD"] {
            rejects("Group, self or injected recipient is refused") { _ = try APRSISOutboundPacket.message(from: "N0QA-IS", to: recipient, text: "Hi", identifier: "A1") }
        }
        rejects("Source cannot inject header/control data") { _ = try APRSISOutboundPacket.message(from: "N0QA\r\nuser BAD", to: "N0PEER", text: "Hi", identifier: "A1") }
        rejects("Internet alpha SSIDs do not change RF validation") { _ = try APRSAddress("N0QA-IS") }
        let rf = try APRSOutboundPacket.message(from: "N0QA-7", to: "N0PEER-9", path: "WIDE1-1", text: "Hello", identifier: "A1")
        check(rf.tnc2.contains(",WIDE1-1:") && !rf.tnc2.contains("TCPIP") && rf.ax25.first != 78, "RF packets retain their distinct address/frame format")

        let ro = Fixture(); try ro.ready(mode: .receiveOnly)
        rejects("Receive Only cannot produce a transmit context") { _ = try ro.session.transmitContext() }
        check(ro.wire.packets.isEmpty, "A verified response in Receive Only emits no data")
        let rejected = Fixture(); try rejected.ready(response: "unverified")
        rejects("Rejected passcode cannot produce a transmit context") { _ = try rejected.session.transmitContext() }
        check(rejected.wire.packets.isEmpty, "Unverified transmit request emits no data")
        let normal = Fixture(); try normal.ready(); let context = try normal.session.transmitContext()
        check(context.callsign == "N0QA-IS", "Transmit context freezes current normalized station")
        let sent = Attempt(); sent.launch(normal.session, beacon, context)
        try await wait("normal send must settle") { sent.result != nil }
        check(sent.succeeded && normal.wire.packets == [beacon], "Verified current context submits exactly the reviewed packet")
        let wrongSource = Attempt(); wrongSource.launch(normal.session, alpha, context)
        try await wait("wrong source must settle") { wrongSource.result != nil }
        check(wrongSource.error == .sourceMismatch && normal.wire.packets.count == 1, "Source/context mismatch never reaches transport")
        let expired = Attempt(); expired.launch(normal.session, beacon, context, deadline: .now.advanced(by: .seconds(-1)))
        try await wait("expired packet must settle") { expired.result != nil }
        check(expired.error == .expiredBeforeSubmission && normal.wire.packets.count == 1, "Already-expired review never reaches transport")
        normal.session.stop()
        let stale = Attempt(); stale.launch(normal.session, beacon, context)
        try await wait("stale context must settle") { stale.result != nil }
        check(stale.error == .staleConnection && normal.wire.packets.count == 1, "Stopped socket context cannot submit")

        let login = Fixture(); try login.start(); login.wire.autoLogin = false; login.wire.identify(); login.wire.accept()
        let beforeCompletion = Attempt(); beforeCompletion.launch(login.session, message, try login.session.transmitContext())
        await Task.yield()
        check(login.session.transmitReady && login.wire.packets.isEmpty, "Server verification alone cannot overtake outstanding login write")
        login.wire.loginCompletions.removeFirst()(nil)
        try await wait("packet after login completion") { beforeCompletion.result != nil }
        check(beforeCompletion.succeeded && login.wire.packets == [message], "Login completion releases verified packet queue")
        login.session.stop()

        let stalledLogin = Fixture(); try stalledLogin.start()
        stalledLogin.wire.autoLogin = false; stalledLogin.wire.identify(); stalledLogin.wire.accept()
        let loginExpiry = Attempt()
        loginExpiry.launch(stalledLogin.session, beacon, try stalledLogin.session.transmitContext(), deadline: .now.advanced(by: .milliseconds(10)))
        try await Task.sleep(for: .milliseconds(20)); stalledLogin.session.checkTimeouts()
        try await wait("login-blocked expiry settles") { loginExpiry.result != nil }
        check(loginExpiry.error == .expiredBeforeSubmission && stalledLogin.wire.packets.isEmpty && stalledLogin.wire.loginCompletions.count == 1,
              "Queued expiry settles even while a successful login write callback is still missing")
        stalledLogin.session.stop()

        let filters = Fixture(); try filters.ready(); filters.wire.autoFilter = false
        try filters.session.updateSubscription(.init(callsigns: ["N0NEXT"]))
        let afterFilter = Attempt(); afterFilter.launch(filters.session, ack, try filters.session.transmitContext())
        await Task.yield()
        check(filters.wire.filters.count == 1 && filters.wire.packets.isEmpty, "Packets do not overtake an outstanding filter write")
        filters.wire.filterCompletions.removeFirst()(nil)
        try await wait("packet after filter") { afterFilter.result != nil }
        check(afterFilter.succeeded && filters.wire.packets == [ack], "Completed filter releases data without reconnect")
        filters.session.stop()

        let stalledFilter = Fixture(); try stalledFilter.ready(); stalledFilter.wire.autoFilter = false
        try stalledFilter.session.updateSubscription(.init(callsigns: ["N0NEXT"]))
        let filterExpiry = Attempt()
        filterExpiry.launch(stalledFilter.session, beacon, try stalledFilter.session.transmitContext(), deadline: .now.advanced(by: .milliseconds(10)))
        try await Task.sleep(for: .milliseconds(20)); stalledFilter.session.checkTimeouts()
        try await wait("filter-blocked expiry settles") { filterExpiry.result != nil }
        check(filterExpiry.error == .expiredBeforeSubmission && stalledFilter.wire.packets.isEmpty && stalledFilter.wire.filterCompletions.count == 1,
              "Queued expiry settles independently of a stalled filter and ongoing receive session")
        stalledFilter.session.stop()

        let held = Fixture(); try held.ready(); held.wire.autoPacket = false
        let heldContext = try held.session.transmitContext()
        let first = Attempt(), second = Attempt()
        first.launch(held.session, message, heldContext); second.launch(held.session, beacon, heldContext)
        try await wait("first packet enters transport") { held.wire.packets.count == 1 }
        check(second.result == nil, "Only one packet operation is handed to transport at once")
        let lateCompletion = held.wire.packetCompletions[held.wire.packetIDs[0]]!
        held.session.stop()
        try await wait("stop settles active and pending") { first.result != nil && second.result != nil }
        check(first.error == .submissionUncertain && second.error == .cancelledBeforeSubmission, "Stop distinguishes in-flight uncertainty from an unsubmitted queue item")
        lateCompletion(.success(()))
        check(first.error == .submissionUncertain && held.wire.packets.count == 1 && !held.session.transmitReady, "Late success cannot complete twice or authorize/replay a stopped send")

        let cancel = Fixture(); try cancel.ready(); cancel.wire.autoPacket = false
        let cancelContext = try cancel.session.transmitContext()
        let active = Attempt(), queued = Attempt()
        active.launch(cancel.session, message, cancelContext); queued.launch(cancel.session, beacon, cancelContext)
        try await wait("cancel fixture handoff") { cancel.wire.packets.count == 1 }
        queued.task?.cancel(); try await wait("queued cancellation settles") { queued.result != nil }
        check(queued.error == .cancelledBeforeSubmission && cancel.wire.packets.count == 1, "Task cancellation removes an unsubmitted packet")
        active.task?.cancel(); try await wait("active cancellation settles") { active.result != nil }
        check(active.error == .submissionUncertain && cancel.session.transmitReady, "In-flight cancellation settles uncertainty without disconnecting reception")
        cancel.session.stop()

        let expiry = Fixture(); try expiry.ready(); expiry.wire.autoPacket = false
        let expiryContext = try expiry.session.transmitContext()
        let blocker = Attempt(), expiring = Attempt()
        blocker.launch(expiry.session, message, expiryContext)
        try await wait("expiry blocker handoff") { expiry.wire.packets.count == 1 }
        expiring.launch(expiry.session, beacon, expiryContext, deadline: .now.advanced(by: .milliseconds(20)))
        try await Task.sleep(for: .milliseconds(30))
        expiry.session.checkTimeouts()
        try await wait("expiry behind active packet settles") { expiring.result != nil }
        check(expiring.error == .expiredBeforeSubmission && blocker.result == nil,
              "An active packet write cannot block expiry cleanup of later requests")
        expiry.wire.finishPacket(expiry.wire.packetIDs[0])
        try await wait("queued expiry settles") { expiring.result != nil && blocker.result != nil }
        check(expiring.error == .expiredBeforeSubmission && expiry.wire.packets.count == 1, "A review expiring while queued is checked immediately before handoff")
        expiry.session.stop()

        let paced = Fixture(interval: .seconds(1)); try paced.ready(); let pacedContext = try paced.session.transmitContext()
        let p1 = Attempt(), p2 = Attempt()
        p1.launch(paced.session, message, pacedContext)
        try await wait("first paced completion") { p1.result != nil }
        p2.launch(paced.session, ack, pacedContext); await Task.yield()
        check(paced.wire.packets.count == 1 && p2.result == nil, "Global packet pacing holds a second kind of packet")
        paced.clock.advance(.milliseconds(999)); paced.session.checkTimeouts()
        check(paced.wire.packets.count == 1, "Injected monotonic clock cannot release data early")
        paced.clock.advance(.milliseconds(1)); paced.session.checkTimeouts()
        try await wait("pacing releases packet") { p2.result != nil }
        check(p2.succeeded && paced.wire.packets == [message, ack], "One-second pacing is shared across messages and acknowledgements")
        paced.session.stop()

        let bounded = Fixture(); try bounded.ready(); bounded.wire.autoPacket = false
        let boundedContext = try bounded.session.transmitContext()
        let attempts = (0...APRSISSession.maximumPendingPackets).map { _ in Attempt() }
        for attempt in attempts { attempt.launch(bounded.session, message, boundedContext) }
        try await wait("queue bound must reject overflow") { attempts.contains { $0.error == .queueFull } }
        check(bounded.wire.packets.count == 1 && attempts.filter { $0.error == .queueFull }.count == 1, "Packet queue is bounded with one deterministic overflow")
        bounded.session.stop()
        try await wait("all bounded requests settle onStop") { attempts.allSatisfy { $0.result != nil } }
        check(attempts.filter { $0.error == .cancelledBeforeSubmission }.count == APRSISSession.maximumPendingPackets - 1,
              "Stop settles every queued bounded request")

        let reconnect = Fixture(); try reconnect.ready(); reconnect.wire.autoPacket = false
        let oldContext = try reconnect.session.transmitContext()
        let pending = Attempt(); pending.launch(reconnect.session, message, oldContext)
        try await wait("reconnect packet handoff") { reconnect.wire.packets.count == 1 }
        reconnect.wire.onEvent?(.closed("QA connection loss"))
        try await wait("disconnect settles send") { pending.result != nil }
        reconnect.clock.advance(.seconds(2)); reconnect.session.checkTimeouts()
        reconnect.wire.identify(); reconnect.wire.accept()
        check(reconnect.session.transmitReady && reconnect.wires.count == 2 && reconnect.wire.packets.isEmpty,
              "Verified reconnect never replays earlier data")
        let oldReview = Attempt(); oldReview.launch(reconnect.session, beacon, oldContext)
        try await wait("old review rejected") { oldReview.result != nil }
        check(oldReview.error == .staleConnection && reconnect.wire.packets.isEmpty, "A reconnect requires a new reviewed context")
        reconnect.session.stop(); ro.session.stop(); rejected.session.stop()
        print("PASS: \(checks) APRS-IS transmit assertions; strict Internet packet encoding, full symbols, authorization/context, login/filter ordering, cancellation settlement, queued expiry, monotonic pacing, bounded queue and no reconnect replay. Fake transports only; no external server or RF.")
    }
}
