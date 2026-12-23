import Foundation
@testable import SkywaveSDR

@MainActor func checkInsights(_ session: RadioSession, folder: URL, preferences: UserDefaults) async throws {
    try await checkDiscoveryCalendar(folder)
    try await checkDCObservationHistory(folder, preferences: preferences)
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

@MainActor private func checkDCObservationHistory(_ folder: URL, preferences: UserDefaults) async throws {
    let root = folder.appendingPathComponent("DCObservationHistory")
    let log = DiscoveryNotebook(root: root, preferences: preferences)
    await log.load()
    let source = DiscoverySource(key: "dc-test", receiver: "RTL", setup: DiscoverySetup())
    let session = UUID()
    let center: UInt32 = 462_637_500, group: UInt32 = 462_638_000, neighbor: UInt32 = 462_575_000
    let band = DiscoveryBand(source: source, mode: .gmrsFM, lower: 462_540_000, upper: 462_735_000,
                             settings: "test", session: session, backgroundMonitoring: true)
    let signal = DiscoveryReading(margin: 20, narrow: false, visible: true)
    let hidden = DiscoveryReading(margin: 18, narrow: true, visible: false)
    let start = ShortwaveSchedule.utc.startOfDay(for: .now).addingTimeInterval(-7200)
    // The exact RF center and its rounded group are both masked. A different
    // station in the slice remains visible, with no splits in the open window.
    for second in 0..<120 {
        log.sample([neighbor: signal], band: band, at: start.addingTimeInterval(Double(second)),
                   monitoring: session, dcSuppressed: [center, group])
    }
    let missing = try await log.calendarEntries(frequency: center)
    let rounded = try await log.calendarEntries(frequency: group)
    precondition(missing.isEmpty && rounded.isEmpty)
    precondition(log.windows.count == 1 && log.windows[0].signals.keys.sorted() == [neighbor])
    // A real signal in the same group takes precedence. One learned-noise
    // observation and one quiet check complete the sequence.
    log.sample([group: signal], band: band, at: start.addingTimeInterval(120),
               monitoring: session, dcSuppressed: [center, group])
    log.sample([group: hidden], band: band, at: start.addingTimeInterval(121),
               monitoring: session, dcSuppressed: [center])
    log.sample([:], band: band, at: start.addingTimeInterval(122), monitoring: session, dcSuppressed: [center])
    log.finishMonitoring(session)
    log.waitForWrites()

    let reopened = DiscoveryNotebook(root: root, preferences: preferences)
    await reopened.load()
    let block = reopened.windows[0]
    precondition(block.dcSuppressed == [center: 123, group: 120] && block.signals[center] == nil)
    let archive = DiscoveryCalendarArchive(root: root)
    try archive.archive([block], since: start)
    let saved = try archive.load(since: start)[0]
    precondition(saved.checked(center) == 0 && saved.checked(group) == 2 && saved.checked(neighbor) == 123)
    precondition(saved.signals[group]?.detections == 1 && saved.signals[group]?.lastActive == start.addingTimeInterval(120))
    precondition(saved.signals[neighbor]?.detections == 120)

    var clean = DiscoveryWindow(start: start, band: band)
    clean.observe([center: signal, group: signal], at: start)
    let diff = DiscoveryPeriod(id: "masked", title: "", windows: [block])
        .compared(to: DiscoveryPeriod(id: "clean", title: "", windows: [clean]))
    precondition(!diff.contains { $0.frequency == center })
    precondition(diff.first { $0.frequency == group }?.left.activity == 50)
    reopened.sample([center: signal], band: band, at: start.addingTimeInterval(1800), monitoring: session)
    precondition(reopened.isNew(center, at: source.setup.locationKey, now: start.addingTimeInterval(1801)))
    reopened.finishMonitoring(session)
    reopened.waitForWrites()
    print("PASS: DC checks preserve nearby coverage, real detections, calendar archives and first-signal alerts")
}

@MainActor private func checkDiscoveryCalendar(_ folder: URL) async throws {
    let root = folder.appendingPathComponent("CalendarChecks")
    let suite = UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let source = DiscoverySource(key: "receiver", receiver: "First", setup: DiscoverySetup(site: "Home", antenna: "Wire"))
    let hz: UInt32 = 146_760_000
    let visible = DiscoveryReading(margin: 14, narrow: true, visible: true)
    let hidden = DiscoveryReading(margin: 12, narrow: true, visible: false)
    let band = DiscoveryBand(source: source, mode: .amateurFM, lower: hz - 50_000, upper: hz + 50_000,
                             settings: "test", session: UUID())
    let cutoff = ChannelActivityLog.retentionStart()
    let today = Calendar.current.startOfDay(for: .now)
    let origin = today.addingTimeInterval(-7200)
    let legacy = today.addingTimeInterval(-45 * 86400)
    let period = DateInterval(start: cutoff.addingTimeInterval(-86400), end: today)
    let folder = root.appendingPathComponent("ReceptionHistory")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

    // Existing, unmarked windows are available on upgrade. Repeated checkpoints
    // for the same UUID must not manufacture additional checks.
    var old = DiscoveryWindow(start: legacy, band: band)
    old.observe([hz: visible], at: legacy)
    old.lastSample = nil
    old.signals[hz]?.lastVisible = nil
    let copy = folder.appendingPathComponent(old.id.uuidString + ".plist")
    let data = try PropertyListEncoder().encode(old)
    try data.write(to: copy)
    var expired = DiscoveryWindow(start: cutoff.addingTimeInterval(-1), band: band)
    expired.observe([hz: visible], at: expired.start)
    try PropertyListEncoder().encode(expired).write(to: folder.appendingPathComponent(expired.id.uuidString + ".plist"))
    let notebook = DiscoveryNotebook(root: root, preferences: prefs)
    await notebook.load()
    precondition(notebook.windows.isEmpty, "Discovery keeps its own 35-day limit")
    let historical = try await notebook.calendarEntries()
    precondition(historical.count == 1 && historical[0].lastActive == legacy)
    let channel = historical[0].channel
    precondition(channel.receiverID.hasPrefix("receiver|") && channel.receiverName.contains("Wire"))

    func sample(_ offset: Int, _ reading: DiscoveryReading?, in range: DiscoveryBand? = nil) {
        notebook.sample(reading.map { [hz: $0] } ?? [:], band: range ?? band,
                        at: origin.addingTimeInterval(Double(offset)), patrolVisit: origin)
    }
    prefs.set(ActivityHistoryPolicy.monitoringOnly.rawValue, forKey: ActivityHistoryPolicy.preferenceKey)
    sample(0, visible)
    sample(1, hidden)
    sample(2, nil)
    prefs.set(ActivityHistoryPolicy.off.rawValue, forKey: ActivityHistoryPolicy.preferenceKey)
    sample(3, visible)
    sample(4, nil)
    prefs.set(ActivityHistoryPolicy.automatic.rawValue, forKey: ActivityHistoryPolicy.preferenceKey)
    sample(5, visible)
    sample(6, nil)
    var excluded = band
    excluded.exclusions = [DiscoveryExclusion("146.760", "")!]
    sample(7, nil, in: excluded)
    var other = band
    other.source.setup.antenna = "Loop"
    sample(8, visible, in: other)
    var renamed = band
    renamed.source = DiscoverySource(key: source.key, receiver: "Renamed", setup: source.setup)
    sample(9, nil, in: renamed)
    let recent = try await notebook.calendarEntries()
    let item = recent.first { $0.channel == channel }
    precondition(recent.count == 2 && item?.lastActive == origin.addingTimeInterval(5))
    precondition(item?.lastChecked == origin.addingTimeInterval(9) && item?.channel.receiverName.contains("Renamed") == true)
    let none = try await notebook.calendarEntries(frequency: hz + 51_000)
    let quiet = try await notebook.calendarEntries(frequency: hz + 10_000)
    precondition(none.isEmpty && quiet.count == 2 && quiet.allSatisfy { $0.lastActive == nil })
    let live = try await notebook.calendarRead(channel, during: period)
    precondition(live.count == 2 && live[0].checked == 1 && live[0].detected == 1)
    precondition(live[1].checked == 5 && live[1].detected == 2)
    notebook.finish(source.key)
    notebook.waitForWrites()
    precondition(notebook.windows.reduce(0) { $0 + $1.samples } == 10, "Off must preserve Discovery's own reception history")
    try data.write(to: copy) // emulate interruption between archive write and removal
    let reopened = DiscoveryNotebook(root: root, preferences: prefs)
    let saved = try await reopened.calendarRead(channel, during: period)
    precondition(saved.count == 2 && saved[0].checked == 1 && saved[1].checked == 5 && saved[1].detected == 2)
    let archive = DiscoveryCalendarArchive(root: root)
    var boundary = DiscoveryWindow(start: cutoff, band: band)
    boundary.observe([:], at: cutoff)
    try archive.archive([boundary, expired], since: expired.start)
    let retained = try archive.load(since: cutoff)
    precondition(Set(retained.map(\.id)) == [boundary.id, old.id], "Retain only valid calendar days")
    let cancelled = Task { try await reopened.calendarEntries() }
    cancelled.cancel()
    do { _ = try await cancelled.value; preconditionFailure("Ignored cancelled calendar request") }
    catch is CancellationError {}
    print("PASS: Discovery calendar coverage, suppression, patrol, Off, profiles, retention and restart deduplication")
}
