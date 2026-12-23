import Combine
import SwiftUI
@testable import SkywaveSDR

@MainActor func checkActivityMonitoring(_ session: RadioSession) async throws {
    let manager = session.activityMonitors
    guard let device = session.availableReceivers.first(where: { $0.id != session.selectedDevice }),
          manager.plans.isEmpty else { throw RadioError.message("Expected an isolated spare SDR") }
    var plan = ActivityMonitorPlan()
    plan.name = "Evening repeaters"
    plan.receiverID = device.physicalIdentity
    plan.receiverName = device.discoveryLabel
    plan.startMinute = 18 * 60
    plan.endMinute = 2 * 60
    plan.ranges = [.init(lower: 146_610_000, upper: 146_970_000, step: 15_000, mode: .amateurFM)]
    plan.channels = [.init(frequency: 146_520_000, mode: .amateurFM, name: "2 m simplex"),
                     .init(frequency: 147_060_000, mode: .amateurFM, name: "Local repeater")]
    precondition(!plan.enabled && !plan.recordAudio && !plan.notify)
    try manager.save(plan)
    defer { manager.remove(plan.id) }
    var alternate = ActivityMonitorPlan()
    alternate.name = "Weather channels"
    alternate.receiverID = device.physicalIdentity
    alternate.receiverName = device.discoveryLabel
    alternate.channels = [.init(frequency: 162_550_000, mode: .weather, name: "Weather Radio")]
    try manager.save(alternate)
    defer { manager.remove(alternate.id) }
    try await render(BackgroundMonitoringWorkspace(session: session), "activity-monitor",
                     width: 900, height: 620, compare: true, rootWindow: true)
    guard manager.plans.count == 2, let saved = manager.plans.first, saved.id == plan.id,
          saved.startMinute == plan.startMinute, saved.endMinute == plan.endMinute,
          manager.plans.allSatisfy({ !$0.enabled && !$0.recordAudio && !$0.notify && $0.receiverID == device.physicalIdentity }),
          manager.running.isEmpty, manager.activationIssue(for: saved) == nil,
          try saved.stations.count == 27 else { throw RadioError.message("Showing a paused monitoring plan changed it") }
    try manager.setEnabled(true, for: alternate.id)
    guard manager.activationIssue(for: saved)?.contains(alternate.name) == true else {
        throw RadioError.message("The plan blocking activation was not identified")
    }
    try await render(BackgroundMonitoringWorkspace(session: session), "activity-monitor-conflict",
                     width: 900, height: 620, rootWindow: true)
    try manager.setEnabled(false, for: alternate.id)
    var band = ActivityMonitorPlan()
    band.isBandDiscovery = true
    band.name = "2 meters"
    band.receiverID = device.physicalIdentity
    band.receiverName = device.discoveryLabel
    band.ranges = [.init(lower: 144_000_000, upper: 148_000_000, step: 0, mode: .amateurFM)]
    try manager.save(band)
    defer { manager.remove(band.id) }
    manager.request = .init(planID: band.id)
    try await render(BackgroundMonitoringWorkspace(session: session), "monitor-band",
                     width: 900, height: 620, compare: true, rootWindow: true)
    precondition(manager.request == nil && manager.unsavedPlan == nil)
    try await checkImportedPatrol(session)
    try await checkLiveMonitoring(device)
    try await checkLiveMonitoringIndicators()
    print("PASS  Monitoring shows two saved plans on the same SDR and names the enabled plan before switching")
}

