import Foundation
@testable import SkywaveSDR

@MainActor func checkInsights(_ session: RadioSession, folder: URL, preferences: UserDefaults) async throws {
    let root = folder.appendingPathComponent("Notebook")
    let journal = SignalJournalStore(folder: root.appendingPathComponent("journal"))
    let fleet = DiscoveryFleet(root: root, preferences: preferences, journal: journal)
    let device = RadioDevice(id: 44, name: "Notebook RTL", identity: "phase11")
    let hunt = fleet.hunt(for: device)
    let house = DiscoverySetup(site: "House", antenna: "Loop")
    let away = DiscoverySetup(site: "Trip", antenna: "Wire")
    let place = SpectrumLocation(latitude: 36.12, longitude: -86.7)
    hunt.options.saved += [house, away]
    hunt.options.coordinates[house.locationKey] = place
    hunt.use(house)
    await hunt.prepare(using: HuntIndex())
    hunt.enabled = true
    hunt.minimumSeconds = 0
    hunt.options.rules.alertNew = true
    let hz: UInt32 = 9_580_000
    let now = Date()
    let midnight = ShortwaveSchedule.utc.startOfDay(for: now)
    let origin = midnight.addingTimeInterval(-3 * 86400 + 3600)
    let band = DiscoveryBand(source: hunt.discoverySource, mode: .shortwaveAM, lower: 9_500_000,
                             upper: 9_600_000, settings: "Test", session: nil)
    let steady = DiscoveryReading(margin: 34, narrow: true, visible: true)
    let broad = DiscoveryReading(margin: 30, narrow: false, visible: true)
    let log = fleet.notebook
    for day in 0...1 {
        let start = origin.addingTimeInterval(Double(day) * 86400)
        for offset in 0..<125 {
            log.sample([hz: steady, hz + 5000: broad], band: band, at: start.addingTimeInterval(Double(offset)))
        }
        log.finish(band.source.key)
    }
    precondition(log.learned(for: band.source).mapValues { $0.levels.count } == [hz: 2])
    let predictions = DiscoveryPatterns.predictions(log.windows, site: "house", now: midnight)
    precondition(predictions.count == 2 && predictions.first?.days == 2 && predictions.first?.next == midnight.addingTimeInterval(3600))
    precondition(DiscoveryPatterns.predictions(log.windows, site: "trip", now: midnight).isEmpty)

    var detector = WaterfallDetector()
    let snapshot = RadioSnapshot(running: true, spectrum: [-80], tunedFrequency: hz, mode: .shortwaveAM, tunerOffset: 128_000)
    func feed(_ seconds: Int, _ bins: [Int]) {
        let date = midnight.addingTimeInterval(Double(seconds))
        var row = [Float](repeating: -80, count: 8192)
        for i in bins { row[i] = -46 }
        detector.receive(snapshot, rows: [row], sensitivity: .normal, now: date)
        hunt.update(detector, session: session, now: date)
    }
    for i in 0...5 { feed(i, [3584, 3664]) }
    precondition(hunt.signals.count == 2)
    let tagged = hunt.liveHistory.rows
    precondition(tagged[0].hint.possibleNoise && !tagged[0].hint.newHere && tagged[1].hint.newHere)
    precondition(hunt.report.events.filter { $0.message.contains("New at House") }.count == 1)
    var stronger = tagged[0].signal
    stronger.margin += 10
    precondition(log.learned(for: band.source)[hz]?.matches(stronger) == false)
    var wider = tagged[0].signal
    wider.bins = 3580..<3590
    precondition(log.learned(for: band.source)[hz]?.matches(wider) == false)
    let quality = tagged[1].trail.quality
    feed(6, [])
    let retained = hunt.liveHistory.rows[1]
    precondition(!retained.isLive && retained.trail.slices[0].isEmpty && retained.trail.quality < quality)
    precondition(retained.trail.slices[1].count == 33 && retained.trail.slices[1][16] > 0)
    var bookmark = hunt.bookmark(retained, session: session)
    bookmark.entry.notes = "Recurring tone"
    try await journal.save(bookmark.entry, media: bookmark.media)
    let saved = try await journal.list().records[0]
    let media = try await journal.media(saved.id)
    precondition(saved.mode == .shortwaveAM && saved.setup == house && saved.notes == "Recurring tone")
    precondition(saved.frequency == Double(hz + 20000) && !media.rows.isEmpty && saved.bookmark?.trail.slices == retained.trail.slices)
    let export = String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
    precondition(!export.contains("latitude") && !export.contains("longitude"))
    var rules = hunt.options.rules
    rules.suppressLearned = true
    hunt.applyRules(rules)
    feed(7, [3584, 3664])
    precondition(hunt.signals.count == 1 && hunt.liveHistory.rows.count == 1)
    hunt.watch(hz, name: "Keep")
    feed(8, [3584, 3664])
    precondition(hunt.signals.count == 2)
    precondition(DiscoveryExclusion("nan", "") == nil && DiscoveryExclusion("10", "9") == nil)
    rules.exclusions = [DiscoveryExclusion("9.58", "")!, DiscoveryExclusion("9.599", "9.601")!]
    hunt.applyRules(rules)
    precondition(hunt.signals.isEmpty && hunt.liveHistory.rows.isEmpty)
    feed(9, [3584, 3664])
    precondition(hunt.signals.isEmpty)
    hunt.use(away)
    precondition(hunt.options.rules.exclusions.isEmpty && hunt.options.location == nil)
    feed(10, [3584])
    precondition(hunt.liveHistory.rows.first?.hint.newHere == true)
    hunt.pause()
    log.waitForWrites()
    let copy = DiscoveryFleet(root: root, preferences: preferences, journal: journal)
    let reopened = copy.hunt(for: device)
    await reopened.prepare(using: HuntIndex())
    precondition(reopened.options.setup == away && reopened.options.saved.contains(house))
    reopened.use(house)
    precondition(reopened.options.location == place && reopened.options.rules.exclusions.count == 2)
    precondition(copy.notebook.learned(for: reopened.discoverySource)[hz]?.levels.count == 2)
    precondition(!copy.notebook.isNew(hz, at: house.locationKey, now: now))

    var a = DiscoveryWindow(start: origin, band: band)
    a.observe([hz: steady, hz+5000: broad], at: origin)
    a.observe([hz: steady], at: origin)
    let otherBand = DiscoveryBand(source: band.source, mode: .shortwaveAM, lower: hz, upper: hz+2500,
                                  settings: "Test", session: UUID())
    var b = DiscoveryWindow(start: midnight, band: otherBand)
    b.observe([hz: steady], at: midnight)
    b.observe([:], at: midnight)
    let periods = DiscoveryPeriod.choices([a, b], now: now)
    precondition(periods.count == 3)
    let differences = DiscoveryPeriod(id: "A", title: "A", windows: [a])
        .compared(to: DiscoveryPeriod(id: "B", title: "B", windows: [b]))
    precondition(differences.count == 1 && differences[0].frequency == hz)
    precondition(differences[0].left.activity == 100 && differences[0].right.activity == 50 && differences[0].left.margin == 34)
    var legacy = OvernightSession(start: origin, deadline: origin.addingTimeInterval(60), device: 44, receiver: "Old",
                                  dial: hz, mode: .shortwaveAM, keepAwake: false)
    legacy.buckets = [OvernightBucket(start: origin, covered: 60)]
    legacy.signals[hz] = OvernightSignal(frequency: hz, duration: 15)
    legacy.completion = "Ended"
    let archived = DiscoveryPeriod.archives([legacy], excluding: [])
    let compared = archived[0].compared(to: DiscoveryPeriod(id: "Other", title: "Other", windows: [b]))
    precondition(compared.count == 1 && compared[0].left.activity == 25 && compared[0].left.margin == nil)
    legacy.setup = house
    precondition(legacy.summary.contains(house.label) && DiscoverySummary([legacy], morning: legacy.morning).text.contains(house.label))
    print("PASS: Profiles, persistent history, recurrence, noise, new alerts, trails, quality, exclusions, bookmarks and coverage comparisons")
}
