import SwiftUI
@testable import SkywaveSDR

@MainActor func checkGuidedReview(_ session: RadioSession, folder: URL, preferences: UserDefaults) async throws {
    let root = folder.appendingPathComponent("guided")
    let journal = SignalJournalStore(folder: root.appendingPathComponent("Discoveries"))
    let store = journal.training
    let fleet = DiscoveryFleet(root: root, preferences: preferences, journal: journal)
    let tuning = GuidedTuning(session: session, fleet: fleet)
    let device = session.listeningReceiver!
    let run = UUID()
    let originalDial = session.radio.snapshot().tunedFrequency

    func entry(_ n: Int, receiver: String) -> (SignalDiscovery, SignalDiscoveryMedia) {
        let snapshot = RadioSnapshot(tunedFrequency: 6_090_000, mode: .shortwaveAM, tunerOffset: 128_000)
        let target = SignalObservation(snapshot: snapshot, rows: [], frequency: 6_147_750 + Double(n * 5000),
            frozen: true, device: device.id, generation: nil,
            capturedAt: Date(timeIntervalSince1970: 1_798_000_000 + Double(n)), receiverName: receiver)
        var m = SignalMeasurements()
        m.margin = 16.1
        m.lower = -4_000
        m.upper = 4_000
        m.width = 3_250
        m.rows = (0..<32).map { y in
            var row = [Float](repeating: -93, count: 32)
            row[16] = -35
            for x in 1...(3 + n) {
                row[16 + x] = Float(-75 + y % 7)
                row[16 - x] = row[16 + x]
            }
            return row
        }
        var entry = SignalDiscovery(target: target, measurements: m, filter: nil, suggestions: ["HFCC · Test broadcaster"])
        entry.setup = DiscoverySetup(site: "Test site", antenna: "20 Meter Dipole")
        return (entry, SignalDiscoveryMedia(target: target, measurements: m, clip: nil))
    }
    for n in 0..<4 {
        let (record, media) = entry(n, receiver: device.discoveryLabel)
        let tap = n == 0 ? TrainingTap(audioRate: 48_000, includeIQ: false) : nil
        tap?.append([], [0.1, 0.1, 0.2, 0.2])
        try await store.save(record, media: media, tap: tap, run: run, center: 6_218_000, rate: 2_048_000, reserveGB: 0)
    }
    let data = try await store.assess()
    let visible = await store.guidedQueue(data.items)
    precondition(visible.count == 4 && visible.first?.audio == true)
    precondition(visible.map(\.id) == TrainingFilter.guided.matching(data.items).map(\.id))
    precondition(FamilyLesson.all.map(\.id) == Array(SignalClassifier.families.dropLast()) + [SignalModelEvaluation.controlLabel])
    let first = visible[0]
    let url = store.folder(first.id).appendingPathComponent("Sample.json")
    let before = try Data(contentsOf: url)
    var navigation = ReviewNavigation()
    precondition(navigation.skip(visible[3].id, in: visible) == first.id)
    for i in 0..<3 {
        let current = visible.filter { !navigation.skipped.contains($0.id) }
        precondition(navigation.skip(visible[i].id, in: current) == current.dropFirst().first?.id)
    }
    precondition(navigation.skipped.count == 4 && navigation.last == visible[2].id)
    navigation = ReviewNavigation()
    precondition(navigation.skipped.isEmpty && navigation.last == nil)
    precondition(session.radio.snapshot().tunedFrequency == originalDial)
    let mismatch = entry(1, receiver: "Different receiver").0
    precondition(!tuning.tune(mismatch, mode: .shortwaveAM))
    precondition(!tuning.tune(first.sample.entry, mode: .adsb))
    precondition(session.radio.snapshot().tunedFrequency == originalDial)

    if ProcessInfo.processInfo.environment["SIGNAL_ID_LIVE_LAYOUT"] == "1" {
        _ = NSApplication.shared
        let view = TrainingLibrary(collector: TrainingCollector(), store: store,
            receiver: "Test site · 20 Meter Dipole · " + device.discoveryLabel, reports: fleet.reports)
            .environment(\.guidedTuning, tuning)
            .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(500))
        host.layoutSubtreeIfNeeded()
        precondition(host.bounds.width <= 960 && host.bounds.height <= 700)
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { preconditionFailure() }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: ".build/guided-review.png"))
    }
    let unchanged = try Data(contentsOf: url)
    precondition(before == unchanged && !data.items.contains(where: \.eligible))
    precondition(tuning.tune(first.sample.entry, mode: .shortwaveAM), tuning.issue(first.sample.entry, mode: .shortwaveAM) ?? "Tune failed")
    precondition(session.radio.snapshot().tunedFrequency == 6_147_750)
    print("PASS: guided review, reversible skips, unchanged labels, original-receiver tuning and family lessons")
}