/// Run both Live cards through ordinary plan validation, reservations and
/// measurement workers. No SDR, microphone or pre-existing library is needed.
@MainActor func checkLiveMonitoringIndicators() async throws {
    let folder = Fixtures.output.appendingPathComponent("live-indicators-\(UUID())")
    defer { try? FileManager.default.removeItem(at: folder) }
    let suite = "LiveIndicators-" + UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let fleet = DiscoveryFleet(root: folder, preferences: prefs,
                               journal: SignalJournalStore(folder: folder.appendingPathComponent("journal")))
    let rtl = RadioDevice(id: 1, name: "RTL-SDR", identity: "live-indicators-rtl")
    let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay RSP2pro",
                          family: .sdrplay, identity: "live-indicators-rsp")
    let devices = [rtl, rsp]
    let desk = ToolRadio(devices)
    let serial = APRSSerialInput(discover: { [] }, connect: { _, _, _ in
        throw RadioError.message("Unexpected serial request in Live monitoring")
    })
    let inbox = APRSMessageInbox(historyURL: nil, preferences: prefs, preferenceKey: "live-indicators.usb")
    var engines = [ToolRadio]()
    let session = RadioSession(radio: desk, preferences: prefs,
        pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"),
        transmissionFolder: folder.appendingPathComponent("clips"),
        independentRadioFactory: { audible in
            precondition(!audible)
            let engine = ToolRadio(devices)
            engine.monitorSignals = [462_550_000, 462_600_000, 462_675_000, 462_725_000,
                                     3_820_000, 3_860_000, 3_925_000, 3_965_000, 3_985_000]
            engines.append(engine)
            return engine
        }, kenwoodRemoteAPRS: KenwoodRemoteAPRS(serial: serial, inbox: inbox, preferences: prefs),
        discoveryFleet: fleet)
    session.updateReceiverSelection(devices)
    fleet.hunt(for: rtl).use(.init(site: "Home", antenna: "UHF vertical"))
    fleet.hunt(for: rsp).use(.init(site: "Home", antenna: "80 m dipole"))
    var gmrs = ActivityMonitorPlan(name: "GMRS Overnight", receiverID: rtl.physicalIdentity,
                                   receiverName: rtl.discoveryLabel, enabled: true)
    gmrs.isBandDiscovery = true
    gmrs.ranges = [.init(lower: 462_540_000, upper: 462_735_000, step: 0, mode: .gmrsFM)]
    gmrs.captures = .init(watched: true, training: true)
    var hf = ActivityMonitorPlan(name: "Overnight HF Classification Patrol", receiverID: rsp.physicalIdentity,
                                 receiverName: rsp.discoveryLabel, enabled: true)
    hf.isBandDiscovery = true
    hf.ranges = [.init(lower: 3_800_000, upper: 4_000_000, step: 0, mode: .amateurLSB,
                       patrol: .init(low: "3.8", high: "4.0", minutes: 4, listen: "3.925"))]
    for var band in PatrolBand.shortwave.prefix(4) {
        guard let range = band.range else { throw RadioError.message("Invalid shortwave fixture range") }
        band.minutes = 4
        hf.ranges.append(.init(lower: range.lower, upper: range.upper, step: 0, mode: .shortwaveAM, patrol: band))
    }
    hf.captures = .init(watched: true, training: true, trainingPreview: true)
    let manager = session.activityMonitors
    try manager.save(gmrs)
    try manager.save(hf)
    manager.start()
    do {
        try await renderLiveIndicators(session, gmrs: gmrs, hf: hf)
    } catch {
        await manager.stop()
        fleet.notebook.waitForWrites()
        throw error
    }
    await manager.stop()
    fleet.notebook.waitForWrites()
    guard engines.count == 2, Set(engines.compactMap(\.deviceID)) == Set(devices.map(\.id)),
          engines.allSatisfy({ $0.starts == 1 && $0.stops == 1 }), desk.starts == 0,
          manager.running.isEmpty, manager.operations.isEmpty, session.externalReceiverReservations.isEmpty else {
        throw RadioError.message("Switching Live layouts changed the simulated reservations")
    }
    print("PASS  Fixed GMRS and five-band HF patrol share Live with separate capture and training preview counts")
}

