import Foundation
import Combine
import UserNotifications

struct SatellitePassReminder: Equatable, Sendable {
    static let prefix = "skywave.satellite-pass."
    static let category = "SkywaveSatellitePass"
    static let testID = "skywave.satellite-reminder-test"
    let identifier: String
    let savedPassID: UUID?
    let fireDate: Date
    let title: String
    let body: String
    var fingerprint: String { "\(Int(fireDate.timeIntervalSince1970))|\(title)|\(body)" }
    var utcComponents: DateComponents {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var result = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fireDate)
        result.calendar = calendar; result.timeZone = calendar.timeZone
        return result
    }
    static func identifier(for id: UUID) -> String { prefix + id.uuidString }
    static func plans(for saved: [SatelliteSavedPass], now: Date, limit: Int) -> [Self] {
        saved.compactMap { saved -> Self? in
            let fire = Date(timeIntervalSince1970: floor(saved.pass.start.timeIntervalSince1970 - 3600))
            guard fire > now else { return nil }
            return Self(identifier: identifier(for: saved.id), savedPassID: saved.id, fireDate: fire,
                        title: "\(saved.satellite.name) pass in 1 hour",
                        body: "Saved pass begins \(saved.observer.format(saved.pass.start, time: .shortened)) (\(saved.observer.timeZoneLabel)) at \(saved.observer.name). Maximum elevation \(Int(saved.pass.maximumElevation))°. Tap to open the saved pass.")
        }.sorted { $0.fireDate == $1.fireDate ? $0.identifier < $1.identifier : $0.fireDate < $1.fireDate }
            .prefix(max(0, limit)).map { $0 }
    }
}

struct SatelliteReminderPermission: Sendable {
    enum State: Sendable { case notDetermined, allowed, denied }
    var state: State
    var alertsEnabled = true
}

struct SatellitePendingReminder: Sendable {
    var identifier: String
    var fingerprint: String?
}

@MainActor protocol SatelliteReminderClient: AnyObject {
    func permission() async -> SatelliteReminderPermission
    func authorize() async throws -> Bool
    func pending() async -> [SatellitePendingReminder]
    func deliveredIdentifiers() async -> [String]
    func add(_ reminder: SatellitePassReminder) async throws
    func removePending(_ identifiers: [String])
    func removeDelivered(_ identifiers: [String])
}

@MainActor final class SystemSatelliteReminderClient: SatelliteReminderClient {
    private let suppliedCenter: UNUserNotificationCenter?
    private var center: UNUserNotificationCenter { suppliedCenter ?? .current() }
    // Delay access until the signed app starts the scheduler. View previews and
    // command-line checks can construct settings/routing without a native center.
    init(center: UNUserNotificationCenter? = nil) { suppliedCenter = center }
    func permission() async -> SatelliteReminderPermission {
        let settings = await center.notificationSettings()
        let state: SatelliteReminderPermission.State
        switch settings.authorizationStatus {
        case .notDetermined: state = .notDetermined
        case .authorized, .provisional: state = .allowed
        default: state = .denied
        }
        return .init(state: state, alertsEnabled: settings.alertSetting != .disabled)
    }
    func authorize() async throws -> Bool { try await center.requestAuthorization(options: [.alert, .sound]) }
    func pending() async -> [SatellitePendingReminder] {
        await center.pendingNotificationRequests().map { .init(identifier: $0.identifier, fingerprint: $0.content.userInfo["satelliteReminderFingerprint"] as? String) }
    }
    func deliveredIdentifiers() async -> [String] { await center.deliveredNotifications().map(\.request.identifier) }
    static func request(for reminder: SatellitePassReminder) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = reminder.title; content.body = reminder.body; content.sound = .default
        content.categoryIdentifier = SatellitePassReminder.category
        content.threadIdentifier = SatellitePassReminder.category
        content.userInfo["satelliteReminderFingerprint"] = reminder.fingerprint
        if let id = reminder.savedPassID { content.userInfo["savedPassID"] = id.uuidString }
        return UNNotificationRequest(identifier: reminder.identifier, content: content,
            trigger: UNCalendarNotificationTrigger(dateMatching: reminder.utcComponents, repeats: false))
    }
    func add(_ reminder: SatellitePassReminder) async throws { try await center.add(Self.request(for: reminder)) }
    func removePending(_ identifiers: [String]) { center.removePendingNotificationRequests(withIdentifiers: identifiers) }
    func removeDelivered(_ identifiers: [String]) { center.removeDeliveredNotifications(withIdentifiers: identifiers) }
}

struct SatellitePassAlertRoute: Equatable {
    let savedPassID: UUID?
    let event = UUID()
}

