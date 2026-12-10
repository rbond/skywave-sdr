import Foundation

@MainActor private final class AutomaticWire: APRSISTransport {
    var onEvent: ((APRSISTransportEvent) -> Void)?
    var call = ""
    var packets: [APRSISOutboundPacket] = []
    var error: APRSISTransmitError?
    var hold = false
    var cancelled = 0
    var completions: [@MainActor @Sendable (Result<Void, APRSISTransmitError>) -> Void] = []
    func start(host: String, port: UInt16) {}
    func login(configuration: APRSISConfiguration, version: String, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        call = configuration.callsign; completion(nil)
    }
    func login(configuration: APRSISConfiguration, version: String, passcode: APRSISPasscode?,
               completion: @escaping @MainActor @Sendable (String?) -> Void) {
        call = configuration.callsign; completion(nil)
    }
    func updateSubscription(_ subscription: APRSISSubscription, completion: @escaping @MainActor @Sendable (String?) -> Void) { completion(nil) }
    func send(_ packet: APRSISOutboundPacket, requestID: UUID, deadline: ContinuousClock.Instant?,
              completion: @escaping @MainActor @Sendable (Result<Void, APRSISTransmitError>) -> Void) {
        if let error { completion(.failure(error)) }
        else {
            packets.append(packet)
            if hold { completions.append(completion) } else { completion(.success(())) }
        }
    }
    func cancelSend(_ requestID: UUID) { cancelled += 1 }
    func cancel() {}
    func connected() {
        onEvent?(.ready)
        onEvent?(.bytes(Data("# aprsc automatic-QA\r\n".utf8)))
        onEvent?(.bytes(Data("# logresp \(call) verified, server AUTOMATIC-QA\r\n".utf8)))
    }
}
@MainActor private final class PositionProvider: APRSDevicePositionTracking {
    var starts = 0, stops = 0
    var update: (@MainActor (Result<APRSPositionFix, Error>) -> Void)?
    func start(_ update: @escaping @MainActor (Result<APRSPositionFix, Error>) -> Void) { starts += 1; self.update = update }
    func stop() { stops += 1; update = nil }
    func emit(_ fix: APRSPositionFix) { update?(.success(fix)) }
}
@MainActor private final class AutomaticState {
    var date = Date()
    var instant = ContinuousClock.now
    var allowed = true
    var blocking: String?
    var factories = 0
    func advance(_ seconds: Double) { date.addTimeInterval(seconds); instant = instant.advanced(by: .seconds(seconds)) }
}

