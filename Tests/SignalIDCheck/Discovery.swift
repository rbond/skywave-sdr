import Foundation
import SwiftUI
@testable import SkywaveSDR

final class TestReceiver: ScanRadio, @unchecked Sendable {
    let device = RadioDevice(id: 1, name: "Test SDR")
    var connected = true
    var frequency: UInt32 = 99_500_000
    var mode = ReceiverMode.broadcastFM
    var running = false
    func snapshot() -> RadioSnapshot { RadioSnapshot(devices: connected ? [device] : [], running: running, tunedFrequency: frequency, mode: mode) }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) { (frequency, mode, 0, running) }
    func start(device: UInt32, frequency: UInt32) { running = true; self.frequency = frequency }
    func stop() { running = false }
    func tune(_ value: UInt32) { frequency = value }
    func tune(_ value: UInt32, mode: ReceiverMode?) { frequency = value; if let mode { self.mode = mode } }
    func setMode(_ mode: ReceiverMode) { self.mode = mode }
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int { tune(frequency, mode: mode); return 1 }
    func discover() {}
    func setScanMuted(_ value: Bool) {}
    func selectHDProgram(_ value: UInt32) {}
    func setForceMono(_ value: Bool) {}
    func setAudio(volume: Float, muted: Bool) {}
}

