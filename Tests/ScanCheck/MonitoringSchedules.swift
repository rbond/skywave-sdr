import Foundation

extension ScanChecks {
    @MainActor private static func checkMonitorOperations(_ session: RadioSession, device: RadioDevice,
                                                          noon: Date, calendar: Calendar) throws {
        // Use one clock anchor for the whole test. No wait or wall-clock change can advance a visit.
        let start = ContinuousClock.now
        func visit(_ plan: ActivityMonitorPlan, _ targets: [ActivityMonitorPlan.Target],
                   _ index: Int, at date: Date) -> MonitorOperation {
            let end = start + .seconds(targets[index].slice!.dwell)
            return .survey(plan, targets: targets, index: index, start: start, end: end,
                           date: date, calendar: calendar)
        }
        precondition(MonitorOperation.hold.transition == nil && MonitorOperation.hold.secondsLeft(at: start) == nil)
        precondition(MonitorOperation.channels.transition == .channel && MonitorOperation.channels.secondsLeft(at: start) == nil)

        var plan = ActivityMonitorPlan()
        plan.name = "Rotation"
        plan.receiverID = device.physicalIdentity
        plan.isBandDiscovery = true
        plan.ranges = [.init(lower: 144_100_000, upper: 144_700_000, step: 0, mode: .amateurFM)]
        let single = try plan.targets(in: session, device: device)
        precondition(single.count == 1 && visit(plan, single, 0, at: noon) == .hold)

        // A narrow band, then two slices of a wider band, then back to the first band.
        plan.ranges.append(.init(lower: 145_000_000, upper: 147_900_000, step: 0, mode: .amateurFM))
        let targets = try plan.targets(in: session, device: device)
        precondition(targets.count == 3)
        let change = visit(plan, targets, 0, at: noon)
        precondition(change.transition == .band && change.end == start + .seconds(8))
        precondition(visit(plan, targets, 1, at: noon).transition == .slice)
        precondition(visit(plan, targets, 2, at: noon) == change)
        precondition(change.secondsLeft(at: start) == 8)
        precondition(change.secondsLeft(at: start + .milliseconds(999)) == 8)
        precondition(change.secondsLeft(at: start + .seconds(1)) == 7)
        precondition(change.secondsLeft(at: start + .milliseconds(7_999)) == 1)
        precondition(change.secondsLeft(at: start + .seconds(8)) == 0)
        precondition(change.secondsLeft(at: start + .seconds(10)) == 0)

        let beforeNoon = noon.addingTimeInterval(-3.25)
        let closing = start + .milliseconds(3_250)
        var daily = plan
        daily.startMinute = 60
        daily.endMinute = 12 * 60
        let stop = visit(daily, targets, 1, at: beforeNoon)
        precondition(stop.transition == .windowEnd && stop.end == closing && stop.secondsLeft(at: start) == 4)
        var once = plan
        once.onceStart = noon.addingTimeInterval(-60)
        once.onceEnd = noon
        precondition(visit(once, targets, 2, at: beforeNoon) == stop)

        // At noon the wide band closes mid-slice. Skip its remaining slice and wrap to the narrow band.
        plan.ranges[1].patrol = PatrolBand(low: "145", high: "147.9", minutes: 1,
                                          scheduled: true, from: "11:00", until: "12:00")
        let timed = try plan.targets(in: session, device: device)
        let handoff = visit(plan, timed, 1, at: beforeNoon)
        precondition(handoff.transition == .band && handoff.end == closing)
        precondition(visit(plan, timed, 0, at: noon.addingTimeInterval(-8)) == .hold)
        precondition(visit(plan, timed, 0, at: noon.addingTimeInterval(-9)) == change)
        plan.ranges[0].patrol = PatrolBand(low: "144.1", high: "144.7", minutes: 1,
                                          scheduled: true, from: "11:00", until: "12:00")
        let allTimed = try plan.targets(in: session, device: device)
        precondition(visit(plan, allTimed, 1, at: beforeNoon) == stop)
        print("PASS: fixed and scanning channels, band rotation, slice wraparound, closed windows and countdown rounding")
    }