/// Per-device preferences and scheduling deliberately stay outside the downloaded
/// satellite library. Native OS requests remain scheduled while the app is closed.
@MainActor final class SatellitePassAlerts: ObservableObject {
    static let shared = SatellitePassAlerts(client: SystemSatelliteReminderClient())
    private static let preferenceKey = "SatellitePassRemindersEnabled"
    private static let allKey = "SatellitePassRemindersAllSaved"
    private static let selectedKey = "SatellitePassRemindersSelected"
    private static let mutedKey = "SatellitePassRemindersMuted"
    @Published private(set) var enabled: Bool
    @Published private(set) var changing = false
    @Published private(set) var allSavedPasses: Bool
    @Published private var selectedIDs: Set<UUID>
    @Published private var mutedIDs: Set<UUID>
    @Published private(set) var status = "Enable one-hour reminders for saved passes on this device."
    @Published private(set) var scheduledIDs: Set<UUID> = []
    @Published private(set) var route: SatellitePassAlertRoute?
    private let client: SatelliteReminderClient
    private let preferences: UserDefaults
    private let now: () -> Date
    private weak var store: SatellitePlannerStore?
    private var subscription: AnyCancellable?
    private var worker: Task<Void, Never>?
    private var monitor: Task<Void, Never>?
    private var revision = 0
    private var openPlanner: (() -> Void)?

