import Foundation
import UserNotifications
import Darwin

@MainActor final class FakeReminders: SatelliteReminderClient {
    var authorization: SatelliteReminderPermission.State = .notDetermined
    var allow = true
    var authorizations = 0
    var queue: [String: SatellitePendingReminder] = [:]
    var delivered: [String] = []
    var adds: [SatellitePassReminder] = []
    var failID: String?
    var blockNextAdd = false
    var waitingForAdd = false
    var resumeAdd: CheckedContinuation<Void, Never>?
    func permission() async -> SatelliteReminderPermission { .init(state: authorization) }
    func authorize() async throws -> Bool {
        authorizations += 1; authorization = allow ? .allowed : .denied; return allow
    }
    func pending() async -> [SatellitePendingReminder] { Array(queue.values) }
    func deliveredIdentifiers() async -> [String] { delivered }
    func add(_ reminder: SatellitePassReminder) async throws {
        if blockNextAdd {
            blockNextAdd = false; waitingForAdd = true
            await withCheckedContinuation { resumeAdd = $0 }
            waitingForAdd = false
        }
        if reminder.identifier == failID { throw NSError(domain: "Test", code: 1) }
        adds.append(reminder)
        queue[reminder.identifier] = .init(identifier: reminder.identifier, fingerprint: reminder.fingerprint)
    }
    func removePending(_ identifiers: [String]) { for id in identifiers { queue.removeValue(forKey: id) } }
    func removeDelivered(_ identifiers: [String]) { delivered.removeAll { identifiers.contains($0) } }
}

