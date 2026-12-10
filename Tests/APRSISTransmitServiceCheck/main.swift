import Foundation

@MainActor private final class InternetWire: APRSISTransport {
    var onEvent: ((APRSISTransportEvent) -> Void)?
    var call = ""
    var packets: [APRSISOutboundPacket] = []
    var starts = 0
    var sendError: APRSISTransmitError?
    func start(host: String, port: UInt16) { starts += 1 }
    func login(configuration: APRSISConfiguration, version: String,
               completion: @escaping @MainActor @Sendable (String?) -> Void) {
        call = configuration.callsign; completion(nil)
    }
    func login(configuration: APRSISConfiguration, version: String, passcode: APRSISPasscode?,
               completion: @escaping @MainActor @Sendable (String?) -> Void) {
        call = configuration.callsign; completion(nil)
    }
    func updateSubscription(_ subscription: APRSISSubscription,
                            completion: @escaping @MainActor @Sendable (String?) -> Void) { completion(nil) }
    func send(_ packet: APRSISOutboundPacket, requestID: UUID, deadline: ContinuousClock.Instant?,
              completion: @escaping @MainActor @Sendable (Result<Void, APRSISTransmitError>) -> Void) {
        if let sendError { completion(.failure(sendError)); return }
        if let deadline, ContinuousClock.now >= deadline { completion(.failure(.expiredBeforeSubmission)); return }
        packets.append(packet); completion(.success(()))
    }
    func cancel() {}
    func line(_ line: String) { onEvent?(.bytes(Data((line + "\r\n").utf8))) }
    func connect(verified: Bool = true) {
        onEvent?(.ready); line("# javAPRSSrvr transmit-QA")
        line("# logresp \(call) \(verified ? "verified" : "unverified"), server TRANSMIT-QA")
    }
}

@MainActor private final class TestState {
    var date = Date()
    var instant = ContinuousClock.now
    var allowed = true
    func advance(_ seconds: TimeInterval) { date.addTimeInterval(seconds); instant = instant.advanced(by: .seconds(seconds)) }
}

