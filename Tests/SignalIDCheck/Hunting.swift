import Foundation
@testable import SkywaveSDR

@MainActor func checkHunting(_ session: RadioSession, folder: URL, preferences: UserDefaults) async throws {
    let now = Date()
    var detector = WaterfallDetector()
    let snapshot = RadioSnapshot(running: true, spectrum: [-80], tunedFrequency: 9_580_000,
                                 mode: .shortwaveAM, tunerOffset: 128_000)
    var weak = [Float](repeating: -81, count: 8192)
    weak[3584] = -73
    var time = now.addingTimeInterval(-10)
    func feed(_ hunting: Bool, _ n: Int) {
        for _ in 0..<n {
            time.addTimeInterval(0.06)
            detector.receive(snapshot, rows: Array(repeating: weak, count: 20), sensitivity: .normal, hunting: hunting, now: time)
        }
    }
    feed(false, 25)
    precondition(detector.active.isEmpty)
    feed(true, 10)
    precondition(detector.active.isEmpty)
    feed(true, 125)
    let signal = detector.active.first!
    precondition(signal.observedHz == 9_580_000)
    precondition(signal.duration > 5 && signal.onDial && signal.margin == 8)
    let day = ShortwaveSchedule.utc.startOfDay(for: time)
    func station(_ hz: UInt32) -> ShortwaveBroadcast {
        ShortwaveBroadcast(id: Int(hz), frequency: hz, startMinute: 0, endMinute: 1440,
            firstDay: day, lastDay: day, weekdays: "1234567", broadcaster: "Demo Radio", site: "Test",
            languages: ["English"], target: "", zones: [], modulation: "D")
    }
    let guide = ShortwaveSchedule(season: "B26", downloaded: now, broadcasts: [station(9_580_000), station(9_582_000)])
    let ref = SignalReference(name: "Test Mode", source: folder, details: "", frequencies: [9_580_000],
        widths: [], modes: ["AM"], modulations: [], categories: ["Active"], location: "", acf: "", picture: "Test.png", audio: nil)
    var index = HuntIndex(catalog: SignalCatalog(updated: now, signals: [ref]), schedule: guide)
    let shape = SignalWaterfallPrint(rows: detector.measurement(for: signal).rows)!
    index.images["Test.png"] = shape
    let hint = index.hint(signal, hunting: true, at: time, print: shape)
    precondition(hint.similarity == 100)
    precondition(hint.stations.count == 1 && hint.persistent && hint.reference == ref.name)
    precondition(index.hint(signal, hunting: false, at: time).stations.isEmpty)
    precondition(index.hint(signal, hunting: true, at: time.addingTimeInterval(86400)).stations.isEmpty)
    let store = HuntReportStore(url: folder.appendingPathComponent("report.json"))
    let journal = SignalJournalStore(folder: folder.appendingPathComponent("auto"))
    let hunt = SignalHunt(preferences: preferences, store: store, journal: journal)
    await hunt.prepare(using: index)
    hunt.hunting = true
    hunt.options.onlySelectedArrivals = true
    hunt.options.arrivalStations = ["Different broadcaster"]
    hunt.update(detector, session: session, now: time)
    precondition(hunt.report.events.isEmpty)
    hunt.options.arrivalStations = ["Demo Radio"]
    feed(true, 10)
    hunt.update(detector, session: session, now: time)
    hunt.options.onlySelectedArrivals = nil
    hunt.options.arrivalStations = nil
    precondition(hunt.report.events.count == 1 && hunt.banner!.message.contains("Demo Radio"))
    try checkShortwave(hunt.liveHistory.rows[0], at: time)
    hunt.watch(9_580_000, name: "My station")
    let next = SignalHunt(preferences: preferences, store: store, journal: journal)
    precondition(next.watches.count == 1)
    feed(true, 18)
    hunt.update(detector, session: session, now: time)
    precondition(hunt.hints[signal.id]?.watched == true && hunt.report.events.count == 2)
    feed(true, 18)
    hunt.update(detector, session: session, now: time)
    precondition(hunt.report.events.count == 2 && hunt.strengths[signal.id]?.count == 3)
    precondition(hunt.report.activity[9_580_000]?.total == 3)
    try await store.save(hunt.report)
    var recent = try await store.load()
    precondition(recent.activity.count == 1 && recent.events.count == 2)
    precondition(recent.summary(at: time).contains("Demo Radio") && recent.summary(at: time).contains("My station"))
    let old = HuntReport.hour(time) - 24
    recent.activity[9_580_000]?.hours[old] = 30
    recent.activity[9_580_000]?.peaks[old] = 46
    recent.prune(time)
    precondition(recent.activity[9_580_000]?.peak == 8 && recent.activity[9_580_000]?.total == 3)
    recent.prune(now.addingTimeInterval(90_000))
    precondition(recent.activity.isEmpty && recent.events.isEmpty)
    // Fades shorter than a minute must not trigger repeat watch alarms.
    time.addTimeInterval(10)
    feed(true, 45)
    hunt.update(detector, session: session, now: time)
    precondition(hunt.report.events.count == 2)
    time.addTimeInterval(65)
    feed(true, 115)
    hunt.update(detector, session: session, now: time)
    precondition(hunt.report.events.count == 3)
    hunt.watches = []
    await hunt.prepare(using: HuntIndex())
    hunt.journalUnknown = true
    feed(true, 18)
    hunt.update(detector, session: session, now: time)
    for _ in 0..<100 where hunt.report.events.first?.discovery == nil {
        try await Task.sleep(for: .milliseconds(10))
    }
    let saved = try await journal.list().records
    precondition(saved.count == 1 && saved.first?.status == .unknown)
    let media = try await journal.media(saved[0].id)
    precondition(media.clip == nil && media.rows.count == 20)
    feed(true, 18)
    hunt.update(detector, session: session, now: time)
    try await Task.sleep(for: .milliseconds(50))
    let final = try await journal.list().records
    precondition(final.count == 1)
    hunt.pause()
    precondition(hunt.signals.isEmpty && hunt.strengths.isEmpty)
    feed(false, 4)
    precondition(detector.active.isEmpty)
    print("PASS: weak-carrier hunting, HFCC time and frequency gates, local hints, watch alerts, history, heatmap and journal")
}