    init(client: SatelliteReminderClient, preferences: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.client = client; self.preferences = preferences; self.now = now
        enabled = preferences.bool(forKey: Self.preferenceKey)
        allSavedPasses = preferences.bool(forKey: Self.allKey)
        selectedIDs = Set((preferences.stringArray(forKey: Self.selectedKey) ?? []).compactMap(UUID.init(uuidString:)))
        mutedIDs = Set((preferences.stringArray(forKey: Self.mutedKey) ?? []).compactMap(UUID.init(uuidString:)))
    }
    deinit { worker?.cancel(); monitor?.cancel() }
    func start(store: SatellitePlannerStore, monitorChanges: Bool = true) {
        guard self.store !== store else { refresh(); return }
        self.store = store
        subscription = store.$library.sink { [weak self] _ in self?.refresh() }
        if monitorChanges {
            monitor?.cancel()
            monitor = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(60)) } catch { return }
                    self?.refresh()
                }
            }
        }
    }
    func refresh() {
        revision += 1
        guard worker == nil else { return }
        worker = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let version = revision
                await reconcile(version: version)
                if version == revision { break }
            }
            worker = nil
        }
    }
    func waitForScheduling() async { while let worker { await worker.value } }
    func setEnabled(_ value: Bool) async {
        guard !changing else { return }
        changing = true; defer { changing = false }
        if value { guard await authorizeIfNeeded() else { return } }
        enabled = value; preferences.set(value, forKey: Self.preferenceKey)
        refresh(); await waitForScheduling()
    }
    private func authorizeIfNeeded() async -> Bool {
        do {
            let permission = await client.permission()
            if permission.state == .allowed { return true }
            if permission.state == .notDetermined, try await client.authorize() { return true }
            status = Self.permissionMessage
        } catch { status = "Could not enable notifications: \(error.localizedDescription)" }
        return false
    }
    func reminderSelected(for id: UUID) -> Bool {
        enabled && (allSavedPasses ? !mutedIDs.contains(id) : selectedIDs.contains(id))
    }
    func setAllSavedPasses(_ value: Bool) async {
        guard !changing else { return }
        if value && !enabled { await setEnabled(true); guard enabled else { return } }
        allSavedPasses = value; preferences.set(value, forKey: Self.allKey)
        refresh(); await waitForScheduling()
    }
    func setPassEnabled(_ id: UUID, _ value: Bool) async {
        guard !changing, store?.library.saved.contains(where: { $0.id == id }) == true else { return }
        changing = true; defer { changing = false }
        if value && !enabled {
            guard await authorizeIfNeeded() else { return }
            // A per-pass action starts with just this pass, rather than reviving
            // other reminders that the user previously turned off globally.
            allSavedPasses = false; selectedIDs = []; mutedIDs = []
            preferences.set(false, forKey: Self.allKey)
            persistSelection()
            enabled = true; preferences.set(true, forKey: Self.preferenceKey)
        }
        if allSavedPasses {
            if value { mutedIDs.remove(id) } else { mutedIDs.insert(id) }
        } else {
            if value { selectedIDs.insert(id) } else { selectedIDs.remove(id) }
        }
        persistSelection(); refresh(); await waitForScheduling()
    }
    private func persistSelection() {
        preferences.set(selectedIDs.map(\.uuidString).sorted(), forKey: Self.selectedKey)
        preferences.set(mutedIDs.map(\.uuidString).sorted(), forKey: Self.mutedKey)
    }
    func sendTest() async {
        guard !changing else { return }
        changing = true; defer { changing = false }
        do {
            let permission = await client.permission()
            if permission.state != .allowed {
                guard permission.state == .notDetermined, try await client.authorize() else { status = Self.permissionMessage; return }
            }
            let pending = await client.pending()
            guard pending.count < 64 || pending.contains(where: { $0.identifier == SatellitePassReminder.testID }) else {
                status = "The app’s notification queue is full. Wait for an alert to fire or remove a future reminder before sending a test."
                return
            }
            let saved = store?.library.saved.sorted { $0.pass.start < $1.pass.start } ?? []
            let sample = saved.first { reminderSelected(for: $0.id) && $0.pass.start > now() }
                ?? saved.first { $0.pass.start > now() } ?? saved.first
            let destination = sample.map { " Tap to open the saved \($0.satellite.name) pass." } ?? " Tap to open the satellite planner."
            let test = SatellitePassReminder(identifier: SatellitePassReminder.testID, savedPassID: sample?.id,
                fireDate: now().addingTimeInterval(5), title: "Skywave Satellite Pass Test",
                body: "This tests your saved-pass notification settings." + destination)
            try await client.add(test)
            status = "Test scheduled in five seconds. You can lock the phone or leave the app to check delivery."
        } catch { status = "Could not schedule the test: \(error.localizedDescription)" }
    }
    func setOpenPlanner(_ action: @escaping () -> Void) {
        openPlanner = action
        if route != nil { action() }
    }
    func openNotification(savedPassID: String?) {
        let id = savedPassID.flatMap(UUID.init(uuidString:))
        openSavedPass(id, source: "notification")
    }
    func openSavedPass(_ id: UUID?, source: String) {
        let validID = id.flatMap { id in store?.library.saved.contains { $0.id == id } == true ? id : nil }
        route = .init(savedPassID: validID)
        if id != nil && validID == nil { store?.message = "This \(source)’s saved pass is no longer in the offline library." }
        openPlanner?()
    }
    private static var permissionMessage: String {
        #if os(macOS)
        "Allow Skywave SDR in System Settings → Notifications, then try again."
        #else
        "Allow Skywave Remote in Settings → Notifications, then try again."
        #endif
    }
    private func reconcile(version: Int) async {
        guard let store else { return }
        let permission = await client.permission()
        guard version == revision, !Task.isCancelled else { return }
        let pending = await client.pending()
        guard version == revision, !Task.isCancelled else { return }
        let delivered = await client.deliveredIdentifiers()
        guard version == revision, !Task.isCancelled else { return }
        let active = enabled && permission.state == .allowed
        let saved = store.library.saved.map { saved -> SatelliteSavedPass in
            var result = saved; result.observer = store.observerForDisplay(saved.observer); return result
        }
        // Keep the nearest 60, leaving space for the app's other notification
        // features and one test request. Never evict Space Weather or NOAA alerts.
        let otherCount = pending.filter { !$0.identifier.hasPrefix(SatellitePassReminder.prefix) }.count
        let capacity = max(0, min(60, 63 - otherCount))
        let selected = saved.filter { reminderSelected(for: $0.id) }
        let all = active ? SatellitePassReminder.plans(for: selected, now: now(), limit: selected.count) : []
        let desired = Array(all.prefix(capacity)), identifiers = Set(desired.map(\.identifier))
        let obsolete = pending.filter { $0.identifier.hasPrefix(SatellitePassReminder.prefix) && !identifiers.contains($0.identifier) }.map(\.identifier)
        client.removePending(obsolete)
        let savedIDs = Set(active ? selected.map { SatellitePassReminder.identifier(for: $0.id) } : [])
        client.removeDelivered(delivered.filter { $0.hasPrefix(SatellitePassReminder.prefix) && !savedIDs.contains($0) })
        var scheduled: Set<UUID> = [], failures = 0
        for reminder in desired {
            guard version == revision, !Task.isCancelled else { return }
            guard reminder.fireDate > now() else { continue }
            if pending.contains(where: { $0.identifier == reminder.identifier && $0.fingerprint == reminder.fingerprint }) {
                if let id = reminder.savedPassID { scheduled.insert(id) }; continue
            }
            // Remove an outdated trigger before replacement, so an add failure
            // cannot leave a reminder pointing to the old time or site metadata.
            if pending.contains(where: { $0.identifier == reminder.identifier }) { client.removePending([reminder.identifier]) }
            do {
                try await client.add(reminder)
                if let id = reminder.savedPassID { scheduled.insert(id) }
            } catch { failures += 1 }
        }
        guard version == revision, !Task.isCancelled else { return }
        scheduledIDs = scheduled
        if !enabled { status = "One-hour saved-pass reminders are off on this device." }
        else if permission.state == .notDetermined { status = "Enable pass reminders to allow notifications on this device." }
        else if permission.state == .denied { status = Self.permissionMessage }
        else if failures > 0 { status = "Scheduled \(scheduled.count) of \(all.count) reminders. Some could not be scheduled; try Refresh Reminders." }
        else if all.count > capacity { status = "Scheduled the nearest \(scheduled.count) of \(all.count) one-hour reminders. Reopen Skywave to refresh the queue before later passes." }
        else if all.isEmpty { status = "Choose a reminder in a saved pass that begins more than one hour from now, or enable automatic reminders for all saved passes." }
        else { status = "\(scheduled.count) one-hour saved-pass reminder\(scheduled.count == 1 ? "" : "s") scheduled on this device." }
        if active && !permission.alertsEnabled { status += " Notification banners are disabled in system settings." }
    }
}