@MainActor private func renderLiveIndicators(_ session: RadioSession, gmrs: ActivityMonitorPlan,
                                            hf: ActivityMonitorPlan) async throws {
    let manager = session.activityMonitors
    let history = manager.history
    let plans = [gmrs, hf]
    for _ in 0..<100 {
        if plans.allSatisfy({ (history.live[$0.id]?.signals.count ?? 0) >= 3 }) { break }
        try await Task.sleep(for: .milliseconds(50))
    }
    guard manager.running == Set(plans.map(\.id)), history.live[gmrs.id]?.total == 1,
          history.live[hf.id]?.total == 5, history.live[hf.id]?.mode == .amateurLSB,
          manager.operations[gmrs.id] == .hold, manager.operations[hf.id]?.transition == .band,
          let remaining = manager.operations[hf.id]?.secondsLeft(at: .now), (1...240).contains(remaining),
          plans.allSatisfy({ session.externalReceiverTelemetry.activities[$0.owner]?.signal != nil }) else {
        throw RadioError.message("Expected a fixed GMRS slice and a rotating HF patrol with live spectrum")
    }
    var captures = [UUID: [UUID]]()
    for plan in plans {
        guard let run = history.live[plan.id], run.signals.count >= 3 else {
            throw RadioError.message("Missing simulated detections for " + plan.name)
        }
        for hit in run.signals.sorted(by: { $0.frequency < $1.frequency }).prefix(plan.id == gmrs.id ? 2 : 3) {
            let station = PinnedStation(frequency: hit.frequency, mode: hit.mode, name: plan.name)
            let entries = try await journalFixtures(session.discoveryFleet.journal, run: run, station: station, count: 1)
            captures[plan.id, default: []] += entries.map(\.id)
        }
    }
    await manager.journalIndex.refresh()
    for run in history.live.values {
        guard manager.journalIndex.groups[run.id]?.count == captures[run.planID]?.count else {
            throw RadioError.message("Journal entries did not match the live plan")
        }
    }

    // Supply an earlier part of each session without waiting for classifier
    // cooldowns. Reapply it to live updates only, never to a saved checkpoint.
    func populateCounts() {
        for plan in plans {
            let fixed = plan.id == gmrs.id
            let samples = fixed ? 4 : 12
            guard var run = history.live[plan.id], run.trainingCount != samples else { continue }
            run.checks += fixed ? 385 : 937
            run.signals.sort { $0.frequency < $1.frequency }
            run.journalIDs = captures[plan.id]
            run.trainingCount = samples
            run.trainingPreviewCount = fixed ? 0 : 7
            if fixed {
                run.dcSpikeChecks = [run.frequency + run.mode.tunerOffset: 16]
                precondition(run.dcSpikeSummary?.contains(SignalReference.hz(462_637_500)) == true)
            }
            history.publish(run, checkpoint: false)
        }
    }
    populateCounts()
    let observation = history.$live.receive(on: DispatchQueue.main).sink { _ in populateCounts() }
    defer { observation.cancel() }
    try await render(BackgroundMonitoringWorkspace(session: session, tab: .live), "monitor-live-indicators",
                     width: 900, height: 1220, compare: true, rootWindow: true)
    try await render(BackgroundMonitoringWorkspace(session: session, tab: .live), "monitor-live-compact",
                     width: 900, height: 620, compare: true, rootWindow: true)
    guard manager.operations[gmrs.id] == .hold,
          let after = manager.operations[hf.id]?.secondsLeft(at: .now), after > 0, after < remaining else {
        throw RadioError.message("The HF countdown did not advance independently of the fixed GMRS hold")
    }
}

@MainActor private func checkImportedPatrol(_ session: RadioSession) async throws {
    guard let device = session.listeningReceiver else { throw RadioError.message("Missing simulated Desk receiver") }
    let manager = session.activityMonitors
    let hunt = session.discoveryFleet.hunt(for: device)
    let timer = hunt.overnight
    let options = hunt.options
    let until = timer.until
    let saved = manager.plans.map(\.id)
    defer {
        manager.unsavedPlan = nil
        timer.until = until
        hunt.options = options
    }
    timer.until = false
    let bands = [PatrolBand(low: "7.20", high: "7.60", minutes: 8, listen: "7.490", scheduled: true),
                 PatrolBand(low: "5.90", high: "6.20", minutes: 12)]
    hunt.options.patrolShortwave = true
    hunt.options.patrolBands = bands
    let start = Calendar.current.dateInterval(of: .minute, for: .now)!.start.addingTimeInterval(600)
    let draft = try DiscoveryPlanSource.patrol.makePlan(session: session, device: device, now: start)
    manager.request = .init(draft: draft)
    try await render(BackgroundMonitoringWorkspace(session: session), "monitor-once",
                     width: 900, height: 620, compare: true, rootWindow: true)
    try await render(MonitorCaptureEditor(plan: draft) { _ in }, "monitor-captures",
                     width: 515, height: 565, compare: true)
    guard let review = manager.unsavedPlan, review.id == draft.id, !review.enabled,
          review.onceStart == start, review.onceEnd == start.addingTimeInterval(Double(timer.minutes) * 60),
          review.ranges.compactMap(\.patrol) == bands, review.shortwaveHunting == true,
          review.keepAwake == timer.keepAwake, manager.request == nil, manager.plans.map(\.id) == saved,
          manager.running.isEmpty, !timer.running, !timer.holdingAwake else {
        throw RadioError.message("Reviewing the one-time patrol changed its settings or started monitoring")
    }
}

