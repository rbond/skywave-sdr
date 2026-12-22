import Foundation

/// Daily windows are local wall-clock minutes. One-time limits are absolute
/// instants, including when a clock change repeats or skips some of those minutes.
private struct MonitoringWindows {
    static let day = IndexSet(integersIn: 0..<1440)
    var minutes: IndexSet
    var start: Date?
    var end: Date?

    init(_ plan: ActivityMonitorPlan) {
        start = plan.onceStart
        end = plan.onceEnd
        minutes = plan.startMinute.map { Self.window($0, plan.endMinute) } ?? Self.day
        if plan.isBandDiscovery, !plan.ranges.isEmpty,
           plan.ranges.allSatisfy({ $0.patrol?.scheduled == true }) {
            var open = IndexSet()
            for range in plan.ranges {
                guard let band = range.patrol, let from = band.minute(band.from),
                      let to = band.minute(band.until) else { continue }
                open.formUnion(Self.window(from, to))
            }
            minutes.formIntersection(open)
        }
    }

    static func window(_ a: Int, _ b: Int) -> IndexSet {
        guard (0..<1440).contains(a), (0..<1440).contains(b), a != b else { return [] }
        if a < b { return IndexSet(integersIn: a..<b) }
        return IndexSet(integersIn: a..<1440).union(IndexSet(integersIn: 0..<b))
    }

    func next(from date: Date, calendar: Calendar) -> Date? {
        guard let first = minutes.first else { return nil }
        var candidate = max(start ?? date, date)
        let limit = end ?? .distantFuture
        while candidate < limit {
            let local = calendar.dateComponents([.hour, .minute], from: candidate)
            guard let hour = local.hour, let minute = local.minute else { return nil }
            let current = hour * 60 + minute
            if minutes.contains(current) { return candidate }
            let next = minutes.integerGreaterThan(current) ?? (1440 + first)
            guard let base = calendar.dateInterval(of: .minute, for: candidate)?.start else { return nil }
            let target = base.addingTimeInterval(Double(next - current) * 60)
            // Re-evaluate at each timezone transition. Searching only for the
            // start clock time would miss a window already open after the jump.
            if let change = calendar.timeZone.nextDaylightSavingTimeTransition(after: candidate),
               change > candidate, change < target {
                candidate = change
            } else {
                guard target > candidate else { return nil }
                candidate = target
            }
        }
        return nil
    }
}

/// A transient description of this visit. The receiver owns the deadline.
/// Opening Live, switching tabs and starting a new history segment never reset it.
struct MonitorOperation: Equatable, Sendable {
    enum Transition: Equatable, Sendable { case band, slice, windowEnd, channel }
    let end: ContinuousClock.Instant?
    let transition: Transition?
    static let hold = Self(end: nil, transition: nil)
    // With channel scanning an active signal can extend the visit.
    static let channels = Self(end: nil, transition: .channel)

    func secondsLeft(at now: ContinuousClock.Instant) -> Int? {
        guard let end else { return nil }
        let remaining = (end - now).components
        return max(0, Int(remaining.seconds) + (remaining.attoseconds > 0 ? 1 : 0))
    }

    static func survey(_ plan: ActivityMonitorPlan, targets: [ActivityMonitorPlan.Target], index: Int,
                       start: ContinuousClock.Instant, end: ContinuousClock.Instant,
                       date: Date, calendar: Calendar = .current) -> Self {
        guard targets.count > 1, let slice = targets[index].slice else { return .hold }
        // A closing schedule or local range window can end a visit before
        // its normal dwell. Reuse the scheduler's DST-aware minute search.
        var closed = MonitoringWindows(plan)
        closed.start = nil
        closed.end = nil
        if let band = slice.patrol, band.scheduled, let from = band.minute(band.from), let to = band.minute(band.until) {
            closed.minutes.formIntersection(MonitoringWindows.window(from, to))
        }
        closed.minutes = MonitoringWindows.day.subtracting(closed.minutes)
        let limit = min(plan.onceEnd ?? .distantFuture, closed.next(from: date, calendar: calendar) ?? .distantFuture)
        let proposed = date.addingTimeInterval(slice.dwell)
        let change = min(proposed, limit)
        let deadline = limit < proposed ? start + .seconds(max(0, limit.timeIntervalSince(date))) : end
        guard plan.scheduled(at: change, calendar: calendar) else {
            return Self(end: deadline, transition: .windowEnd)
        }
        for offset in 1..<targets.count {
            guard let next = targets[(index + offset) % targets.count].slice,
                  next.patrol?.active(at: change, calendar: calendar) != false else { continue }
            return Self(end: deadline, transition: next.requested == slice.requested ? .slice : .band)
        }
        // All other ranges are outside their windows. Another pass over
        // the same tuning is not a band change.
        return .hold
    }
}

extension ActivityMonitorPlan {
    var scheduleLabel: String {
        if let start = onceStart, let end = onceEnd {
            let same = Calendar.current.isDate(start, inSameDayAs: end)
            return start.formatted(date: .abbreviated, time: .shortened) + " – " +
                end.formatted(date: same ? .omitted : .abbreviated, time: .shortened)
        }
        guard let startMinute else { return "Continuous" }
        return String(format: "Daily %02d:%02d – %02d:%02d", startMinute / 60, startMinute % 60, endMinute / 60, endMinute % 60)
    }

    func expired(at date: Date) -> Bool { onceEnd.map { $0 <= date } ?? false }

    /// Endpoints are half-open, so back-to-back plans can share the SDR.
    func scheduled(at date: Date, calendar: Calendar = .current) -> Bool {
        if let start = onceStart, date < start { return false }
        if expired(at: date) { return false }
        if let startMinute {
            let minute = calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
            let open = startMinute < endMinute ? startMinute <= minute && minute < endMinute :
                startMinute > endMinute && (minute >= startMinute || minute < endMinute)
            if !open { return false }
        }
        return !isBandDiscovery || ranges.contains { $0.patrol?.active(at: date, calendar: calendar) ?? true }
    }

    func nextStart(after date: Date, calendar: Calendar = .current) -> Date? {
        MonitoringWindows(self).next(from: date, calendar: calendar)
    }

    func overlaps(_ other: Self, from date: Date = .now, calendar: Calendar = .current) -> Bool {
        guard receiverID == other.receiverID else { return false }
        var shared = MonitoringWindows(self)
        let right = MonitoringWindows(other)
        shared.minutes.formIntersection(right.minutes)
        shared.start = max(shared.start ?? date, right.start ?? date)
        shared.end = min(shared.end ?? .distantFuture, right.end ?? .distantFuture)
        return shared.next(from: date, calendar: calendar) != nil
    }

    func validateSchedule() throws {
        if onceStart != nil || onceEnd != nil {
            guard let start = onceStart, let end = onceEnd, startMinute == nil, start < end else {
                throw RadioError.message("Choose an end date and time after the start.")
            }
        }
        if let startMinute, !(0..<1440).contains(startMinute) || !(0..<1440).contains(endMinute) || startMinute == endMinute {
            throw RadioError.message("Choose different daily start and end times.")
        }
        if isBandDiscovery && !ranges.isEmpty && nextStart(after: onceStart ?? .now) == nil {
            throw RadioError.message("No patrol window is open during this schedule. Adjust the times or a band’s local window.")
        }
    }
}