@main struct SatellitePassAlertsCheck {
    static func require(_ condition: Bool, _ message: String) {
        if !condition { FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8)); Darwin.exit(1) }
    }
    @MainActor static func main() async {
        do { try await checks() }
        catch { FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8)); Darwin.exit(1) }
    }
    @MainActor static func checks() async throws {
        let now = ISO8601DateFormatter().date(from: "2026-11-25T18:00:00Z")!
        let directory = URL.temporaryDirectory.appendingPathComponent("skywave-reminder-test-\(UUID())")
        let suite = "SkywaveReminderTests.\(UUID())", phoneSuite = "SkywaveReminderPhone.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!, phoneDefaults = UserDefaults(suiteName: phoneSuite)!
        defer {
            try? FileManager.default.removeItem(at: directory)
            defaults.removePersistentDomain(forName: suite); phoneDefaults.removePersistentDomain(forName: phoneSuite)
        }
        let elements = SatelliteElements(line1: "1 00005U 58002B   00179.78495062  .00000023  00000-0  28098-4 0  4753",
            line2: "2 00005  34.2682 348.7242 1859667 331.7664  19.3264 10.82419157413667")
        let record = SatelliteRecord(id: 5, name: "Test satellite", category: "Amateur", elements: elements,
            downlinks: [.init(id: "fm", name: "FM", frequencyHz: 437800000, mode: "FM", source: "Fixture", reportedStatus: "Fixture")], source: "Fixture", fetchedAt: now)
        let observer = SatelliteObserver(name: "Stoney Point", latitude: 30.6, longitude: -90.9, altitudeMeters: 25, timeZoneIdentifier: "America/Chicago")
        func saved(_ index: Int, after seconds: Double) -> SatelliteSavedPass {
            let start = now.addingTimeInterval(seconds), end = start.addingTimeInterval(600)
            func point(_ date: Date) -> SatelliteTrackPoint {
                .init(date: date, latitude: 0, longitude: 0, azimuth: 45, elevation: 10, rangeKm: 1500, rangeRateKmS: -1)
            }
            return .init(satellite: record, observer: observer, minimumElevation: 10,
                pass: .init(id: "pass-\(index)", satelliteID: 5, start: start, peak: start.addingTimeInterval(300), end: end,
                            maximumElevation: 45, track: [point(start), point(end)]), savedAt: now)
        }
        let first = saved(1, after: 7200), second = saved(2, after: 10800), late = saved(3, after: 3599)
        let plans = SatellitePassReminder.plans(for: [second, late, first], now: now, limit: 60)
        require(plans.map(\.savedPassID) == [first.id, second.id], "Only future one-hour triggers are queued, in time order")
        require(plans[0].fireDate == first.pass.start.addingTimeInterval(-3600), "Reminder is exactly one hour before the saved pass")
        require(plans[0].body.contains("America/Chicago") && plans[0].body.contains("Stoney Point"), "Notification identifies saved site and site time zone")
        let request = SystemSatelliteReminderClient.request(for: plans[0])
        let trigger = request.trigger as! UNCalendarNotificationTrigger
        require(!trigger.repeats && trigger.dateComponents.timeZone?.secondsFromGMT() == 0, "Native calendar trigger pins UTC instead of the device time zone")
        require(trigger.dateComponents.calendar?.date(from: trigger.dateComponents) == plans[0].fireDate, "UTC components preserve the absolute instant across date/DST boundaries")
        require(request.content.sound != nil && request.content.categoryIdentifier == SatellitePassReminder.category && request.content.userInfo["savedPassID"] as? String == first.id.uuidString, "Native request carries sound and an offline saved-pass route")

        let store = SatellitePlannerStore(directory: directory)
        var library = store.library; library.catalog = [record]; library.saved = [first, second, late]
        try store.commit(library)
        let fake = FakeReminders()
        fake.queue["space-weather-test"] = .init(identifier: "space-weather-test")
        fake.delivered = ["noaa-alert", SatellitePassReminder.identifier(for: second.id)]
        let alerts = SatellitePassAlerts(client: fake, preferences: defaults, now: { now })
        alerts.start(store: store, monitorChanges: false)
        await alerts.waitForScheduling()
        require(fake.authorizations == 0 && fake.adds.isEmpty, "App startup never asks notification permission or silently enables reminders")
        await alerts.setPassEnabled(first.id, true)
        require(alerts.enabled && alerts.scheduledIDs == [first.id] && fake.authorizations == 1, "First per-pass opt-in authorizes and schedules just that pass")
        let addCount = fake.adds.count
        alerts.refresh(); await alerts.waitForScheduling()
        require(fake.adds.count == addCount, "Unchanged pending requests are not repeatedly recreated")
        await alerts.setPassEnabled(second.id, true)
        require(alerts.scheduledIDs == [first.id, second.id] && fake.authorizations == 1, "Additional pass opt-in reuses permission")
        await alerts.setPassEnabled(first.id, false)
        require(alerts.scheduledIDs == [second.id] && fake.queue["space-weather-test"] != nil, "Per-pass disable cancels only that reminder")
        await alerts.setAllSavedPasses(true)
        require(alerts.scheduledIDs == [first.id, second.id], "Automatic mode includes eligible saved passes and skips late saves")
        fake.delivered.append(SatellitePassReminder.identifier(for: second.id))
        await alerts.setPassEnabled(second.id, false)
        require(alerts.scheduledIDs == [first.id] && !fake.delivered.contains(SatellitePassReminder.identifier(for: second.id)), "An individual pass can be muted in automatic mode, including its delivered alert")
        let third = saved(4, after: 14400)
        store.save(third); await alerts.waitForScheduling()
        require(alerts.scheduledIDs == [first.id, third.id], "New saves or downloaded-library commits update the queue automatically")
        let nativeID = SatellitePassReminder.identifier(for: first.id)
        fake.failID = nativeID
        var changed = store.library; changed.saved[0].observer.timeZoneIdentifier = "UTC"
        try store.commit(changed); await alerts.waitForScheduling()
        require(fake.queue[nativeID] == nil && alerts.status.contains("could not"), "Failed replacement cannot leave the old reminder queued")
        fake.failID = nil; alerts.refresh(); await alerts.waitForScheduling()
        require(alerts.scheduledIDs.contains(first.id) && fake.adds.last(where: { $0.identifier == nativeID })!.body.contains("UTC"), "Retry reschedules corrected site metadata without shifting the pass instant")
        var resaved = first; resaved.id = UUID(); resaved.observer.timeZoneIdentifier = nil
        store.save(resaved); await alerts.waitForScheduling()
        require(store.library.saved.count == 4 && store.library.saved[0].id == first.id && store.library.saved[0].observer.timeZoneIdentifier == "UTC", "Resaving an existing site/pass preserves reminder identity and resolved clock metadata")
        store.removeSaved(third.id); await alerts.waitForScheduling()
        require(!alerts.scheduledIDs.contains(third.id) && fake.queue[SatellitePassReminder.identifier(for: third.id)] == nil, "Deleting a saved pass cancels its pending reminder")
        fake.authorization = .denied; alerts.refresh(); await alerts.waitForScheduling()
        require(alerts.scheduledIDs.isEmpty && fake.queue["space-weather-test"] != nil, "Revoked OS permission clears only satellite reminders")
        fake.authorization = .allowed; alerts.refresh(); await alerts.waitForScheduling()
        require(alerts.scheduledIDs == [first.id], "OS permission restoration recovers the selected reminders")
        await alerts.setEnabled(false)
        require(alerts.scheduledIDs.isEmpty && fake.queue["space-weather-test"] != nil && fake.delivered.contains("noaa-alert"), "Global disable preserves Space Weather and NOAA notifications")
        await alerts.setPassEnabled(second.id, true)
        require(alerts.scheduledIDs == [second.id] && !alerts.allSavedPasses, "Per-pass opt-in after global disable restarts only the requested pass")
        await alerts.sendTest()
        require(fake.adds.last?.identifier == SatellitePassReminder.testID && fake.adds.last?.fireDate == now.addingTimeInterval(5) && fake.adds.last?.savedPassID == second.id, "Five-second test uses a separate notification identifier and opens a real selected saved pass")
        let fullClient = FakeReminders(); fullClient.authorization = .allowed
        for index in 0..<64 { let id = "other-full-\(index)"; fullClient.queue[id] = .init(identifier: id) }
        let fullAlerts = SatellitePassAlerts(client: fullClient, preferences: phoneDefaults, now: { now })
        await fullAlerts.sendTest()
        require(fullClient.adds.isEmpty && fullClient.queue.count == 64 && fullAlerts.status.contains("full"), "A test cannot displace another feature's notification when the queue is full")
        let cold = SatellitePassAlerts(client: fake, preferences: defaults, now: { now })
        cold.start(store: store, monitorChanges: false); await cold.waitForScheduling()
        require(cold.enabled && cold.scheduledIDs == [second.id], "Preferences and selected reminders survive a cold reopen")
        let phoneClient = FakeReminders(); phoneClient.allow = false
        let phone = SatellitePassAlerts(client: phoneClient, preferences: phoneDefaults, now: { now })
        phone.start(store: store, monitorChanges: false); await phone.waitForScheduling()
        require(!phone.enabled && phone.scheduledIDs.isEmpty, "Downloaded pass data does not copy Mac notification preferences to iPhone")
        await phone.setPassEnabled(first.id, true)
        require(!phone.enabled && phoneClient.authorizations == 1 && phoneClient.adds.isEmpty, "Denied first opt-in leaves reminders off")
        await phone.setPassEnabled(first.id, true)
        require(phoneClient.authorizations == 1, "Denied permission is not requested repeatedly")
        phoneClient.authorization = .allowed
        await phone.setPassEnabled(first.id, true)
        require(phone.scheduledIDs == [first.id] && phoneClient.authorizations == 1, "Enabling permission in system settings recovers per-pass opt-in")
        var opened = 0
        phone.openNotification(savedPassID: first.id.uuidString)
        require(phone.route?.savedPassID == first.id && opened == 0, "Cold-launch notification retains its offline pass destination until UI is ready")
        phone.setOpenPlanner { opened += 1 }
        let event = phone.route?.event
        phone.openNotification(savedPassID: first.id.uuidString)
        require(opened == 2 && phone.route?.event != event, "Repeated notification taps have distinct navigation events")
        phone.openNotification(savedPassID: UUID().uuidString)
        require(phone.route?.savedPassID == nil && store.message.contains("no longer"), "Deleted-pass notification opens the planner with an honest message")
        phone.openSavedPass(first.id, source: "widget")
        require(phone.route?.savedPassID == first.id, "Widget opens the correct offline saved pass without notification permission changes")
        let widgetEvent = phone.route?.event
        phone.openSavedPass(first.id, source: "widget")
        require(phone.route?.event != widgetEvent, "Repeated widget taps reset the navigation destination")
        phone.openSavedPass(UUID(), source: "widget")
        require(phone.route?.savedPassID == nil && store.message.contains("widget"), "Stale widget link never opens a different pass")
        phone.openSavedPass(nil, source: "widget")
        require(phone.route?.savedPassID == nil, "Empty widget opens saved-pass browsing")

        let queueDefaults = UserDefaults(suiteName: suite + ".queue")!
        defer { queueDefaults.removePersistentDomain(forName: suite + ".queue") }
        let largeStore = SatellitePlannerStore(directory: directory.appendingPathComponent("large"))
        var many = library; many.saved = (0..<100).map { saved(100 + $0, after: 7200 + Double($0 * 60)) }
        try largeStore.commit(many)
        let largeClient = FakeReminders(); largeClient.authorization = .allowed
        for index in 0..<8 { let id = "other-feature-\(index)"; largeClient.queue[id] = .init(identifier: id) }
        let large = SatellitePassAlerts(client: largeClient, preferences: queueDefaults, now: { now })
        large.start(store: largeStore, monitorChanges: false)
        await large.setAllSavedPasses(true)
        require(large.scheduledIDs.count == 55 && largeClient.queue.count == 63 && large.status.contains("55 of 100"), "Large libraries respect bounded capacity and preserve other feature requests")
        require(large.scheduledIDs == Set(many.saved.prefix(55).map(\.id)), "Only the nearest passes consume limited queue slots")
        await large.setEnabled(false)
        let racePass = many.saved.last!
        largeClient.blockNextAdd = true
        let enabling = Task { await large.setPassEnabled(racePass.id, true) }
        let deadline = Date().addingTimeInterval(3)
        while !largeClient.waitingForAdd && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        require(largeClient.waitingForAdd, "Replacement-race fixture reached a pending native add")
        largeStore.removeSaved(racePass.id)
        largeClient.resumeAdd?.resume(); largeClient.resumeAdd = nil
        await enabling.value; await large.waitForScheduling()
        require(large.scheduledIDs.isEmpty && largeClient.queue[SatellitePassReminder.identifier(for: racePass.id)] == nil, "A deletion during asynchronous scheduling cannot resurrect a stale reminder")
        print("PASS: exact lead time/UTC triggers, per-pass and automatic preferences, permissions, offline reopen, queue bounds, failure/deletion races and saved-pass navigation")
    }
}
