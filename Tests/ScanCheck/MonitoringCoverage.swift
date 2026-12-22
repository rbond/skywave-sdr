import Foundation

extension ScanChecks {
    @MainActor static func checkMonitoringCoverage() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("coverage-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "Coverage-" + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let fleet = DiscoveryFleet(root: root, preferences: prefs, journal: SignalJournalStore(folder: root.appendingPathComponent("journal")))
        let session = RadioSession(radio: FakeRadio(), preferences: prefs, pinDatabaseURL: root.appendingPathComponent("pins.sqlite"),
            transmissionFolder: root.appendingPathComponent("clips"), discoveryFleet: fleet)
        let device = RadioDevice(id: 0, name: "RTL-SDR", identity: "coverage")
        let station = PinnedStation(frequency: 144_390_000, mode: .amateurFM, name: "APRS")
        let store = session.activityMonitors.history
        var plan = ActivityMonitorPlan()
        plan.name = "Evening patrol"
        plan.isBandDiscovery = true
        plan.listenAlong = true
        plan.receiverID = device.physicalIdentity
        plan.ranges = [.init(lower: 144_000_000, upper: 146_000_000, step: 0, mode: .amateurFM),
                       .init(lower: 147_000_000, upper: 148_000_000, step: 0, mode: .amateurFM)]
        let recorder = BackgroundMonitorRecorder(store: store, session: session, plan: plan, device: device,
                                                 first: station, total: 3)
        let start = recorder.run.start
        func time(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
        recorder.begin(station, position: 1, range: SpectrumRange("144", "145"))
        recorder.interval(.init(start: start, end: time(150)), valid: true, at: time(150), noise: -90)
        let detection = DiscoveryReading(margin: 27, narrow: true, visible: true)
        for offset in 1...5 {
            recorder.bandCheck([station.frequency: detection, 144_450_000: detection], at: time(Double(offset)))
        }
        recorder.begin(station, position: 2, range: SpectrumRange("145", "146"))
        recorder.interval(.init(start: time(150), end: time(310)), valid: true, at: time(310), noise: -70)
        recorder.bandCheck([145_500_000: .init(margin: 12, narrow: true, visible: false)], at: time(310))
        recorder.interval(nil, valid: false, at: time(312))
        recorder.interval(nil, valid: false, at: time(316))
        recorder.interval(nil, valid: true, at: time(320))
        recorder.begin(station, position: 3, range: SpectrumRange("147", "148"))
        recorder.interval(.init(start: time(320), end: time(330)), valid: true, at: time(330), noise: .nan)
        recorder.bandCheck([147_060_000: detection], at: time(330))
        recorder.begin(station, position: 1, range: SpectrumRange("144", "145"))
        recorder.interval(.init(start: time(330), end: time(340)), valid: true, at: time(340))
        let oldID = recorder.run.id
        let first = UUID(), late = UUID()
        recorder.savedCapture(runID: oldID, journalID: first)
        precondition(recorder.run.trainingPreviewCount == 0)
        let secondSetup = DiscoverySetup(site: "Hill", antenna: "VHF Yagi")
        precondition(recorder.splitIfNeeded(setup: secondSetup, at: time(340)))
        recorder.savedCapture(runID: oldID, journalID: late, audio: true)
        recorder.savedCapture(runID: oldID, journalID: late, audio: true)

        let state = RadioSnapshot(inputRate: TrainingAudio.inputRate, tunedFrequency: station.frequency,
                                  mode: station.mode, tunerOffset: station.mode.tunerOffset)
        let signal = WaterfallSignal(source: state, binCount: 8192, first: start, last: time(5),
            startRow: 1, endRow: 14, bins: 4346..<4358, peak: 4352, level: -30, margin: 20, confirmed: true)
        let preview = TrainingAudio(signal)!
        func save(_ tap: TrainingTap, to library: TrainingStore, runID: UUID, frequency: Double) async throws -> TrainingSample {
            let target = SignalObservation(snapshot: state, rows: [], frequency: frequency,
                                           frozen: true, device: device.id, generation: nil)
            let measurements = SignalMeasurements()
            let entry = SignalDiscovery(target: target, measurements: measurements, filter: nil, suggestions: [])
            let media = SignalDiscoveryMedia(target: target, measurements: measurements, clip: nil)
            let sample = try await library.save(entry, media: media, tap: tap, run: runID,
                                                center: preview.center, rate: state.inputRate, reserveGB: 0)
            recorder.savedTrainingSample(sample)
            return sample
        }
        let library = fleet.journal.training
        let tap = TrainingTap(audioRate: 0, includeIQ: false, preview: preview)
        tap.append([UInt8](repeating: 127, count: Int(state.inputRate)), [])
        let published = try await save(tap, to: library, runID: oldID, frequency: signal.observedHz)
        let wav = try await library.media(published.id).audio
        precondition(published.audioBytes > 44 && wav?.count == published.audioBytes && published.previewFrequency == preview.frequency)
        precondition(recorder.run.journalIDs == nil && recorder.run.trainingCount == nil && recorder.run.listenAlong == true)
        let newID = recorder.run.id
        let dial = TrainingTap(audioRate: 48_000, includeIQ: false)
        dial.append([], [Float](repeating: 0.25, count: 9_600))
        let tuned = try await save(dial, to: library, runID: newID, frequency: Double(station.frequency))
        precondition(tuned.audioBytes > 44 && tuned.previewFrequency == nil)
        let short = TrainingTap(audioRate: 0, includeIQ: false, preview: preview)
        let silent = try await save(short, to: library, runID: newID, frequency: signal.observedHz)
        precondition(silent.audioBytes == 0 && silent.previewFrequency == nil)
        let full = TrainingStore(root: root.appendingPathComponent("full"), sampleLimit: 0)
        let rejected = TrainingTap(audioRate: 0, includeIQ: false, preview: preview)
        rejected.append([UInt8](repeating: 127, count: Int(state.inputRate)), [])
        let failed = try? await save(rejected, to: full, runID: newID, frequency: signal.observedHz)
        precondition(failed == nil && recorder.run.trainingCount == 2 && recorder.run.trainingPreviewCount == 0)
        precondition(recorder.run.journalIDs == nil && recorder.run.journalClipCount == nil)
        recorder.interval(.init(start: time(340), end: time(344)), valid: true, at: time(344), noise: -80)
        recorder.finish("Paused", at: time(344))
        precondition(recorder.run.coverage?.bands.first?.visits == 1)
        await store.drain()

        let reopened = BackgroundMonitorStore(root: root, preferences: prefs)
        await reopened.load()
        let run = reopened.completed.first { $0.id == oldID }!
        let detail = run.coverage!
        precondition(run.trainingPreviewCount == 1 && reopened.completed.first { $0.id == newID }?.trainingPreviewCount == 0)
        precondition(run.listenAlong == true && run.journalIDs == [first, late] && run.trainingCount == 1 && run.journalClipCount == 1)
        precondition(run.checks == 7 && run.covered == 330 && run.gaps == 1 && detail.gaps.count == 1)
        precondition(detail.gaps[0].start == time(310) && detail.gaps[0].end == time(320))
        precondition(detail.buckets.map(\.covered) == [300, 30])
        precondition(detail.buckets.map(\.noise) == [-80, -70] && detail.buckets.map(\.active) == [0, 0])
        precondition(detail.buckets[1].missing(through: run.through) == 10)
        precondition(detail.bands.map(\.visits) == [2, 1] && detail.bands.map(\.covered) == [320, 10])
        precondition(detail.bands.map(\.checks) == [6, 1] && detail.bands.map(\.detected) == [5, 1])
        let summary = DiscoverySummary([], morning: run.morning, monitors: [run])
        precondition(summary.traces == 2 && summary.clips == 1 && summary.inboxCounts.isEmpty)
        let report = summary.text
        for label in ["Five-minute intervals", "Band patrol", "Morning highlights", "Listen Along", "Unreliable reading",
                      "2 waterfall saves", "Training samples saved · 1", "-80.0 dBFS"] {
            precondition(report.contains(label), "Missing report field " + label)
        }
        print("PASS: five-minute weighted noise and gaps, multi-slice patrol visits, independent checks, late journal/training saves and profile boundaries")

        let source = DiscoverySource(key: run.receiverID, receiver: run.receiverName, setup: run.setup)
        let band = DiscoveryBand(source: source, mode: station.mode, lower: 144_000_000, upper: 146_000_000,
                                 settings: "", session: UUID())
        var prior = DiscoveryWindow(start: time(-3600), band: band, samples: 20)
        prior.band.source.setup = secondSetup
        func isNew(_ window: DiscoveryWindow) -> Bool {
            MonitorCoverage.highlights(for: run, windows: [window], history: []).contains { $0.contains("New on this setup") }
        }
        precondition(!isNew(prior))
        prior.band.source = source
        precondition(isNew(prior))
        prior.band.exclusions = [DiscoveryExclusion("144", "145")!]
        precondition(!isNew(prior))
        var channel = MonitorCoverage(start: start, ranges: [])
        channel.measure(DateInterval(start: time(299), end: time(302)), noise: -87, active: true)
        precondition(channel.buckets.map(\.active) == [1, 2])
        var legacy = run
        legacy.coverage = nil
        legacy.journalIDs = nil
        legacy.journalClipCount = nil
        legacy.trainingCount = nil
        legacy.trainingPreviewCount = nil
        legacy.listenAlong = nil
        let plist = try PropertyListEncoder().encode(legacy)
        let decoded = try PropertyListDecoder().decode(BackgroundMonitorRun.self, from: plist)
        precondition(decoded.coverage == nil && decoded.journalIDs == nil && decoded.checks == 7 && decoded.coverageLines.isEmpty)
        precondition(decoded.trainingPreviewCount == nil)
        print("PASS: highlights respect SDR profiles and exclusions, channel activity spans interval boundaries, legacy runs retain totals without invented detail")
    }
}
