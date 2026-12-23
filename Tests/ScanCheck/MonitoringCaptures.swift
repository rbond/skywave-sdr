import Foundation

extension ScanChecks {
    @MainActor static func checkMonitoringCaptures() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("capture-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let suite = "Captures-" + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let journal = SignalJournalStore(folder: folder.appendingPathComponent("journal"))
        let fleet = DiscoveryFleet(root: folder, preferences: preferences, journal: journal)
        let device = RadioDevice(id: 0, name: "RTL-SDR", identity: "capture-rtl")
        let station = PinnedStation(frequency: 146_520_000, mode: .amateurFM, name: "Simplex")
        let watch = HuntWatch(frequency: station.frequency, name: "Calling")
        preferences.set(device.discoveryKey, forKey: "DiscoveryOriginalReceiver")
        preferences.set(try JSONEncoder().encode([watch]), forKey: "SignalHuntWatches")
        precondition(fleet.monitoringWatches(for: device).first?.id == watch.id)
        precondition(fleet.monitoringWatches(for: .init(id: 1, name: "Other")).isEmpty && fleet.hunts.isEmpty)
        let session = RadioSession(radio: FakeRadio(), preferences: preferences,
            pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"),
            transmissionFolder: folder.appendingPathComponent("inbox"), discoveryFleet: fleet)
        let engine = FakeRadio()
        engine.setTransmissionCapture(true)
        engine.signals = [station.frequency]
        let epoch = engine.scanTune(station.frequency, mode: station.mode)
        checkWaterfallAges(engine.snapshot())
        var plan = ActivityMonitorPlan()
        plan.name = "2 m survey"
        plan.receiverID = device.physicalIdentity
        plan.isBandDiscovery = true
        let patrol = PatrolBand(low: "146.4", high: "146.8", listen: "146.520")
        plan.ranges = [.init(lower: 146_400_000, upper: 146_800_000, step: 0, mode: station.mode, patrol: patrol)]
        let slice = try BackgroundBandSlice.slices(for: plan, session: session, device: device)[0]
        let start = Date()
        let setup = DiscoverySetup(site: "Home", antenna: "Yagi")
        let run = BackgroundMonitorRun(planID: plan.id, name: plan.name, receiverID: device.discoveryKey,
            receiverName: device.discoveryLabel, setup: setup, isBandDiscovery: true, start: start, through: start,
            total: 1, frequency: station.frequency, mode: station.mode, ranges: plan.ranges, notify: false,
            recordAudio: false, threshold: 12)
        func observe(_ collector: MonitorCaptureCollector, _ seconds: Int, run: BackgroundMonitorRun,
                     rules: DiscoveryRules = .init()) {
            var detector = BackgroundBandDetector(slice: slice, threshold: 12)
            for tick in 0...(seconds * 5) {
                let time = start.addingTimeInterval(Double(tick) / 5)
                let sample = engine.snapshot()
                _ = detector.receive(sample, at: time, rules: rules, learned: [:])
                collector.band(sample, run: run, detector: detector, at: time)
                engine.transmissionCapture(epoch: epoch)?.append([Float](repeating: 0.4, count: 8))
            }
        }
        func collector() -> MonitorCaptureCollector {
            MonitorCaptureCollector(plan: plan, device: device, fleet: fleet, engine: engine)
        }
        let disabled = collector()
        observe(disabled, 7, run: run)
        await disabled.drain()
        var settings = MonitorCaptureSettings()
        precondition(!settings.enabled && !settings.audioEnabled && settings.retentionDays == 0)
        settings.training = true
        settings.watched = true
        settings.strong = true
        settings.watchedAudio = true
        settings.clipLimit = 1
        settings.limit = 1
        settings.retentionDays = 1
        plan.captures = settings
        let gated = collector()
        observe(gated, 4, run: run)
        gated.endVisit()
        var blocked = DiscoveryRules()
        blocked.exclusions = [DiscoveryExclusion("146.520", "")!]
        observe(gated, 7, run: run, rules: blocked)
        await gated.drain()
        let none = try await journal.list()
        let noTraining = try await journal.training.list()
        precondition(none.records.isEmpty && noTraining.samples.isEmpty)
        print("PASS: optional capture gates, exclusion rules, short activity and receiver-specific watchlists")

        let enabled = collector()
        observe(enabled, 8, run: run)
        enabled.endVisit()
        observe(enabled, 8, run: run)
        await enabled.drain()
        let first = try await journal.list()
        guard first.records.count == 1, var entry = first.records.first else {
            preconditionFailure(enabled.issue ?? "Expected one journal entry for the watched dial")
        }
        let media = try await journal.media(entry.id)
        precondition(entry.setup == setup && entry.monitorReceiverID == run.receiverID)
        precondition(entry.monitorRunID == run.id && entry.monitorPlanID == plan.id && entry.monitorPlanName == plan.name)
        precondition(entry.monitorFrequency == station.frequency && entry.monitorBand == true && entry.monitorMargin == 45)
        precondition(entry.monitorAudio == true && entry.monitorExpires != nil && (media.clip?.count ?? 0) > 44)
        precondition(media.rows.count >= 20 && media.rows.allSatisfy { !$0.isEmpty && $0.count <= 512 })
        let ages = entry.measurements.waterfallAges ?? []
        precondition(ages.count == media.rows.count && ages.first == 0)
        precondition(ages.indices.allSatisfy { abs(ages[$0] - Double($0) / 5) < 0.00001 })
        let trained = try await journal.training.list()
        precondition(trained.samples.count == 1 && trained.samples.first?.runID == run.id)
        precondition(trained.samples.first?.entry.measurements.waterfallAges == ages)
        precondition(trained.samples.first?.iqBytes == 0 && trained.samples.first?.audioBytes == 0)
        precondition(trained.samples.first?.entry.monitorExpires == nil && session.transmissionInbox.clips.isEmpty)
        print("PASS: a single Signal Journal waterfall with bounded dial audio, exact plan and profile, independent training opt-ins")

        var offDial = run
        offDial.id = UUID()
        engine.signals = [146_570_000, 146_630_000]
        settings.strongAudio = true
        settings.training = false
        plan.captures = settings
        let limited = collector()
        observe(limited, 8, run: offDial)
        await limited.drain()
        let saved = try await journal.list()
        let distant = saved.records.filter { $0.monitorRunID == offDial.id }
        precondition(distant.count == 1 && distant[0].monitorAudio == false)
        let trace = try await journal.media(distant[0].id)
        precondition(!trace.rows.isEmpty && trace.clip == nil)
        print("PASS: per-run waterfall limit, strong off-dial signals never record the tuned channel")

        engine.signals = [station.frequency]
        plan.isBandDiscovery = false
        plan.ranges = []
        plan.channels = [station]
        settings.strongAudio = false
        settings.watchedAudio = false
        settings.strong = false
        plan.captures = settings
        let channel = collector()
        var dial = BackgroundMonitorRun(planID: plan.id, name: plan.name, receiverID: device.discoveryKey,
            receiverName: device.discoveryLabel, setup: setup, isBandDiscovery: false, start: start, through: start,
            total: 1, frequency: station.frequency, mode: station.mode, ranges: [], notify: false,
            recordAudio: false, threshold: 12)
        let original = dial.id
        for tick in 0...50 {
            if tick == 20 { dial.id = UUID() }
            let sample = engine.snapshot()
            let date = start.addingTimeInterval(Double(tick) / 5)
            channel.channel(sample, run: dial, active: true, at: date)
            channel.channel(sample, run: dial, active: true, at: date) // duplicate frame
        }
        await channel.drain()
        let all = try await journal.list()
        precondition(all.records.filter { $0.monitorRunID == dial.id && $0.monitorBand == false }.count == 1)
        let switched = all.records.first { $0.monitorRunID == dial.id }!
        let switchedMedia = try await journal.media(switched.id)
        precondition(switchedMedia.rows.count == ages.count && switched.measurements.waterfallAges == ages)
        precondition(!all.records.contains { $0.monitorRunID == original })

        entry.notes = "Keep this example"
        try await journal.save(entry, media: nil)
        try await journal.pruneMonitorCaptures(at: start.addingTimeInterval(3 * 86400))
        let retained = try await journal.list()
        let library = try await journal.training.list()
        precondition(retained.records.map(\.id) == [entry.id] && retained.records[0].monitorExpires == nil)
        precondition(library.samples.count == 1 && library.samples[0].runID == run.id)
        print("PASS: channel profile split resets waterfall, independent expiration preserves edited entries and classifier samples")
    }