@MainActor func checkDiscoveries(_ folder: URL) async throws {
    try await checkGuidedEvidence()
    try await checkGuidedComparison()
    try await checkTrainingAudio()
    try await checkDataset(folder)
    checkModel()
    try checkTrainingReadiness()
    try await checkTrainingContributions(folder)
    try await checkHistoricalProfiles(folder)
    try await checkTrainingLab(folder)
    let suite = UUID().uuidString
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    let receiver = TestReceiver()
    let session = RadioSession(radio: receiver, preferences: preferences, pinDatabaseURL: folder.appendingPathComponent("pins"),
                               transmissionFolder: folder)
    session.updateReceiverSelection([receiver.device])
    try checkWaterfallDetection(session)
    try checkOvernight(folder)
    try await checkExplorer(session, folder: folder, preferences: preferences)
    try await checkHunting(session, folder: folder, preferences: preferences)
    await checkSignalPersistence(session, folder: folder, preferences: preferences)
    try await checkInsights(session, folder: folder, preferences: preferences)
    let dial: UInt32 = 9_580_000
    let start = try Date.ISO8601FormatStyle().parse("2026-12-13T00:00:00Z")
    let time = start.addingTimeInterval(86_400 + 600)
    let broadcast = ShortwaveBroadcast(id: 3, frequency: dial, startMinute: 1380, endMinute: 40, firstDay: start,
        lastDay: start, weekdays: "1", broadcaster: "Station", site: "South", languages: ["English"], target: "", zones: [], modulation: "D")
    let schedule = ShortwaveSchedule(season: "B26", downloaded: start, broadcasts: [broadcast])
    precondition(schedule.matches(hz: 9_580_201, time: time, query: "engl").first?.site == "South")
    precondition(schedule.matches(hz: 9_580_000, time: time, query: "South").count == 1)
    precondition(schedule.matches(hz: 9_581_001, time: time).isEmpty)
    precondition(schedule.matches(hz: 9_580_000, time: time.addingTimeInterval(1800)).isEmpty)
    let recommendation = SignalRecommendation(frequency: dial, mode: .shortwaveAM, widths: [50, 10_000, 75_000])!
    precondition(recommendation.width == 10_000 && !receiver.running)
    precondition(SignalRecommendation(frequency: 14_074_000, mode: .amateurUSB, widths: [50])?.width == 2700)
    precondition(SignalRecommendation(frequency: 100_000_000, mode: .shortwaveAM) == nil)
    recommendation.apply(session)
    precondition(receiver.running && receiver.frequency == dial && receiver.mode == .shortwaveAM)
    precondition(session.deskBandwidth(for: .shortwaveAM) == 10_000 && session.deskBandwidth(for: .broadcastAM) == nil)
    let bounds = 9_500_000.0...9_800_000.0
    precondition(SignalDial.parseMHz("9.575", within: bounds) == 9_575_000)
    for bad in ["9.9", "nan", "-1", "infinity", "4295", ""] {
        precondition(SignalDial.parseMHz(bad, within: bounds) == nil)
    }
    SignalDial(frequency: 9_575_000, mode: .shortwaveAM).tune(session)
    precondition(receiver.frequency == 9_575_000 && session.deskBandwidth(for: .shortwaveAM) == 10_000)
    SignalDial(frequency: 2_000_000_001, mode: .broadcastFM).tune(session)
    precondition(receiver.frequency == 9_575_000)
    SignalDial(frequency: dial, mode: .shortwaveAM).tune(session)

    let wav = folder.appendingPathComponent("tones.wav")
    var pcm = [Int16]()
    for i in 0..<(8000 * 46) {
        let tone: Double = (i / 4096).isMultiple(of: 2) ? 1000 : 1171.875
        let sample = Int16(18000 * sin(2 * Double.pi * tone * Double(i) / 8000))
        pcm.append(sample)
        pcm.append(sample)
    }
    try TransmissionArchive.wav(TransmissionAudio(samples: pcm, sampleRate: 8000)).write(to: wav)
    let desk = SignalIDDesk()
    let info = SignalRecordingInfo(name: "Test audio", mode: "USB", recordedAt: time)
    await desk.load(wav, info: info, frequency: Double(dial))
    guard let observation = desk.observation, let clip = desk.clip else { fatalError(desk.notice) }
    let m = desk.measurements
    precondition(m.seconds == 45 && m.rows.count <= 100 && !m.rows.isEmpty && m.centerOffset == nil)
    precondition(abs((m.toneSpacing ?? 0) - 171.875) < 10 && m.lowEdge != nil && m.highEdge != nil)
    precondition(m.focusedRange?.contains(1000) == true && m.focusedRange?.contains(1172) == true)
    precondition(clip.count == 8000 * 10 * 4 + 44 && observation.scheduleTime == time && !observation.live)
    let exact = folder.appendingPathComponent("exact.wav")
    try TransmissionArchive.wav(TransmissionAudio(samples: Array(pcm.prefix(4096 * 2)), sampleRate: 8000)).write(to: exact)
    let block = try SignalRecording.read(exact)
    precondition(block.measurements.seconds == 0.512 && !block.limited)
    let bad = folder.appendingPathComponent("broken.wav")
    try Data("invalid".utf8).write(to: bad)
    await desk.load(bad, info: info, frequency: 0)
    precondition(desk.observation?.id == observation.id && desk.clip == clip && !desk.notice.isEmpty)
    let store = SignalJournalStore(folder: folder.appendingPathComponent("journal"))
    var record = SignalDiscovery(target: observation, measurements: m, filter: nil, suggestions: ["Station"])
    let media = SignalDiscoveryMedia(target: observation, measurements: m, clip: clip)
    let inspector = WaterfallInspection(entry: record, rows: media.rows)!
    precondition(inspector.isAudio && inspector.ages?.first == 0 && inspector.ages?.count == m.rows.count)
    precondition(inspector.waterfall.first == m.lower && abs(inspector.waterfall.last - m.upper) < 0.01)
    precondition(inspector.waterfall.last < 5000 && inspector.ages!.last! > 44)
    print("PASS: imported recording uses audio Hz, independent of station dial, and full-duration pooled row ages")
    try await store.save(record, media: media)
    let suggested = record.dxDraft(using: [broadcast])
    precondition(suggested.title == record.title && suggested.dx?.site == "South" && suggested.confirmedDX == nil)
    precondition(record.dxDraft(using: [broadcast, broadcast]).dx?.site == "")
    var automatic = record
    automatic.title = "Dial recording · Test"
    precondition(automatic.dxDraft(using: [broadcast]).title == "Station")
    record.notes = "Recheck this one"
    record.dx = DXReport(country: "Canada", site: "Test", quality: 4)
    precondition(record.confirmedDX == nil)
    record.status = .confirmed
    try await store.save(record, media: nil)
    let entries = try await store.list()
    let saved = entries.records[0]
    precondition(saved.status == .confirmed && saved.notes == record.notes && saved.suggestions == ["Station"])
    precondition(saved.measurements.rows.isEmpty && saved.resembles(observation, m))
    desk.reopen(saved, media: try await store.media(saved.id))
    precondition(desk.observation?.savedID == saved.id && desk.observation?.scheduleTime == time)
    precondition(desk.measurements.rows == m.rows && desk.clip == clip && desk.observation?.live == false)
    precondition(receiver.frequency == dial && receiver.mode == .shortwaveAM)
    let output = try await store.export(saved, into: folder)
    let exported = try Data(contentsOf: output.appendingPathComponent("Audio.wav"))
    let notes = try String(contentsOf: output.appendingPathComponent("Discovery.txt"), encoding: .utf8)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let json = try Data(contentsOf: output.appendingPathComponent("Discovery.json"))
    let copy = try decoder.decode(SignalDiscovery.self, from: json)
    precondition(copy.confirmedDX?.quality == 4 && notes.contains("Canada") && notes.contains("Readability 4/5"))
    precondition(exported == clip && notes.contains(record.notes) && copy.id == saved.id)
    try await checkFingerprints(folder, output: output, media: media, target: observation, wav: wav)
    try await store.remove(saved.id)
    let remaining = try await store.list()
    precondition(remaining.records.isEmpty)

    var snapshot = receiver.snapshot()
    snapshot.tunerOffset = receiver.mode.tunerOffset
    let bins = [Float](repeating: -50, count: 8192)
    desk.inspect(session, snapshot: snapshot, rows: [bins], frequency: Double(dial), frozen: true, capturedAt: time)
    let frozen = desk.observation!
    let crop = SignalDiscoveryMedia(target: frozen, measurements: desk.measurements, clip: nil)
    precondition(crop.rows.first?.count == 100 && frozen.scheduleTime == time && frozen.receiverName == receiver.device.name)
    var measurement = SignalMeasurements()
    measurement.centerOffset = 123
    precondition(frozen.matchingFrequency(measurement) == Double(dial) + 123)
    snapshot.mode = .amateurUSB
    desk.inspect(session, snapshot: snapshot, rows: [], frequency: Double(dial), frozen: false)
    precondition(desk.observation!.matchingFrequency(measurement) == Double(dial))
    if let file = ProcessInfo.processInfo.environment["SIGNAL_ID_SAMPLE"] {
        let sample = try SignalRecording.read(URL(fileURLWithPath: file))
        precondition(sample.measurements.seconds > 0 && !sample.measurements.rows.isEmpty)
        print("Decoded local reference audio", sample.measurements.seconds, "seconds, spacing", sample.measurements.toneSpacing ?? 0)
    }
    print("PASS: HFCC overnight matches, receiver suggestions, filter isolation, WAV import, malformed audio, journal round trip, frozen slice and SSB dial")
    if ProcessInfo.processInfo.environment["SIGNAL_ID_LIVE_LAYOUT"] == "1" {
        try await checkLiveLayout(session, folder: folder, preferences: preferences)
    }
    try await checkGuidedReview(session, folder: folder, preferences: preferences)
    try await checkSavedActivity(folder)
    try await checkSavedReception(folder)
    try await checkSavedWorkspace(folder)
}