@MainActor private func checkLiveMonitoring(_ device: RadioDevice) async throws {
    let folder = Fixtures.output.appendingPathComponent("fixture-\(UUID())")
    defer { try? FileManager.default.removeItem(at: folder) }
    let suite = "LiveMonitor-" + UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let fleet = DiscoveryFleet(root: folder, preferences: prefs,
                               journal: SignalJournalStore(folder: folder.appendingPathComponent("journal")))
    let desk = ToolRadio([device]), engine = ToolRadio([device])
    engine.monitorSignals = [144_220_000, 144_390_000, 145_100_000, 146_520_000, 146_760_000, 147_060_000]
    let session = RadioSession(radio: desk, preferences: prefs,
        pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"),
        transmissionFolder: folder.appendingPathComponent("clips"),
        independentRadioFactory: { _ in engine }, discoveryFleet: fleet)
    session.updateReceiverSelection([device])
    let manager = session.activityMonitors
    fleet.hunt(for: device).use(.init(site: "Home", antenna: "2 m Yagi"))
    var band = ActivityMonitorPlan()
    band.isBandDiscovery = true
    band.name = "2 meters"
    band.receiverID = device.physicalIdentity
    band.receiverName = device.discoveryLabel
    band.ranges = [.init(lower: 144_000_000, upper: 148_000_000, step: 0, mode: .amateurFM)]
    band.enabled = true
    band.listenAlong = true
    session.receiverDeskOpened()
    try manager.save(band)
    manager.start()
    for _ in 0..<60 {
        if manager.history.live[band.id]?.signals.count == 3 { break }
        try await Task.sleep(for: .milliseconds(50))
    }
    guard manager.history.live[band.id]?.signals.count == 3 else {
        throw RadioError.message("Simulated Band Discovery never became live")
    }
    precondition(session.monitorListening.outputs[band.owner]?.planID == band.id && session.monitorListening.deskOpen)
    try await render(BackgroundMonitoringWorkspace(session: session, tab: .live), "monitor-live",
                     width: 900, height: 620, compare: true, rootWindow: true)
    session.receiverDeskClosed()
    precondition(!session.monitorListening.deskOpen && engine.running && manager.running.contains(band.id))
    for _ in 0..<250 {
        if let live = manager.history.live[band.id], live.cycles > 0 { break }
        try await Task.sleep(for: .milliseconds(100))
    }
    guard let run = manager.history.live[band.id], run.visited == [1, 2, 3], run.cycles == 1,
          run.signals.count == 6, engine.starts == 1 else {
        throw RadioError.message("The monitored receiver did not finish all 2 m slices")
    }
    print("PASS  Full 144–148 MHz pass with six simultaneous or successive detections and one SDR start")
    try manager.setEnabled(false, for: band.id)
    await manager.stop()
    precondition(session.monitorListening.outputs.isEmpty && manager.history.completed.first?.listenAlong == true)
    precondition(manager.history.completed.count == 1 && manager.history.live.isEmpty)
    try await render(BackgroundMonitoringWorkspace(session: session, tab: .history), "monitor-history",
                     width: 900, height: 620, compare: true, rootWindow: true)
    try await render(DiscoveryWorkspace(session: session, fleet: fleet, mode: .monitoring), "discovery-monitoring",
                     width: 900, height: 600, compare: true, rootWindow: true)
    try await render(DiscoveryWorkspace(session: session, fleet: fleet), "discovery-receiver-compact",
                     width: 900, height: 600, rootWindow: true)
    try await checkMonitoringReports(session, band: manager.history.completed[0])
    precondition(engine.starts == 1 && engine.stops == 1 && !desk.running)
    fleet.notebook.waitForWrites()
}

