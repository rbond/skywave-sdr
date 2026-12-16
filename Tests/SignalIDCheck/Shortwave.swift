import Foundation
@testable import SkywaveSDR

func checkShortwave(_ row: LiveSignalRow, at now: Date) throws {
    let station = row.hint.stations.first!
    let source = DiscoverySource(key: "rtl", receiver: "Test", setup: DiscoverySetup())
    let band = DiscoveryBand(source: source, mode: .shortwaveAM, lower: 9_000_000, upper: 10_000_000,
                             settings: "", session: nil)
    let prior = now.addingTimeInterval(-86400)
    var window = DiscoveryWindow(start: prior, band: band)
    for margin in [7.0, 8, 9, 50] {
        let reading = DiscoveryReading(margin: margin, narrow: true, visible: margin < 50)
        window.observe([station.frequency: reading], at: prior)
    }
    let history = ShortwaveHistory([window, window], source: source, at: now)
    precondition(history.priorDays[station.frequency]?.count == 1)
    precondition(history.hours.count == 1 && history.hours[0].mean == 8)
    precondition(history.bands.first?.id == "9–10 MHz" && history.bands[0].samples == 6)
    let other = DiscoverySource(key: "rsp", receiver: "Other", setup: source.setup)
    precondition(ShortwaveHistory([window], source: other, at: now).hours.isEmpty)
    precondition(ShortwaveHistory([window], source: source, at: now.addingTimeInterval(36 * 86400)).bands.isEmpty)
    let stronger = ShortwaveBroadcast(id: 1, frequency: 9_600_000, startMinute: 0, endMinute: 1440,
        firstDay: station.firstDay, lastDay: station.lastDay, weekdays: "1234567", broadcaster: "Other",
        site: "Site", languages: [], target: "", zones: [], modulation: "D", powerKW: 500)
    let picks = ShortwavePick.rank([station, stronger], at: now, listener: nil, history: history)
    precondition(picks.first?.id == stronger.id && picks.last?.days == 1)
    precondition(ShortwavePick.ordered(picks, live: [station.id: row], liveOnly: false).first?.id == station.id)
    precondition(ShortwavePick.ordered(picks, live: [:], liveOnly: true).isEmpty)
    precondition(ShortwavePick.rank([station], at: now.addingTimeInterval(86400), listener: nil, history: history).isEmpty)
    let clock = try Date.ISO8601FormatStyle().parse("2026-12-15T23:45:00Z")
    let midnight = ShortwaveSchedule.utc.startOfDay(for: clock).addingTimeInterval(86400)
    func upcoming(_ minute: Int, day: String = "1234567") -> ShortwaveBroadcast {
        ShortwaveBroadcast(id: minute, frequency: 9_580_000, startMinute: minute, endMinute: 120,
            firstDay: midnight, lastDay: midnight, weekdays: day, broadcaster: "Tomorrow", site: "Station",
            languages: [], target: "", zones: [], modulation: "D")
    }
    let later = ShortwaveStart.nextHour([upcoming(0), upcoming(45), upcoming(46), upcoming(10, day: "1")], at: clock)
    precondition(later.map(\.id) == [0, 45] && later.first?.start == midnight)
    precondition(ShortwavePick.nearby(picks, hz: 9_581_000).isEmpty)
    precondition(ShortwavePick.nearby(picks, hz: 9_583_000).first?.id == station.id)
    precondition(ShortwavePick.nearby(picks, hz: 9_583_001).isEmpty)
    let guide = row.hint.scheduleID!
    var lost = row
    lost.signal.saved = SignalMeasurements()
    lost.signal.margin = 50
    let evidence = ShortwavePick.evidence([lost, row, lost], guide: guide)
    precondition(evidence[station.id]?.isLive == true && ShortwavePick.evidence([row], guide: UUID()).isEmpty)
    let recent = ShortwavePick.ordered(picks, live: [station.id: lost], liveOnly: true)
    precondition(recent.count == 1 && recent[0].reception(lost).contains("Recently lost"))
    var stable = row
    stable.signal.last = stable.signal.first.addingTimeInterval(20)
    stable.trail.margins = Array(repeating: 28, count: 18)
    precondition(recent[0].reception(stable) == "High")
    print("PASS: UTC midnight starts, 1–3 kHz bounds, recent fades, current evidence and reception confidence")
    var prefs = DiscoveryPreferences()
    precondition(prefs.acceptsArrival(station))
    prefs.arrivalStations = [stronger.broadcaster]
    prefs.onlySelectedArrivals = true
    let copy = try JSONDecoder().decode(DiscoveryPreferences.self, from: JSONEncoder().encode(prefs))
    precondition(!copy.acceptsArrival(station) && copy.acceptsArrival(stronger))
    for date in ["2026-12-21T12:00:00Z", "2026-06-21T12:00:00Z", "2026-03-20T00:00:00Z"] {
        let sun = ShortwaveSun(try Date.ISO8601FormatStyle().parse(date))
        for lon in stride(from: -180.0, through: 180.0, by: 15) {
            let point = SpectrumLocation(latitude: sun.boundary(at: lon), longitude: lon)
            precondition(abs(sun.elevation(point)) < 1e-6 && sun.twilight(point))
        }
    }
    print("PASS: shortwave ranking, receiver isolation, measured history, station filters and seasonal gray line")
}
