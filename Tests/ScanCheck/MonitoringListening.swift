import Foundation

extension ScanChecks {
    @MainActor static func checkMonitoringListening() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("listen-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "ListenAlong-" + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set(ActivityHistoryPolicy.monitoringOnly.rawValue, forKey: ActivityHistoryPolicy.preferenceKey)
        let fleet = DiscoveryFleet(root: root, preferences: prefs, journal: SignalJournalStore(folder: root.appendingPathComponent("journal")))
        let main = RadioDevice(id: 0, name: "FM Desk", identity: "listen-main")
        let rtl = RadioDevice(id: 1, name: "RTL-SDR", identity: "listen-rtl")
        let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay", family: .sdrplay, identity: "listen-rsp")
        let desk = FakeRadio()
        desk.running = false
        desk.devices = [main, rtl, rsp]
        var audible = [FakeRadio](), silent = [FakeRadio]()
        let session = RadioSession(radio: desk, preferences: prefs, pinDatabaseURL: root.appendingPathComponent("pins.sqlite"),
            transmissionFolder: root.appendingPathComponent("clips"), independentRadioFactory: { listen in
                let engine = FakeRadio()
                engine.running = false
                engine.devices = desk.devices
                if listen { audible.append(engine) } else { silent.append(engine) }
                return engine
            }, discoveryFleet: fleet)
        session.updateReceiverSelection(desk.devices)
        let manager = session.activityMonitors
        let listening = session.monitorListening
        var plan = ActivityMonitorPlan()
        plan.name = "2 meter rotation"
        plan.receiverID = rtl.physicalIdentity
        plan.receiverName = rtl.discoveryLabel
        plan.enabled = true
        plan.listenAlong = true
        plan.channels = [PinnedStation(frequency: 146_520_000, mode: .amateurFM, name: "Simplex"),
                         PinnedStation(frequency: 146_760_000, mode: .amateurFM, name: "Repeater")]
        try manager.save(plan)
        var quiet = ActivityMonitorPlan()
        quiet.name = "Weather"
        quiet.receiverID = rsp.physicalIdentity
        quiet.receiverName = rsp.discoveryLabel
        quiet.enabled = true
        quiet.channels = [PinnedStation(frequency: 162_550_000, mode: .weather, name: "NOAA")]
        try manager.save(quiet)
        let stored = ActivityMonitorManager(session: session, preferences: prefs)
        precondition(stored.plans.first?.listenAlong == true && stored.plans.last?.listenAlong == nil)
        manager.start()
        try await SDRplayRecoveryChecks.wait { audible.first?.running == true && silent.first?.running == true }
        let engine = audible[0], other = silent[0]
        precondition(audible.count == 1 && silent.count == 1 && !desk.running)
        precondition(engine.startedDevice == rtl.id && engine.deskMonitoringAudio && engine.audioMuted && !engine.muted)
        precondition(!engine.recordingEnabled && engine.measuring && !other.deskMonitoringAudio && other.muted)
        precondition(listening.outputs.count == 1 && listening.outputs[quiet.owner] == nil)
        guard let route = listening.outputs[plan.owner], let lease = session.externalReservation(for: plan.owner) else {
            preconditionFailure("Missing Listen Along reservation")
        }
        session.monitorDeskRequest = lease.id
        precondition(session.takeMonitorDeskRequest(lease.id) == rtl && session.monitorDeskRequest == nil)
        session.receiverDeskOpened()
        precondition(!engine.audioMuted && !engine.muted && !other.deskMonitoringAudio)
        // A separate Desk and phone listener can keep hearing their own SDR.
        session.listen(94_900_000)
        let phoneOwner = UUID()
        _ = try session.acquirePhoneReceiver(main, owner: phoneOwner)
        precondition(session.phoneSharesDesk && (try? session.acquirePhoneReceiver(rtl, owner: UUID())) == nil)
        var selection = ReceiverDeskSelection()
        precondition(selection.select(rtl.id, in: session) && selection.device(in: session) == rtl)
        precondition(session.selectedDevice == main.id && desk.frequency == 94_900_000 && desk.running)
        session.volume = 0.75
        listening.adjust(plan.owner, id: route.id, volume: 0.5, muted: true)
        precondition(engine.audioVolume == 0.5 && engine.audioMuted && desk.audioVolume == 0.75 && !desk.audioMuted)
        listening.adjust(plan.owner, id: route.id, muted: false)
        try await SDRplayRecoveryChecks.wait { engine.epoch >= 2 }
        precondition(engine.running && !engine.audioMuted && !engine.muted && engine.starts == 1 && engine.audioVolume == 0.5)
        precondition(session.externalReservation(for: plan.owner)?.activity?.signal != nil && other.muted)
        session.receiverDeskClosed()
        precondition(engine.audioMuted && engine.running && desk.running && session.phoneSharesDesk)
        let epoch = engine.epoch
        try await SDRplayRecoveryChecks.wait { engine.epoch > epoch }
        precondition(engine.audioMuted && engine.starts == 1 && engine.stops == 0)
        session.receiverDeskOpened()
        precondition(!engine.audioMuted && engine.audioVolume == 0.5 && desk.audioVolume == 0.75)
        listening.adjust(plan.owner, id: route.id, muted: true)
        session.monitorDeskRequest = lease.id
        try manager.setEnabled(false, for: plan.id)
        try await SDRplayRecoveryChecks.wait { !manager.running.contains(plan.id) }
        precondition(engine.audioMuted && !engine.deskMonitoringAudio && !engine.running && listening.outputs.isEmpty)
        precondition(session.phoneReceiverIssue(rtl) == nil && desk.running && other.running)
        try manager.setEnabled(true, for: plan.id)
        try await SDRplayRecoveryChecks.wait { audible.count == 2 && audible[1].running }
        precondition(session.takeMonitorDeskRequest(lease.id) == nil && session.monitorDeskRequest == nil)
        listening.adjust(plan.owner, id: route.id, volume: 1, muted: false)
        precondition(audible[1].audioMuted && audible[1].audioVolume == 0.5)
        precondition(!other.deskMonitoringAudio && other.muted && desk.starts == 1 && desk.stops == 0)
        await manager.stop()
        precondition(listening.outputs.isEmpty && session.externalReceiverReservations.isEmpty && !audible[1].running)
        precondition(desk.running && session.phoneSharesDesk && session.transmissionInbox.clips.isEmpty)
        session.releasePhoneReceiver(owner: phoneOwner)
        session.receiverDeskClosed()
        print("PASS: Listen Along volume, mute, closed Desk, independent phone and Desk, monitor hops, stale controls and silent plans")
    }
}