@MainActor private func checkMonitoringReports(_ session: RadioSession, band: BackgroundMonitorRun) async throws {
    let manager = session.activityMonitors
    let fleet = session.discoveryFleet
    let inbox = session.transmissionInbox
    // Use the same interval on three receivers so even a pass across local noon
    // belongs to a single report. Only one of the two clips belongs to the run.
    let station = PinnedStation(frequency: 146_760_000, mode: .amateurFM, name: "Local repeater")
    var channels = BackgroundMonitorRun(planID: UUID(), name: "Evening repeaters", receiverID: "tools-rsp",
        receiverName: "SDRplay RSP2pro", setup: .init(site: "Home", antenna: "VHF vertical"),
        isBandDiscovery: false, start: band.start, through: band.through, completion: "Schedule ended",
        covered: 15, checks: 6, total: 2, visited: [1, 2], cycles: 3, frequency: station.frequency,
        mode: station.mode, ranges: [], notify: false, recordAudio: true, threshold: 12, gaps: 1,
        signals: [.init(frequency: station.frequency, mode: station.mode, first: band.start,
                        last: band.through, peak: 27, count: 3, name: station.name)])
    var coverage = MonitorCoverage(start: channels.start, ranges: channels.ranges)
    coverage.measure(DateInterval(start: channels.start, duration: 9), noise: -85, active: true)
    coverage.measure(DateInterval(start: channels.through.addingTimeInterval(-6), duration: 6), noise: -82, active: false)
    coverage.interrupt(from: channels.start.addingTimeInterval(9), until: channels.through.addingTimeInterval(-6),
                       reason: "No fresh samples")
    coverage.highlights = MonitorCoverage.highlights(for: channels, windows: [], history: [band])
    channels.coverage = coverage
    let entries = try await journalFixtures(fleet.journal, run: channels, station: station)
    channels.journalIDs = entries.map(\.id)
    manager.history.publish(channels, checkpoint: true)
    await manager.history.drain()
    let audio = TransmissionAudio(samples: Array(repeating: 0, count: 48_000), sampleRate: 12_000)
    inbox.save(audio, station: station, at: band.start, monitorRunID: channels.id)
    inbox.save(audio, station: station, at: band.start)
    await inbox.drain()
    var desk = OvernightSession(start: band.start, deadline: band.through, device: 2, receiver: "RTL-SDR #2",
        dial: 162_550_000, mode: .weather, keepAwake: false)
    desk.through = band.through
    desk.setup = .init(site: "Home", antenna: "Discone")
    desk.completion = "Timer finished"
    desk.buckets = [OvernightBucket(start: band.start, covered: 16)]
    desk.signals[desk.dial] = OvernightSignal(frequency: desk.dial, duration: 14, appearances: 1, peak: 19)
    try OvernightArchive(folder: fleet.root.appendingPathComponent("Overnight")).save(desk)
    let archive = try await fleet.reports.history()
    let report = DiscoverySummary(archive, morning: band.morning, monitors: manager.history.completed, inbox: inbox.clips)
    guard report.sessions == 3, report.receivers == 3, report.clips == 1, inbox.clips.count == 2, report.traces == entries.count,
          report.inboxCounts == [channels.id: 1] else {
        throw RadioError.message("The mixed morning report lost a session or linked unrelated audio")
    }
    manager.request = .init(tab: .morning, morning: band.morning)
    try await render(BackgroundMonitoringWorkspace(session: session), "monitor-morning",
                     width: 900, height: 620, compare: true, rootWindow: true)
    manager.request = .init(tab: .history, runID: channels.id)
    try await render(BackgroundMonitoringWorkspace(session: session), "monitor-recordings",
                     width: 900, height: 620, compare: true, rootWindow: true)
    precondition(manager.request == nil && manager.history.completed.count == 2 && inbox.clips.count == 2)
    let selection = MonitorJournalSelection(run: channels.id, frequency: station.frequency, mode: station.mode)
    let linked = manager.journalIndex.groups[channels.id]?.filter(selection.includes) ?? []
    precondition(linked.map(\.id) == entries.map(\.id) && manager.journalIndex.groups[band.id] == nil)
    try await render(MonitorJournalReview(session: session, entries: linked), "monitor-gallery",
                     width: 770, height: 490, compare: true)
    let journal = SignalJournal(store: fleet.journal)
    await journal.refresh()
    let selectedID = entries[1].id
    try await render(SignalJournalView(journal: journal, desk: SignalIDDesk(), selected: selectedID,
                                       restrictedID: selectedID), "monitor-journal-entry",
                     width: 810, height: 500, compare: true)
    try await renderPatrolCoverage(session, sample: band)
    print("PASS  Listen Along releases sound on Desk close, Journal links match run and mode, detailed patrol coverage")
}

