import SwiftUI

/// The comparison tabs share one bulk read. Scrolling, changing the sort
/// order or switching between them must not query the database again.
struct ActivityCalendarOverview: View {
    typealias Analysis = ActivityCalendarAnalysis
    typealias Row = Analysis.Row
    let tab: ActivityCalendarTab
    let rows: [ActivityCalendarBrowser.Row]
    let filter: ActivityCalendarBrowser.Filter
    let period: DateInterval
    let tick: Int
    let activity: ChannelActivityLog
    let notebook: DiscoveryNotebook
    let studio: Bool
    let inspect: (ActivityHistoryChannel, Int?) -> Void

    private struct Load: Equatable {
        let filter: ActivityCalendarBrowser.Filter
        let period: DateInterval
        let tick: Int
        let sourceCount: Int
    }

    private enum Order: String, CaseIterable {
        case score = "Rank", frequency = "Frequency", fraction = "Activity", coverage = "Coverage"
        case peak = "Peak hour", last = "Last heard"
    }

    @State private var analysis: Analysis?
    @State private var error: String?
    @State private var sort: Order = .score
    @State private var ascending = false
    @State private var fullCoverage = false

    var body: some View {
        Group {
            if let error {
                ContentUnavailableView("Couldn’t read activity", systemImage: "exclamationmark.circle",
                                       description: Text(error))
            } else if let analysis {
                switch tab {
                case .channel: EmptyView()
                case .band: band(analysis.rows)
                case .active: leaderboard(analysis.rows)
                case .insights: highlights(analysis.insights)
                }
            } else {
                ProgressView("Comparing observations…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: Load(filter: filter, period: period, tick: tick, sourceCount: rows.reduce(0) { $0 + $1.entries.count })) {
            do {
                let result = try await Analysis.load(rows: rows, period: period, activity: activity, notebook: notebook)
                try Task.checkCancellation()
                error = nil
                analysis = result
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
        .onChange(of: period) { _, _ in analysis = nil }
    }

    private func name(_ row: Row) -> String {
        let receiver = row.channel.receiverName
        let source = row.channel.source.rawValue
        return receiver.isEmpty ? source : "\(source) · \(receiver)"
    }

    private func channelLabel(_ row: Row) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(row.station.frequencyLabel).font(.headline.monospacedDigit()).fixedSize()
                Text(row.station.name).font(.callout).foregroundStyle(.secondary)
            }
            Text(name(row)).font(.caption).foregroundStyle(.secondary).truncationMode(.middle)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help("\(row.station.name) · \(row.channel.mode.rawValue)\n\(name(row))")
    }

    private func time(_ h: Int) -> String { String(format: "%02d:00", h) }

    private func observation(_ row: Row, hour: Int) -> String {
        let value = row.hours[hour]
        let label = "\(row.station.frequencyLabel) · \(time(hour))"
        guard value.monitored > 0 else { return "\(label) · Not checked" }
        let share = (value.active / value.monitored).formatted(.percent.precision(.fractionLength(0...1)))
        if row.sampled { return "\(label) · \(Int(value.active)) of \(Int(value.monitored)) checks with signal (\(share))" }
        return "\(label) · \(ActivityPalette.duration(value.active)) active in \(ActivityPalette.duration(value.monitored)) checked (\(share))"
    }

    private func band(_ rows: [Row]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(rows.count) channel sources").font(.headline)
                Spacer()
                Text("Hours combine the selected dates. Select a cell to inspect its most recent signal.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            VStack(spacing: 7) {
                ActivityHourAxis(width: 278)
                Divider()
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(rows) { row in
                            HStack(spacing: 3) {
                                Button { inspect(row.channel, nil) } label: { channelLabel(row).contentShape(Rectangle()) }
                                    .buttonStyle(.plain).frame(width: 278)
                                ForEach(0..<24, id: \.self) { h in
                                    let value = row.hours[h]
                                    Button { inspect(row.channel, h) } label: {
                                        RoundedRectangle(cornerRadius: 4)
                                            .fill(ActivityPalette.color(value))
                                            .overlay {
                                                if value.active > 0 { Circle().frame(width: 4, height: 4).opacity(0.75) }
                                            }
                                            .frame(height: 33).contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help(observation(row, hour: h))
                                    .accessibilityLabel(observation(row, hour: h))
                                }
                            }
                        }
                    }
                }
            }.studioToolPanel(studio)
            ActivityScale(caption: "Discovery uses checks. Other sources use time.")
        }
    }

    private func sortedRows(_ rows: [Row]) -> [Row] {
        func number(_ row: Row) -> Double {
            switch sort {
            case .score: return row.score
            case .frequency: return Double(row.channel.frequency)
            case .fraction: return row.fraction ?? 0
            case .coverage: return row.totals.monitored
            case .peak: return row.peakHour.map(Double.init) ?? (ascending ? .infinity : -.infinity)
            case .last: return row.lastActive?.timeIntervalSince1970 ?? (ascending ? .infinity : -.infinity)
            }
        }
        return rows.sorted { lhs, rhs in
            // Group the two units rather than comparing a count with seconds.
            if sort == .coverage && lhs.sampled != rhs.sampled { return !lhs.sampled }
            let a = number(lhs), b = number(rhs)
            if a != b { return ascending ? a < b : a > b }
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.channel.frequency < rhs.channel.frequency
        }
    }

