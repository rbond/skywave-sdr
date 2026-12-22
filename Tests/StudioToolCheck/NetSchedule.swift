import EventKit
import Foundation
@testable import SkywaveSDR

struct FixtureCalendar: NetScheduleReading {
    let status: EKAuthorizationStatus
    func authorization() -> EKAuthorizationStatus { status }
    func requestAccess() async throws { fatalError("Unexpected calendar permission request") }
    func read(preferred: String?, interval: DateInterval) async -> NetScheduleSnapshot? {
        precondition(status == .fullAccess)
        let calendar = NetCalendar(id: "mock", title: "Radio", account: "Example")
        let locations = [
            ("Evening Roundtable", "146.760- MHz Repeater (pl 107.2)"),
            ("40 Meter Net", "40 Meters – 7.275 Mhz (+/- 5 khz)"),
            ("Regional D-STAR Net", "REF003A"),
            ("Traffic Net", "14.265 MHz USB"),
            ("Linked Repeater Net", "W4ABC"),
            ("Emergency Communications Net", "COB1 145.490 - (Minus offset) 107.2 (tone) KK4ABC"),
            ("Simplex Net", "146.475 MHz")
        ]
        let now = Date.now
        let events = locations.enumerated().map { index, pair in
            let start = now.addingTimeInterval(Double(index * 3600 - 600))
            return NetOccurrence(series: "mock-\(index)", title: pair.0, location: pair.1,
                                 start: start, end: start.addingTimeInterval(3600))
        }
        return NetScheduleSnapshot(calendars: [calendar], selected: calendar.id, events: events)
    }
}
