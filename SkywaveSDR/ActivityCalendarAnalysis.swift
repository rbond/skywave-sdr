import Foundation

/// One row per source, mode and receiver setup. Measured time and Discovery
/// checks have different denominators and are never added together.
struct ActivityCalendarAnalysis: Sendable {
    let rows: [Row]
    let insights: [Insight]

    struct Row: Identifiable, Sendable {
        let station: PinnedStation
        let channel: ActivityHistoryChannel
        let hours: [ChannelActivityTotals]
        let totals: ChannelActivityTotals
        let lastActive: Date?
        let peakHour: Int?
        var id: ActivityHistoryChannel { channel }
        var sampled: Bool { channel.source.countsChecks }
        var fraction: Double? { totals.monitored > 0 ? totals.active / totals.monitored : nil }
        var limited: Bool { totals.monitored < minimum }
        var score: Double { score(for: totals) }

        // Discount tiny samples for ranking only. Display the actual proportion.
        fileprivate var minimum: Double { sampled ? 10 : 60 }
        fileprivate func score(for value: ChannelActivityTotals) -> Double {
            value.active / (value.monitored + minimum)
        }

        fileprivate init(station: PinnedStation, channel: ActivityHistoryChannel, summary: Summary) {
            self.station = station
            self.channel = channel
            hours = summary.hours
            totals = hours.reduce(into: ChannelActivityTotals()) { $0.add($1) }
            lastActive = summary.lastActive
            let minimum: Double = channel.source.countsChecks ? 10 : 60
            peakHour = hours.indices.filter { summary.hours[$0].active > 0 }.max { a, b in
                let l = summary.hours[a], r = summary.hours[b]
                return l.active / (l.monitored + minimum) < r.active / (r.monitored + minimum)
            }
        }
    }

    struct Insight: Identifiable, Sendable {
        enum Kind: CaseIterable, Sendable { case weekly, new, recurring, bestTime, unusual, quiet }
        let kind: Kind
        let row: Row
        let title: String
        let detail: String
        let symbol: String
        var id: Kind { kind }
    }

    /// All aggregation runs outside the UI actor. Only fetch the data sources
    /// requested by the existing band, profile, source and search filters.
    static func load(rows: [ActivityCalendarBrowser.Row], period: DateInterval, activity: ChannelActivityLog,
                     notebook: DiscoveryNotebook, calendar: Calendar = .current) async throws -> Self {
        let dates = Dates(period, calendar: calendar)
        var stations = [ActivityHistoryChannel: PinnedStation]()
        for row in rows {
            for entry in row.entries { stations[entry.channel] = row.station }
        }
        let channels = Set(stations.keys)
        let measured = channels.filter { !$0.source.countsChecks }
        let discovery = channels.subtracting(measured)
        let series = try await activity.readSeries(measured, during: dates.read)
        try Task.checkCancellation()
        let windows = discovery.isEmpty ? [] : try await notebook.calendarSnapshot()
        try Task.checkCancellation()
        var summaries = try sampledSummaries(discovery, windows: windows, dates: dates)
        var moments = [Date: Moment]()
        for (channel, stream) in series {
            try Task.checkCancellation()
            var summary = Summary()
            summary.activeBefore = stream.activeBefore
            for bucket in stream.buckets {
                let time = moments[bucket.start] ?? dates.moment(bucket.start)
                moments[bucket.start] = time
                summary.add(bucket.totals, at: time, heard: bucket.start)
            }
            summaries[channel] = summary
        }
        let sorted = stations.keys.sorted {
            ($0.frequency, $0.mode.rawValue, $0.source.rawValue, $0.receiverID) <
            ($1.frequency, $1.mode.rawValue, $1.source.rawValue, $1.receiverID)
        }
        var results = [Row]()
        var highlights = Highlights(days: dates.days)
        for channel in sorted {
            try Task.checkCancellation()
            let summary = summaries[channel] ?? Summary()
            let row = Row(station: stations[channel]!, channel: channel, summary: summary)
            results.append(row)
            highlights.consider(row, summary)
        }
        return Self(rows: results, insights: highlights.insights)
    }
}