@MainActor func checkSignalPersistence(_ session: RadioSession, folder: URL, preferences: UserDefaults) async {
    let root = folder.appendingPathComponent("persistence")
    let fleet = DiscoveryFleet(root: root, preferences: preferences)
    let radio = RadioDevice(id: 12, name: "Test RTL", identity: "history-test")
    let hunt = fleet.hunt(for: radio)
    await hunt.prepare(using: HuntIndex())
    hunt.enabled = true
    hunt.minimumSeconds = 0
    hunt.groupRelated = false
    let start = Date()
    // Recreate detector tracks on every tick to exercise reacquisition across different UUIDs.
    func tick(_ seconds: Double, _ peaks: [Int]) {
        let now = start.addingTimeInterval(seconds)
        var detector = WaterfallDetector()
        var bins = [Float](repeating: -80, count: 8192)
        for i in peaks { bins[i] = -40 }
        let snapshot = RadioSnapshot(running: true, spectrum: bins, tunedFrequency: 9_580_000,
                                     mode: .shortwaveAM, tunerOffset: 128_000)
        detector.receive(snapshot, rows: [bins], sensitivity: .normal, now: now)
        hunt.update(detector, session: session, now: now)
    }
    precondition(hunt.persistence == .thirty)
    tick(0, [3584, 3592])
    let initial = hunt.liveHistory.rows
    precondition(initial.count == 2 && initial.allSatisfy { $0.status == .live && $0.lastSeen == "Now" })
    let id = initial[0].id
    let total = hunt.report.activity[9_580_000]?.total
    let original = hunt.detector.measurement(for: initial[0].signal)
    tick(1, [])
    let faded = hunt.liveHistory.rows[0]
    precondition(faded.id == id && faded.status == .fading && faded.lastSeen == "1 s ago")
    precondition(!original.rows.isEmpty && hunt.detector.measurement(for: faded.signal).rows == original.rows)
    precondition(!hunt.canRecord(faded.signal, session: session))
    tick(5, [])
    precondition(hunt.liveHistory.rows[0].status == .lost && hunt.signals.isEmpty && hunt.hints.isEmpty)
    precondition(total == 1 && hunt.report.activity[9_580_000]?.total == total && hunt.report.events.isEmpty)
    tick(12, [3584])
    let back = hunt.liveHistory.rows[0]
    precondition(back.id == id && back.signal.id != initial[0].signal.id && back.isLive && back.lastSeen == "Now")
    precondition(hunt.liveHistory.rows.count == 2 && !hunt.liveHistory.rows[1].isLive)
    tick(13, [])
    tick(20, [3585])
    precondition(hunt.liveHistory.rows[0].id == id && hunt.liveHistory.rows[0].status == .intermittent)
    tick(30, [])
    precondition(hunt.liveHistory.rows.count == 1 && hunt.liveHistory.rows[0].lastSeen == "10 s ago")
    tick(50, [])
    precondition(hunt.liveHistory.rows.isEmpty)
    tick(51, [3584])
    precondition(hunt.liveHistory.rows[0].id != id)
    tick(57, [])
    hunt.persistence = .five
    precondition(hunt.liveHistory.rows.isEmpty)
    hunt.persistence = .off
    tick(60, [3584])
    tick(61, [])
    precondition(hunt.liveHistory.rows.isEmpty)
    let reopened = DiscoveryFleet(root: root, preferences: preferences)
    precondition(reopened.hunt(for: radio).persistence == .off)
    precondition(reopened.hunt(for: RadioDevice(id: 13, name: "Other", identity: "second-test")).persistence == .thirty)
    hunt.persistence = .twoMinutes
    tick(65, [3584])
    tick(130, [])
    precondition(hunt.liveHistory.rows[0].lastSeen == "65 s ago")
    hunt.pause()
    precondition(hunt.liveHistory.rows.isEmpty)
    print("PASS: Live persistence, frozen traces, stable returns, intermittent status, expiry, per-SDR settings and activity isolation")
}