    private func sortButton(_ order: Order) -> some View {
        Button {
            if sort == order { ascending.toggle() }
            else { sort = order; ascending = order == .frequency || order == .peak }
        } label: {
            HStack(spacing: 3) {
                Text(order.rawValue)
                if order == sort { Image(systemName: ascending ? "chevron.up" : "chevron.down").font(.caption2.bold()) }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(order == sort ? Color.accentColor : .secondary)
        .accessibilityValue(sort == order ? (ascending ? "Ascending" : "Descending") : "Unsorted")
    }

    private func leaderboard(_ rows: [Row]) -> some View {
        let ranked = rows.filter { $0.totals.monitored > 0 && (!fullCoverage || !$0.limited) }
            .sorted { $0.score > $1.score }
        let ranks = Dictionary(uniqueKeysWithValues: ranked.enumerated().map { ($0.element.id, $0.offset + 1) })
        let results = sort == .score ? (ascending ? Array(ranked.reversed()) : ranked) : sortedRows(ranked)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Most Active").font(.headline)
                Text("· \(results.count) sources").foregroundStyle(.secondary)
                Spacer()
                Toggle("Hide limited coverage", isOn: $fullCoverage)
                    .help("Hide rows with less than one minute of listening or ten Discovery checks.")
            }
            VStack(spacing: 6) {
                HStack(spacing: 12) {
                    sortButton(.score).frame(width: 58)
                    sortButton(.frequency).frame(maxWidth: .infinity, alignment: .leading)
                    sortButton(.fraction).frame(width: 126, alignment: .leading)
                    sortButton(.coverage).frame(width: 116, alignment: .leading)
                    sortButton(.peak).frame(width: 86, alignment: .leading)
                    sortButton(.last).frame(width: 144, alignment: .leading)
                }.font(.callout.weight(.semibold))
                Divider()
                if results.isEmpty {
                    ContentUnavailableView("No matching coverage", systemImage: "chart.bar",
                        description: Text("Try a longer time range or include limited observations."))
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(results) { row in
                                Button { inspect(row.channel, nil) } label: {
                                    leaderRow(row, rank: ranks[row.id] ?? 0)
                                }.buttonStyle(.plain)
                                Divider()
                            }
                        }
                    }
                }
            }.studioToolPanel(studio)
            Text("Rank discounts short observations by adding 60 seconds or 10 checks to coverage. Activity shows the measured share. Last heard shows the local hour.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func leaderRow(_ row: Row, rank: Int) -> some View {
        HStack(spacing: 12) {
            Text("#\(rank)").font(.callout.weight(.semibold)).frame(width: 58)
                .foregroundStyle(studio ? StudioDeskColors.highlight : Color.accentColor)
                .help("Coverage-adjusted score · \(row.score.formatted(.percent.precision(.fractionLength(2))))")
            channelLabel(row)
            VStack(alignment: .leading, spacing: 4) {
                Text((row.fraction ?? 0).formatted(.percent.precision(.fractionLength(1))))
                ProgressView(value: min(1, row.fraction ?? 0)).progressViewStyle(.linear).controlSize(.small)
                    .tint(studio ? StudioDeskColors.highlight : Color.accentColor)
            }.frame(width: 126, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.sampled ? "\(Int(row.totals.monitored)) checks" : ActivityPalette.duration(row.totals.monitored))
                if row.limited { Text("Limited").font(.caption).foregroundStyle(.orange) }
            }.frame(width: 116, alignment: .leading)
            Text(row.peakHour.map(time) ?? "—").frame(width: 86, alignment: .leading)
            Text(row.lastActive.map { $0.formatted(.dateTime.month(.abbreviated).day()) + " · " +
                  time(Calendar.current.component(.hour, from: $0)) } ?? "Quiet")
                .frame(width: 144, alignment: .leading)
        }
        .monospacedDigit().padding(.vertical, 8).contentShape(Rectangle())
    }

    private func highlights(_ cards: [Analysis.Insight]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if cards.isEmpty {
                ContentUnavailableView("More observations needed", systemImage: "chart.line.uptrend.xyaxis",
                    description: Text("Insights need a detected signal and at least 60 seconds of coverage or ten Discovery checks."))
            } else {
                ScrollView {
                    LazyVGrid(columns: [.init(.flexible(), alignment: .top), .init(.flexible(), alignment: .top)], spacing: 12) {
                        ForEach(cards) { item in
                            Button { inspect(item.row.channel, item.kind == .bestTime ? item.row.peakHour : nil) } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack {
                                        Label(item.title, systemImage: item.symbol).font(.headline)
                                            .foregroundStyle(studio ? StudioDeskColors.highlight : .accentColor)
                                        Spacer()
                                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                    }
                                    channelLabel(item.row)
                                    Text(item.detail).font(.callout).fixedSize(horizontal: false, vertical: true)
                                        .frame(minHeight: 33, alignment: .topLeading)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .studioToolPanel(studio, padding: 13)
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
                Text("Changes compare the final seven days, or the full selection if shorter, with the preceding period of equal length. Quiet requires measured coverage in both periods.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
