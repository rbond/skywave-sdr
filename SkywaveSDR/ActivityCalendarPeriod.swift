import Foundation

enum ActivityCalendarTab: String, CaseIterable {
    case channel = "Channel Activity"
    case band = "Band Activity"
    case active = "Most Active"
    case insights = "Insights"
}

/// Inclusive local dates in the controls, half-open local days in storage.
/// Daylight saving changes can make a day longer or shorter than 24 hours.
struct ActivityCalendarPeriod: Equatable {
    enum Preset: String, CaseIterable {
        case today = "Today", week = "7 days", month = "30 days", quarter = "90 days", custom = "Custom"
        var length: Int? {
            switch self {
            case .today: 1
            case .week: 7
            case .month: 30
            case .quarter: 90
            case .custom: nil
            }
        }
    }

    var preset: Preset = .week
    var page = 0
    var custom: ClosedRange<Date>?

    func dates(at now: Date, retention: ActivityHistoryRetention, calendar: Calendar = .current) -> ClosedRange<Date> {
        let today = calendar.startOfDay(for: now)
        let first = ChannelActivityLog.retentionStart(at: now, calendar: calendar, retention: retention)
        if preset == .custom, let custom {
            let start = min(today, max(first, calendar.startOfDay(for: custom.lowerBound)))
            let end = min(today, max(start, calendar.startOfDay(for: custom.upperBound)))
            return start...end
        }
        let count = preset.length ?? 7
        let offset = min(max(page, 0), (retention.rawValue - 1) / count) * count
        let end = calendar.date(byAdding: .day, value: -offset, to: today) ?? today
        let start = calendar.date(byAdding: .day, value: 1 - count, to: end) ?? first
        return max(first, start)...end
    }

    func interval(at now: Date, retention: ActivityHistoryRetention, calendar: Calendar = .current) -> DateInterval {
        let dates = dates(at: now, retention: retention, calendar: calendar)
        let end = calendar.date(byAdding: .day, value: 1, to: dates.upperBound) ?? dates.upperBound
        return DateInterval(start: dates.lowerBound, end: end)
    }

    func days(at now: Date, retention: ActivityHistoryRetention, calendar: Calendar = .current) -> [Date] {
        let dates = dates(at: now, retention: retention, calendar: calendar)
        let count = calendar.dateComponents([.day], from: dates.lowerBound, to: dates.upperBound).day ?? 0
        return (0...count).compactMap { calendar.date(byAdding: .day, value: -$0, to: dates.upperBound) }
    }

    mutating func showWeek(containing date: Date, at now: Date, retention: ActivityHistoryRetention,
                           calendar: Calendar = .current) {
        let ago = calendar.dateComponents([.day], from: calendar.startOfDay(for: date),
                                          to: calendar.startOfDay(for: now)).day ?? 0
        self = Self(page: min((retention.rawValue - 1) / 7, max(0, ago / 7)))
    }
}