@main @MainActor struct APRSISAutomaticBeaconCheck {
    static func main() async throws {
        var count = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) { precondition(value(), message); count += 1 }
        func rejects(_ message: String, _ action: () throws -> Void) {
            do { try action(); preconditionFailure(message) } catch { count += 1 }
        }
        func settle() async { for _ in 0..<150 { await Task.yield() } }
        let name = "AutomaticBeaconQA." + UUID().uuidString, preferences = UserDefaults(suiteName: name)!
        defer { preferences.removePersistentDomain(forName: name) }
        let state = AutomaticState(), wire = AutomaticWire(), provider = PositionProvider()
        let session = APRSISSession(transportFactory: { wire }, now: { state.date }, automaticMonitoring: false,
            minimumPacketInterval: .zero, packetNow: { state.instant })
        let config = APRSISConfiguration(callsign: "N0AUTO-I", subscription: .init(callsigns: ["N0PEER"]), accessMode: .transmit)
        func connect() throws {
            try session.start(configuration: config, version: "automatic-QA", passcode: APRSISPasscode("12345")); wire.connected()
            check(session.transmitReady, "Fake verified login establishes a transmit context: \(session.status) / \(session.loginStatus)")
        }
        func engine(_ namespace: String) -> APRSISAutomaticBeaconing {
            APRSISAutomaticBeaconing(preferences: preferences, namespace: namespace, context: {
                guard state.allowed else { throw APRSISTransmitError.notAuthorized }
                return try session.transmitContext()
            }, problem: { state.blocking }, send: { packet, position, context, deadline in
                check(packet.kind == .beacon && packet.source == context.callsign && position.latitude.isFinite,
                      "Every automatic send remains a typed Internet beacon for the frozen station")
                try await session.send(packet, context: context, deadline: deadline)
            }, providerFactory: { state.factories += 1; return provider },
                now: { state.date }, clock: { state.instant }, timers: false)
        }
        preferences.set("40", forKey: "fixed.beaconDraft.latitude")
        preferences.set("-75", forKey: "fixed.beaconDraft.longitude")
        preferences.set("A#", forKey: "fixed.beaconDraft.symbol")
        preferences.set("Automatic QA", forKey: "fixed.beaconDraft.comment")
        let fixed = engine("fixed")
        check(!fixed.armed && !fixed.tracking && state.factories == 0 && wire.packets.isEmpty,
              "Opening automatic controls starts neither a location provider nor a connection/send")
        check(fixed.draft.latitude == "40" && fixed.draft.longitude == "-75" && fixed.draft.symbol == "A#",
              "First automatic draft inherits the existing entered manual coordinates and full symbol")
        rejects("Disconnected automatic session cannot be reviewed") { _ = try fixed.prepareReview() }
        try connect()
        fixed.draft.intervalMinutes = 1; fixed.draft.sessionMinutes = 15
        let unconfirmed = try fixed.prepareReview()
        check(wire.packets.isEmpty && !fixed.armed, "Preparing an automatic review never sends")
        rejects("A session requires explicit authorization") { try fixed.start(unconfirmed, confirmed: false) }
        state.advance(31)
        rejects("Expired automatic review cannot start") { try fixed.start(unconfirmed, confirmed: true) }
        let review = try fixed.prepareReview()
        try fixed.start(review, confirmed: true); await settle()
        check(fixed.armed && fixed.submitted == 1 && wire.packets.count == 1,
              "Explicit Start submits exactly one initial fixed-position beacon")
        rejects("An active automatic session cannot create a second arm/timer") { _ = try fixed.prepareReview() }
        check(fixed.armed && fixed.submitted == 1, "Rejecting another arm preserves the existing reviewed session")
        check(wire.packets[0].tnc2.contains("N0AUTO-I>APRS,TCPIP*") && wire.packets[0].body.hasSuffix("Automatic QA"),
              "Automatic beacons preserve the reviewed Internet identity, symbol/comment and route")
        fixed.tick(); await settle()
        check(wire.packets.count == 1, "Repeating a timer tick cannot duplicate an attempt")
        state.advance(59); fixed.tick(); await settle()
        check(wire.packets.count == 1, "The configured minimum interval is honored")
        state.advance(1); fixed.tick(); await settle()
        check(wire.packets.count == 2 && fixed.submitted == 2, "The next fixed interval submits one beacon")
        state.advance(300); fixed.tick(); await settle()
        check(wire.packets.count == 3, "A late timer submits at most one current beacon, never an overdue burst")
        fixed.tick(); await settle()
        check(wire.packets.count == 3 && fixed.nextBeaconAt! > state.date,
              "After a late submission the next interval starts in the future")
        fixed.draft.comment = "Changed draft"
        check(!fixed.armed && fixed.preview == nil && fixed.nextBeaconAt == nil,
              "Changing the packet template immediately ends automatic authorization")
        let restored = engine("fixed")
        check(restored.draft.comment == "Changed draft" && !restored.armed && !restored.tracking && restored.fix == nil && restored.preview == nil,
              "Only draft settings survive reopening; session authorization and live fixes never restore")
        fixed.draft.intervalMinutes = 0
        check(fixed.reviewProblem != nil, "Invalid interval cannot authorize automatic sending")
        fixed.draft.intervalMinutes = 1; fixed.draft.sessionMinutes = 5
        check(fixed.reviewProblem != nil, "Session duration must be one of the bounded reviewed choices")
        fixed.draft.sessionMinutes = 15; fixed.draft.symbol = "bad"
        check(fixed.reviewProblem != nil, "Invalid full APRS symbol cannot start a session")
        fixed.draft.symbol = "A#"; fixed.draft.comment = String(repeating: "x", count: 44)
        check(fixed.reviewProblem != nil, "Oversized comment blocks automatic review")
        fixed.draft.comment = "Changed draft"
        let old = try fixed.prepareReview(); fixed.draft.symbol = "/>"
        rejects("A changed draft cannot reuse its earlier review") { try fixed.start(old, confirmed: true) }
        let blocked = engine("blocked"); blocked.draft.latitude = "40"; blocked.draft.longitude = "-75"
        let blockedReview = try blocked.prepareReview(); state.blocking = "Wait 30 seconds between beacon attempts."
        // Confirmation can wait out a transient pacing blocker without authorizing a send.
        rejects("Pacing blocker prevents confirmation until it clears") { try blocked.start(blockedReview, confirmed: true) }
        state.blocking = nil
        let ready = try blocked.prepareReview(); try blocked.start(ready, confirmed: true); await settle()
        state.blocking = "A beacon is already being submitted."; state.advance(300); blocked.tick(); await settle()
        check(blocked.armed && !blocked.sending && blocked.status.contains("paused"), "A transient writer blocker pauses rather than retries or disarms")
        let beforeResume = wire.packets.count
        state.blocking = nil; blocked.tick(); await settle()
        check(wire.packets.count == beforeResume + 1, "Clearing a writer blocker permits only one fresh due submission")
        blocked.stop()
        let stopped = wire.packets.count; state.advance(120); blocked.tick(); await settle()
        check(wire.packets.count == stopped && !blocked.armed, "Stop never reconnects, rearms or submits again")

