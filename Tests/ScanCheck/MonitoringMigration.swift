import Foundation

extension ScanChecks {
    @MainActor static func checkMonitoringMigration() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("migration-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "Migration-" + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let radio = FakeRadio()
        radio.running = false
        let first = RadioDevice(id: 0, name: "RTL-SDR", identity: "old-patrol")
        let second = RadioDevice(id: 1, name: "RTL-SDR", identity: "former-desk")
        radio.devices = [first, second]
        let journal = SignalJournalStore(folder: root.appendingPathComponent("journal"))
        let fleet = DiscoveryFleet(root: root, preferences: prefs, journal: journal)
        let legacy = PatrolBand(low: "144.1", high: "144.9", minutes: 5, listen: "144.39",
                                scheduled: true, from: "21:00", until: "06:00")
        var options = DiscoveryPreferences()
        options.patrolBands = [legacy]
        options.patrolShortwave = false
        let original = try JSONEncoder().encode(options)
        prefs.set(original, forKey: DiscoveryPreferences.storageKey(for: first))
        options.patrolBands = PatrolBand.shortwave
        options.patrolShortwave = true
        prefs.set(try JSONEncoder().encode(options), forKey: DiscoveryPreferences.storageKey(for: second))
        let session = RadioSession(radio: radio, preferences: prefs, pinDatabaseURL: root.appendingPathComponent("pins.sqlite"),
            transmissionFolder: root.appendingPathComponent("clips"),
            independentRadioFactory: { _ in preconditionFailure("Migration claimed a radio") }, discoveryFleet: fleet)
        let manager = session.activityMonitors
        manager.start()
        session.updateReceiverSelection(radio.devices)
        try await SDRplayRecoveryChecks.wait { manager.plans.count == 2 || manager.patrolMigrationIssue != nil }
        precondition(manager.patrolMigrationIssue == nil, manager.patrolMigrationIssue ?? "")
        precondition(manager.plans.allSatisfy { !$0.enabled && !$0.recordAudio && $0.captures == nil && $0.listenAlong != true })
        let saved = manager.plans.first { $0.receiverID == first.physicalIdentity }!
        precondition(saved.ranges.first?.patrol == legacy && saved.onceEnd == nil)
        precondition(manager.plans.contains { $0.receiverID == second.physicalIdentity && $0.ranges.count == 5 && $0.shortwaveHunting == true })
        precondition(fleet.hunts.isEmpty && !radio.running && prefs.data(forKey: DiscoveryPreferences.storageKey(for: first)) == original)
        manager.remove(saved.id)
        await manager.stop()
        let reopened = ActivityMonitorManager(session: session, preferences: prefs)
        reopened.migratePatrols(radio.devices, session: session, preferences: prefs)
        precondition(reopened.plans.count == 1 && reopened.plans[0].receiverID == second.physicalIdentity)
        for preset in DiscoveryPlanSource.allCases {
            let draft = try preset.makePlan(session: session, device: first)
            precondition(!draft.enabled && draft.captures == nil && draft.listenAlong != true && !draft.recordAudio)
            if preset == .patrol { precondition(draft.ranges.first?.patrol == legacy) }
        }
        precondition(!radio.running && session.externalReceiverReservations.isEmpty)
        print("PASS: one-time paused migration, reconnected receivers, original presets preserved and no automatic capture or playback")

        let setup = DiscoverySetup(site: "Home", antenna: "VHF")
        let mode = ReceiverMode.amateurFM
        let frequency: UInt32 = 146_520_000
        let time = Date()
        var snapshot = radio.snapshot()
        snapshot.mode = mode
        snapshot.tunedFrequency = frequency
        let target = SignalObservation(snapshot: snapshot, rows: [], frequency: Double(frequency), frozen: true,
            device: first.id, generation: nil, capturedAt: time, receiverName: first.discoveryLabel, antenna: setup.antenna)
        let measurements = SignalMeasurements()
        var entry = SignalDiscovery(target: target, measurements: measurements, filter: nil, suggestions: [])
        entry.monitorRunID = UUID()
        entry.monitorPlanID = UUID()
        entry.monitorReceiverID = first.discoveryKey
        entry.monitorBand = true
        entry.monitorFrequency = frequency
        entry.setup = setup
        let id = entry.monitorRunID!
        let channel = ActivityHistoryChannel(frequency: frequency, mode: mode, source: .backgroundBand,
            receiverID: ActivityHistoryChannel.profiledReceiverID(first.discoveryKey, setup: setup), receiverName: first.name)
        let hour = MonitorJournalSelection(channel: channel, intervals: [.init(start: time, duration: 3600)])
        precondition(hour.includes(entry))
        precondition(!MonitorJournalSelection(channel: channel, intervals: [.init(start: time.addingTimeInterval(-3600), duration: 3600)]).includes(entry))
        precondition(!MonitorJournalSelection(run: UUID(), frequency: frequency).includes(entry))
        precondition(!MonitorJournalSelection(run: id, frequency: frequency, mode: .amateurAM).includes(entry))
        var other = entry
        other.monitorReceiverID = second.discoveryKey
        precondition(!hour.includes(other))
        other = entry
        other.setup = DiscoverySetup(site: "Home", antenna: "Yagi")
        precondition(!hour.includes(other))
        other = entry
        other.monitorBand = false
        precondition(!hour.includes(other))
        try await journal.save(entry, media: SignalDiscoveryMedia(target: target, measurements: measurements, clip: nil))
        await manager.journalIndex.refresh()
        precondition(manager.journalIndex.groups[id]?.count == 1)
        try await journal.remove(entry.id)
        await manager.journalIndex.refresh()
        precondition(manager.journalIndex.groups[id] == nil)
        print("PASS: Journal links isolate monitor, SDR, antenna, mode and hour and update after deletion")
    }
}