private extension ActivityCalendarAnalysis {
    /// Compare the last seven local dates of the selection (or fewer for a
    /// shorter selection) with the same number of dates immediately before.
    struct Dates {
        let calendar: Calendar
        let selected: DateInterval
        let days: Int
        let recent: Date
        let previous: Date
        var read: DateInterval { DateInterval(start: min(selected.start, previous), end: selected.end) }

        init(_ selected: DateInterval, calendar: Calendar) {
            self.selected = selected
            self.calendar = calendar
            let count = calendar.dateComponents([.day], from: selected.start, to: selected.end).day ?? 1
            days = min(7, max(1, count))
            recent = max(selected.start, calendar.date(byAdding: .day, value: -days, to: selected.end) ?? selected.start)
            previous = calendar.date(byAdding: .day, value: -days, to: recent) ?? recent
        }

        func moment(_ date: Date) -> Moment {
            Moment(day: calendar.startOfDay(for: date), hour: calendar.component(.hour, from: date),
                   selected: date >= selected.start, recent: date >= recent,
                   previous: date >= previous && date < recent)
        }
    }

    struct Moment {
        let day: Date
        let hour: Int
        let selected: Bool
        let recent: Bool
        let previous: Bool
    }

    struct Summary {
        var hours = Array(repeating: ChannelActivityTotals(), count: 24)
        var recent = ChannelActivityTotals()
        var previous = ChannelActivityTotals()
        var activeBefore = false
        var lastActive: Date?
        var activeDays = [Int: Set<Date>]()

        mutating func add(_ value: ChannelActivityTotals, at time: Moment, heard: Date? = nil) {
            if time.recent { recent.add(value) }
            if time.previous { previous.add(value) }
            if time.selected {
                hours[time.hour].add(value)
                if value.active > 0, let heard {
                    lastActive = max(lastActive ?? heard, heard)
                    activeDays[time.hour, default: []].insert(time.day)
                }
            } else if value.active > 0 { activeBefore = true }
        }

        mutating func addCoverage(_ coverage: Self) {
            for hour in hours.indices { hours[hour].add(coverage.hours[hour]) }
            recent.add(coverage.recent)
            previous.add(coverage.previous)
        }
    }

    /// A wide Discovery visit can cover thousands of channels. Register two
    /// changes per covered range, then sweep the sorted frequencies once.
    /// Only actual detections and suppressions need per-signal work.
    static func sampledSummaries(_ channels: Set<ActivityHistoryChannel>, windows: [DiscoveryCalendarWindow],
                                 dates: Dates) throws -> [ActivityHistoryChannel: Summary] {
        guard !channels.isEmpty else { return [:] }
        let targets = Dictionary(grouping: channels) {
            DiscoveryCalendarWindow.Group(receiver: $0.receiverID, mode: $0.mode, source: $0.source)
        }
        let groups = Dictionary(grouping: windows, by: \.group)
        var result = [ActivityHistoryChannel: Summary]()
        for (key, requested) in targets {
            let sorted = requested.sorted { $0.frequency < $1.frequency }
            let indices = Dictionary(uniqueKeysWithValues: sorted.enumerated().map { ($0.element.frequency, $0.offset) })
            var summaries = Array(repeating: Summary(), count: sorted.count)
            var changes = Array(repeating: [(Moment, Double)](), count: sorted.count + 1)

            func lowerBound(_ hz: Int) -> Int {
                var lo = 0, hi = sorted.count
                while lo < hi {
                    let mid = (lo + hi) / 2
                    if sorted[mid].frequency < hz { lo = mid + 1 } else { hi = mid }
                }
                return lo
            }

            for window in groups[key] ?? [] where window.start < dates.selected.end {
                try Task.checkCancellation()
                let time = dates.moment(window.start)
                if window.start >= dates.read.start {
                    let upper = lowerBound(Int(window.band.upper) + 1)
                    var cursor = lowerBound(Int(window.band.lower))
                    func cover(to end: Int) {
                        guard cursor < end else { return }
                        changes[cursor].append((time, Double(window.checks)))
                        changes[end].append((time, -Double(window.checks)))
                    }
                    for exclusion in (window.band.exclusions ?? []).sorted(by: { $0.lower < $1.lower }) {
                        cover(to: min(upper, lowerBound(Int(exclusion.lower))))
                        cursor = max(cursor, lowerBound(Int(exclusion.upper) + 1))
                        if cursor >= upper { break }
                    }
                    cover(to: upper)
                }
                for (frequency, signal) in window.signals {
                    guard let index = indices[frequency] else { continue }
                    let checked = window.checked(frequency)
                    let detected = min(checked, signal.detections)
                    if window.start < dates.read.start {
                        if detected > 0 { summaries[index].activeBefore = true }
                        continue
                    }
                    // The sweep adds all nominal checks. Remove only the
                    // in-band checks suppressed for this particular signal.
                    guard window.band.span.contains(frequency),
                          window.band.exclusions?.contains(where: { $0.lower <= frequency && frequency <= $0.upper }) != true
                    else { continue }
                    let adjustment = ChannelActivityTotals(monitored: Double(checked - window.checks), active: Double(detected))
                    summaries[index].add(adjustment, at: time, heard: signal.lastActive)
                }
            }

            var coverage = Summary()
            for i in sorted.indices {
                try Task.checkCancellation()
                for (time, delta) in changes[i] {
                    coverage.add(ChannelActivityTotals(monitored: delta), at: time)
                }
                summaries[i].addCoverage(coverage)
                result[sorted[i]] = summaries[i]
            }
        }
        return result
    }
}

