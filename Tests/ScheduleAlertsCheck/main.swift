import Foundation

func utc(_ value: String) -> Date { try! Date.ISO8601FormatStyle().parse(value) }

let kp = NOAASpaceWeather.Index.kp
let now = utc("2026-11-07T21:05:00Z")
let feed = Data("""
    [
      {"time_tag":"2026-11-07T21:00:00","Kp":4.00},
      {"time_tag":"2026-11-07T12:00:00","Kp":6.00},
      {"time_tag":"2026-11-07T18:00:00","Kp":5.33}
    ]
    """.utf8)
let readings = try NOAASpaceWeather.decodeIndex(kp, data: feed, now: now)
let qualifying = utc("2026-11-07T18:00:00Z")
precondition(readings.last?.value == 4)
precondition(kp.pendingAlerts(in: readings, threshold: 15, after: nil, excluding: [], now: now).map(\.time) == [qualifying])
precondition(kp.pendingAlerts(in: readings, threshold: 15, after: nil, excluding: [qualifying], now: now).isEmpty)
precondition(kp.pendingAlerts(in: readings, threshold: 15, after: qualifying, excluding: [], now: now).isEmpty)

let friday = utc("2026-11-06T00:00:00Z")
let sunday = utc("2026-11-08T00:00:00Z")
let overnight = ShortwaveBroadcast(id: 1, frequency: 5_845_000, startMinute: 23 * 60, endMinute: 60,
                                   firstDay: friday, lastDay: sunday, weekdays: "6", broadcaster: "Test",
                                   site: "", languages: [], target: "", zones: [], modulation: "D")
let lateSaturday = utc("2026-11-07T00:59:59Z")
precondition(overnight.hasRemainingAirtime(at: friday))
precondition(overnight.isOnAir(at: lateSaturday) && overnight.hasRemainingAirtime(at: lateSaturday))
precondition(!overnight.hasRemainingAirtime(at: utc("2026-11-07T01:00:00Z")))
precondition(!overnight.hasRemainingAirtime(at: sunday))

print("PASS: Kp catch-up and deduplication, plus shortwave expiry across UTC midnight and non-broadcast days")
