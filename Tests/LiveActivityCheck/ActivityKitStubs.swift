import Foundation

/// Only ActivityKit's storage/delivery is replaced on this Mac host. The
/// production activity owner and freshness policy run without a phone/radio.
struct SkywaveRadioActivity { let sessionID: UUID }
struct ActivityContent<State> { let state: State; let staleDate: Date? }
struct ActivityAuthorizationInfo { var areActivitiesEnabled: Bool { true } }
enum ActivityState { case active, stale, dismissed, ended }

@MainActor final class TestRadioActivity {
    static var activities: [TestRadioActivity] = []
    static var all: [TestRadioActivity] = []
    let id = UUID().uuidString
    let attributes: SkywaveRadioActivity
    var activityState = ActivityState.active
    var content: ActivityContent<RadioActivityState>
    var updates: [ActivityContent<RadioActivityState>] = []
    var ends = 0
    let activityStateUpdates: AsyncStream<ActivityState>
    private let events: AsyncStream<ActivityState>.Continuation
    var blockNextUpdate = false
    var blocked: CheckedContinuation<Void, Never>?
    enum DismissalPolicy { case immediate }
    private init(attributes: SkywaveRadioActivity, content: ActivityContent<RadioActivityState>) {
        self.attributes = attributes; self.content = content
        let stream = AsyncStream<ActivityState>.makeStream()
        activityStateUpdates = stream.stream; events = stream.continuation
    }
    static func request(attributes: SkywaveRadioActivity, content: ActivityContent<RadioActivityState>, pushType: String?) throws -> TestRadioActivity {
        let next = TestRadioActivity(attributes: attributes, content: content)
        activities.append(next); all.append(next); return next
    }
    func update(_ content: ActivityContent<RadioActivityState>) async {
        updates.append(content)
        if blockNextUpdate {
            blockNextUpdate = false
            await withCheckedContinuation { blocked = $0 }
        }
        self.content = content; activityState = .active; events.yield(.active)
    }
    func end(_ content: ActivityContent<RadioActivityState>?, dismissalPolicy: DismissalPolicy) async {
        ends += 1; activityState = .ended; events.yield(.ended); events.finish()
        Self.activities.removeAll { $0 === self }
    }
}

@MainActor func checkActivityPublisher() async throws -> Int {
    var checks = 0
    func check(_ condition: @autoclosure () -> Bool, _ label: String) { checks += 1; precondition(condition(), label) }
    func settle(_ label: String, until condition: () -> Bool) async {
        for _ in 0..<300 {
            if condition() { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
        preconditionFailure("Publisher timed out: \(label)")
    }
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    let first = now
    func state(_ frequency: UInt32 = 94_900_000, proof: Date? = nil, receiving: Bool = true) -> RadioActivityState {
        .init(receiver: "Test SDR", frequency: frequency, mode: "Broadcast FM", mac: "Test Mac", receiving: receiving,
              confirmedAt: proof ?? now)
    }
    let cold = try TestRadioActivity.request(attributes: .init(sessionID: UUID()),
        content: .init(state: state(), staleDate: now.addingTimeInterval(45)), pushType: nil)
    let owner = RemoteLiveActivity(now: { now })
    await settle("cold activity cleanup") { cold.ends == 1 }
    check(owner.sessionID == nil, "A cold launch cannot claim old audio is playing")
    let legacy = RadioActivityState(receiver: "Test", frequency: 1, mode: "FM", mac: "Mac", receiving: true)
    owner.refresh(legacy, canStart: true, enabled: true)
    try? await Task.sleep(for: .milliseconds(5))
    check(TestRadioActivity.activities.isEmpty, "Missing confirmation time never creates false freshness")
    owner.refresh(state(), canStart: true, enabled: true)
    let activity = TestRadioActivity.activities.last!
    check(activity.content.state.confirmedAt == first && activity.content.staleDate == first.addingTimeInterval(120), "New activity uses actual Mac evidence and a two-minute display lease")
    let session = owner.sessionID
    now = first.addingTimeInterval(15)
    owner.refresh(state(), canStart: true, enabled: true)
    try? await Task.sleep(for: .milliseconds(5))
    check(activity.updates.isEmpty, "Unchanged content does not publish every status callback")
    now = first.addingTimeInterval(30)
    owner.refresh(state(), canStart: true, enabled: true)
    await settle("30-second heartbeat") { activity.updates.count == 1 }
    check(activity.content.state.confirmedAt == now && activity.content.state != state(proof: first), "Healthy unchanged tuning advances a real content timestamp")
    check(activity.content.staleDate == now.addingTimeInterval(120), "New evidence extends the display lease")
    now = first.addingTimeInterval(35)
    owner.refresh(state(144_390_000), canStart: true, enabled: true)
    await settle("tune change") { activity.updates.count == 2 }
    check(activity.content.state.frequency == 144_390_000, "Real tuning changes publish immediately")
    now = first.addingTimeInterval(50)
    owner.refresh(state(144_390_000, proof: first), canStart: true, enabled: true)
    try? await Task.sleep(for: .milliseconds(5))
    check(activity.updates.count == 2 && activity.content.staleDate == first.addingTimeInterval(155), "A stale cached status cannot extend the deadline")
    owner.refresh(state(144_390_000), canStart: false, enabled: true)
    owner.refresh(state(144_390_000), canStart: true, enabled: true)
    await settle("foreground recovery") { activity.updates.count == 3 }
    check(owner.sessionID == session, "Refreshing the display does not restart the listening session")
    activity.blockNextUpdate = true
    now = first.addingTimeInterval(80)
    owner.refresh(state(144_390_000), canStart: true, enabled: true)
    await settle("held ActivityKit update") { activity.blocked != nil }
    now = first.addingTimeInterval(81)
    owner.refresh(state(14_074_000), canStart: true, enabled: true)
    activity.blocked?.resume(); activity.blocked = nil
    await settle("coalesced final state") { activity.content.state.frequency == 14_074_000 }
    check(activity.updates.count == 5 && activity.content.state.confirmedAt == now, "Serial writer drains the latest evidence after an in-flight update")
    owner.refresh(nil, canStart: false, enabled: true)
    await settle("actual playback end") { activity.ends == 1 }
    check(owner.sessionID == nil && TestRadioActivity.activities.isEmpty, "Pause/disconnect immediately retires the activity instead of waiting for display expiry")
    return checks
}
