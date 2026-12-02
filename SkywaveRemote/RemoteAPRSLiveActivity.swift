import ActivityKit
import Combine
import Foundation

/// APRS has its own ActivityKit type; the Radio audio activity is independent.
/// Bluetooth reception never depends on ActivityKit authorization or visibility.
@MainActor final class RemoteAPRSLiveActivity: ObservableObject {
    static let shared = RemoteAPRSLiveActivity(session: .shared, radtel: .shared)
    @Published private(set) var notice: String?
    @Published var enabled: Bool {
        didSet { preferences.set(enabled, forKey: "showAPRSLiveActivity"); refresh() }
    }
    private let session: BBLinkAPRSSession
    private let radtel: RadtelAPRSManager?
    private let preferences: UserDefaults
    private var subscription: AnyCancellable?
    private var radtelSubscription: AnyCancellable?
    private var activity: Activity<SkywaveAPRSActivity>?
    private var connection: UUID?
    private var desired: APRSActivityState?
    private var published: APRSActivityState?
    private var publishedAt = Date.distantPast
    private var dismissed = false
    private var pendingEnds: [Activity<SkywaveAPRSActivity>] = []
    private var writer: Task<Void, Never>?
    private var deferred: Task<Void, Never>?
    private var observer: Task<Void, Never>?

    init(session: BBLinkAPRSSession, preferences: UserDefaults = .standard, radtel: RadtelAPRSManager? = nil) {
        self.session = session; self.preferences = preferences
        self.radtel = radtel
        enabled = preferences.object(forKey: "showAPRSLiveActivity") as? Bool ?? true
        // This version does not restore a BLE session after process termination.
        pendingEnds = Activity<SkywaveAPRSActivity>.activities
        subscription = session.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.refresh() }
        radtelSubscription = radtel?.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.refresh() }
        drain()
    }

    func refresh() {
        let radio = radtel?.activeReceivers.first(where: \.connected)
        let useRadtel = radio != nil && (preferences.string(forKey: "remoteAPRSSource") == PhoneAPRSSource.radtel.rawValue || !session.running)
        let next = enabled ? (useRadtel ? radio?.activitySnapshot : session.activitySnapshot) : nil
        let id = useRadtel ? radio?.connectionID : session.activitySessionID
        let foreground = useRadtel ? radio?.foreground == true : session.foreground
        if connection != id || next == nil {
            retireActivity(); connection = next == nil ? nil : id
        }
        desired = next
        if let next, let id, activity == nil, !dismissed, foreground {
            guard ActivityAuthorizationInfo().areActivitiesEnabled else {
                notice = "Live Activities are disabled in iPhone Settings. APRS reception continues."
                drain(); return
            }
            do {
                let created = try Activity.request(attributes: SkywaveAPRSActivity(sessionID: id),
                    content: ActivityContent(state: next, staleDate: Date().addingTimeInterval(300)), pushType: nil)
                activity = created; published = next; publishedAt = Date(); notice = nil
                observer = Task { [weak self] in
                    for await state in created.activityStateUpdates {
                        guard !Task.isCancelled, let self, self.activity?.id == created.id else { return }
                        if state == .dismissed || state == .ended {
                            self.activity = nil; self.dismissed = true
                            self.notice = "APRS Live Activity ended. Reception continues; reconnect or toggle this setting to show it again."
                            return
                        }
                    }
                }
            } catch {
                dismissed = true
                notice = "Couldn’t show the APRS Live Activity. Reception continues normally."
            }
        }
        drain()
    }

    private func retireActivity() {
        deferred?.cancel(); deferred = nil; observer?.cancel(); observer = nil
        if let activity { pendingEnds.append(activity) }
        activity = nil; published = nil; dismissed = false; notice = nil
    }

    private func drain() {
        guard writer == nil else { return }
        writer = Task { [weak self] in
            guard let self else { return }
            while true {
                if !pendingEnds.isEmpty {
                    await pendingEnds.removeFirst().end(nil, dismissalPolicy: .immediate)
                    continue
                }
                guard let activity, let desired else { break }
                let elapsed = Date().timeIntervalSince(publishedAt)
                let urgent = published?.phase != desired.phase || published?.background != desired.background
                // Packet bursts coalesce to at most one update per five seconds.
                // Foreground status checks renew a quiet card at most every 120s.
                let changed = published.map {
                    $0.packets != desired.packets || $0.stations != desired.stations || $0.lastSource != desired.lastSource || $0.tuning != desired.tuning
                } ?? true
                guard urgent || changed || elapsed >= 120 else { break }
                if !urgent, elapsed < 5 {
                    if deferred == nil {
                        deferred = Task { [weak self] in
                            do { try await Task.sleep(for: .seconds(5 - elapsed)) } catch { return }
                            guard let self else { return }
                            self.deferred = nil; self.drain()
                        }
                    }
                    break
                }
                published = desired; publishedAt = Date()
                await activity.update(ActivityContent(state: desired, staleDate: Date().addingTimeInterval(300)))
            }
            writer = nil
        }
    }
}