@main @MainActor struct InternetTransmitChecks {
    static func main() async throws {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) { precondition(value(), message); checks += 1 }
        func rejects(_ message: String, _ action: () throws -> Void) {
            do { try action(); preconditionFailure(message) } catch { checks += 1 }
        }
        func spin(_ count: Int = 40) async { for _ in 0..<count { await Task.yield() } }
        let suite = "APRSISTransmitQA." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let state = TestState(), wire = InternetWire()
        let session = APRSISSession(transportFactory: { wire }, now: { state.date }, automaticMonitoring: false,
            minimumPacketInterval: .zero)
        let sender = APRSISTransmitController(session: session, preferences: preferences, namespace: "phone-test",
            allowed: { state.allowed }, now: { state.date }, clock: { state.instant })
        let configuration = APRSISConfiguration(callsign: "N0CALL-I",
            subscription: .init(callsigns: ["N0PEER"]), accessMode: .transmit)
        let passcode = try APRSISPasscode("12345")
        func connect(_ config: APRSISConfiguration = configuration, verified: Bool = true) throws {
            try session.start(configuration: config, version: "qa", passcode: config.accessMode == .transmit ? passcode : nil)
            wire.connect(verified: verified)
        }
        func manual() throws -> APRSPositionFix {
            try .init(source: .manual, provider: "Entered coordinates", latitude: 40, longitude: -75,
                timestamp: state.date, receivedAt: state.date)
        }
        func received(from: String = "N0PEER", to: String = "N0CALL-I", text: String,
                      input: APRSReceiveSource.Kind = .aprsIS, at: Date? = nil) -> APRSPacket {
            APRSPacket(tnc2: "\(from)>APRS,TCPIP*::\(to.padding(toLength: 9, withPad: " ", startingAt: 0)):\(text)",
                       time: at ?? state.date)!.received(on: .init(kind: input))
        }
        check(!sender.ready && !sender.automaticAcknowledgements && wire.starts == 0,
              "Constructing the isolated sender neither connects nor opts in to ACKs")
        rejects("Disconnected beacon cannot be reviewed") { _ = try sender.prepareBeacon(position: manual(), symbol: "/>", comment: "QA") }
        try connect(); check(sender.ready && sender.stationSummary.contains("N0CALL-I"), "Verified alphabetic-SSID station becomes available")
        check(wire.packets.isEmpty, "Connecting does not automatically beacon, send messages or ACK")
        let expired = try sender.prepareBeacon(position: manual(), symbol: "A#", comment: "QA")
        state.advance(31)
        check(sender.reviewProblem(expired) != nil, "Monotonic beacon review expires")
        do { try await sender.submitBeacon(expired); preconditionFailure("Expired beacon submitted") } catch { checks += 1 }
        check(wire.packets.isEmpty && sender.submittedBeacons.isEmpty, "Expired beacon emits no packet or submitted-position marker")
        let live = try APRSPositionFix(source: .device, provider: "Device fix", latitude: 40, longitude: -75,
            timestamp: state.date.addingTimeInterval(-119), receivedAt: state.date.addingTimeInterval(-119), accuracy: 20)
        let freshReview = try sender.prepareBeacon(position: live, symbol: "/[", comment: "")
        check(freshReview.expiresAt.timeIntervalSince(state.date) <= 1.001, "Nearly stale fix limits review lifetime below 30 seconds")
        state.advance(2); check(sender.reviewProblem(freshReview) != nil, "Live position cannot outlive its source freshness")
        let stale = try APRSPositionFix(source: .device, provider: "Device fix", latitude: 40, longitude: -75,
            timestamp: state.date.addingTimeInterval(-121), receivedAt: state.date, accuracy: 20)
        rejects("Stale device position cannot prepare") { _ = try sender.prepareBeacon(position: stale, symbol: "/>", comment: "") }
        let inaccurate = try APRSPositionFix(source: .device, provider: "Device fix", latitude: 40, longitude: -75,
            timestamp: state.date, receivedAt: state.date, accuracy: 1_001)
        rejects("Inaccurate device position cannot prepare") { _ = try sender.prepareBeacon(position: inaccurate, symbol: "/>", comment: "") }
        let beacon = try sender.prepareBeacon(position: manual(), symbol: "A#", comment: "QA")
        check(sender.submittedBeacons.isEmpty && beacon.symbol == "A#" && beacon.comment == "QA",
              "Preparing a frozen beacon review creates no submitted marker")
        try await sender.submitBeacon(beacon)
        check(wire.packets.count == 1 && wire.packets[0].kind == .beacon && wire.packets[0].tnc2.contains("N0CALL-I>APRS,TCPIP*"),
              "Reviewed beacon uses direct Internet text and full overlay symbol")
        check(sender.submittedBeaconCount == 1 && sender.status?.contains("submitted") == true,
              "Beacon reports submission without claiming service publication or recipient delivery")
        let submitted = sender.submittedBeacon(for: configuration.callsign)
        check(submitted?.source == configuration.callsign && submitted?.position == APRSPacket(tnc2: wire.packets[0].tnc2)?.position
            && submitted?.symbol == "A#" && submitted?.submittedAt == state.date,
              "Successful submission saves the actual encoded position and symbol separately from reception")
        check(sender.submittedBeacon(for: "N0OTHER-I") == nil,
              "Changing station identity cannot display another station's submitted marker")
        let markerRestore = APRSISTransmitController(session: APRSISSession(automaticMonitoring: false), preferences: preferences, namespace: "phone-test", allowed: { true })
        check(markerRestore.submittedBeacon(for: configuration.callsign) == submitted && markerRestore.submittedBeaconCount == 0,
              "A relaunch restores the display-only submitted position without replay or new session send counts")
        check(APRSISTransmitController(session: session, preferences: preferences, namespace: "other-marker", allowed: { true }).submittedBeacons.isEmpty,
              "Mac and phone submission-marker namespaces remain independent")
        check(sender.reviewProblem(beacon) != nil && sender.beaconProblem != nil, "Beacon review is single use and 30-second paced")
        rejects("Double tap cannot prepare another beacon inside pacing interval") { _ = try sender.prepareBeacon(position: manual(), symbol: "/>", comment: "") }
        check(sender.transmitProblem == nil, "Beacon cooldown does not block messaging")
        rejects("Self message refused") { _ = try sender.prepareMessage(to: "N0CALL-I", text: "hello") }
        rejects("Bulletin/group message refused") { _ = try sender.prepareMessage(to: "BLN1", text: "hello") }
        rejects("General group refused") { _ = try sender.prepareMessage(to: "ALL", text: "hello") }
        rejects("APRS query refused") { _ = try sender.prepareMessage(to: "N0PEER", text: "?APRSP") }
        rejects("Message line injection refused") { _ = try sender.prepareMessage(to: "N0PEER", text: "hello\r\nuser BAD") }
        rejects("Message number injection refused") { _ = try sender.prepareMessage(to: "N0PEER", text: "hello{123") }
        let first = try sender.prepareMessage(to: "N0PEER-IS", text: "hello")
        check(wire.packets.count == 1 && sender.records.isEmpty, "Message preparation creates no write or history record")
        let id = try sender.confirmSend(first); await spin()
        check(sender.records.first?.id == id && sender.records.first?.attempts == 1
            && sender.records.first?.delivery == .awaitingAcknowledgement, "Confirmed personal message waits for ACK after submission")
        check(wire.packets.last?.kind == .message && sender.records.first?.routeSummary == "APRS-IS · N0CALL-I",
              "Outgoing model preserves the explicit Internet route for alphabetic SSIDs")
        rejects("Message review cannot be confirmed twice") { _ = try sender.confirmSend(first) }
        sender.receive(received(from: "N0WRONG", text: "ack\(first.identifier)"))
        sender.receive(received(from: first.to, to: "N0OTHER", text: "ack\(first.identifier)"))
        sender.receive(received(from: first.to, text: "ack\(first.identifier)", input: .bbLink))
        sender.receive(received(from: first.to, text: "ack\(first.identifier)", at: state.date.addingTimeInterval(-121)))
        check(sender.records.first?.delivery == .awaitingAcknowledgement,
              "Wrong peer/recipient, RF copy and stale/history timestamp cannot establish delivery")
        sender.cancelMessage(id: id)
        check(sender.records.first?.delivery == .cancelled, "Cancel stops further retries")
        sender.receive(received(from: first.to, text: "ack\(first.identifier)"))
        check(sender.records.first?.delivery == .acknowledged, "Late matching live ACK still acknowledges a previously submitted cancelled message")
        let second = try sender.prepareMessage(to: "N0PEER", text: "reject test")
        _ = try sender.confirmSend(second); await spin()
        sender.receive(received(text: "rej\(second.identifier)"))
        check(sender.records.first?.delivery == .rejected, "Matching rejection establishes recipient rejection")
        let third = try sender.prepareMessage(to: "N0PEER", text: "reply ACK")
        _ = try sender.confirmSend(third); await spin()
        sender.receive(received(text: "reply{A}\(third.identifier == "ZZ" ? "YY" : "ZZ")"))
        check(sender.records.first?.delivery == .awaitingAcknowledgement, "Wrong reply-ACK cannot acknowledge a different identifier")
        sender.receive(received(text: "reply{A}\(third.identifier)")); await spin()
        check(sender.records.first?.delivery == .acknowledged, "Matching reply-ACK establishes delivery with two-character message IDs")
        let beforeACK = wire.packets.count
        sender.receive(received(text: "incoming{B1")); await spin()
        check(wire.packets.count == beforeACK, "Automatic ACKs are off until explicitly enabled")
        sender.automaticAcknowledgements = true
        let inbound = received(text: "incoming{B1")
        sender.receive(inbound); sender.receive(inbound); await spin()
        check(wire.packets.count == beforeACK + 1 && wire.packets.last?.kind == .acknowledgement,
              "Opt-in numbered personal messages get one Internet ACK with duplicate suppression")
        sender.receive(received(to: "N0OTHER", text: "other{B2"))
        sender.receive(received(to: "BLN1", text: "group{B3"))
        sender.receive(received(text: "?APRSP{B4"))
        sender.receive(received(text: "unnumbered"))
        sender.receive(received(text: "RF{B5", input: .radtelBluetooth)); await spin()
        check(wire.packets.count == beforeACK + 1, "Other recipients/groups/queries/unnumbered/RF packets are never auto-ACKed")
        let beforeBound = wire.packets.count
        for i in 0..<24 { sender.receive(received(text: "bounded{C\(i)")) }
        await spin(100)
        check(wire.packets.count - beforeBound == 16, "At most 16 automatic ACK tasks may be pending")
        state.advance(31); sender.receive(inbound); await spin()
        check(wire.packets.last?.body.hasSuffix("ackB1") == true, "Duplicate ACK window expires after 30 seconds")
        let frozen = try sender.prepareMessage(to: "N0PEER", text: "old session")
        session.stop()
        check(!sender.automaticAcknowledgements && sender.reviewProblem(frozen) != nil, "Disconnect resets ACK permission and invalidates reviews")
        try connect(); check(!sender.automaticAcknowledgements, "A later verified connection never restores automatic ACK opt-in")
        rejects("Old message review cannot cross a socket generation") { _ = try sender.confirmSend(frozen) }
        for i in 0..<5 { _ = try sender.confirmSend(sender.prepareMessage(to: "N0PEER", text: "pending \(i)")) }
        rejects("Sixth pending message cannot be reviewed") { _ = try sender.prepareMessage(to: "N0PEER", text: "sixth") }
        await spin()
        let countBeforeStop = wire.packets.count
        let archivedWaiting = preferences.data(forKey: "phone-test.internetOutbox.v1")!
        session.stop(); await spin()
        check(!sender.hasPending && sender.records.prefix(5).allSatisfy { $0.delivery == .cancelled }, "Disconnect cancels every pending outbox attempt")
        preferences.set(archivedWaiting, forKey: "crash-test.internetOutbox.v1")
        let restored = APRSISTransmitController(session: session, preferences: preferences, namespace: "crash-test", allowed: { true })
        check(!restored.hasPending && restored.records.count == sender.records.count
            && restored.records.prefix(5).allSatisfy { $0.delivery == .cancelled }, "Crash-restored waiting history is visible but never restarted")
        await spin(); check(wire.packets.count == countBeforeStop, "History restoration produces no writes")
        let independent = APRSISTransmitController(session: session, preferences: preferences, namespace: "mac-test", allowed: { true })
        check(independent.records.isEmpty, "Mac and phone namespaces keep separate outgoing history")
        preferences.set(Data(repeating: 65, count: 2_000_001), forKey: "large-test.internetOutbox.v1")
        let oversized = APRSISTransmitController(session: session, preferences: preferences, namespace: "large-test", allowed: { true })
        check(oversized.records.isEmpty && oversized.storageError != nil && oversized.historyNeedsReset,
              "Oversized outbox is refused without replay and requires explicit recovery")
        let unreadable = Data("unreadable outbox".utf8)
        preferences.set(unreadable, forKey: "bad-test.internetOutbox.v1")
        let corrupt = APRSISTransmitController(session: session, preferences: preferences, namespace: "bad-test", allowed: { true })
        corrupt.cancelAll()
        check(corrupt.historyNeedsReset && preferences.data(forKey: "bad-test.internetOutbox.v1") == unreadable,
              "Opening or cancelling an unreadable outbox preserves its exact original bytes")
        try connect()
        rejects("Damaged history must be explicitly reset before a new message") { _ = try corrupt.prepareMessage(to: "N0PEER", text: "preserve original") }
        check(preferences.data(forKey: "bad-test.internetOutbox.v1") == unreadable, "Blocked message leaves unreadable archive unchanged")
        let independentBeacon = try corrupt.prepareBeacon(position: manual(), symbol: "/>", comment: "")
        check(independentBeacon.packet.kind == .beacon,
              "Damaged message history does not block independently reviewed beacons")
        try corrupt.resetOutgoingHistory()
        check(!corrupt.historyNeedsReset && corrupt.storageError == nil && corrupt.records.isEmpty
            && preferences.data(forKey: "bad-test.internetOutbox.v1") != unreadable,
              "Explicit reset replaces the damaged outbox with an empty valid archive")
        let resetMessage = try corrupt.prepareMessage(to: "N0PEER", text: "after reset")
        check(resetMessage.text == "after reset", "Explicit reset restores message preparation without sending")
        let gated = try sender.prepareMessage(to: "N0PEER", text: "foreground")
        state.allowed = false
        check(!sender.ready && sender.reviewProblem(gated) != nil, "Foreground gate blocks an already-reviewed message")
        rejects("Background cannot confirm a message") { _ = try sender.confirmSend(gated) }
        state.allowed = true
        session.stop(); var readOnly = configuration; readOnly.accessMode = .receiveOnly
        try connect(readOnly)
        check(!sender.ready && sender.transmitProblem != nil, "Receive-only connection remains blocked even when server reports verified")
        session.stop(); try connect(verified: false)
        check(!sender.ready && session.authenticationStatus == .passcodeRejected, "Rejected passcode can receive but cannot transmit")
        session.stop()

