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
    for lesson in FamilyLesson.all {
        precondition(SignalModelEvaluation.canonicalLabel(lesson.menuTitle) == SignalModelEvaluation.canonicalLabel(lesson.id))
    }
    precondition(FamilyLesson.all.first { $0.id == "FSK" }?.menuTitle.contains("RTTY") == true)
    precondition(FamilyLesson.all.first { $0.id == "FT8" }?.menuTitle.contains("8-GFSK") == true)
    precondition(TrainingFilter.decoderConfirmed.matching(data.items).isEmpty)
    let first = visible[0]
    checkWaterfallInspector(first.sample.entry)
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

@MainActor private func checkWaterfallInspector(_ source: SignalDiscovery) {
    var entry = source
    let original = entry.frequency
    entry.measurements.lower = -4_000
    entry.measurements.upper = 4_000
    entry.measurements.seconds = 70
    entry.measurements.waterfallBinHz = 250
    let rows = (0..<4).map { i in (0..<32).map { Float($0 + i - 84) } }
    let fine = TrainingDetail(levels: [Float](repeating: -51, count: 513),
                              binHz: 7.8125, lowerHz: original - 2000)
    let legacy = WaterfallInspection(entry: entry, rows: rows, detail: fine)!
    let top = legacy.reading(at: .zero, fine: false)
    let bottom = legacy.reading(at: CGPoint(x: 1, y: 1), fine: false)
    precondition(top.hz == original - 4000 && top.level == -84 && top.row == 0 && top.age == nil)
    precondition(bottom.hz == original + 3750 && bottom.level == -50 && bottom.row == 3)
    precondition(legacy.reading(at: top.location, fine: false) == top)
    precondition(legacy.reading(at: bottom.location, fine: false) == bottom)
    precondition(legacy.coverage == (8.5/32)...(24.5/32))
    precondition(legacy.reading(at: .zero, fine: true).hz == original - 2_000)
    precondition(legacy.reading(at: CGPoint(x: 1, y: 0), fine: true).hz == original + 2_000)
    var pair = InspectionMarkers()
    pair.mark(top)
    pair.mark(bottom)
    precondition(pair.difference == "7750.00 Hz  ·  3 rows  ·  +34.0 dB")
    let a = legacy.reading(at: CGPoint(x: 0.5, y: 0.5), fine: true)
    let b = legacy.reading(at: CGPoint(x: 358.0 / 512, y: 0), fine: true)
    pair.mark(a)
    precondition(pair.b == nil && pair.difference == nil && a.hz == original)
    pair.mark(b)
    precondition(pair.difference == "796.88 Hz  ·  +0.0 dB")
    var peaks = fine.levels
    peaks[256] = -20
    let trace = TrainingDetail(levels: peaks, binHz: fine.binHz, lowerHz: fine.lowerHz)
    let detail = WaterfallInspection(entry: entry, rows: rows, detail: trace)!
    let near = CGPoint(x: 258.0 / 512, y: 0)
    precondition(detail.reading(at: near, fine: true).hz == original + 15.625)
    precondition(detail.reading(at: near, fine: true, snapWithin: 0.49...0.51).hz == original)
    precondition(detail.reading(at: near, fine: true, snapWithin: 0.502...0.51).hz == original + 15.625)
    var viewport = InspectionViewport()
    let anchor = CGPoint(x: 0.375, y: 0.75)
    viewport.scale(4, anchor: anchor)
    precondition(viewport.imagePoint(anchor) == anchor)
    viewport.pan(by: CGSize(width: -30, height: 30))
    precondition(viewport.origin == CGPoint(x: 0.75, y: 0))
    precondition(viewport.imagePoint(viewport.visiblePoint(top.location)) == top.location)
    viewport.scale(1)
    precondition(viewport.origin == .zero)
    viewport.horizontalOnly = true
    viewport.scale(32)
    precondition(viewport.zoom == 16 && viewport.origin.y == 0 && viewport.heightZoom == 1)

    entry.measurements.waterfallAges = [0, 0.12, 0.26, 0.4]
    let timed = WaterfallInspection(entry: entry, rows: rows)!
    precondition(timed.fine == nil && timed.coverage == nil)
    pair = InspectionMarkers()
    pair.mark(timed.reading(at: top.location, fine: false))
    pair.mark(timed.reading(at: bottom.location, fine: false))
    precondition(pair.difference == "7750.00 Hz  ·  0.400 s  ·  +34.0 dB")
    entry.measurements.waterfallAges = [0, 0.12, 0.11, 0.4]
    precondition(WaterfallInspection(entry: entry, rows: rows)!.ages == nil)
    precondition(WaterfallInspection(entry: entry, rows: []) == nil)
    precondition(WaterfallInspection(entry: entry, rows: [rows[0], [0]]) == nil)
    precondition(WaterfallInspection(entry: entry, rows: [[.nan]]) == nil)
    let invalid = TrainingDetail(levels: [0, .nan], binHz: 8, lowerHz: 7e6)
    precondition(WaterfallInspection(entry: entry, rows: rows, detail: invalid)!.detail == nil)
    entry.measurements.lower = -500
    entry.measurements.upper = 500
    let narrow = WaterfallInspection(entry: entry, rows: [[0, 2, 3, 4]], detail: fine)!
    precondition(narrow.coverage!.lowerBound < 0 && narrow.coverage!.upperBound > 1)
    entry.measurements.upper = -500
    precondition(WaterfallInspection(entry: entry, rows: rows) == nil)
    print("PASS: Waterfall Inspector markers, untouched legacy rows, measured age, bin centers, separate fine FFT, zoom and pan")
}
