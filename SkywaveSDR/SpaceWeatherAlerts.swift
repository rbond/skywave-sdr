import AppKit
import Combine
import UserNotifications

@MainActor
final class SpaceWeatherAlerts: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let interval = 300
    private static let enabledKey = "SpaceWeatherAlertsEnabledAt"
    private static let seenKey = "SpaceWeatherAlertsSeen"
    nonisolated private static let category = "SkywaveGeomagneticAlert"

    @Published private(set) var enabled: Bool
    @Published private(set) var changing = false
    @Published private(set) var bulletins: [NOAASpaceWeather.Bulletin] = []
    @Published private(set) var failed = false
    @Published private(set) var lastChecked: Date?
    @Published private(set) var status: String?
    @Published private(set) var enabledIndices: Set<NOAASpaceWeather.Index> = []
    @Published private(set) var indexReadings: [NOAASpaceWeather.Index: NOAASpaceWeather.Reading] = [:]
    @Published private(set) var failedIndices: Set<NOAASpaceWeather.Index> = []
    @Published private var thresholds: [NOAASpaceWeather.Index: Int] = [:]

    var monitoring: Bool { enabled || !enabledIndices.isEmpty }

    private let preferences = UserDefaults.standard
    private var enabledAt: Date?
    private var lastAttempt: Date?
    private var request: Task<Void, Never>?
    private var monitor: Task<Void, Never>?
    private var openDashboard: (() -> Void)?
    private var pendingOpen = false

    override init() {
        enabledAt = UserDefaults.standard.object(forKey: Self.enabledKey) as? Date
        enabled = enabledAt != nil
        super.init()
        for index in NOAASpaceWeather.Index.allCases {
            if preferences.bool(forKey: key(index, "Enabled")) { enabledIndices.insert(index) }
            let saved = preferences.integer(forKey: key(index, "Threshold"))
            if index.thresholdRange.contains(saved) { thresholds[index] = saved }
        }
    }

    func start() {
        UNUserNotificationCenter.current().delegate = self
        startMonitoring()
    }

    func setOpenDashboard(_ action: @escaping () -> Void) {
        openDashboard = action
        if pendingOpen { showDashboard() }
    }

    func setEnabled(_ value: Bool) async {
        guard !changing, value != enabled else { return }
        if value {
            guard await authorize() else { return }
            let now = Date()
            preferences.set(now, forKey: Self.enabledKey)
            enabledAt = now
            enabled = true
        } else {
            preferences.removeObject(forKey: Self.enabledKey)
            enabledAt = nil
            enabled = false
        }
        updateMonitoring()
    }

    func setIndexEnabled(_ index: NOAASpaceWeather.Index, _ value: Bool) async {
        guard !changing, value != enabledIndices.contains(index) else { return }
        if value {
            guard await authorize() else { return }
            enabledIndices.insert(index)
        } else {
            enabledIndices.remove(index)
        }
        preferences.set(value, forKey: key(index, "Enabled"))
        updateMonitoring()
        if value { await refresh(force: true) }
    }

    func threshold(for index: NOAASpaceWeather.Index) -> Int {
        thresholds[index] ?? index.defaultThreshold
    }

    func setThreshold(_ value: Int, for index: NOAASpaceWeather.Index) {
        guard index.thresholdRange.contains(value) else { return }
        thresholds[index] = value
        preferences.set(value, forKey: key(index, "Threshold"))
    }

    private func key(_ index: NOAASpaceWeather.Index, _ suffix: String) -> String {
        "SpaceWeatherIndex.\(index.rawValue).\(suffix)"
    }

    private func authorize() async -> Bool {
        changing = true
        status = nil
        defer { changing = false }
        do {
            if try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) { return true }
            status = "Allow Skywave notifications in System Settings → Notifications."
        } catch {
            status = "Couldn’t enable macOS notifications."
            SkywaveLog.failure(.app, "Space weather notification authorization failed.", error)
        }
        return false
    }

    func refresh(force: Bool = false) async {
        if let request { await request.value; return }
        let now = Date()
        if !force, let lastAttempt, (0..<Double(Self.interval)).contains(now.timeIntervalSince(lastAttempt)) { return }
        lastAttempt = now
        let task = Task { await fetch() }
        request = task
        await task.value
        request = nil
    }

    func sendTest() async {
        status = nil
        do {
            guard await canNotify() else {
                status = "Allow Skywave notifications in System Settings → Notifications."
                return
            }
            try await post(id: "space-weather-test", title: "Skywave Space Weather Test",
                           body: "Your enabled NOAA storm and geomagnetic index alerts will appear here.")
        } catch {
            status = "Couldn’t send the test notification."
            SkywaveLog.failure(.app, "Space weather test notification failed.", error)
        }
    }

    private func startMonitoring() {
        guard monitoring, monitor == nil else { return }
        monitor = Task { [weak self] in
            var first = true
            while !Task.isCancelled {
                await self?.refresh(force: first)
                first = false
                let elapsed = self?.lastAttempt.map { max(0, Date().timeIntervalSince($0)) } ?? 0
                let delay = max(1, Double(Self.interval) - elapsed)
                do { try await Task.sleep(for: .seconds(delay)) }
                catch { break }
            }
        }
    }

    private func updateMonitoring() {
        if monitoring { startMonitoring() }
        else {
            monitor?.cancel()
            monitor = nil
        }
    }

    private func fetch() async {
        async let bulletinRefresh: Void = fetchBulletins()
        async let apRefresh: Void = fetchIndex(.ap)
        await fetchIndex(.kp)
        await bulletinRefresh
        await apRefresh
    }

    private func download(_ url: URL) async throws -> Data {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }

    private func fetchBulletins() async {
        do {
            let data = try await download(NOAASpaceWeather.bulletinURL)
            let reports = try NOAASpaceWeather.decodeBulletins(data)
            bulletins = Array(reports.prefix(8))
            lastChecked = .now
            failed = false
            await notify(about: reports)
        } catch {
            if !failed { SkywaveLog.failure(.app, "NOAA space weather bulletin refresh failed.", error) }
            failed = true
        }
    }

    private func fetchIndex(_ index: NOAASpaceWeather.Index) async {
        do {
            let data = try await download(index.url)
            let readings = try NOAASpaceWeather.decodeIndex(index, data: data)
            indexReadings[index] = readings.last
            failedIndices.remove(index)
            await notify(index, readings: readings)
        } catch {
            if failedIndices.insert(index).inserted {
                SkywaveLog.failure(.app, "NOAA \(index.name) refresh failed.", error)
            }
        }
    }

    private func notify(_ index: NOAASpaceWeather.Index, readings: [NOAASpaceWeather.Reading]) async {
        guard enabledIndices.contains(index), await canNotify() else { return }
        let periodsKey = key(index, "NotifiedPeriods")
        let legacyCutoff = preferences.object(forKey: key(index, "LastNotified")) as? Date
        let now = Date.now
        let oldest = now.addingTimeInterval(-index.maximumAge)
        var notified = Set((preferences.array(forKey: periodsKey) as? [Date] ?? []).filter { $0 >= oldest })
        let threshold = threshold(for: index)
        let pending = index.pendingAlerts(in: readings, threshold: threshold, after: legacyCutoff,
                                          excluding: notified, now: now)
        for reading in pending {
            guard enabledIndices.contains(index), threshold == self.threshold(for: index) else { return }
            do {
                let value = index.label(reading.value)
                let limit = index.label(index.value(forThreshold: threshold))
                try await post(id: "\(index.rawValue):\(reading.time.timeIntervalSince1970)",
                               title: "\(index.name) reached \(value)",
                               body: "NOAA’s reading met your threshold of \(limit). Open Space Weather for details.")
                notified.insert(reading.time)
                preferences.set(notified.sorted(), forKey: periodsKey)
            } catch {
                SkywaveLog.failure(.app, "Space weather index notification delivery failed.", error)
            }
        }
    }

    private func notify(about reports: [NOAASpaceWeather.Bulletin]) async {
        guard let enabledAt else { return }
        let seen = preferences.stringArray(forKey: Self.seenKey) ?? []
        let new = NOAASpaceWeather.freshStormAlerts(reports, enabledAt: enabledAt, seen: Set(seen), now: .now)
        guard let bulletin = new.first, let level = bulletin.geomagneticLevel,
              await canNotify(), enabledAt == self.enabledAt else { return }
        do {
            try await post(id: bulletin.id, title: "NOAA G\(level) Geomagnetic Storm",
                           body: "NOAA observed a planetary K-index of \(level + 4). Open Space Weather for details.")
            preferences.set(Array((seen + new.map(\.id)).suffix(128)), forKey: Self.seenKey)
        } catch {
            SkywaveLog.failure(.app, "Space weather notification delivery failed.", error)
        }
    }

    private func canNotify() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .authorized
    }

    private func post(id: String, title: String, body: String) async throws {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.categoryIdentifier = Self.category
        content.threadIdentifier = Self.category
        try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    private func showDashboard() {
        pendingOpen = openDashboard == nil
        if let openDashboard {
            NSApplication.shared.activate()
            openDashboard()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        if [APRSMessageNotifications.category, APRSWatchNotifications.category, APRSISWatchNotifications.category].contains(notification.request.content.categoryIdentifier) { return [.banner, .list, .sound] }
        if notification.request.content.categoryIdentifier == SatellitePassReminder.category {
            await SatellitePassAlerts.shared.refresh()
            return [.banner, .list, .sound]
        }
        return [.banner, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        if response.notification.request.content.categoryIdentifier == APRSISWatchNotifications.category,
           let source = response.notification.request.content.userInfo["aprsSource"] as? String {
            await APRSISActivityRoute.shared.open(source)
        } else if [APRSMessageNotifications.category, APRSWatchNotifications.category].contains(response.notification.request.content.categoryIdentifier),
           let source = response.notification.request.content.userInfo["aprsSource"] as? String {
            let origin = (response.notification.request.content.userInfo["aprsOrigin"] as? String).flatMap(APRSMessageOrigin.init(rawValue:)) ?? .bluetooth
            let station = response.notification.request.content.categoryIdentifier == APRSWatchNotifications.category
            let radioID = (response.notification.request.content.userInfo["aprsRadioID"] as? String).flatMap(UUID.init(uuidString:))
            await APRSMessageRoute.shared.open(source, origin: origin, destination: station ? .stations : .messages, radioID: radioID)
        } else if response.notification.request.content.categoryIdentifier == SatellitePassReminder.category {
            await SatellitePassAlerts.shared.openNotification(savedPassID: response.notification.request.content.userInfo["savedPassID"] as? String)
        } else if response.notification.request.content.categoryIdentifier == Self.category {
            await showDashboard()
        }
    }
}
