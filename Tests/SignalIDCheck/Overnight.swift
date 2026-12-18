import Foundation
@testable import SkywaveSDR

@MainActor func checkOvernight(_ folder: URL) throws {
    let start = try Date.ISO8601FormatStyle().parse("2026-12-15T04:00:00Z")
    let end = start.addingTimeInterval(9 * 3600)
    let run = OvernightSession(start: start, deadline: end, device: 1, receiver: "Test SDR", dial: 9_580_000,
                               mode: .shortwaveAM, keepAwake: false)
    var snapshot = RadioSnapshot(devices: [RadioDevice(id: 1, name: "Test SDR")], running: true, spectrum: [-80],
        tunedFrequency: run.dial, mode: run.mode, tunerOffset: 128_000)
    var detector = WaterfallDetector()
    var bins = [Float](repeating: -80, count: 8192)
    bins[3584] = -48
    bins[3690] = -38
    detector.receive(snapshot, rows: [bins], sensitivity: .normal, now: start)
    let a = detector.active.first { $0.observedHz == 9_580_000 }!
    let b = detector.active.first { $0.id != a.id }!
    let station = ShortwaveBroadcast(id: 1, frequency: run.dial, startMinute: 0, endMinute: 1440,
        firstDay: start, lastDay: end, weekdays: "1234567", broadcaster: "Example Radio", site: "",
        languages: [], target: "", zones: [], modulation: "D")
    let hints = [a.id: HuntHint(stations: [station])]
    let utc = ShortwaveSchedule.utc
    let midnight = utc.startOfDay(for: start)
    let evening = PatrolBand(low: "9", high: "10", minutes: 2, scheduled: true, from: "22:00", until: "01:00")
    let morningBand = PatrolBand(low: "6", high: "7", minutes: 1, scheduled: true, from: "04:00", until: "07:00")
    precondition(evening.active(at: midnight.addingTimeInterval(-60), calendar: utc))
    precondition(evening.active(at: midnight, calendar: utc) && !evening.active(at: midnight.addingTimeInterval(3600), calendar: utc))
    precondition(!PatrolBand(low: "6", high: "7", scheduled: true, from: "24:15").validTime)
    var clock = PatrolClock([PatrolStop(band: evening, range: evening.range!, dial: 9_500_000),
                             PatrolStop(band: morningBand, range: morningBand.range!, dial: 6_500_000)])
    precondition(clock.advance(at: midnight, calendar: utc) && clock.index == 0)
    precondition(!clock.advance(at: midnight.addingTimeInterval(120), calendar: utc))
    precondition(clock.advance(at: midnight.addingTimeInterval(3600), calendar: utc) && clock.waiting)
    precondition(clock.advance(at: start, calendar: utc) && clock.index == 1 && !clock.waiting)
    var patrol = run
    patrol.patrol = [PatrolCoverage(id: evening.id, range: evening.range!, dial: run.dial)]
    patrol.patrolIndex = 0
    patrol.sample(until: start.addingTimeInterval(1), health: .waiting, noise: nil, detections: [], hints: [:])
    for second in 2...7 {
        patrol.sample(until: start.addingTimeInterval(Double(second)), health: .active, noise: -80, detections: [a,b], hints: hints)
    }
    precondition(patrol.coverage == 100 && patrol.patrol?.first?.seconds == 6 && patrol.waitingSeconds == 1)
    let src = DiscoverySource(key: "A", receiver: "Test", setup: DiscoverySetup())
    let band = DiscoveryBand(source: src, mode: run.mode, lower: 9_000_000, upper: 10_000_000, settings: "", session: nil)
    var windows = [DiscoveryWindow]()
    for day in 1...3 {
        var w = DiscoveryWindow(start: start.addingTimeInterval(-86400 * Double(day)), band: band)
        for _ in 0..<12 { w.observe(day == 1 ? [run.dial: DiscoveryReading(margin: 10, narrow: false, visible: true)] : [:], at: w.start) }
        windows.append(w)
    }
    patrol.highlights = DiscoveryHighlight.select(run: patrol, windows: windows, source: src)
    let loaded = try JSONDecoder().decode(OvernightSession.self, from: JSONEncoder().encode(patrol))
    precondition(loaded.summary.contains("Rare") && loaded.summary.contains("New on this setup") && loaded.summary.contains("above prior peak"))
    print("PASS: scheduled windows over midnight, planned pauses, range coverage and persisted new, rare and strong highlights")
    try checkReceptionReview(start: start, source: src)
    var simulated = run
    for n in 1...32400 {
        let active = n <= 1800 || (n > 3600 && n <= 3660)
        let state: OvernightHealth = n > 7200 && n <= 7800 ? .disconnected : active ? .active : .quiet
        let noise: Float = n > 6000 && n <= 6300 ? -95 : -77
        simulated.sample(until: start.addingTimeInterval(Double(n)), health: state, noise: noise,
                         detections: active ? (n <= 60 || n > 3600 ? [a, a, b] : [a]) : [], hints: hints)
    }
    precondition(simulated.buckets.count == 108 && simulated.gapCount == 1)
    precondition(simulated.busy == 1860 && simulated.covered == 31800 && simulated.elapsed == 32400)
    precondition(simulated.quietest?.noise == -95 && simulated.busiest?.busy == 300)
    precondition(simulated.ranked.count == 2 && simulated.ranked.first?.duration == 1860)
    precondition(simulated.ranked.last?.appearances == 2 && simulated.ranked.last?.peak == 42)
    precondition(simulated.summary.contains("Example Radio") && simulated.summary.contains("1 recurring unknowns"))
    let legacyData = try JSONEncoder().encode(simulated)
    precondition(!String(decoding: legacyData, as: UTF8.self).contains("receiverKey"))
    let legacy = try JSONDecoder().decode(OvernightSession.self, from: legacyData)
    let archived = DiscoverySummary.archived([legacy])
    precondition(archived[legacy.id]?.completion == "Interrupted · Last checkpoint" && legacy.completion == nil)
    var other = OvernightSession(start: start, deadline: end, device: 2, receiver: "Second SDR",
                                 dial: run.dial, mode: run.mode, keepAwake: false)
    other.receiverKey = "second"
    other.signals[run.dial] = simulated.signals[run.dial]
    let summary = DiscoverySummary([legacy, other], morning: legacy.morning)
    precondition(summary.frequencies == 2 && summary.ranked.count == 3 && summary.receivers == 2)
    precondition(Set(summary.ranked.map(\.id)).count == 3)
    var local = Calendar(identifier: .gregorian)
    local.timeZone = .current
    func morning(_ day: Int, _ hour: Int) -> String {
        let date = local.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
        return OvernightSession(start: date, deadline: date.addingTimeInterval(60), device: 1,
                                receiver: "Test SDR", dial: run.dial, mode: run.mode, keepAwake: false).morning
    }
    precondition(morning(14, 23) == "2026-12-15" && morning(15, 1) == morning(14, 23))
    precondition(morning(15, 11) == morning(15, 1) && morning(15, 12) == "2026-12-16")
    print("PASS: Shared frequencies retain both receivers, local noon boundary, legacy and interrupted reports")

    let destination = folder.appendingPathComponent("nights")
    var space: Int64? = 12_000_000_000
    let monitor = OvernightMonitor(folder: destination, available: { space })
    monitor.limits.clips = 1
    monitor.limits.traces = 2
    precondition(monitor.begin(run) && !monitor.holdingAwake)
    precondition(monitor.allowCapture(clip: true, at: start))
    monitor.reserve(clip: true)
    precondition(!monitor.allowCapture(clip: true, at: start))
    space = 200_000_000
    precondition(!monitor.allowCapture(clip: false, at: start) && monitor.storagePaused)
    space = nil
    monitor.refreshSpace(at: start)
    precondition(monitor.storagePaused && monitor.report?.storagePauses == 1)
    space = 12_000_000_000
    monitor.refreshSpace(at: start)
    precondition(monitor.traceAllowed && !monitor.clipAllowed)
    func tick(_ seconds: Double) {
        monitor.tick(at: start.addingTimeInterval(seconds), snapshot: snapshot, device: 1,
                     busy: false, detector: detector, signals: [a], hints: hints)
    }
    tick(1)
    precondition(monitor.health == .active)
    tick(2)
    precondition(monitor.health == .stalled)
    snapshot.running = false
    tick(3)
    precondition(monitor.health == .stopped)
    snapshot.devices = []
    tick(4)
    precondition(monitor.health == .disconnected)
    snapshot.running = true
    snapshot.tunedFrequency += 1000
    tick(5)
    precondition(monitor.health == .changed)
    snapshot.tunedFrequency = run.dial
    tick(65)
    precondition(monitor.health == .interrupted && monitor.report?.covered == 1)
    detector.receive(snapshot, rows: [bins], sensitivity: .normal, now: start.addingTimeInterval(66))
    tick(66)
    precondition(monitor.health == .active && monitor.report?.covered == 2)
    precondition(monitor.report?.ranked.first?.appearances == 1, "A missing minute is not evidence of a signal fading and returning")
    monitor.saved(run.id, clip: true)
    let pendingClip = monitor.beginCaptureSave()
    let pendingTraining = monitor.beginCaptureSave()
    monitor.end(at: start.addingTimeInterval(66), reason: "Stopped")
    precondition(monitor.hasPendingSaves(for: run.id) && !monitor.hasPendingSaves(for: UUID()))
    monitor.finishCaptureSave(pendingClip)
    precondition(monitor.hasPendingSaves(for: run.id))
    monitor.finishCaptureSave(pendingTraining)
    precondition(!monitor.hasPendingSaves(for: run.id) && monitor.beginCaptureSave() == nil)
    let reloaded = try monitor.archive.latest()
    precondition(reloaded?.completion == "Stopped" && reloaded?.clips == 1 && reloaded?.through == start.addingTimeInterval(66))
    let text = try String(contentsOf: destination.appendingPathComponent(run.id.uuidString + ".txt"), encoding: .utf8)
    precondition(text.contains("Receiver disconnected") && text.contains("No fresh waterfall frames"))
    try monitor.archive.save(simulated)
    let recovered = try monitor.archive.latest()
    precondition(recovered?.completion == "Interrupted · Last checkpoint" && recovered?.elapsed == 32400)
    print("PASS: Nine simulated hours, quiet vs missing RF, gap recovery, peak and noise history, recurrence, space safeguards and reports")
}

