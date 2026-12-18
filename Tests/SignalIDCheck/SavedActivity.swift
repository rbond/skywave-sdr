import Foundation
@testable import SkywaveSDR

@MainActor func checkSavedActivity(_ folder: URL) async throws {
    let root = folder.appendingPathComponent("saved-activity")
    let suite = UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let journal = SignalJournalStore(folder: root.appendingPathComponent("Discoveries"))
    let fleet = DiscoveryFleet(root: root, preferences: prefs, journal: journal)
    let now = Date()
    let old = now.addingTimeInterval(-90_000)
    let first = RadioDevice(id: 1, name: "First")
    let second = RadioDevice(id: 2, name: "Second")
    let third = RadioDevice(id: 3, name: "Watch only")
    let a = first.discoveryKey, b = second.discoveryKey, c = third.discoveryKey
    let empty = try await SavedActivity.load(from: fleet, now: now)
    precondition(empty.isEmpty && fleet.hunts.isEmpty && !FileManager.default.fileExists(atPath: root.path))

    let all = "SignalHuntWatches"
    func watch(_ hz: UInt32, _ key: String) throws {
        let rows = [HuntWatch(frequency: hz, name: "Test")]
        prefs.set(try JSONEncoder().encode(rows), forKey: key)
    }
    try watch(6_060_000, all)
    try watch(162_550_000, all + "." + b)
    try watch(100_300_000, all + "." + c)
    try watch(40_000_000, all + ".invalid")
    let rootFile = root.appendingPathComponent("Activity.json")
    let otherFile = root.appending(path: "Receivers/\(b)/Activity.json")
    var report = HuntReport()
    let target = SignalObservation(snapshot: RadioSnapshot(tunedFrequency: 6_060_000, mode: .shortwaveAM),
        rows: [], frequency: 6_060_000, frozen: true, device: 1, generation: nil, capturedAt: now,
        receiverName: first.discoveryLabel)
    var measurements = SignalMeasurements()
    measurements.rows = [[-54, -83], [-62, -93]]
    let entry = SignalDiscovery(target: target, measurements: measurements, filter: nil, suggestions: [])
    try await journal.save(entry, media: SignalDiscoveryMedia(target: target, measurements: measurements, clip: nil))
    report.events = [HuntEvent(id: UUID(), date: now, message: "Save", discovery: entry.id),
                     HuntEvent(id: UUID(), date: old, message: "Expired")]
    report.activity[6_060_000] = HuntActivity(frequency: 6_060_000,
        hours: [HuntReport.hour(now): 4, HuntReport.hour(old): 9], last: now, title: "Test")
    try await HuntReportStore(url: rootFile).save(report)
    try await HuntReportStore(url: otherFile).save(HuntReport(events: [HuntEvent(id: UUID(), date: now, message: "Alert")]))
    let originalBytes = try Data(contentsOf: rootFile)
    let unclaimed = try await SavedActivity.load(from: fleet, now: now)
    precondition(unclaimed.count == 3 && unclaimed.first { $0.id.isEmpty }?.receiver == "Original SDR")
    precondition(prefs.string(forKey: "DiscoveryOriginalReceiver") == nil && fleet.hunts.isEmpty)

    prefs.set(a, forKey: "DiscoveryOriginalReceiver")
    let reports = root.appendingPathComponent("Overnight")
    try FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
    for device in [first, second] {
        var run = OvernightSession(start: old, deadline: now, device: device.id, receiver: device.discoveryLabel,
            dial: 6_060_000, mode: .shortwaveAM, keepAwake: false)
        run.receiverKey = device.discoveryKey
        try JSONEncoder().encode(run).write(to: reports.appendingPathComponent(run.id.uuidString + ".json"))
    }
    let stored = try await SavedActivity.load(from: fleet, now: now)
    let byID = Dictionary(uniqueKeysWithValues: stored.map { ($0.id, $0) })
    precondition(byID.count == 3 && byID[a]?.receiver == first.discoveryLabel && byID[b]?.receiver == second.discoveryLabel)
    precondition(byID[a]?.watches.first?.frequency == 6_060_000 && byID[b]?.watches.first?.frequency == 162_550_000)
    precondition(byID[c]?.watches.first?.frequency == 100_300_000 && byID[c]?.report.events.isEmpty == true)
    precondition(byID[a]?.report.events.count == 1 && byID[a]?.report.events.first?.discovery == entry.id)
    precondition(byID[a]?.report.activity[6_060_000]?.total == 4 && byID[b]?.report.events.first?.message == "Alert")
    precondition(fleet.hunts.isEmpty && fleet.hunt(for: nil).notebook === fleet.notebook)
    let unchanged = try Data(contentsOf: rootFile)
    precondition(unchanged == originalBytes && prefs.string(forKey: "DiscoveryOriginalReceiver") == a)

    let (opened, media) = try await journal.savedEvent(entry.id)
    precondition(opened.id == entry.id && media.rows == measurements.rows)
    try await journal.remove(entry.id)
    do { _ = try await journal.savedEvent(entry.id); preconditionFailure("Opened a deleted event") }
    catch { }
    try Data("invalid".utf8).write(to: otherFile)
    let damaged = try await SavedActivity.load(from: fleet, now: now)
    precondition(damaged.first { $0.id == b }?.warning.isEmpty == false)
    precondition(damaged.first { $0.id == a }?.report.events.first?.message == "Save")
    print("PASS: saved activity, original and per-receiver watches, expiry, linked captures and isolated corruption")
}
