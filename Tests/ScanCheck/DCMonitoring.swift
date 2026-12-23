import Foundation

extension ScanChecks {
    @MainActor static func checkDCMonitoring() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dc-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "DCMonitoring-" + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let journal = SignalJournalStore(folder: root.appendingPathComponent("journal"))
        let fleet = DiscoveryFleet(root: root, preferences: prefs, journal: journal)
        let desk = FakeRadio(), automatic = FakeRadio(), listen = FakeRadio()
        let first = RadioDevice(id: 1, name: "RTL-SDR", identity: "automatic")
        let second = RadioDevice(id: 2, name: "RTL-SDR", identity: "fixed")
        let center: UInt32 = 462_637_500
        for radio in [desk, automatic, listen] {
            radio.running = false
            radio.devices = [first, second]
        }
        // Both receivers have the same hardware spur. One also sees a true
        // signal at the original center. Only the hardware spur moves.
        automatic.dcSpike = true
        automatic.signals = [center]
        listen.dcSpike = true
        let session = RadioSession(radio: desk, preferences: prefs,
            pinDatabaseURL: root.appendingPathComponent("pins.sqlite"),
            transmissionFolder: root.appendingPathComponent("inbox"),
            independentRadioFactory: { $0 ? listen : automatic }, discoveryFleet: fleet)
        session.updateReceiverSelection(desk.devices)
        var plan = ActivityMonitorPlan(name: "GMRS", receiverID: first.physicalIdentity,
                                       receiverName: first.discoveryLabel, enabled: true)
        plan.isBandDiscovery = true
        plan.ranges = [.init(lower: 462_540_000, upper: 462_735_000, step: 0, mode: .gmrsFM)]
        plan.captures = .init(strong: true, training: true)
        let legacy = try JSONDecoder().decode(ActivityMonitorPlan.self, from: JSONEncoder().encode(plan))
        precondition(legacy.filterDCSpikes == nil && legacy.detectsDCSpikes)
        let slice = try plan.targets(in: session, device: first)[0].slice!
        func shift(_ draft: ActivityMonitorPlan, _ target: BackgroundBandSlice, count: Int = 1) -> BackgroundBandSlice? {
            target.shiftedForDC(plan: draft, targets: count, session: session, device: first, antenna: .a)
        }
        let shifted = shift(plan, slice)!
        let alternate = shifted.station.frequency + shifted.station.mode.tunerOffset
        precondition(shifted.range == slice.range && !slice.range.hz.contains(Double(alternate)))
        precondition(shift(plan, slice, count: 2) == nil)
        var variant = plan
        variant.filterDCSpikes = false
        let decoded = try JSONDecoder().decode(ActivityMonitorPlan.self, from: JSONEncoder().encode(variant))
        precondition(!decoded.detectsDCSpikes && shift(decoded, slice) == nil)
        variant = plan
        variant.captures?.strongAudio = true
        precondition(shift(variant, slice) == nil)
        variant = plan
        variant.ranges[0].patrol = PatrolBand(low: "462.540", high: "462.735", listen: "462.575")
        let fixed = try variant.targets(in: session, device: first)[0].slice!
        precondition(shift(variant, fixed) == nil)
        variant = plan
        variant.ranges[0].lower = 461_000_000
        let wide = try variant.targets(in: session, device: first)[0].slice!
        precondition(shift(variant, wide) == nil)
        var pinned = plan
        pinned.id = UUID()
        pinned.receiverID = second.physicalIdentity
        pinned.receiverName = second.discoveryLabel
        pinned.name = "Listen"
        pinned.listenAlong = true
        precondition(shift(pinned, slice) == nil)

        let manager = session.activityMonitors
        try manager.save(plan)
        try manager.save(pinned)
        manager.start()
        for _ in 0..<150 {
            if manager.history.live[plan.id]?.trainingCount == 1 && manager.history.live[plan.id]?.journalIDs?.count == 1 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let preview = session.externalReservation(for: plan.owner)?.activity?.signal
        let original = session.externalReservation(for: pinned.owner)?.activity?.signal
        await manager.stop()
        fleet.notebook.waitForWrites()
        await manager.history.drain()
        let reopened = BackgroundMonitorStore(root: root, preferences: prefs)
        await reopened.load()
        let recovered = reopened.completed.first { $0.planID == plan.id }!
        let passive = reopened.completed.first { $0.planID == pinned.id }!
        precondition(automatic.epoch == 2 && automatic.starts == 1 && automatic.stops == 1)
        precondition(listen.epoch == 1 && listen.starts == 1 && listen.stops == 1 && desk.starts == 0)
        precondition(preview?.centerFrequency == alternate && original?.centerFrequency == center)
        precondition(recovered.dcShift?.original == center && recovered.dcShift?.shifted == alternate)
        precondition(recovered.dcShift?.followed == true && recovered.dcSpikeChecks == [center: 2])
        precondition(recovered.gaps == 0)
        precondition(recovered.signals.map(\.frequency) == [462_638_000] && recovered.trainingCount == 1)
        precondition(recovered.journalIDs?.count == 1 && recovered.coverage?.bands.first?.visits == 1)
        precondition(passive.dcShift == nil && passive.dcSpikeChecks == [center: passive.checks])
        precondition(passive.checks >= 5 && passive.signals.isEmpty && passive.trainingCount == nil && passive.journalIDs == nil)
        let records = try await journal.list()
        let training = try await journal.training.list()
        precondition(records.records.count == 1 && training.samples.count == 1)
        precondition(training.samples[0].runID == recovered.id && training.samples[0].centerHz == alternate)
        let report = DiscoverySummary([], morning: recovered.morning, monitors: [recovered, passive]).text
        precondition(report.contains("Suspected DC spike") && report.contains("Peak recurred"))
        precondition(manager.running.isEmpty && session.externalReceiverReservations.isEmpty)
        print("PASS: DC follows one safe shift, a real signal at the old center survives and Listen Along rejects only the spur")
    }
}