private extension ActivityCalendarAnalysis {
    struct Highlights {
        let days: Int
        private var winners = [Insight.Kind: (score: Double, insight: Insight)]()
        var insights: [Insight] { Insight.Kind.allCases.compactMap { winners[$0]?.insight } }

        init(days: Int) { self.days = days }

        private mutating func record(_ kind: Insight.Kind, _ row: Row, _ score: Double, _ title: String,
                                     _ symbol: String, detail: @autoclosure () -> String) {
            guard score > (winners[kind]?.score ?? 0) else { return }
            winners[kind] = (score, Insight(kind: kind, row: row, title: title, detail: detail(), symbol: symbol))
        }

        mutating func consider(_ row: Row, _ summary: Summary) {
            let recent = summary.recent, previous = summary.previous
            let span = days == 1 ? "day" : "\(days) days"
            let unit = row.sampled ? "checks" : "observed time"
            func share(_ value: ChannelActivityTotals) -> String {
                (value.active / value.monitored).formatted(.percent.precision(.fractionLength(0...1)))
            }
            func hour(_ value: Int) -> String { String(format: "%02d:00", value) }

            if recent.monitored >= row.minimum {
                record(.weekly, row, row.score(for: recent), "Most active", "chart.bar.fill",
                       detail: "Active for \(share(recent)) of \(unit) in the final \(span) of the selection.")
                if previous.monitored >= row.minimum {
                    let change = recent.active / recent.monitored - previous.active / previous.monitored
                    if recent.active == 0 {
                        record(.quiet, row, row.score(for: previous), "Gone quiet", "speaker.slash",
                               detail: "No signal in the final \(span), down from \(share(previous)) of \(unit) in the preceding \(span).")
                    } else if change >= 0.2 {
                        record(.unusual, row, change, "Unusually active", "arrow.up.right",
                               detail: "Up to \(share(recent)) of \(unit) in the final \(span), from \(share(previous)) in the preceding \(span).")
                    }
                }
            }
            guard !row.limited, let peak = row.peakHour else { return }
            if !summary.activeBefore {
                record(.new, row, row.score, "Newly active", "sparkles",
                       detail: "First heard in this period within the retained history for this source.")
            }
            for h in summary.activeDays.keys.sorted() {
                let count = summary.activeDays[h]?.count ?? 0
                if count >= 3 {
                    record(.recurring, row, Double(count) + row.score(for: row.hours[h]), "Recurring activity", "repeat",
                           detail: "Signal during the \(hour(h)) hour on \(count) different dates.")
                }
            }
            let best = row.hours[peak]
            if best.monitored >= row.minimum {
                record(.bestTime, row, row.score(for: best), "Best time to listen", "clock",
                       detail: "Active for \(share(best)) of \(unit) during the \(hour(peak)) hour.")
            }
        }
    }
}