    private static func checkWaterfallAges(_ sample: RadioSnapshot) {
        var detector = WaterfallDetector()
        var rows = [[Float]]()
        func feed(_ seconds: Double, signal: Bool) {
            var bins = [Float](repeating: -85, count: 256)
            if signal { bins[112] = -40 }
            rows.insert(bins, at: 0)
            detector.receive(sample, rows: rows, sensitivity: .normal, now: Date(timeIntervalSinceReferenceDate: seconds))
        }
        feed(0, signal: false)
        feed(0.125, signal: false)
        feed(0.5, signal: true)
        feed(0.75, signal: true)
        for n in 7...9 { feed(Double(n) / 8, signal: false) }
        // Include available pre-roll, exclude the three rows after the fade.
        let capture = detector.history.first!.saved!
        precondition(capture.seconds == 0.25 && capture.rows.count == 4)
        precondition(capture.waterfallAges == [0, 0.25, 0.625, 0.75])
        detector.interrupt()
        rows.removeAll()
        for n in 0...70 { feed(10 + Double(n) / 8, signal: true) }
        let cropped = detector.measurement(for: detector.active.first!)
        precondition(cropped.rows.count == 64 && cropped.waterfallAges == (0..<64).map { Double($0) / 8 })
        feed(10 + 70.0 / 8, signal: true)
        precondition(detector.measurement(for: detector.active.first!).waterfallAges == nil)
        print("PASS: saved waterfall row times follow irregular arrivals, partial pre-roll, fading, resets and the 64-row cap")
    }
}