        let live = engine("live")
        live.draft.source = .device; live.draft.intervalMinutes = 1; live.draft.sessionMinutes = 15
        rejects("GPS session cannot review a saved fixed position instead of a live fix") { _ = try live.prepareReview() }
        live.startPositionUpdates()
        check(live.tracking && provider.starts == 1 && state.factories == 1,
              "Only explicit Start GPS Updates creates and starts the provider")
        func fix(latitude: Double = 40, accuracy: Double? = 10, timestamp: Date? = nil, course: Double = 0) throws -> APRSPositionFix {
            try APRSPositionFix(source: .device, provider: "fake-device", latitude: latitude, longitude: -75,
                timestamp: timestamp ?? state.date, receivedAt: state.date, accuracy: accuracy, speed: 10, course: course)
        }
        provider.emit(try fix(accuracy: 101))
        check(live.positionProblem != nil, "Automatic GPS refuses inaccurate fixes")
        provider.emit(try fix(accuracy: nil))
        check(live.positionProblem != nil, "Automatic GPS requires reported accuracy")
        provider.emit(try fix(timestamp: state.date.addingTimeInterval(5)))
        check(live.positionProblem != nil, "Future-dated GPS cannot authorize a beacon")
        let firstFix = try fix(); provider.emit(firstFix)
        let liveReview = try live.prepareReview(); try live.start(liveReview, confirmed: true); await settle()
        let sentLive = wire.packets.count
        state.advance(61); live.tick(); await settle()
        check(live.armed && wire.packets.count == sentLive && live.status.contains("paused"),
              "Stale GPS pauses the session without substituting entered coordinates")
        provider.emit(firstFix)
        check(live.positionProblem != nil, "Replaying the same stale GPS fix cannot refresh it")
        provider.emit(try fix()); live.tick(); await settle()
        check(wire.packets.count == sentLive + 1, "A new fresh GPS report can resume one due beacon")
        let same = live.fix!
        state.instant = state.instant.advanced(by: .seconds(31)); provider.emit(same)
        check(live.positionProblem != nil, "A repeated GPS timestamp cannot renew monotonic freshness")
        live.stop()
        check(!live.tracking && live.fix == nil && provider.update == nil, "Stop also clears live GPS and stops the provider")

