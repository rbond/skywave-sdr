import AppKit
import SwiftUI
@testable import SkywaveSDR

// The catalog, image, journal, fingerprints and receiver observations all
// belong to this test. The offline sheet's automatic check cannot go online.
@MainActor func checkSignalID(_ session: RadioSession, root: URL, prefs: UserDefaults) async throws {
    guard prefs !== UserDefaults.standard else {
        throw RadioError.message("Signal ID tests require isolated preferences.")
    }
    let folder = root.appendingPathComponent("signal-id-\(UUID())")
    let cache = folder.appendingPathComponent("prints")
    let store = SignalJournalStore(folder: folder.appendingPathComponent("journal"))
    let storage = SignalLibrary(folder: folder.appendingPathComponent("catalog")) { _, _ in
        throw URLError(.notConnectedToInternet)
    }
    let dial = session.radio.snapshot().tunedFrequency
    let owner = session.selectedDevice
    let date = Date(timeIntervalSince1970: 1_797_552_000)
    let frequency: UInt32 = 94_900_000
    let snapshot = RadioSnapshot(tunedFrequency: frequency, mode: .broadcastFM)
    let target = SignalObservation(snapshot: snapshot, rows: [], frequency: Double(frequency),
        frozen: false, device: 1, generation: nil, capturedAt: date, receiverName: "SDRplay · Simulated")
    var measurements = SignalMeasurements()
    measurements.seconds = 45
    measurements.width = 156_000
    measurements.margin = 32
    measurements.lowEdge = -78_000
    measurements.highEdge = 78_000
    measurements.lower = -110_000
    measurements.upper = 110_000
    var trail = DiscoveryTrail()
    for row in 0..<96 {
        var bins = [Float]()
        let spread = 49 + 16 * sin(Double(row) / 8)
        for bin in 0..<192 {
            let offset = Double(bin - 96)
            let energy = 46 * exp(-pow(offset / spread, 4))
            let variation = 7 * sin(Double(bin * row) + offset)
            bins.append(Float(-92 + energy + variation))
        }
        measurements.rows.append(bins)
        let slice = bins.map { UInt8(max(0, min(255, ($0 + 90) * 4))) }
        trail.append(slice, margin: 19, at: date.addingTimeInterval(Double(row)))
    }
    let media = SignalDiscoveryMedia(target: target, measurements: measurements, clip: nil)
    var entry = SignalDiscovery(target: target, measurements: measurements, filter: 180_000,
                                suggestions: ["FM Broadcast Radio"])
    entry.title = "94.9 MHz · Local FM"
    entry.notes = "Simulated capture for comparing layouts."
    entry.status = .possible
    try await store.save(entry, media: media)
    var bookmark = SignalDiscovery(target: target, measurements: measurements, filter: nil, suggestions: [])
    bookmark.title = "Evening reception"
    bookmark.bookmark = DiscoveryBookmark(trail: trail, strengths: [-43, -48, -40], group: frequency)
    try await store.save(bookmark, media: media)
    let exported = try await store.export(entry, into: folder)
    let reference = SignalReference(name: "FM Broadcast Radio", source: URL(string: "https://example.org/fm")!,
        details: "Simulated FM reference", frequencies: [88e6, 108e6], widths: [160_000], modes: ["WFM"],
        modulations: ["FM"], categories: ["Active"], location: "", acf: "", picture: "FM.png", audio: nil)
    let digital = SignalReference(name: "Digital FM subcarriers", source: URL(string: "https://example.org/digital")!,
        details: "Simulated comparison", frequencies: [88e6, 108e6], widths: [200_000], modes: ["WFM"],
        modulations: ["OFDM"], categories: ["Active"], location: "", acf: "", picture: nil, audio: nil)
    _ = try await storage.install(SignalCatalog(updated: date, signals: [reference, digital], includesUnidentified: true))
    let file = try await storage.fileURL("FM.png")
    try FileManager.default.copyItem(at: exported.appendingPathComponent("Waterfall.png"), to: file)

    let desk = SignalIDDesk()
    desk.reopen(entry, media: media)
    try await render(SignalIDView(session: session, desk: desk, storage: storage, journalStore: store,
        cache: cache, preferences: prefs), "signal-id", width: 1110, height: 755, compare: true, rootWindow: true)
    let compact = SignalIDDesk()
    compact.reopen(entry, media: media)
    try await render(SignalIDView(session: session, desk: compact, storage: storage, journalStore: store,
        cache: cache, preferences: prefs), "signal-compact", width: 925, height: 590, rootWindow: true)

    let journal = SignalJournal(store: store)
    await journal.refresh()
    try await render(SignalJournalView(journal: journal, desk: desk, selected: entry.id),
                     "signal-journal", width: 810, height: 500, compare: true)
    try await render(SignalJournalView(journal: journal, desk: desk, bookmarksOnly: true, selected: bookmark.id),
                     "signal-bookmark", width: 810, height: 500)
    try await render(SignalDiscoveryEditor(journal: journal, draft: .init(entry: entry, media: media)),
                     "signal-editor", width: 475, height: 465)
    let hf = RadioSnapshot(tunedFrequency: 9_580_000, mode: .shortwaveAM)
    let shortwave = SignalObservation(snapshot: hf, rows: [], frequency: 9_580_000, frozen: true,
        device: 1, generation: nil, capturedAt: date)
    var dx = SignalDiscovery(target: shortwave, measurements: .init(), filter: nil, suggestions: [])
    dx.status = .confirmed
    dx.dx = DXReport(country: "United States", site: "Test site", quality: 4)
    try await render(SignalDiscoveryEditor(journal: journal, draft: .init(entry: dx, media: nil)),
                     "signal-dx", width: 475, height: 570)
    let broadcast = ShortwaveBroadcast(id: 1, frequency: 9_580_000, startMinute: 0, endMinute: 1440,
        firstDay: date.addingTimeInterval(-86_400), lastDay: date, weekdays: "1234567", broadcaster: "Test station",
        site: "Test site", languages: ["English"], target: "", zones: [], modulation: "D")
    let schedule = ShortwaveSchedule(season: ShortwaveSchedule.season(at: date), downloaded: date, broadcasts: [broadcast])
    try await render(SignalStationView(session: session, schedule: schedule, frequency: 9_580_000,
        time: date, busy: false, updated: { _ in preconditionFailure("Unexpected schedule update") }),
        "signal-schedule", width: 475, height: 330)
    let request = SignalRecordingRequest(url: folder.appendingPathComponent("Test reception.wav"), reference: nil)
    try await render(SignalRecordingView(request: request, desk: desk), "signal-recording", width: 450, height: 360)

    let browser = SignalIDBrowser(storage: storage, preferences: prefs)
    await browser.refresh(initial: true)
    let matcher = SignalMatcher(cache: cache)
    matcher.update(browser)
    let deadline = Date().addingTimeInterval(8)
    while matcher.indexing && Date() < deadline { try await Task.sleep(for: .milliseconds(25)) }
    guard !matcher.indexing && matcher.index.images.count == 1 else {
        throw RadioError.message("The simulated reference waterfall did not finish indexing.")
    }
    try await render(SignalIndexView(matcher: matcher, library: browser),
                     "signal-fingerprints", width: 358, height: 320)
    let manager = SignalOfflineManager()
    try await render(SignalOfflineView(browser: browser, manager: manager), "signal-offline", width: 545, height: 335)
    let saved = try await store.list()
    let retained = try await store.media(entry.id)
    guard manager.phase == .failed, browser.signals.count == 2, browser.images["FM.png"] == file,
          Set(saved.records.map(\.id)) == [entry.id, bookmark.id], saved.unreadable == 0,
          retained.rows == media.rows, session.selectedDevice == owner, session.radio.snapshot().tunedFrequency == dial else {
        throw RadioError.message("Signal ID changed saved media, receiver assignment or tuning during the offline preview.")
    }
    print("PASS  Signal ID preserved saved media, receiver assignment and tuning during isolated previews")
}
