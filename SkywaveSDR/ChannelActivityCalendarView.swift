import SwiftUI

struct ChannelActivityCalendarView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    @ObservedObject private var activity: ChannelActivityLog
    @ObservedObject private var inbox: TransmissionInbox
    @State private var station: PinnedStation.ID?
    @State private var weeksBack = 0
    @State private var selectedHour: Hour?
    @State private var review: TransmissionInboxFilter?
    @State private var snapshot: Snapshot?
    @State private var readError: String?

    init(session: RadioSession) {
        self.session = session
        activity = session.channelActivity
        inbox = session.transmissionInbox
    }

    private struct Hour: Hashable {
        let day: Date
        let hour: Int
    }

    private struct Scope: Equatable {
        let station: PinnedStation.ID
        let period: DateInterval
    }

    private struct LoadID: Equatable {
        let scope: Scope?
        let revision: Int
    }

    private struct Snapshot {
        let scope: Scope
        let totals: [Hour: ChannelActivityTotals]
    }

    private var calendar: Calendar { .current }

    private var days: [Date] {
        let today = calendar.startOfDay(for: .now)
        return (0..<7).compactMap { calendar.date(byAdding: .day, value: $0 - 6 - weeksBack * 7, to: today) }
    }

    private var scope: Scope? {
        guard let station, let first = days.first, let last = days.last,
              let end = calendar.date(byAdding: .day, value: 1, to: last) else { return nil }
        return Scope(station: station, period: DateInterval(start: first, end: end))
    }

    private var totals: [Hour: ChannelActivityTotals] {
        guard let snapshot, snapshot.scope == scope else { return [:] }
        return snapshot.totals
    }

    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 10 : 16) {
            header
            if session.pinnedStations.isEmpty {
                ContentUnavailableView("No Pinned Channels", systemImage: "pin",
                                       description: Text("Pin a frequency in Receiver Desk or a channel list, then run Scan My Pins to build its activity history."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                toolbar.studioToolPanel(studio)
                heatmap.studioToolPanel(studio, padding: 0)
                legend
                if let issue = readError ?? activity.error {
                    Label(issue, systemImage: "exclamationmark.circle")
                        .font(.callout).foregroundStyle(.orange)
                }
                detail
                Spacer(minLength: 0)
            }
        }
        .padding(studio ? 14 : 22)
        .frame(minWidth: 870, minHeight: 560)
        .onChange(of: session.pinnedStations.map(\.id), initial: true) { _, ids in
            if station.map(ids.contains) != true {
                station = ids.first
                selectedHour = nil
            }
        }
        .onChange(of: station) { _, _ in selectedHour = nil }
        .task(id: LoadID(scope: scope, revision: activity.revision)) { await load() }
        .task { await inbox.reload() }
        .sheet(item: $review) { filter in
            VStack(spacing: 0) {
                TransmissionInboxView(inbox: inbox, filter: filter)
                HStack {
                    Spacer()
                    Button("Done") { review = nil }.keyboardShortcut(.defaultAction)
                }
                .padding([.horizontal, .bottom], 20)
            }
            .studioDetailCanvas(studio)
        }
        .studioToolWindow()
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 13) {
            if studio {
                StudioToolHeading(title: "Channel Activity Calendar", symbol: "calendar",
                                  subtitle: "Hourly activity recorded while scanning your pins")
            } else {
                Image(systemName: "calendar")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.cyan)
                    .frame(width: 48, height: 48)
                    .background(.cyan.opacity(0.13), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Channel Activity Calendar").font(.title2.bold())
                    Text("See when a pinned channel is active based on what your receiver checked.")
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if session.activeBand == .pins {
                Label("Logging Scan My Pins", systemImage: "circle.fill")
                    .font(.caption).foregroundStyle(.green)
            }
        }
    }

    private var toolbar: some View {
        HStack {
            Picker("Pinned Channel", selection: $station) {
                ForEach(session.pinnedStations) { pin in
                    Text("\(pin.name) · \(pin.frequencyLabel)").tag(Optional(pin.id))
                }
            }
            .frame(maxWidth: 345)
            Spacer()
            Button {
                weeksBack += 1
                selectedHour = nil
            } label: {
                Label("Previous 7 Days", systemImage: "chevron.left").labelStyle(.iconOnly)
            }
            Text(weekLabel).font(.subheadline.monospacedDigit()).frame(minWidth: 145)
            Button {
                weeksBack -= 1
                selectedHour = nil
            } label: {
                Label("Next 7 Days", systemImage: "chevron.right").labelStyle(.iconOnly)
            }
            .disabled(weeksBack == 0)
            Button("Latest") {
                weeksBack = 0
                selectedHour = nil
            }
            .disabled(weeksBack == 0)
        }
    }

    private var weekLabel: String {
        guard let first = days.first, let last = days.last else { return "" }
        return "\(first.formatted(.dateTime.month(.abbreviated).day())) – \(last.formatted(.dateTime.month(.abbreviated).day()))"
    }

    private var heatmap: some View {
        VStack(spacing: 4) {
            HStack(spacing: 3) {
                Text("Local time").foregroundStyle(.secondary)
                    .frame(width: 98, alignment: .leading)
                ForEach(0..<24, id: \.self) { hour in
                    Group {
                        if hour.isMultiple(of: 3) {
                            Text(String(format: "%02d", hour))
                        } else {
                            Color.clear
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
                }
            }
            .font(.caption.monospacedDigit())
            .frame(height: 16)
            ForEach(days, id: \.self) { day in
                HStack(spacing: 3) {
                    Text(day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                        .font(.caption.monospacedDigit())
                        .frame(width: 98, alignment: .leading)
                    ForEach(0..<24, id: \.self) { hour in
                        cell(Hour(day: day, hour: hour))
                    }
                }
            }
        }
        .padding(12)
        .background(.quaternary.opacity(studio ? 0 : 0.20), in: RoundedRectangle(cornerRadius: 10))
    }

    private func cell(_ hour: Hour) -> some View {
        let value = totals[hour] ?? ChannelActivityTotals()
        let selected = selectedHour == hour
        return Button {
            selectedHour = hour
        } label: {
            RoundedRectangle(cornerRadius: 4)
                .fill(color(for: value))
                .overlay {
                    if value.active > 0 {
                        Circle().fill(.primary.opacity(0.75)).frame(width: 4, height: 4)
                    }
                }
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 4).strokeBorder(.primary, lineWidth: 1.5)
                    }
                }
                .frame(height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(hourLabel(hour))
        .accessibilityValue(summary(value))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("\(hourLabel(hour)) · \(summary(value))")
    }

    private func color(for value: ChannelActivityTotals) -> Color {
        guard value.monitored > 0 else { return .secondary.opacity(0.10) }
        guard value.active > 0 else { return .secondary.opacity(0.36) }
        return .cyan.opacity(0.36 + 0.55 * min(1, value.active / value.monitored))
    }

    private var legend: some View {
        HStack(spacing: 15) {
            swatch("Not checked", color: .secondary.opacity(0.10))
            swatch("Checked, quiet", color: .secondary.opacity(0.36))
            swatch("Signal detected", color: .cyan.opacity(0.65), dot: true)
            Spacer()
            Text("Brighter cells had activity for more of the time checked.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func swatch(_ text: String, color: Color, dot: Bool = false) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 3)
                .fill(color)
                .frame(width: 16, height: 14)
                .overlay {
                    if dot { Circle().fill(.primary).frame(width: 4, height: 4) }
                }
                .accessibilityHidden(true)
            Text(text).font(.caption)
        }
    }

    @ViewBuilder
    private var detail: some View {
        if let hour = selectedHour, let station {
            let value = totals[hour] ?? ChannelActivityTotals()
            let filter = TransmissionInboxFilter(station: station, intervals: intervals(for: hour),
                                                 title: hourLabel(hour))
            let count = inbox.clips.filter(filter.includes).count
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(hourLabel(hour)).font(.headline)
                    Text(summary(value)).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if count > 0 {
                    Button("Review \(count) \(count == 1 ? "Clip" : "Clips")", systemImage: "tray") { review = filter }
                        .buttonStyle(.borderedProminent)
                } else {
                    Text("No saved Inbox clips").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .background(.quaternary.opacity(studio ? 0 : 0.2), in: RoundedRectangle(cornerRadius: 8))
            .studioToolPanel(studio, padding: 0)
        } else {
            Text("Select an hour for checked time, detected activity, and any saved clips. Only Scan My Pins contributes to this calendar.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func hourLabel(_ hour: Hour) -> String {
        let day = hour.day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        return "\(day) · \(String(format: "%02d:00", hour.hour))"
    }

    private func summary(_ value: ChannelActivityTotals) -> String {
        guard value.monitored > 0 else { return "Not checked" }
        if value.active == 0 { return "\(timeLabel(value.monitored)) checked · quiet" }
        let share = min(1, value.active / value.monitored).formatted(.percent.precision(.fractionLength(0)))
        return "\(timeLabel(value.monitored)) checked · \(timeLabel(value.active)) active (\(share) of checked time)"
    }

    private func timeLabel(_ seconds: TimeInterval) -> String {
        if seconds < 1 { return seconds < 0.05 ? "<0.1 s" : String(format: "%.1f s", seconds) }
        let total = Int(seconds.rounded(.down))
        if total >= 60 { return "\(total / 60) min \(total % 60) s" }
        return "\(total) s"
    }

    private func intervals(for hour: Hour) -> [DateInterval] {
        guard let day = calendar.dateInterval(of: .day, for: hour.day) else { return [] }
        var intervals: [DateInterval] = []
        var cursor = day.start
        while cursor < day.end, let interval = calendar.dateInterval(of: .hour, for: cursor), interval.end > cursor {
            if calendar.component(.hour, from: cursor) == hour.hour { intervals.append(interval) }
            cursor = interval.end
        }
        return intervals
    }

    private func load() async {
        readError = nil
        guard let scope else { snapshot = nil; return }
        do {
            let buckets = try await activity.read(scope.station, during: scope.period)
            guard !Task.isCancelled else { return }
            var totals: [Hour: ChannelActivityTotals] = [:]
            for bucket in buckets {
                let key = Hour(day: calendar.startOfDay(for: bucket.start),
                               hour: calendar.component(.hour, from: bucket.start))
                totals[key, default: ChannelActivityTotals()].add(bucket.totals)
            }
            snapshot = Snapshot(scope: scope, totals: totals)
        } catch {
            guard !Task.isCancelled else { return }
            snapshot = nil
            readError = "Couldn’t read channel activity. \(error.localizedDescription)"
        }
    }
}