private func checkReceptionReview(start: Date, source: DiscoverySource) throws {
    let hz: UInt32 = 9_650_000
    var run = OvernightSession(start: start, deadline: start.addingTimeInterval(3600), device: 1,
        receiver: source.receiver, dial: 9_500_000, mode: .broadcastAM, keepAwake: false)
    run.receiverKey = source.key
    run.through = run.deadline
    run.completion = "Timer finished"
    run.patrol = []
    run.signals[hz] = OvernightSignal(frequency: hz)
    let day = ShortwaveSchedule.utc.startOfDay(for: start)
    func station(_ id: Int, _ from: Int, _ until: Int, _ frequency: UInt32) -> ShortwaveBroadcast {
        ShortwaveBroadcast(id: id, frequency: frequency, startMinute: from, endMinute: until,
            firstDay: day, lastDay: day, weekdays: "1234567", broadcaster: "Radio \(id)",
            site: "Test", languages: ["English"], target: "", zones: [], modulation: "D")
    }
    let guide = ShortwaveSchedule(season: "B26", downloaded: start, broadcasts: [
        station(1, 240, 245, hz), station(2, 245, 250, hz), station(3, 250, 260, hz),
        station(4, 240, 300, hz+1000), station(5, 299, 300, hz)
    ])
    func block(_ session: UUID, _ key: String) -> DiscoveryWindow {
        DiscoveryWindow(start: start, band: DiscoveryBand(
            source: DiscoverySource(key: key, receiver: source.receiver, setup: source.setup),
            mode: .broadcastAM, lower: 9_300_000, upper: 9_990_000, settings: "", session: session))
    }
    let reading = DiscoveryReading(margin: 19, narrow: false, visible: true)
    var first = block(run.id, source.key)
    first.observe([hz: reading], at: start.addingTimeInterval(10))
    first.observe([hz: reading], at: start.addingTimeInterval(300))
    first.observe([hz: DiscoveryReading(margin: 12, narrow: true, visible: false)], at: start.addingTimeInterval(650))
    var otherRun = block(UUID(), source.key)
    var otherSDR = block(run.id, "other")
    otherRun.observe([hz: reading], at: start.addingTimeInterval(650))
    otherSDR.observe([hz: reading], at: start.addingTimeInterval(650))
    var second = DiscoveryWindow(start: start.addingTimeInterval(1800), band: first.band)
    second.patrolVisit = second.start
    second.observe([:], at: second.start)
    let blocks = try PropertyListDecoder().decode([DiscoveryWindow].self,
        from: PropertyListEncoder().encode([first, otherRun, otherSDR, second]))
    let result = ReceptionReview(run: run, windows: blocks, training: [], guide: guide)
    precondition(result.visits.count == 2 && result.visits[0].visible[hz] == 2 && result.visits[0].samples == 3)
    precondition(result.candidates[hz]?.map(\.name) == ["Radio 1", "Radio 2"])
    first.signals[hz]?.visibleMinutes = nil
    first.signals[hz]?.count = 2
    let legacy = ReceptionReview(run: run, windows: [first], training: [], guide: guide)
    precondition(legacy.legacyTimes && legacy.candidates[hz]?.map(\.name) == ["Radio 1"])
    precondition(ReceptionReview(run: run, windows: [], training: [], guide: guide).candidates.isEmpty)
    run.signals[hz]?.lastDetection = run.through.addingTimeInterval(-5)
    precondition(ReceptionReview(run: run, windows: [], training: [], guide: guide).candidates[hz]?.first?.name == "Radio 5")
    precondition(ReceptionReview(run: run, windows: blocks, training: [], guide: nil).visits.count == 2)
    print("PASS: historical Broadcast AM matches, visible minutes, visit isolation, old reports and unavailable schedule")
}