        // Accelerated production retry loop: four attempts, then timeout; a
        // late matching live ACK can still establish delivery in this session.
        let retryWire = InternetWire()
        let retrySession = APRSISSession(transportFactory: { retryWire }, automaticMonitoring: false, minimumPacketInterval: .zero)
        let retrySender = APRSISTransmitController(session: retrySession, preferences: preferences, namespace: "retry-test", allowed: { true },
            retryDelays: [.milliseconds(100), .milliseconds(100), .milliseconds(100), .milliseconds(100)])
        try retrySession.start(configuration: configuration, version: "qa", passcode: passcode); retryWire.connect()
        let retryReview = try retrySender.prepareMessage(to: "N0PEER", text: "bounded retry")
        _ = try retrySender.confirmSend(retryReview)
        let retryDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while retrySender.records.first?.delivery != .timedOut && ContinuousClock.now < retryDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        check(retryWire.packets.count == 4 && retrySender.records.first?.delivery == .timedOut,
              "Four bounded attempts stop at the retry window")
        retrySender.receive(APRSPacket(tnc2: "N0PEER>APRS,TCPIP*::N0CALL-I :ack\(retryReview.identifier)")!.received(on: .init(kind: .aprsIS)))
        check(retrySender.records.first?.delivery == .acknowledged, "Late live ACK after timeout updates history without restarting attempts")
        retrySession.stop()