    @MainActor static func checkMonitoringSchedules() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let formatter = ISO8601DateFormatter()
        func utc(_ date: String) -> Date { formatter.date(from: date + "Z")! }
        let noon = utc("2026-03-07T12:00:00")
        func hour(_ value: Int) -> Date { noon.addingTimeInterval(Double(value - 12) * 3600) }
        let station = PinnedStation(frequency: 146_520_000, mode: .amateurFM, name: "Simplex")
        let device = RadioDevice(id: 0, name: "RTL-SDR", identity: "scheduler-test")
        var night = ActivityMonitorPlan()
        night.receiverID = device.physicalIdentity
        night.receiverName = device.discoveryLabel
        night.channels = [station]
        night.name = "Night"
        night.enabled = true
        night.startMinute = 22 * 60
        night.endMinute = 6 * 60
        var day = night
        day.id = UUID()
        day.name = "Day"
        day.startMinute = night.endMinute
        day.endMinute = night.startMinute!
        precondition(!night.overlaps(day, from: noon, calendar: calendar))
        var conflict = day
        conflict.startMinute = night.endMinute - 1
        precondition(night.overlaps(conflict, from: noon, calendar: calendar))
        conflict.receiverID = "second"
        precondition(!night.overlaps(conflict, from: noon, calendar: calendar))
        var once = night
        once.id = UUID()
        once.name = "Once"
        once.startMinute = nil
        once.onceStart = hour(20)
        once.onceEnd = hour(22)
        precondition(once.overlaps(day, from: noon, calendar: calendar) && !once.overlaps(night, from: noon, calendar: calendar))
        precondition(!once.overlaps(day, from: hour(22), calendar: calendar))
        once.onceEnd = hour(23)
        precondition(night.overlaps(once, from: noon, calendar: calendar))
        once.onceEnd = once.onceStart
        precondition((try? once.validateSchedule()) == nil)
        once.onceEnd = hour(21)
        var eastern = calendar
        eastern.timeZone = TimeZone(identifier: "America/New_York")!
        var shifted = night
        shifted.startMinute = 130
        shifted.endMinute = 195
        precondition(shifted.nextStart(after: utc("2026-03-08T06:59:00"), calendar: eastern) == utc("2026-03-08T07:00:00"))
        shifted.startMinute = 75
        shifted.endMinute = 90
        precondition(shifted.nextStart(after: utc("2026-11-01T05:50:00"), calendar: eastern) == utc("2026-11-01T06:15:00"))
        print("PASS: adjacent and overnight daily windows, dated conflicts, skipped and repeated local minutes")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("schedule-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "ScheduleCheck-" + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set(ActivityHistoryPolicy.monitoringOnly.rawValue, forKey: ActivityHistoryPolicy.preferenceKey)
        once.onceStart = Date().addingTimeInterval(-120)
        once.onceEnd = Date().addingTimeInterval(-60)
        prefs.set(try JSONEncoder().encode([once]), forKey: "ActivityMonitorPlans")
        let fleet = DiscoveryFleet(root: root, preferences: prefs, journal: SignalJournalStore(folder: root.appendingPathComponent("journal")))
        let desk = FakeRadio()
        desk.running = false
        desk.devices = [device]
        var engines = [FakeRadio]()
        let session = RadioSession(radio: desk, preferences: prefs, pinDatabaseURL: root.appendingPathComponent("pins.sqlite"),
            transmissionFolder: root.appendingPathComponent("clips"), independentRadioFactory: { _ in
                precondition(engines.allSatisfy { !$0.running })
                let engine = FakeRadio()
                engine.running = false
                engine.devices = desk.devices
                engine.signals = [station.frequency]
                engines.append(engine)
                return engine
            }, discoveryFleet: fleet)
        session.updateReceiverSelection([device])
        desk.tune(station.frequency, mode: station.mode)
        try checkMonitorOperations(session, device: device, noon: noon, calendar: calendar)
        let manager = session.activityMonitors
        manager.start()
        precondition(manager.plans.count == 1 && !manager.plans[0].enabled && engines.isEmpty)
        precondition((try? manager.setEnabled(true, for: once.id)) == nil)
        await manager.stop()
        let restored = ActivityMonitorManager(session: session, preferences: prefs)
        precondition(restored.plans.first?.enabled == false)
        manager.remove(once.id)
        try manager.save(night)
        try manager.save(day)
        conflict.receiverID = night.receiverID
        precondition((try? manager.save(conflict)) == nil && manager.plans.allSatisfy(\.enabled))
        precondition(manager.overlapOnDesk(device, from: noon, until: hour(37)) != nil)
        manager.remove(night.id)
        manager.remove(day.id)

        let hunt = fleet.hunt(for: device)
        hunt.overnight.until = false
        hunt.overnight.minutes = 1440
        hunt.overnight.keepAwake = true
        hunt.sensitivity = .high
        hunt.range = SpectrumRange("146.4", "146.8")
        let band = PatrolBand(low: "144.2", high: "144.6", minutes: 2, listen: "144.4", scheduled: true, from: "22:00", until: "06:00")
        hunt.options.patrolBands = [band]
        hunt.options.patrolShortwave = false
        let overnight = try DiscoveryPlanSource.overnight.makePlan(session: session, device: device, now: noon)
        let patrol = try DiscoveryPlanSource.patrol.makePlan(session: session, device: device, now: noon)
        for draft in [overnight, patrol] {
            precondition(!draft.enabled && !draft.notify && !draft.recordAudio && draft.keepAwake == true)
            precondition(draft.onceStart == noon && draft.onceEnd == hour(36) && draft.threshold == 8 && draft.isBandDiscovery)
        }
        precondition(manager.plans.isEmpty && !hunt.overnight.running && !desk.running && engines.isEmpty)
        let overnightTargets = try overnight.targets(in: session, device: device)
        precondition(overnightTargets.map(\.station.frequency) == [station.frequency])
        precondition(overnight.ranges.first?.lower == 146_400_000 && overnight.ranges.first?.upper == 146_800_000)
        let patrolTargets = try patrol.targets(in: session, device: device)
        precondition(patrolTargets.count == 1 && patrolTargets[0].station.frequency == 144_400_000)
        precondition(patrolTargets[0].slice?.dwell == 120 && patrolTargets[0].slice?.patrol == band)
        precondition(patrol.nextStart(after: noon, calendar: calendar) == hour(22))
        precondition(!patrol.overlaps(day, from: noon, calendar: calendar) && patrol.overlaps(night, from: noon, calendar: calendar))
        var wide = patrol
        wide.ranges[0].upper = 147_900_000
        precondition((try? wide.targets(in: session, device: device)) == nil)
        wide.ranges[0].patrol?.listen = nil
        let slices = try wide.targets(in: session, device: device)
        precondition(slices.count > 1 && abs(slices.reduce(0.0) { $0 + $1.slice!.dwell } - 120) < 0.001)
        precondition(hunt.options.patrolBands == [band])
        hunt.overnight.until = true
        hunt.overnight.endTime = noon.addingTimeInterval(-3600)
        let copied = try DiscoveryPlanSource.patrol.makePlan(session: session, device: device, now: noon.addingTimeInterval(37))
        precondition(copied.onceStart == noon && copied.onceEnd! > noon && !copied.enabled)
        precondition(Calendar.current.component(.second, from: copied.onceEnd!) == 0)
        precondition(hunt.overnight.endTime == noon.addingTimeInterval(-3600))
        print("PASS: Overnight and Patrol drafts, fixed dials, local band windows, shared dwell and unchanged Desk settings")

        let begin = Date()
        let end = begin.addingTimeInterval(3600)
        let timed = OvernightSession(start: begin, deadline: end, device: device.id, receiver: device.discoveryLabel,
                                     dial: station.frequency, mode: station.mode, keepAwake: false)
        precondition(hunt.overnight.begin(timed) && fleet.timedHunts.count == 1)
        once.onceStart = begin
        once.onceEnd = end
        precondition(manager.activationIssue(for: once)?.contains("Signal Discovery") == true)
        once.onceStart = end
        once.onceEnd = end.addingTimeInterval(60)
        precondition(manager.activationIssue(for: once) == nil)
        hunt.endOvernight(reason: "Ended manually")
        fleet.reports.waitForWrites()
        precondition(fleet.timedHunts.isEmpty)
        print("PASS: a Desk timer blocks only overlapping plans and releases its window on End")

        let now = Date()
        once.onceStart = now.addingTimeInterval(-1)
        once.onceEnd = now.addingTimeInterval(2)
        var second = once
        second.id = UUID()
        second.name = "Following"
        second.onceStart = once.onceEnd
        second.onceEnd = now.addingTimeInterval(4)
        try manager.save(once)
        try manager.save(second)
        precondition(manager.overlapOnDesk(device, from: now.addingTimeInterval(4), until: now.addingTimeInterval(6)) == nil)
        manager.start()
        precondition(manager.running == [once.id])
        var observedSecond = false
        for _ in 0..<90 {
            precondition(manager.running.count <= 1 && session.externalReceiverReservations.count <= 1)
            precondition(manager.operations.keys.allSatisfy { manager.running.contains($0) })
            if manager.running.contains(second.id) { observedSecond = true }
            if manager.running.isEmpty && manager.plans.allSatisfy({ !$0.enabled }) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        precondition(observedSecond && engines.count == 2 && engines.allSatisfy { $0.starts == 1 && $0.stops == 1 })
        precondition(manager.history.completed.filter { $0.completion == "Schedule ended" }.count == 2)
        precondition(manager.running.isEmpty && manager.operations.isEmpty && session.externalReceiverReservations.isEmpty)
        await manager.stop()
        let relaunched = ActivityMonitorManager(session: session, preferences: prefs)
        precondition(relaunched.plans.count == 2 && relaunched.plans.allSatisfy { !$0.enabled })
        print("PASS: same-SDR handoff, no simultaneous ownership, missed and completed one-time plans stay disabled on relaunch")
    }
}