@MainActor private func journalFixtures(_ journal: SignalJournalStore, run: BackgroundMonitorRun,
                                        station: PinnedStation, count: Int = 3) async throws -> [SignalDiscovery] {
    let snapshot = RadioSnapshot(running: true, tunedFrequency: station.frequency, mode: station.mode,
                                 tunerOffset: station.mode.tunerOffset)
    var entries = [SignalDiscovery]()
    for i in 0..<count {
        let time = run.through.addingTimeInterval(-Double(i * 8))
        let target = SignalObservation(snapshot: snapshot, rows: [], frequency: Double(station.frequency), frozen: true,
            device: 0, generation: nil, capturedAt: time, receiverName: run.receiverName, antenna: run.setup.antenna)
        var measurement = SignalMeasurements()
        measurement.lower = -16_000
        measurement.upper = 16_000
        measurement.waterfallBinHz = 250
        measurement.seconds = 6.4
        measurement.margin = Double(27 - i * 3)
        // Deterministic noise, a narrow carrier and intermittent FM sidebands.
        var seed = UInt32(71 + i)
        for y in 0..<64 {
            var row = [Float]()
            for x in 0..<128 {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                let noise = Float(seed >> 24) / 255
                let offset = abs(x - 64)
                var db = -86 + noise * 12
                let width = 7 + Int(7 * abs(sin(Double(y + i * 10) * 0.23)))
                if y < 54 && offset <= width { db += (1 - Float(offset) / Float(width + 1)) * (12 + 24 * noise) }
                if y < 54 && offset < 2 { db = -38 + noise * 7 }
                row.append(db)
            }
            measurement.rows.append(row)
        }
        var entry = SignalDiscovery(target: target, measurements: measurement, filter: nil, suggestions: [])
        entry.setup = run.setup
        entry.title = station.name
        entry.monitorRunID = run.id
        entry.monitorReceiverID = run.receiverID
        entry.monitorPlanName = run.name
        entry.monitorPlanID = run.planID
        entry.monitorFrequency = station.frequency
        entry.monitorBand = run.isBandDiscovery
        entry.monitorMargin = Float(27 - i * 3)
        try await journal.save(entry, media: .init(target: target, measurements: measurement, clip: nil))
        entries.append(entry)
    }
    return entries
}

@MainActor private func renderPatrolCoverage(_ session: RadioSession, sample: BackgroundMonitorRun) async throws {
    let manager = session.activityMonitors
    let start = sample.start.addingTimeInterval(-3600)
    let ranges = [ActivityMonitorRange(lower: 144_000_000, upper: 145_999_999, step: 0, mode: .amateurFM),
                  ActivityMonitorRange(lower: 146_000_000, upper: 148_000_000, step: 0, mode: .amateurFM)]
    var coverage = MonitorCoverage(start: start, ranges: ranges)
    for (i, busy) in [74, 133, 71, 85, 140, 54, 101, 77, 89, 155, 130, 202].enumerated() {
        let date = start.addingTimeInterval(300 * Double(i))
        let measured = i == 5 ? 190 : 300
        let floor = -86 + Float(4 * sin(Double(i) * 0.7))
        coverage.measure(DateInterval(start: date, duration: Double(measured)), noise: floor, active: nil)
        coverage.bands[i % 2].covered += Double(measured)
        coverage.bands[i % 2].visits += 1
        for second in 0..<measured {
            coverage.check(at: date.addingTimeInterval(Double(second)), bandIndex: i % 2, detected: second < busy)
        }
        if measured < 300 {
            coverage.interrupt(from: date.addingTimeInterval(Double(measured)), until: date.addingTimeInterval(300),
                               reason: "Waiting for fresh samples")
        }
    }
    var run = BackgroundMonitorRun(planID: UUID(), name: "2 meter patrol", receiverID: sample.receiverID,
        receiverName: sample.receiverName, setup: sample.setup, isBandDiscovery: true, start: start,
        through: sample.start, completion: "Schedule ended", covered: 3490, checks: 3490,
        position: 2, total: 2, visited: [1, 2], cycles: 6, frequency: 146_520_000, mode: .amateurFM,
        ranges: ranges, notify: false, recordAudio: false, threshold: 12, gaps: 1,
        signals: [.init(frequency: 146_520_000, mode: .amateurFM, first: start.addingTimeInterval(323),
                        last: sample.start.addingTimeInterval(-126), peak: 31, count: 409, name: "Simplex")],
        startedBy: "Band Patrol")
    coverage.highlights = MonitorCoverage.highlights(for: run, windows: [], history: [])
    run.coverage = coverage
    manager.history.publish(run, checkpoint: true)
    await manager.history.drain()
    manager.request = .init(tab: .history, runID: run.id)
    try await render(BackgroundMonitoringWorkspace(session: session), "monitor-coverage",
                     width: 900, height: 680, compare: true, rootWindow: true)
    precondition(manager.request == nil && manager.history.completed.count == 3)
}
