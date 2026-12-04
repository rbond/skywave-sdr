import Foundation

@MainActor final class FakePosition: APRSDevicePositionTracking {
    var update: (@MainActor (Result<APRSPositionFix,Error>) -> Void)?
    var starts = 0, stops = 0
    func start(_ update: @escaping @MainActor (Result<APRSPositionFix, Error>) -> Void) { starts += 1; self.update = update }
    func stop() { stops += 1; update = nil }
}

@main @MainActor struct NavigationChecks {
    static func main() async throws {
        var checks = 0
        func check(_ condition: @autoclosure () throws -> Bool, _ message: String) { checks += 1; precondition(try! condition(), message) }
        func rejects(_ label: String, _ action: () throws -> Void) { do { try action(); preconditionFailure(label) } catch { checks += 1 } }
        var date = Date(), clock = ContinuousClock.now
        func advance(_ seconds: Double) { date.addTimeInterval(seconds); clock = clock.advanced(by: .seconds(seconds)) }
        func fix(_ lat: Double = 34, _ lon: Double = -84, accuracy: Double? = 5, speed: Double? = 25, course: Double? = 90, age: Double = 0, source: APRSPositionSource = .device) throws -> APRSPositionFix {
            try .init(source: source, provider: source == .device ? "this-device" : "verified-radio", latitude: lat, longitude: lon,
                      timestamp: date.addingTimeInterval(-age), receivedAt: date, accuracy: accuracy, speed: speed, course: course)
        }
        for lat in [Double.nan, .infinity, 90.01, -90.01] { rejects("Invalid latitude") { _ = try fix(lat) } }
        for lon in [Double.nan, .infinity, 180.01, -180.01] { rejects("Invalid longitude") { _ = try fix(0,lon) } }
        for a in [-1.0, .nan, .infinity, 1e300] { rejects("Invalid accuracy") { _ = try fix(accuracy: a) } }
        for s in [-1.0, 101, .infinity] { rejects("Invalid speed") { _ = try fix(speed: s) } }
        for c in [-1.0, 360, .nan] { rejects("Invalid course") { _ = try fix(course: c) } }
        check(try fix().problem(at: date) == nil, "Fresh device fix")
        check(try fix(age: 121).problem(at: date) != nil, "Stale one-shot fix")
        check(try fix(age: 31).problem(at: date, maximumAge: 30, movement: true) != nil, "Movement has a stricter 30 second age")
        check(try fix(age: -4).problem(at: date) != nil, "Future timestamp rejected")
        check(try fix(accuracy: 101).problem(at: date, movement: true) != nil, "Movement accuracy gate")
        check(try fix(accuracy: 101).problem(at: date) == nil, "One-shot accuracy gate is independent")
        check(try fix(source: .manual).problem(at: date, movement: true) != nil, "Manual coordinates never become live GPS")
        check(try fix().summary(at: date).contains("0 s old"), "Age is visible")
        check(try fix(accuracy: nil).summary(at: date).contains("not supplied"), "Missing radio accuracy is honest")
        let a = try fix(0,179.999), b = try fix(0,-179.999)
        check((200...230).contains(a.distance(to:b)), "Dateline distance follows short arc")
        check(abs(a.bearing(to:b)-90) < 1, "Dateline bearing")
        let policy = APRSMovementPolicy(), initial = try fix()
        check(policy.valid, "Conservative default policy")
        var indefinite = policy; indefinite.sessionMinutes = nil
        check(indefinite.valid && indefinite.sessionDescription.contains("Indefinite"), "Indefinite is an explicit valid session choice")
        for minutes in [-1, 0, 4, 121, Int.max] {
            var bad = policy; bad.sessionMinutes = minutes; check(!bad.valid, "Finite session lengths remain bounded")
        }
        for value in [0.0, 59, 601, .nan] { var bad = policy; bad.minimumSeconds = value; check(!bad.valid, "Bounded minimum interval") }
        check(policy.reason(fix: initial, last: nil, lastTime: nil, lastCourse: nil, at: date) != nil, "First beacon requires an armed session")
        let turned = try fix(34.01,-84,course: 180)
        check(policy.reason(fix: turned, last: initial, lastTime: date.addingTimeInterval(-59), lastCourse: 90, at: date) == nil, "No fast turn burst")
        check(policy.reason(fix: turned, last: initial, lastTime: date.addingTimeInterval(-60), lastCourse: 90, at: date)?.contains("Turn") == true, "Turn plus actual movement")
        let jitter = try fix(34.00001,-84,course:180)
        check(policy.reason(fix: jitter, last: initial, lastTime: date.addingTimeInterval(-120), lastCourse:90, at:date) == nil, "Heading jitter is not a corner")
        check(policy.reason(fix: initial, last: initial, lastTime: date.addingTimeInterval(-1_800), lastCourse:nil, at:date)?.contains("Stationary") == true, "Stationary interval")
        let template = APRSBeaconTemplate(callsign:"N0USER-9",path:"",symbol:">",comment:"Navigation QA",messaging:false)
        let provider = FakePosition(), nav = APRSBeaconNavigation(now:{date},clock:{clock},timers:false)
        nav.deviceProvider = provider
        var context: String? = "connection-one", busy: String?, frames: [APRSOutboundPacket] = []
        func prepare() { nav.configure(template:template, context:{context}, busy:{busy}, send:{ packet,_ in frames.append(packet) }) }
        func settle() async { for _ in 0..<100 where nav.sending { await Task.yield() } }
        check(!nav.armed && !nav.tracking && provider.starts == 0, "Construction never requests location, arms or transmits")
        prepare(); check(nav.preview == nil && frames.isEmpty, "Manual source cannot arm")
        nav.select(.device); check(provider.starts == 0, "Selecting source does not request location")
        nav.startTracking(); provider.update?(.success(try fix()))
        check(nav.positionProblem(movement:true) == nil && nav.fix != nil, "Explicit device tracking supplies a valid fix")
        prepare(); check(nav.preview != nil && frames.isEmpty, "Review never transmits")
        nav.arm(nav.preview!.id, confirmed:false); nav.tick(); check(!nav.armed && frames.isEmpty, "Explicit RF session confirmation required")
        prepare(); let reviewed = nav.preview!; nav.arm(reviewed.id,confirmed:true)
        check(nav.armed && frames.isEmpty, "Arm creates session but deterministic test waits for scheduler")
        nav.tick(); await settle()
        check(frames.count == 1 && nav.submitted == 1 && nav.armed, "One initial submitted beacon")
        nav.arm(reviewed.id,confirmed:true); nav.tick(); await settle(); check(frames.count == 1, "Consumed arm review cannot replay")
        advance(59); provider.update?(.success(try fix(34.01,-84,course:180))); nav.tick(); await settle()
        check(frames.count == 1, "Automatic minimum interval is monotonic")
        advance(1); provider.update?(.success(try fix(34.011,-84,course:180))); nav.tick(); await settle()
        check(frames.count == 2 && frames.last?.body != frames.first?.body, "Moving beacons encode current coordinates, never repeat frozen review position")
        advance(31); nav.tick(); await settle(); check(frames.count == 2 && nav.armed && nav.status.contains("Paused"), "Stale source pauses without backlog RF")
        advance(120); provider.update?(.success(try fix(34.1,-84,course:180))); busy = "Another packet is pending"; nav.tick()
        check(frames.count == 2 && nav.status.contains("Waiting"), "Busy writer is respected")
        busy = nil; nav.tick(); await settle(); check(frames.count == 3, "Fresh source resumes same authorized session once")
        context = "connection-two"; nav.tick(); check(!nav.armed && frames.count == 3, "Connection change disarms rather than rearming")
        prepare(); advance(61); nav.arm(nav.preview!.id,confirmed:true); check(!nav.armed, "Expired review cannot arm")
        provider.update?(.success(try fix(34.1))); prepare(); nav.arm(nav.preview!.id,confirmed:true)
        nav.select(.manual); nav.tick(); check(!nav.armed && !nav.tracking && provider.update == nil, "Source switch cancels tracking and session")
        nav.select(.device); nav.startTracking(); provider.update?(.success(try fix())); prepare(); nav.arm(nav.preview!.id,confirmed:true)
        nav.policy.sessionMinutes = 15; check(!nav.armed, "Policy changes invalidate authorization")
        prepare(); nav.arm(nav.preview!.id,confirmed:true); advance(901); provider.update?(.success(try fix())); nav.tick()
        check(!nav.armed, "Session expires without a catch-up transmission")
        nav.startTracking(); provider.update?(.success(try fix())); prepare(); nav.arm(nav.preview!.id,confirmed:true)
        provider.update?(.failure(APRSOperationError.invalid("denied"))); nav.tick(); check(nav.armed && nav.status.contains("Paused"), "Location loss never falls back to manual position")
        nav.stop(); check(!nav.armed && !nav.tracking, "Lifecycle stop ends location and RF authorization")
        nav.startTracking(); let fixed = try fix(); provider.update?(.success(fixed)); advance(31); provider.update?(.success(fixed))
        check(nav.positionProblem(movement:true) != nil, "Duplicate timestamp cannot refresh a stale fix")
        nav.stop(); nav.importSnapshot(try fix(source:.radio))
        prepare(); check(nav.preview == nil && !nav.tracking, "One-time radio GPS snapshot cannot arm live movement beaconing")
        check(nav.positionProblem() == nil, "A fresh imported radio snapshot remains useful for one-shot review")
        nav.select(.device); nav.startTracking(); provider.update?(.success(try fix()))
        advance(1); provider.update?(.success(try fix(35)))
        check(nav.fix == nil && nav.status.contains("jump"), "Implausible GPS jump is rejected rather than transmitted")
        advance(1); provider.update?(.success(try fix(34.0001)))
        check(nav.fix != nil, "A consistent fresh fix recovers without accepting the jump")
        nav.stop(); advance(61); nav.startTracking(); provider.update?(.success(try fix()))
        prepare(); nav.arm(nav.preview!.id,confirmed:true)
        provider.update?(.failure(APRSPositionAccessError.denied)); nav.tick()
        check(!nav.armed && !nav.tracking && frames.count == 3, "Revoking location permission disarms and cancels tracking, rather than silently resuming RF")
        advance(61); nav.startTracking(); provider.update?(.success(try fix()))
        nav.configure(template:template,context:{context},busy:{nil},send:{_,_ in throw APRSOperationError.invalid("uncertain") })
        nav.arm(nav.preview!.id,confirmed:true); nav.tick(); await settle()
        check(!nav.armed && frames.count == 3, "Submission failure ends the RF session without automatic retry")
        nav.tick(); check(frames.count == 3, "A failed RF session does not replay on later scheduler ticks")
        advance(61); nav.startTracking(); provider.update?(.success(try fix()))
        var held: CheckedContinuation<Void,Error>?
        nav.configure(template:template,context:{context},busy:{nil},send:{_,_ in try await withCheckedThrowingContinuation { held = $0 } })
        nav.arm(nav.preview!.id,confirmed:true); nav.tick()
        for _ in 0..<100 where held == nil { await Task.yield() }
        check(held != nil && nav.sending, "Only one bounded submission can be in flight")
        advance(11); nav.tick(); check(!nav.armed && !nav.sending, "Submission watchdog stops a blocked sender instead of hanging an armed session")
        held?.resume(throwing:CancellationError()); held = nil
        nav.stop()
        nav.policy.sessionMinutes = nil
        nav.startTracking(); provider.update?(.success(try fix()))
        prepare(); nav.arm(nav.preview!.id, confirmed: true)
        check(nav.armed && nav.sessionEndsAt == nil, "Indefinite session has no fabricated expiry date")
        nav.tick(); await settle()
        let indefiniteCount = frames.count
        advance(10_800); nav.tick(); await settle()
        check(nav.armed && nav.status.contains("Paused") && frames.count == indefiniteCount,
              "Indefinite session remains armed past two hours but stale GPS still pauses RF")
        provider.update?(.success(try fix())); nav.tick(); await settle()
        check(nav.armed && frames.count == indefiniteCount + 1, "Fresh GPS resumes one indefinite-session submission without a backlog")
        context = nil; nav.tick()
        check(!nav.armed && nav.sessionEndsAt == nil, "Connection/access loss still ends an indefinite session")
        context = "connection-three"
        prepare(); nav.arm(nav.preview!.id, confirmed: true); nav.stop()
        nav.tick(); await settle()
        check(!nav.armed && !nav.tracking && frames.count == indefiniteCount + 1, "Explicit Stop cancels an indefinite session and prevents replay")
        nav.startTracking(); provider.update?(.success(try fix())); prepare(); nav.arm(nav.preview!.id, confirmed: true)
        nav.policy.sessionMinutes = 15
        check(!nav.armed, "Changing an indefinite policy requires a fresh review")
        nav.stop()
        print("APRS navigation: \(checks) checks passed; synthetic positions/transports only, no permission request or RF.")
        _ = try await checkUSBBeaconReviews()
    }
}