        // Cancel a beacon queued behind session pacing, before it reaches the
        // transport. This exercises the UI-parent cancellation forwarding.
        let queuedWire = InternetWire()
        let queuedSession = APRSISSession(transportFactory: { queuedWire }, automaticMonitoring: false, minimumPacketInterval: .seconds(10))
        let queuedSender = APRSISTransmitController(session: queuedSession, preferences: preferences, namespace: "queue-test", allowed: { true })
        try queuedSession.start(configuration: configuration, version: "qa", passcode: passcode); queuedWire.connect()
        let anchor = try APRSISOutboundPacket.message(from: configuration.callsign, to: "N0PEER", text: "anchor", identifier: "QA1")
        try await queuedSession.send(anchor, context: queuedSession.transmitContext())
        let queueFix = try APRSPositionFix(source: .manual, provider: "Manual", latitude: 40, longitude: -75, timestamp: .now, receivedAt: .now)
        let queuedReview = try queuedSender.prepareBeacon(position: queueFix, symbol: "/>", comment: "")
        let submission = Task { try await queuedSender.submitBeacon(queuedReview) }
        await spin(); submission.cancel()
        do { try await submission.value; preconditionFailure("Cancelled queued beacon succeeded") } catch { checks += 1 }
        await spin()
        check(queuedWire.packets.count == 1 && queuedWire.packets[0].kind == .message,
              "Cancelling the UI submission task reaches the nested beacon and prevents its queued write")
        check(queuedSender.submittedBeacons.isEmpty,
              "A cancelled queued beacon cannot create a submitted-position marker")
        queuedSession.stop()
        preferences.set(Data("not a marker archive".utf8), forKey: "bad-marker.submittedBeacons.v1")
        let badMarker = APRSISTransmitController(session: session, preferences: preferences, namespace: "bad-marker", allowed: { true })
        check(badMarker.submittedBeacons.isEmpty && badMarker.submittedBeaconStorageError != nil,
              "Malformed saved marker data never invents a public position")
        // Exercise the three features together through the actual app-owned sender.
        let featureState = TestState(), featureWire = InternetWire()
        let featureSession = APRSISSession(transportFactory: { featureWire }, now: { featureState.date },
            automaticMonitoring: false, minimumPacketInterval: .zero)
        let featureSender = APRSISTransmitController(session: featureSession, preferences: preferences,
            namespace: "three-features", automaticTimers: false, allowed: { featureState.allowed },
            now: { featureState.date }, clock: { featureState.instant })
        let featureInbox = APRSMessageInbox(historyURL: nil, preferences: preferences, preferenceKey: "three-features.received")
        featureInbox.beginConnection()
        featureSession.onPacket = { [weak featureSender, weak featureInbox] packet in
            featureInbox?.receive(packet, localCallsign: configuration.callsign, path: "", acknowledge: false, send: nil)
            featureSender?.receive(packet)
        }
        try featureSession.start(configuration: configuration, version: "qa", passcode: passcode)
        featureWire.connect()
        let automatic = featureSender.automatic
        automatic.draft.latitude = "40.125"
        automatic.draft.longitude = "-75.25"
        automatic.draft.symbol = "A#"
        automatic.draft.comment = "Automatic QA"
        automatic.draft.intervalMinutes = 1
        automatic.draft.sessionMinutes = 15
        check(featureWire.packets.isEmpty && !automatic.armed && featureSender.beaconHistory.records.isEmpty,
              "Opening all three feature stores and editing the draft never sends")
        let automaticReview = try automatic.prepareReview()
        check(featureWire.packets.isEmpty, "An automatic review alone creates no wire or sent-log attempt")
        try automatic.start(automaticReview, confirmed: true)
        await spin(120)
        check(automatic.armed && automatic.submitted == 1 && featureWire.packets.count == 1,
              "Explicit Start sends one initial automatic beacon through the central typed writer")
        check(featureSender.beaconHistory.records.first?.origin == .automatic
            && featureSender.beaconHistory.records.first?.status == .submitted,
              "Automatic submission enters the chronological sent history")
        check(featureSender.submittedBeacon(for: configuration.callsign)?.symbol == "A#"
            && featureSession.packetCount == 0 && featureInbox.records.isEmpty,
              "A submitted map marker never becomes a received packet or conversation")
        rejects("An active automatic session blocks a separate manual review") {
            _ = try featureSender.prepareBeacon(position: manual(), symbol: "/>", comment: "")
        }
        let personal = try featureSender.prepareMessage(to: "N0PEER-7", text: "Messages remain independent")
        _ = try featureSender.confirmSend(personal)
        await spin(120)
        check(featureWire.packets.last?.kind == .message
            && featureSender.records.first?.delivery == .awaitingAcknowledgement && automatic.armed,
              "Conversation messaging remains available during automatic beaconing")
        let address = configuration.callsign.padding(toLength: 9, withPad: " ", startingAt: 0)
        featureWire.line("N0PEER-7>APRS,TCPIP*::\(address):ack\(personal.identifier)")
        featureWire.line("N0PEER-7>APRS,TCPIP*::\(address):An incoming reply{F1")
        check(featureSender.records.first?.delivery == .acknowledged,
              "The existing matching ACK engine still acknowledges outgoing conversation messages")
        let threads = APRSISConversationProjection.conversations(localCallsign: configuration.callsign,
            incoming: featureInbox.records, outgoing: featureSender.records)
        check(threads.count == 1 && threads[0].peer == "N0PEER-7" && threads[0].messages.count == 2,
              "A conversation combines the authoritative sent record and incoming personal reply")
        check(featureSender.conversations.unreadCount(in: threads[0]) == 1,
              "An ACK does not create an unread personal message")
        featureSender.conversations.markRead(threads[0])
        check(featureSender.conversations.unreadCount(in: threads[0]) == 0,
              "Marking the thread read changes read status without touching delivery")
        featureState.advance(60); automatic.tick(); await spin(120)
        check(automatic.submitted == 2 && featureSender.beaconHistory.records.count == 2
            && featureSender.submittedBeacons.count == 1,
              "Each interval is logged while the existing map keeps only the latest submitted marker")
        check(featureSession.packetCount == 2,
              "Only the actual incoming ACK and reply count as received packets")
        featureWire.sendError = .submissionUncertain
        featureState.advance(60); automatic.tick(); await spin(120)
        check(!automatic.armed && featureSender.beaconHistory.records.first?.status == .uncertain
            && featureSender.beaconHistory.canClear,
              "An uncertain automatic write stops the session and terminates its history attempt")
        let featureWrites = featureWire.packets.count
        featureState.advance(180); automatic.tick(); await spin()
        check(featureWire.packets.count == featureWrites,
              "Uncertain automatic beaconing never silently replays after a later tick")
        let restoredFeatures = APRSISTransmitController(session: APRSISSession(automaticMonitoring: false),
            preferences: preferences, namespace: "three-features", automaticTimers: false, allowed: { true })
        check(!restoredFeatures.automatic.armed && restoredFeatures.beaconHistory.records.count == 3,
              "Relaunch restores the sent timeline and draft without automatic authorization")
        check(restoredFeatures.conversations.unreadCount(in: threads[0]) == 0,
              "Conversation read status survives relaunch independently of the message engine")
        try featureSender.beaconHistory.clear()
        check(featureSender.beaconHistory.records.isEmpty && featureSender.submittedBeacons.isEmpty,
              "Clearing sent history also removes its saved local map markers")
        let clearedFeatures = APRSISTransmitController(session: APRSISSession(automaticMonitoring: false),
            preferences: preferences, namespace: "three-features", automaticTimers: false, allowed: { true })
        check(clearedFeatures.beaconHistory.records.isEmpty && clearedFeatures.submittedBeacons.isEmpty,
              "A cleared sent archive does not reimport old marker positions on relaunch")
        featureSender.cancelAll(); featureSession.stop()
        check(queuedSender.beaconHistory.records.first?.status == .cancelled && queuedSender.beaconHistory.canClear,
              "Cancelling a queued manual write completes its history record and releases Clear")
        print("PASS: \(checks) APRS-IS transmit-controller checks; reviewed single-use beacons, freshness/expiry/pacing, personal outbox/retries/live ACKs, opt-in ACK isolation, bounded history, stop/background/reconnect and queued cancellation. Fake transports and isolated preferences only; no Keychain, public network or RF.")
    }
}
