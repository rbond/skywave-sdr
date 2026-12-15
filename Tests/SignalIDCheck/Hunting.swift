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
    hunt.update(detector, session: session, now: time)
    precondition(hunt.report.events.count == 1 && hunt.banner!.message.contains("Demo Radio"))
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
