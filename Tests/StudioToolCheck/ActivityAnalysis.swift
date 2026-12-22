import Foundation
@testable import SkywaveSDR

@MainActor func checkActivityAnalysis() async throws {
    let calendar = Calendar.current
    let today = calendar.startOfDay(for: .now)
    func date(_ day: Int, _ hour: Int = 0) -> Date {
        let start = calendar.date(byAdding: .day, value: day, to: today)!
        return calendar.date(bySettingHour: hour, minute: 0, second: 0, of: start)!
    }
    let week = DateInterval(start: date(-7), end: today)
    let suite = "ActivityAnalysis-\(UUID())"
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let activity = ChannelActivityLog(inMemory: true, preferences: prefs)
    let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true).appendingPathComponent(suite)
    let notebook = DiscoveryNotebook(root: root, preferences: prefs)
    await notebook.load()
    let setup = DiscoverySetup(site: "Test", antenna: "Loop")
    let antenna = ActivityHistoryChannel.profiledReceiverID("RSP", setup: setup)
    let other = ActivityHistoryChannel.profiledReceiverID("RSP", setup: DiscoverySetup(site: "Test", antenna: "Dipole"))
    func note(_ hz: UInt32, on day: Int, _ hour: Int, _ seconds: Double, active: Bool,
              source: ActivityHistorySource = .desk, receiver: String = antenna) {
        activity.note(.init(frequency: hz, mode: .amateurFM),
                      period: DateInterval(start: date(day, hour), duration: seconds), active: active,
                      source: source, receiverID: receiver, receiverName: "RSP", calendar: calendar)
    }
    let strong: UInt32 = 146_760_000, sparse: UInt32 = 146_580_000, silent: UInt32 = 146_900_000
    let fresh: UInt32 = 146_520_000, missing: UInt32 = 146_985_000, old: UInt32 = 146_430_000
    note(strong, on: -9, 14, 120, active: false)
    note(strong, on: -10, 14, 10, active: true)
    for day in -6 ... -4 { note(strong, on: day, 14, 180, active: true) }
    note(strong, on: -4, 17, 180, active: false)
    note(strong, on: -3, 20, 120, active: false, receiver: other)
    note(strong, on: 0, 0, 30, active: true) // outside the selected period
    note(sparse, on: -1, 15, 1, active: true)
    note(fresh, on: -1, 19, 90, active: true, source: .background)
    note(fresh, on: -2, 19, 90, active: false, source: .background)
    note(silent, on: -12, 16, 120, active: true, source: .pins)
    note(silent, on: -6, 16, 120, active: false, source: .pins)
    note(missing, on: -13, 16, 240, active: true, source: .band)
    note(old, on: -25, 16, 120, active: true)
    note(old, on: -3, 16, 120, active: true)
    await activity.drain()
    let measured = try await activity.entries()
    let browser = ActivityCalendarBrowser(entries: measured)
    let report = try await ActivityCalendarAnalysis.load(rows: browser.rows, period: week, activity: activity,
                                                         notebook: notebook, calendar: calendar)
    func row(_ hz: UInt32, receiver: String = antenna) -> ActivityCalendarAnalysis.Row {
        report.rows.first { $0.channel.frequency == hz && $0.channel.receiverID == receiver }!
    }
    precondition(row(strong).hours.count == 24 && row(strong).peakHour == 14 && row(strong).fraction == 0.75)
    precondition(row(strong).hours[14] == .init(monitored: 540, active: 540))
    precondition(row(strong).lastActive == date(-4, 14) && row(strong, receiver: other).fraction == 0)
    precondition(row(sparse).fraction == 1 && row(sparse).limited && row(sparse).score < row(strong).score)
    precondition(row(missing).fraction == nil && row(missing).lastActive == nil && row(missing).peakHour == nil)
    precondition(row(silent).fraction == 0 && row(silent).peakHour == nil)
    let highlights = Dictionary(uniqueKeysWithValues: report.insights.map { ($0.kind, $0.row.channel.frequency) })
    precondition(highlights == [.weekly: strong, .new: fresh, .recurring: strong, .bestTime: strong,
                                .unusual: strong, .quiet: silent])
    print("PASS  Activity rankings, period-bounded last heard, profile isolation and six coverage-aware insights")

    // Compare the frequency sweep against the individual-channel reader, including
    // overlapping exclusions, fully suppressed checks and changing band edges.
    let source = DiscoverySource(key: "RSP", receiver: "RSP", setup: setup)
    let first = DiscoveryBand(source: source, mode: .amateurFM, lower: fresh, upper: silent,
                              settings: "first", session: nil)
    let second = DiscoveryBand(source: source, mode: .amateurFM, lower: strong, upper: missing,
                               settings: "second", session: nil,
                               exclusions: [DiscoveryExclusion("146.84", "146.94")!, DiscoveryExclusion("146.81", "146.88")!])
    let visible = DiscoveryReading(margin: 20, narrow: true, visible: true)
    let hidden = DiscoveryReading(margin: 20, narrow: true, visible: false)
    for i in 0..<12 {
        var data = [silent: visible, sparse: hidden]
        if i < 3 { data[strong] = visible }
        notebook.sample(data, band: first, at: date(-3, 13).addingTimeInterval(Double(i)))
    }
    for i in 0..<4 {
        var data = [missing: visible, silent: visible]
        if i <= 2 { data[strong] = i == 0 ? hidden : visible }
        notebook.sample(data, band: second, at: date(-2, 15).addingTimeInterval(Double(i)))
    }
    notebook.sample([strong: visible], band: first, at: today)
    let sampled = try await notebook.calendarEntries()
    let direct = try await notebook.calendarEntries(frequency: fresh)
    let all = ActivityCalendarBrowser(entries: measured + sampled + direct)
    let combined = try await ActivityCalendarAnalysis.load(rows: all.rows, period: week, activity: activity,
                                                           notebook: notebook)
    let checks = combined.rows.filter(\.sampled)
    precondition(checks.count == 4 && combined.rows.count == report.rows.count + checks.count)
    for row in checks {
        let buckets = try await notebook.calendarRead(row.channel, during: week)
        let expected = buckets.reduce(into: ChannelActivityTotals()) { totals, bucket in
            totals.monitored += Double(bucket.checked)
            totals.active += Double(bucket.detected)
        }
        precondition(expected == row.totals)
    }
    let discovered = checks.first { $0.channel.frequency == strong }!
    precondition(discovered.lastActive == date(-2, 15).addingTimeInterval(2))
    precondition(discovered.totals == .init(monitored: 15, active: 5))
    precondition(checks.first { $0.channel.frequency == fresh }?.fraction == 0)
    precondition(checks.first { $0.channel.frequency == silent }?.totals == .init(monitored: 12, active: 12))
    precondition(checks.first { $0.channel.frequency == missing }?.limited == true)
    print("PASS  Bulk Discovery matches per-channel checks, quiet lookup, suppressed checks, exclusions and exact last detection")

    let run = UUID()
    let background = DiscoveryBand(source: source, mode: .amateurFM, lower: fresh, upper: silent,
        settings: "Band Discovery", session: run, backgroundMonitoring: true)
    let next = DiscoveryBand(source: source, mode: .amateurFM, lower: silent + 1, upper: missing,
        settings: "Band Discovery", session: run, backgroundMonitoring: true)
    let when = date(-3, 13)
    notebook.sample([strong: visible], band: background, at: when, monitoring: run)
    notebook.sample([:], band: next, at: when.addingTimeInterval(8), monitoring: run)
    notebook.sample([:], band: background, at: when.addingTimeInterval(16), monitoring: run)
    notebook.finishMonitoring(run)
    precondition(notebook.windows.filter { $0.band.session == run }.count == 2)
    let mixed = try await notebook.calendarEntries(frequency: strong)
    precondition(mixed.count == 2)
    let backgrounds = ActivityCalendarBrowser(entries: mixed, filter: .init(scope: .background))
    precondition(backgrounds.rows.first?.entries.count == 1)
    let discovery = ActivityCalendarBrowser(entries: mixed, filter: .init(scope: .discovered))
    let analysis = try await ActivityCalendarAnalysis.load(rows: discovery.rows, period: week,
                                                            activity: activity, notebook: notebook)
    precondition(analysis.rows.count == 2)
    precondition(analysis.rows.first { $0.channel.source == .discovery }?.totals == discovered.totals)
    let sweep = analysis.rows.first { $0.channel.source == .backgroundBand }!
    precondition(sweep.totals == .init(monitored: 2, active: 1) && sweep.sampled)
    let read = try await notebook.calendarRead(sweep.channel, during: week)
    precondition(read.count == 1 && read[0].checked == 2 && read[0].detected == 1)
    print("PASS  Band Discovery reuses sweep windows, filters as background and keeps separate check counts on the same dial")
}
