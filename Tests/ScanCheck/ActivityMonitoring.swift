import Combine
import Foundation

extension ScanChecks {
    @MainActor static func checkActivityMonitors() async throws {
        try await checkMonitoringMigration()
        try await checkMonitoringCaptures()
        try await checkMonitoringCoverage()
        try await checkMonitoringListening()
        try await checkMonitoringSchedules()
        try await checkMonitoringMorning()
        try await checkBandSurvey()
        try await checkDCMonitoring()
        let direct = PinnedStation(frequency: 146_520_000, mode: .amateurFM, name: "Simplex")
        let quiet = PinnedStation(frequency: 146_760_000, mode: .amateurFM, name: "Test repeater")
        var plan = ActivityMonitorPlan()
        precondition(!plan.enabled && !plan.recordAudio && !plan.notify && plan.scheduled(at: .now))
        let legacy = try JSONEncoder().encode(plan)
        precondition(!String(decoding: legacy, as: UTF8.self).contains("bandDiscovery"))
        let decoded = try JSONDecoder().decode(ActivityMonitorPlan.self, from: legacy)
        precondition(!decoded.isBandDiscovery && decoded.id == plan.id)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let midnight = calendar.startOfDay(for: .now)
        func time(_ hour: Int) -> Date { midnight.addingTimeInterval(TimeInterval(hour * 3600)) }
        plan.startMinute = 22 * 60
        plan.endMinute = 6 * 60
        precondition(!plan.scheduled(at: time(21), calendar: calendar) && plan.scheduled(at: time(22), calendar: calendar)
                     && plan.scheduled(at: time(0), calendar: calendar) && !plan.scheduled(at: time(6), calendar: calendar))
        plan.startMinute = 3 * 60
        precondition(!plan.scheduled(at: time(2), calendar: calendar) && plan.scheduled(at: time(3), calendar: calendar)
                     && !plan.scheduled(at: time(6), calendar: calendar))
        plan.startMinute = nil
        plan.channels = [direct]
        plan.ranges = [.init(lower: direct.frequency, upper: 146_560_000, step: 12_500, mode: .amateurFM)]
        let channels = try plan.stations
        precondition(channels.map(\.frequency) == [146_520_000, 146_532_500, 146_545_000, 146_557_500])
        plan.ranges[0].step = 0
        precondition((try? plan.stations) == nil)
        plan.ranges = [.init(lower: 1_000, upper: UInt32.max, step: 1, mode: .amateurFM)]
        precondition((try? plan.stations) == nil)
        plan.ranges = []
        var gate = ActivityMonitorAlertGate()
        precondition(gate.admit(direct.id, at: midnight))
        precondition(!gate.admit(quiet.id, at: midnight.addingTimeInterval(59)))
        precondition(gate.admit(quiet.id, at: midnight.addingTimeInterval(60)))
        precondition(!gate.admit(direct.id, at: midnight.addingTimeInterval(899)))
        precondition(gate.admit(direct.id, at: midnight.addingTimeInterval(900)))
        print("PASS: day and overnight schedules, range safety, mode-aware deduplication and notification limits")

        let deskDevice = RadioDevice(id: 0, name: "Desk QA", identity: "monitor-desk")
        let first = RadioDevice(id: 1, name: "Monitor QA", identity: "monitor-1")
        let second = RadioDevice(id: 2, name: "Monitor QA", identity: "monitor-2")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("monitor-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let suite = "MonitorCheck-" + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set(ActivityHistoryPolicy.monitoringOnly.rawValue, forKey: ActivityHistoryPolicy.preferenceKey)
        let fleet = DiscoveryFleet(root: folder.appendingPathComponent("discovery"), preferences: prefs,
            journal: SignalJournalStore(folder: folder.appendingPathComponent("journal")))
        let fourth = RadioDevice(id: 3, name: "Spare QA", identity: "monitor-spare")
        let desk = FakeRadio(), spare = FakeRadio()
        desk.running = false
        spare.running = false
        desk.devices = [deskDevice, first, second, fourth]
        spare.devices = desk.devices
        var created = [FakeRadio]()
        let session = RadioSession(radio: desk, preferences: prefs, pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"),
            transmissionFolder: folder.appendingPathComponent("clips"), backgroundRadio: spare, independentRadioFactory: { _ in
                let engine = FakeRadio()
                engine.running = false
                engine.devices = desk.devices
                engine.signals = [direct.frequency]
                created.append(engine)
                return engine
            }, discoveryFleet: fleet)
        session.updateReceiverSelection(desk.devices)
        // A stopped SDRplay retains its input even when Desk now shows a different radio.
        let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay input test", family: .sdrplay, identity: "monitor-rsp")
        let parked = DeskReceiverSession(device: rsp, radio: spare, volume: 0, muted: true, antenna: .highZ)
        parked.requestedPlayback = false
        session.deskReceiverSessions[rsp.physicalIdentity] = parked
        var vhf = plan
        vhf.name = "VHF input"
        vhf.receiverID = rsp.physicalIdentity
        vhf.channels = [direct]
        vhf.ranges = []
        precondition(session.selectedAntenna == .a)
        precondition((try? vhf.validate(in: session, device: rsp)) == nil)
        parked.antenna = .b
        let list = try vhf.validate(in: session, device: rsp)
        precondition(list.count == 1)
        session.deskReceiverSessions[rsp.physicalIdentity] = nil
        print("PASS: scheduled SDRplay reception validates the assigned receiver’s own input")
        session.listen(94_900_000)
        let owner = UUID()
        _ = try session.acquirePhoneReceiver(deskDevice, owner: owner)
        let manager = session.activityMonitors
        plan.receiverID = deskDevice.physicalIdentity
        plan.name = "Desk assignment"
        plan.enabled = true
        try manager.save(plan)
        manager.start()
        precondition(created.isEmpty && manager.running.isEmpty && desk.running && desk.frequency == 94_900_000)
        manager.remove(plan.id)
        plan.name = "Simplex"
        plan.receiverID = first.physicalIdentity
        plan.receiverName = first.discoveryLabel
        var other = plan
        other.id = UUID()
        other.name = "Scanning"
        other.receiverID = second.physicalIdentity
        other.receiverName = second.discoveryLabel
        other.channels = [quiet]
        other.ranges = [.init(lower: 144_000_000, upper: 188_000_000, step: 50_000, mode: .amateurFM)]
        // Observe every publication so even a brief return to Starting during a hop fails the check.
        let scanOwner = other.owner
        let scanStations = try other.stations
        var scanStates = [ExternalReceiverActivity.State]()
        var frames = [UInt32: Set<Int>]()
        let statusObservation = session.externalReceiverTelemetry.$activities.compactMap { $0[scanOwner] }.removeDuplicates().sink { activity in
            if scanStates.last != activity.state { scanStates.append(activity.state) }
            precondition(activity.sharesSignal)
            if activity.state == .starting { return }
            guard let station = scanStations.first(where: { [$0.frequency] == activity.frequencies }),
                  let preview = activity.signal else {
                preconditionFailure("A frequency hop lost the monitor's spectrum")
            }
            precondition(activity.detail == "Monitoring · " + station.mode.rawValue)
            precondition(preview.centerFrequency == station.frequency + 128_000 && preview.bins.count == 256)
            precondition(preview.sampleRate == station.mode.radioRate && activity.sampleRate == preview.sampleRate)
            frames[station.frequency, default: []].insert(preview.frame)
        }
        try manager.save(plan)
        try manager.save(other)
        try await SDRplayRecoveryChecks.wait { created.count == 2 && created[0].running && created[1].running }
        let active = created[0], scanning = created[1]
        precondition(active.startedDevice == first.id && scanning.startedDevice == second.id && active.muted &&
                     scanning.muted && !active.deskMonitoringAudio && !active.recordingEnabled && !scanning.recordingEnabled)
        precondition(manager.running == [plan.id, other.id] && session.externalReceiverReservations.count == 2)
        precondition(session.phoneReceiverIssue(first) != nil && !session.selectDeskReceiver(second.id))
        precondition(desk.frequency == 94_900_000 && desk.stops == 0 && session.phoneOwns(deskDevice))
        session.selectReceiver(first.id)
        precondition(session.selectedDevice == deskDevice.id && !session.scanning)
        precondition(session.receiverForPinScan([direct], requestedID: second.id) == nil)
        precondition(session.receiverForPinScan([direct], requestedID: nil) == fourth)
        session.scanPins([quiet], priority: [], threshold: 12)
        try await SDRplayRecoveryChecks.wait { spare.running && spare.epoch > 0 }
        precondition(spare.startedDevice == fourth.id && desk.running && desk.frequency == 94_900_000)
        session.cancelScan()
        try await SDRplayRecoveryChecks.wait { !session.scanning }
        precondition(!spare.running && active.running && scanning.running && manager.running.count == 2)
        print("PASS: an automatic pin scan uses the remaining free SDR and stops independently")
        let restored = ActivityMonitorManager(session: session, preferences: prefs)
        precondition(restored.plans.count == 2 && restored.plans[1].ranges == other.ranges && restored.plans[0].enabled)
        try await SDRplayRecoveryChecks.wait {
            (frames[144_000_000]?.count ?? 0) > 1 && (frames[144_050_000]?.count ?? 0) > 1
        }
        statusObservation.cancel()
        precondition(scanStates == [.starting, .listening] && scanning.starts == 1 && scanning.stops == 0)
        precondition(manager.operations == [plan.id: .hold, other.id: .channels])
        precondition(restored.operations.isEmpty, "An inactive manager restored a live operation")
        let held = session.externalReservation(for: plan.owner)?.activity
        precondition(held?.state == .receiving && held?.signal?.centerFrequency == direct.frequency + 128_000)
        print("PASS: one startup, steady Listening across retunes, Receiving on a held signal and fresh spectra at the true RF centers")
        await session.channelActivity.drain()
        let entries = try await session.channelActivity.entries()
        precondition(entries.contains { $0.channel.source == .background && $0.channel.frequency == direct.frequency &&
            $0.channel.deviceKey == first.discoveryKey && $0.lastActive != nil })
        precondition(entries.contains { $0.channel.source == .background && $0.channel.frequency == quiet.frequency &&
            $0.channel.deviceKey == second.discoveryKey && $0.lastActive == nil })
        precondition(session.transmissionInbox.clips.isEmpty && active.epoch == 1)
        let hunt = fleet.hunt(for: first)
        let profile = DiscoverySetup(site: "Hill", antenna: "VHF")
        hunt.options.saved.append(profile)
        hunt.use(profile)
        try await Task.sleep(for: .milliseconds(450))
        await session.channelActivity.drain()
        let changed = try await session.channelActivity.entries()
        precondition(changed.contains { $0.channel.setup == profile && $0.channel.deviceKey == first.discoveryKey })
        precondition(active.epoch == 1 && active.stops == 0 && desk.stops == 0)
        precondition(manager.operations == [plan.id: .hold, other.id: .channels])
        print("PASS: multiple independent monitors, persisted assignments, Desk and phone ownership, active and quiet history, profile switch")

        prefs.set(ActivityHistoryPolicy.off.rawValue, forKey: ActivityHistoryPolicy.preferenceKey)
        try await SDRplayRecoveryChecks.wait { manager.running.isEmpty }
        precondition(!scanning.running && !active.running && session.externalReceiverReservations.isEmpty)
        precondition(manager.operations.isEmpty)
        precondition(session.externalReceiverTelemetry.activities.isEmpty)
        await manager.stop()
        let previous = manager.history.completed
        precondition(previous.contains { $0.planID == plan.id && $0.setup == profile && $0.covered > 0 })
        precondition(previous.contains { $0.planID == plan.id && $0.setup != profile && $0.signals.first?.frequency == direct.frequency
            && $0.signals.first?.count == 1 && $0.checks == 1 && $0.completion == "Profile changed" })
        precondition(previous.contains { $0.planID == other.id && $0.checks > 1 && $0.signals.isEmpty })
        precondition(manager.history.live.isEmpty)
        let reopened = BackgroundMonitorStore(root: fleet.root, preferences: prefs)
        await reopened.load()
        precondition(Set(reopened.completed.map(\.id)) == Set(previous.map(\.id)) && reopened.issue == nil)
        print("PASS: quiet and active visits, profile boundary and persisted monitoring sessions")
        manager.remove(other.id)
        prefs.set(ActivityHistoryPolicy.automatic.rawValue, forKey: ActivityHistoryPolicy.preferenceKey)
        plan.recordAudio = true
        try manager.save(plan)
        desk.devices = [deskDevice, second]
        manager.start()
        precondition(manager.running.isEmpty && created.count == 2)
        let reconnected = RadioDevice(id: 4, name: first.name, identity: first.physicalIdentity)
        desk.devices.append(reconnected)
        try await SDRplayRecoveryChecks.wait { created.count == 3 && created[2].recordingEnabled && created[2].epoch > 0 }
        let recording = created[2]
        precondition(recording.startedDevice == reconnected.id)
        try await SDRplayRecoveryChecks.wait { manager.status[plan.id]?.hasPrefix("Recording") == true }
        let before = manager.history.live[plan.id]!.id
        recording.transmissionCapture(epoch: recording.epoch)?.append([Float](repeating: 0.25, count: 40))
        let changedProfile = DiscoverySetup(site: "Home", antenna: "Yagi")
        hunt.options.saved.append(changedProfile)
        hunt.use(changedProfile)
        try await SDRplayRecoveryChecks.wait {
            manager.history.live[plan.id]?.setup == changedProfile && manager.status[plan.id]?.hasPrefix("Recording") == true
        }
        let after = manager.history.live[plan.id]!.id
        precondition(after != before)
        recording.transmissionCapture(epoch: recording.epoch)?.append([Float](repeating: 0.5, count: 40))
        precondition(manager.pauseMonitor(named: plan.owner))
        await manager.stop()
        await session.transmissionInbox.drain()
        precondition(!recording.running && !recording.recordingEnabled && !manager.plans[0].enabled)
        let clips = session.transmissionInbox.clips
        precondition(clips.count == 2 && clips.allSatisfy { $0.frequency == direct.frequency && $0.duration == 1 })
        precondition(Set(clips.compactMap(\.monitorRunID)) == Set([before, after]))
        precondition(manager.history.completed.contains { $0.id == before && $0.completion == "Profile changed" })
        precondition(manager.history.completed.contains { $0.id == after && $0.setup == changedProfile })
        let filter = TransmissionInboxFilter(runID: before, frequency: direct.frequency, mode: direct.mode)
        precondition(clips.filter(filter.includes).count == 1)
        precondition(clips.filter(TransmissionInboxFilter(runID: before, mode: .amateurAM).includes).isEmpty)
        var old = clips[0]
        old.monitorRunID = nil
        let legacyClip = try JSONDecoder().decode(TransmissionClip.self, from: JSONEncoder().encode(old))
        precondition(legacyClip.monitorRunID == nil && !filter.includes(legacyClip))
        print("PASS: same-channel recordings split by antenna session, exact Inbox matching and untagged legacy clips")
        precondition(desk.running && desk.starts == 1 && desk.stops == 0 && desk.frequency == 94_900_000)
        session.releasePhoneReceiver(owner: owner)
        print("PASS: history Off pauses hardware, reconnect follows physical identity, opt-in recording finishes on pause")

        // Stopping Simplex should leave it saved and free the very same RTL-SDR for another plan.
        var repeater = ActivityMonitorPlan()
        repeater.name = "Repeater"
        repeater.receiverID = reconnected.physicalIdentity
        repeater.receiverName = reconnected.discoveryLabel
        repeater.channels = [quiet]
        try manager.save(repeater)
        precondition(manager.plans.count == 2 && manager.plans.allSatisfy { !$0.enabled } && manager.running.isEmpty)

        // Restore an enabled plan before a Desk has populated the receiver inventory.
        try manager.setEnabled(true, for: plan.id)
        let boot = FakeRadio(), receiver = FakeRadio()
        boot.devices = [reconnected]
        boot.running = false
        receiver.running = false
        let relaunched = RadioSession(radio: boot, preferences: prefs, pinDatabaseURL: folder.appendingPathComponent("restart.sqlite"),
            transmissionFolder: folder.appendingPathComponent("clips"), independentRadioFactory: { monitor in
                if monitor {
                    let free = FakeRadio()
                    free.devices = boot.devices
                    free.running = false
                    return free
                }
                return receiver
            }, discoveryFleet: fleet)
        relaunched.activityMonitors.start()
        try await SDRplayRecoveryChecks.wait { receiver.running }
        precondition(relaunched.selectedDevice == reconnected.id && relaunched.listeningBusy)
        relaunched.listen(94_900_000)
        precondition(!boot.running && receiver.frequency == direct.frequency)
        let monitors = relaunched.activityMonitors
        precondition(monitors.plans.count == 2 && monitors.plans.allSatisfy { $0.receiverID == reconnected.physicalIdentity })
        precondition(monitors.plans.contains { $0.id == plan.id && $0.enabled && $0.recordAudio })
        precondition(monitors.plans.contains { $0.id == repeater.id && !$0.enabled && $0.channels.first?.id == quiet.id })
        repeater.threshold = 17
        try monitors.save(repeater)
        var duplicate = repeater
        duplicate.id = UUID()
        duplicate.name = plan.name.uppercased()
        precondition((try? monitors.save(duplicate)) == nil, "An inactive plan reused an existing name")
        precondition((try? monitors.setEnabled(true, for: repeater.id)) == nil, "Two continuous plans claimed one SDR")
        precondition(monitors.plans.count == 2 && monitors.running == [plan.id] && receiver.starts == 1 && receiver.stops == 0)
        precondition(relaunched.externalReceiverReservations.map(\.name) == [plan.owner] && receiver.frequency == direct.frequency)

        // Switch immediately, while the previous worker may still be releasing its reservation.
        try monitors.setEnabled(false, for: plan.id)
        try monitors.setEnabled(true, for: repeater.id)
        try await SDRplayRecoveryChecks.wait { receiver.running && receiver.frequency == quiet.frequency }
        precondition(monitors.running == [repeater.id] && receiver.starts == 2 && receiver.stops == 1 && !receiver.recordingEnabled)
        precondition(relaunched.externalReceiverReservations.map(\.name) == [repeater.owner])
        try monitors.setEnabled(false, for: repeater.id)
        try monitors.setEnabled(true, for: plan.id)
        try await SDRplayRecoveryChecks.wait { receiver.running && receiver.frequency == direct.frequency }
        precondition(monitors.running == [plan.id] && receiver.starts == 3 && receiver.stops == 2 && receiver.recordingEnabled)
        precondition(relaunched.externalReceiverReservations.map(\.name) == [plan.owner])
        print("PASS: saved plans share one RTL-SDR across launch and switching, with exclusive monitoring and distinct settings")
        boot.devices.append(fourth)
        precondition(relaunched.selectDeskReceiver(fourth.id) && !relaunched.listeningBusy)
        relaunched.listen(94_900_000)
        precondition(relaunched.radio.snapshot().running && receiver.frequency == direct.frequency)
        await relaunched.activityMonitors.stop()
        precondition(!receiver.running && relaunched.radio.snapshot().running)
        relaunched.receiverDeskClosed()
        print("PASS: startup on a nonzero SDR index protects monitoring and leaves a second Desk receiver available")
        try monitors.setEnabled(false, for: plan.id)
        var band = ActivityMonitorPlan()
        band.name = "Two meters"
        band.receiverID = reconnected.physicalIdentity
        band.receiverName = reconnected.discoveryLabel
        band.isBandDiscovery = true
        band.ranges = [.init(lower: 144_000_000, upper: 148_000_000, step: 0, mode: .amateurFM)]
        band.recordAudio = true
        precondition((try? monitors.save(band)) == nil)
        band.recordAudio = false
        let firstSignal: UInt32 = 144_400_000
        let another: UInt32 = 144_500_000
        receiver.signals = [firstSignal, another, direct.frequency]
        band.enabled = true
        try monitors.save(band)
        let launches = receiver.starts
        monitors.start()
        try await SDRplayRecoveryChecks.wait { monitors.history.live[band.id]?.signals.count == 2 }
        guard let live = monitors.history.live[band.id] else { preconditionFailure("No band survey") }
        guard let firstVisit = monitors.operations[band.id], let firstEnd = firstVisit.end else {
            preconditionFailure("No slice deadline for the first tuning")
        }
        precondition(firstVisit.transition == .slice)
        precondition(live.total == 3 && live.position == 1 && live.visited == [1] && live.setup == changedProfile)
        precondition(Set(live.signals.map(\.frequency)) == [firstSignal, another])
        precondition(!receiver.recordingEnabled && receiver.muted && receiver.starts == launches + 1)
        precondition(relaunched.phoneReceiverIssue(reconnected) != nil)
        let remote = DigitalReceptionService(session: relaunched)
        let key = IPhoneReceiverRouter.key(reconnected)
        let phoneChoice = remote.remoteReceivers().first { $0.id == key }
        precondition(phoneChoice?.available == false && phoneChoice?.detail.contains("Background Monitoring") == true)
        let firstPreview = relaunched.externalReservation(for: band.owner)?.activity
        precondition(firstPreview?.state == .receiving && firstPreview?.signal?.centerFrequency == receiver.frequency + 128_000)
        relaunched.receiverDeskClosed()
        precondition(monitors.operations[band.id] == firstVisit)
        for _ in 0..<125 {
            if monitors.history.live[band.id]?.signals.count == 3 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        precondition(monitors.history.live[band.id]?.visited == [1, 2])
        guard let secondVisit = monitors.operations[band.id], let secondEnd = secondVisit.end else {
            preconditionFailure("No slice deadline for the second tuning")
        }
        precondition(secondVisit.transition == .slice && secondEnd > firstEnd)
        precondition(receiver.starts == launches + 1 && receiver.running)
        try monitors.setEnabled(false, for: band.id)
        await monitors.stop()
        let saved = monitors.history.completed.first { $0.id == live.id }!
        precondition(saved.isBandDiscovery && saved.signals.count == 3 && saved.completion == "Paused")
        precondition(saved.covered > 8 && saved.checks >= 8 && saved.visited.count == 2)
        precondition(!receiver.running && monitors.operations.isEmpty && relaunched.externalReceiverReservations.isEmpty)
        precondition(remote.remoteReceivers().first { $0.id == key }?.available == true)
        let notebook = fleet.notebook
        notebook.waitForWrites()
        let fromDisk = DiscoveryNotebook(root: fleet.root, preferences: prefs)
        let entriesAfter = try await fromDisk.calendarEntries()
        let windows = fromDisk.windows.filter { $0.band.session == live.id }
        precondition(windows.reduce(0) { $0 + $1.samples } == saved.checks)
        precondition(entriesAfter.count == 3 && entriesAfter.allSatisfy { $0.channel.source == .backgroundBand && $0.channel.setup == changedProfile })
        let silent = try await fromDisk.calendarEntries(frequency: 144_700_000)
        precondition(silent.count == 1 && silent[0].lastActive == nil)
        let tuned = try await relaunched.channelActivity.entries()
        precondition(!tuned.contains { $0.channel.frequency == live.frequency || $0.channel.frequency == firstSignal })
        let restoredBand = ActivityMonitorManager(session: relaunched, preferences: prefs)
        await restoredBand.history.load()
        precondition(restoredBand.plans.contains { $0.id == band.id && $0.isBandDiscovery && !$0.enabled })
        precondition(restoredBand.history.completed.contains { $0.id == saved.id && $0.checks == saved.checks })
        print("PASS: 2 m survey holds one SDR across slices, finds multiple signals, shares persisted Discovery and Calendar checks, excludes synthetic listening time")

        // Simulate a crash after checkpoint, and a retention change.
        var partial = live
        partial.id = UUID()
        restoredBand.history.publish(partial, checkpoint: true)
        var expired = saved
        expired.id = UUID()
        expired.through = Date.now.addingTimeInterval(-100 * 86400)
        restoredBand.history.publish(expired, checkpoint: true)
        var failed = BackgroundMonitorRun(planID: UUID(), name: saved.name, receiverID: saved.receiverID,
            receiverName: saved.receiverName, setup: profile, isBandDiscovery: true,
            start: saved.start, through: saved.start, completion: "Receiver offline", total: saved.total,
            frequency: saved.frequency, mode: saved.mode, ranges: saved.ranges, notify: false,
            recordAudio: false, threshold: 12, gaps: 1)
        restoredBand.history.publish(failed, checkpoint: true)
        failed.id = UUID()
        restoredBand.history.publish(failed, checkpoint: true)
        await restoredBand.history.drain()
        let recovered = BackgroundMonitorStore(root: fleet.root, preferences: prefs)
        await recovered.load()
        precondition(recovered.completed.contains { $0.id == partial.id && $0.completion?.contains("Interrupted") == true })
        precondition(!recovered.completed.contains { $0.id == expired.id })
        let retries = recovered.completed.filter { $0.completion == "Receiver offline" }
        precondition(retries.count == 1 && retries[0].gaps == 2)
        print("PASS: incomplete checkpoints recover as interrupted, repeated failures merge, expired sessions age out")
        print("PASS: Skywave Remote Digital Modes reports the monitored SDR busy and releases it after Pause")
    }
}
