import EventKit
import Foundation

struct NetScheduleSnapshot: Sendable {
    let calendars: [NetCalendar]
    let selected: String?
    let events: [NetOccurrence]
}

protocol NetScheduleReading: Sendable {
    func authorization() -> EKAuthorizationStatus
    func requestAccess() async throws
    func read(preferred: String?, interval: DateInterval) async -> NetScheduleSnapshot?
}

/// Keep EventKit objects on one actor. Only immutable schedule data leaves it.
/// EventKit requires full permission to fetch events. There is no write path.
actor NetCalendarReader: NetScheduleReading {
    private lazy var store = EKEventStore()

    nonisolated func authorization() -> EKAuthorizationStatus {
        EKEventStore.authorizationStatus(for: .event)
    }

    func requestAccess() async throws {
        _ = try await store.requestFullAccessToEvents()
    }

    func read(preferred: String?, interval: DateInterval) -> NetScheduleSnapshot? {
        guard authorization() == .fullAccess, !Task.isCancelled else { return nil }
        let sources = store.calendars(for: .event)
        let choices = sources.map {
            NetCalendar(id: $0.calendarIdentifier, title: $0.title, account: $0.source.title)
        }.sorted { ($0.title, $0.account) < ($1.title, $1.account) }
        guard let id = NetCalendar.selection(in: choices, preferred: preferred),
              let calendar = sources.first(where: { $0.calendarIdentifier == id }) else {
            return NetScheduleSnapshot(calendars: choices, selected: nil, events: [])
        }

        let predicate = store.predicateForEvents(withStart: interval.start, end: interval.end, calendars: [calendar])
        var events: [NetOccurrence] = []
        for event in store.events(matching: predicate) {
            guard !Task.isCancelled else { return nil }
            guard event.status != .canceled, event.calendar.calendarIdentifier == id,
                  event.startDate < interval.end, event.endDate > interval.start else { continue }
            events.append(NetOccurrence(series: event.calendarItemIdentifier, title: event.title ?? "Untitled event",
                                        location: event.location ?? "", start: event.startDate, end: event.endDate,
                                        allDay: event.isAllDay))
        }
        events.sort { ($0.start, $0.title) < ($1.start, $1.title) }
        return NetScheduleSnapshot(calendars: choices, selected: id, events: events)
    }
}
