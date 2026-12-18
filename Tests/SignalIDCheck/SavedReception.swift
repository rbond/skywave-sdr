import Foundation
@testable import SkywaveSDR

@MainActor func checkSavedReception(_ folder: URL) async throws {
    let root = folder.appendingPathComponent("SavedReception")
    let suite = UUID().uuidString
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    let journal = SignalJournalStore(folder: root.appendingPathComponent("Discoveries"))
    let notebook = DiscoveryNotebook(root: root)
    await notebook.load()
    let first = DiscoverySource(key: "a", receiver: "One", setup: DiscoverySetup(site: "Home", antenna: "Wire"))
    let second = DiscoverySource(key: "b", receiver: "Two", setup: DiscoverySetup(site: "HOME", antenna: "Loop"))
    let away = DiscoverySource(key: "b", receiver: "Two", setup: DiscoverySetup(site: "Away", antenna: "Whip"))
    let start = ShortwaveSchedule.utc.startOfDay(for: .now).addingTimeInterval(-4 * 86400)
    let hz: UInt32 = 9_580_000
    func record(_ source: DiscoverySource, day: Int, margin: Double, mode: ReceiverMode = .shortwaveAM) {
        let channel = mode == .shortwaveAM ? hz : 162_500_000
        let band = DiscoveryBand(source: source, mode: mode, lower: channel - 10_000, upper: channel + 10_000,
                                 settings: "Test", session: nil)
        for i in 0..<3 {
            notebook.sample([channel: DiscoveryReading(margin: margin, narrow: true, visible: true)],
                            band: band, at: start.addingTimeInterval(Double(day * 86400 + i)))
        }
        notebook.finish(source.key)
    }
    record(first, day: 0, margin: 10)
    record(second, day: 1, margin: 20)
    record(away, day: 2, margin: 30, mode: .weather)
    notebook.waitForWrites()

    let dir = root.appendingPathComponent("Overnight")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    var legacy = OvernightSession(start: start, deadline: start.addingTimeInterval(60), device: 1, receiver: "Old",
                                  dial: hz, mode: .shortwaveAM, keepAwake: false)
    legacy.buckets = [OvernightBucket(start: start, covered: 60)]
    legacy.signals[hz] = OvernightSignal(frequency: hz, duration: 15)
    legacy.completion = "Ended"
    try JSONEncoder().encode(legacy).write(to: dir.appendingPathComponent(legacy.id.uuidString + ".json"))

    // Fresh launch without creating a receiver hunt or claiming legacy settings.
    let fleet = DiscoveryFleet(root: root, preferences: preferences, journal: journal)
    let patterns = try await SavedReception.load(.patterns, fleet: fleet)
    precondition(patterns.locations.map(\.id) == ["away", "home"])
    precondition(patterns.locations.first?.predictions.isEmpty == true)
    precondition(patterns.locations.last?.predictions.first?.frequency == hz)
    precondition(patterns.locations.last?.predictions.first?.days == 2)
    let history = try await SavedReception.load(.history, fleet: fleet)
    precondition(history.setups.map(\.source) == [second, first])
    precondition(history.setups.map { $0.history.bands.first?.mean } == [20, 10])
    let compare = try await SavedReception.load(.compare, fleet: fleet)
    precondition(compare.periods.count == 4 && compare.periods.last?.id == legacy.id.uuidString)
    precondition(compare.periods[1].compared(to: compare.periods[2]).first?.frequency == hz)

    let cancelled = Task { try await SavedReception.load(.history, fleet: fleet) }
    cancelled.cancel()
    do { _ = try await cancelled.value; preconditionFailure("Published a cancelled history refresh") }
    catch is CancellationError {}
    precondition(fleet.hunts.isEmpty && preferences.string(forKey: "DiscoveryOriginalReceiver") == nil)
    print("PASS: disconnected reception history, location patterns, setup isolation, archive comparisons and cancellation")
}