// Exercise the actual split view without showing a window or opening hardware.
@MainActor private func checkLiveLayout(_ session: RadioSession, folder: URL, preferences: UserDefaults) async throws {
    _ = NSApplication.shared
    NSApp.setActivationPolicy(.prohibited)
    NSApp.finishLaunching()
    session.listen(6_050_000, mode: .shortwaveAM)
    let fleet = DiscoveryFleet(root: folder.appendingPathComponent("layout"), preferences: preferences)
    let hunt = fleet.hunt(for: session.listeningReceiver)
    await hunt.prepare(using: HuntIndex())
    hunt.hunting = true
    hunt.minimumSeconds = 0
    hunt.persistence = .off
    hunt.scheduleAlerts = false
    let host = NSHostingView(rootView: DiscoveryWorkspace(session: session, fleet: fleet))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }

    func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let result = view as? T { return result }
        for child in view.subviews {
            if let result = find(type, in: child) { return result }
        }
        return nil
    }
    var now = Date()
    for size in [NSSize(width: 900, height: 600), NSSize(width: 1050, height: 780), NSSize(width: 1350, height: 940)] {
        window.setContentSize(size)
        var baseline: [NSRect]?
        for count in [20, 2, 1, 0, 1, 0, 16] {
            var bins = [Float](repeating: -82, count: 8192)
            for i in 0..<count { bins[2048 + i * 151] = -32 }
            var detector = WaterfallDetector()
            let snapshot = RadioSnapshot(running: true, spectrum: bins, tunedFrequency: 6_050_000,
                                         mode: .shortwaveAM, tunerOffset: 128_000)
            now = now.addingTimeInterval(2)
            detector.receive(snapshot, rows: [bins], sensitivity: .normal, now: now)
            hunt.update(detector, session: session, now: now)
            precondition(hunt.signals.count == count)
            try await Task.sleep(for: .milliseconds(150))
            host.layoutSubtreeIfNeeded()
            guard let split = find(NSSplitView.self, in: host), split.arrangedSubviews.count == 2 else { fatalError("Missing Live panes") }
            let frames = split.arrangedSubviews.map { $0.convert($0.bounds, to: host) }
            if let baseline { precondition(frames == baseline, "Live panes moved at \(count) signals in \(size)") }
            else { baseline = frames }
        }
    }
    guard let table = find(NSTableView.self, in: host) else { fatalError("Missing Live list") }
    hunt.persistence = .thirty
    let selected = hunt.liveHistory.rows[2]
    table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
    try await Task.sleep(for: .milliseconds(100))
    for present in [false, true] {
        var detector = WaterfallDetector()
        var bins = [Float](repeating: -82, count: 8192)
        if present { bins[selected.signal.peak] = -32 }
        let snapshot = RadioSnapshot(running: true, spectrum: bins, tunedFrequency: 6_050_000,
                                     mode: .shortwaveAM, tunerOffset: 128_000)
        now = now.addingTimeInterval(8)
        detector.receive(snapshot, rows: [bins], sensitivity: .normal, now: now)
        hunt.update(detector, session: session, now: now)
        try await Task.sleep(for: .milliseconds(150))
        host.layoutSubtreeIfNeeded()
        precondition(table.selectedRow == 2 && hunt.liveHistory.rows[2].id == selected.id)
        precondition(hunt.liveHistory.rows[2].isLive == present)
    }
    print("PASS: Live panes stay fixed at three window sizes and a selected frequency survives loss and return")

    // Compare the rendered tab strip with itself, excluding the timestamp
    // and refresh indicator. No external screenshots or hardware are needed.
    typealias Section = DiscoveryInsightsView.Section
    let insights = NSHostingView(rootView: DiscoveryInsightsView(session: session, hunt: hunt, section: .constant(.compare)))
    window.contentView = insights
    var expected = [Section: Data]()
    for width in [900, 1050, 1350] {
        window.setContentSize(NSSize(width: width, height: 600))
        for section in Section.allCases {
            insights.rootView = DiscoveryInsightsView(session: session, hunt: hunt, section: .constant(section))
            try await Task.sleep(for: .milliseconds(150))
            for present in [true, false, true] {
                var detector = WaterfallDetector()
                var bins = [Float](repeating: -82, count: 8192)
                if present { bins[3584] = -32 }
                let snapshot = RadioSnapshot(running: true, spectrum: bins, tunedFrequency: 6_050_000, mode: .shortwaveAM)
                now = now.addingTimeInterval(2)
                detector.receive(snapshot, rows: [bins], sensitivity: .normal, now: now)
                hunt.update(detector, session: session, now: now)
                try await Task.sleep(for: .milliseconds(65))
                insights.layoutSubtreeIfNeeded()
                let strip = NSRect(x: 0, y: insights.isFlipped ? 0 : insights.bounds.height - 46, width: 505, height: 46)
                let bitmap = insights.bitmapImageRepForCachingDisplay(in: strip)!
                insights.cacheDisplay(in: strip, to: bitmap)
                let pixels = Data(bytes: bitmap.bitmapData!, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
                if let baseline = expected[section] { precondition(pixels == baseline, "Insights tabs shifted on \(section)") }
                else { expected[section] = pixels }
            }
        }
    }
    precondition(Set(expected.values).count == Section.allCases.count, "Each section must show a distinct selection")
    print("PASS: Insights tabs stay fixed during live changes at three window widths")

    // Live only, search and schedule updates share the same empty results view.
    // Reproduce the transition with a deterministic schedule and no live radio.
    hunt.pause()
    let day = ShortwaveSchedule.utc.startOfDay(for: .now)
    let station = ShortwaveBroadcast(id: 0, frequency: 6_050_000, startMinute: 0, endMinute: 1440,
        firstDay: day, lastDay: day.addingTimeInterval(86400), weekdays: "1234567", broadcaster: "Test",
        site: "Test", languages: [], target: "", zones: [], modulation: "D",
        transmitter: SpectrumLocation(latitude: 40, longitude: -80))
    let guide = ShortwaveSchedule(season: ShortwaveSchedule.season(at: day), downloaded: day, broadcasts: [station])
    for section in [ShortwaveIntelligenceView.Section.bets, .map] {
        let shortwave = NSHostingView(rootView: ShortwaveIntelligenceView(session: session, hunt: hunt,
            section: .constant(section)).frame(maxWidth: .infinity, maxHeight: .infinity))
        window.contentView = shortwave
        for size in [NSSize(width: 900, height: 400), NSSize(width: 1350, height: 740)] {
            window.setContentSize(size)
            var baseline: NSRect?
            for populated in [true, false, true] {
                await hunt.prepare(using: HuntIndex(schedule: populated ? guide : nil))
                try await Task.sleep(for: .milliseconds(150))
                shortwave.layoutSubtreeIfNeeded()
                guard let field = find(NSTextField.self, in: shortwave) else { fatalError("Missing Shortwave filters") }
                let frame = field.convert(field.bounds, to: shortwave)
                precondition((find(NSScrollView.self, in: shortwave) != nil) == populated, "Unexpected Shortwave results")
                if let baseline {
                    precondition(frame == baseline, "Shortwave filters moved on \(section) from \(baseline) to \(frame)")
                } else { baseline = frame }
            }
        }
    }
    print("PASS: Best bets and World map filters stay fixed when results disappear and return")
}