        let movement = engine("movement")
        movement.draft.source = .device; movement.draft.timing = .movement
        movement.startPositionUpdates(); provider.emit(try fix())
        try movement.start(movement.prepareReview(), confirmed: true); await settle()
        let beforeTurn = wire.packets.count
        state.advance(60); provider.emit(try fix(latitude: 40.002, course: 90)); movement.tick(); await settle()
        check(wire.packets.count == beforeTurn + 1 && movement.lastReason?.contains("Turn") == true,
              "Fresh confirmed movement and a turn can trigger the shared movement policy after 60 seconds")
        movement.stop()
        let permission = engine("permission"); permission.draft.source = .device
        permission.startPositionUpdates(); provider.emit(try fix())
        try permission.start(permission.prepareReview(), confirmed: true); await settle()
        provider.update?(.failure(APRSPositionAccessError.denied))
        check(!permission.armed && !permission.tracking && permission.fix == nil,
              "Revoked GPS permission stops rather than silently pausing an authorized session")
        let held = engine("held"); held.draft.latitude = "40"; held.draft.longitude = "-75"
        wire.hold = true
        try held.start(held.prepareReview(), confirmed: true); await settle()
        check(held.sending && !wire.completions.isEmpty, "Fixture holds one active automatic native write")
        held.stop(); await settle()
        check(!held.armed && !held.sending && wire.cancelled > 0, "Stop cancels an in-flight automatic submission")
        for completion in wire.completions { completion(.success(())) }
        wire.completions.removeAll(); wire.hold = false; await settle()
        check(held.submitted == 0 && !held.armed, "A late write callback cannot revive a stopped session or count a confirmed submission")
        let expires = engine("expires"); expires.draft.latitude = "40"; expires.draft.longitude = "-75"; expires.draft.sessionMinutes = 15
        try expires.start(expires.prepareReview(), confirmed: true); await settle()
        state.advance(901); expires.tick(); await settle()
        check(!expires.armed && expires.sessionEndsAt == nil, "The reviewed session stops at its bounded expiry")
        let changed = engine("changed"); changed.draft.latitude = "40"; changed.draft.longitude = "-75"
        try changed.start(changed.prepareReview(), confirmed: true); await settle()
        try connect(); changed.invalidateContextIfNeeded()
        check(!changed.armed, "A new verified socket cannot inherit a previous session's automatic authorization")
        let restarted = engine("restarted"); restarted.draft.latitude = "40"; restarted.draft.longitude = "-75"
        try restarted.start(restarted.prepareReview(), confirmed: true); await settle()
        let beforeRestart = wire.packets.count
        restarted.stop(); state.advance(30)
        try restarted.start(restarted.prepareReview(), confirmed: true); await settle()
        check(restarted.armed && wire.packets.count == beforeRestart,
              "Stop and Start cannot bypass the 60-second automatic attempt minimum")
        check(abs(restarted.nextBeaconAt!.timeIntervalSince(state.date) - 30) < 0.001,
              "A restarted session visibly schedules the next eligible automatic attempt")
        state.advance(29); restarted.tick(); await settle()
        check(wire.packets.count == beforeRestart, "A restarted session still waits through the 59th second")
        state.advance(1); restarted.tick(); await settle()
        check(wire.packets.count == beforeRestart + 1, "A restarted session can send at the 60-second minimum")
        restarted.stop()
        let foreground = engine("foreground"); foreground.draft.latitude = "40"; foreground.draft.longitude = "-75"
        try foreground.start(foreground.prepareReview(), confirmed: true); await settle()
        state.allowed = false; foreground.invalidateContextIfNeeded()
        check(!foreground.armed && !foreground.tracking, "Loss of foreground/authorization immediately ends automatic permission")
        state.allowed = true
        let failed = engine("failed"); failed.draft.latitude = "40"; failed.draft.longitude = "-75"
        wire.error = .submissionUncertain
        try failed.start(failed.prepareReview(), confirmed: true); await settle()
        check(!failed.armed && failed.status.contains("uncertain"), "Uncertain submission stops automatic sending instead of silently retrying")
        let failureCount = wire.packets.count; state.advance(600); failed.tick(); await settle()
        check(wire.packets.count == failureCount, "An uncertain packet is never replayed by later ticks")
        wire.error = nil
        check(session.packetCount == 0 && session.totalPacketCount == 0,
              "Automatic submissions never masquerade as received Internet packets")
        print("PASS: \(count) automatic APRS-IS beacon assertions; explicit review/arm, fixed/GPS/movement pacing, expiry, freshness, namespace persistence, context/foreground loss and uncertain-write cancellation. Fake Internet writer/GPS only; no public APRS-IS, physical location, Keychain or RF.")
    }
}
