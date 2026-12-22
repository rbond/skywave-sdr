import SwiftUI

struct ActivityMonitorShortcut: View {
    @ObservedObject var manager: ActivityMonitorManager
    var receiverID: String?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let count = manager.running.count
        Menu {
            Button("Manage Plans") { open(.plans) }
            Button("Live Monitoring") { open(.live) }
            Button("Monitoring History") { open(.history) }
            Button("Morning Report") { open(.morning) }
        } label: {
            Label(count > 0 ? "Monitoring · \(count)" : "Monitoring", systemImage: "waveform.badge.magnifyingglass")
        } primaryAction: {
            open(.plans)
        }
        .fixedSize()
        .help("Open Background Monitoring to manage plans, review live receivers and browse sessions")
    }

    private func open(_ tab: BackgroundMonitoringWorkspace.Tab) {
        manager.request = .init(receiverID: receiverID, tab: tab)
        openWindow(id: "background-monitoring")
    }
}

struct ActivityPeriodPicker: View {
    @Binding var period: ActivityCalendarPeriod
    let now: Date
    let retention: ActivityHistoryRetention
    @State private var editDates = false
    @State private var start = Date.now
    @State private var end = Date.now

    private var earliest: Date { ChannelActivityLog.retentionStart(at: now, retention: retention) }
    private var dates: ClosedRange<Date> { period.dates(at: now, retention: retention) }
    private var caption: String {
        let first = dates.lowerBound, last = dates.upperBound
        let format = Date.FormatStyle.dateTime.month(.abbreviated).day()
        if first == last { return first.formatted(format.weekday(.abbreviated)) }
        return "\(first.formatted(format)) – \(last.formatted(format))"
    }

    var body: some View {
        HStack(spacing: 7) {
            Menu {
                ForEach(ActivityCalendarPeriod.Preset.allCases, id: \.self) { option in
                    if (option.length ?? 0) <= retention.rawValue {
                        Button {
                            if option == .custom { customize() }
                            else { period = .init(preset: option) }
                        } label: {
                            let title = option == .custom ? "Custom dates…" : option.rawValue
                            if period.preset == option { Label(title, systemImage: "checkmark") }
                            else { Text(title) }
                        }
                    }
                }
            } label: { Text(period.preset.rawValue) }
            .frame(width: 96).help("Choose a date range")
            Button("Earlier", systemImage: "chevron.left") { period.page += 1 }
                .labelStyle(.iconOnly).disabled(!canPage || dates.lowerBound <= earliest)
                .help("Previous period")
            Button(caption, action: customize)
                .buttonStyle(.plain).font(.callout.monospacedDigit()).frame(width: 132)
                .help("Set custom start and end dates")
                .popover(isPresented: $editDates) { editor }
            Button("Later", systemImage: "chevron.right") { period.page -= 1 }
                .labelStyle(.iconOnly).disabled(!canPage || period.page == 0)
                .help("Next period")
            Button("Latest", systemImage: "arrow.right.to.line") {
                period = .init(preset: period.preset == .custom ? .week : period.preset)
            }.labelStyle(.iconOnly).disabled(period.page == 0 && period.preset != .custom)
                .help("Return to the latest dates")
        }
        .controlSize(.small).fixedSize()
    }

    private var canPage: Bool { period.preset != .today && period.preset != .custom }

    private func customize() {
        start = dates.lowerBound
        end = dates.upperBound
        editDates = true
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Custom dates").font(.headline)
            DatePicker("From", selection: $start, in: earliest...now, displayedComponents: .date)
                .onChange(of: start) { _, day in if end < day { end = day } }
            DatePicker("Through", selection: $end, in: earliest...now, displayedComponents: .date)
                .onChange(of: end) { _, day in if start > day { start = day } }
            HStack {
                Button("Cancel") { editDates = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Apply") {
                    period = .init(preset: .custom, custom: min(start, end)...max(start, end))
                    editDates = false
                }.keyboardShortcut(.defaultAction)
            }
        }.controlSize(.regular).padding(16).frame(width: 264)
    }
}

enum ActivityPalette {
    static func color(_ value: ChannelActivityTotals) -> Color {
        guard value.monitored > 0 else { return .secondary.opacity(0.10) }
        guard value.active > 0 else { return .secondary.opacity(0.35) }
        switch value.active / value.monitored {
        case ..<0.2: return .blue.opacity(0.78)
        case ..<0.5: return .green.opacity(0.84)
        default: return .red.opacity(0.84)
        }
    }

    static func duration(_ seconds: TimeInterval) -> String {
        if seconds < 1 { return seconds < 0.05 ? "<0.1 s" : String(format: "%.1f s", seconds) }
        let total = Int(seconds.rounded(.down))
        if total >= 3600 { return "\(total / 3600) hr \((total / 60) % 60) min" }
        if total >= 60 { return "\(total / 60) min \(total % 60) s" }
        return "\(total) s"
    }
}

struct ActivityHourAxis: View {
    let width: CGFloat
    var body: some View {
        HStack(spacing: 3) {
            Text("Local time").foregroundStyle(.secondary).frame(width: width, alignment: .leading)
            ForEach(0..<24, id: \.self) { hour in
                Text(hour.isMultiple(of: 3) ? String(format: "%02d", hour) : "")
                    .frame(maxWidth: .infinity).accessibilityHidden(true)
            }
        }
        .font(.caption.monospacedDigit()).frame(height: 16)
    }
}

struct ActivityScale: View {
    let caption: String
    var body: some View {
        HStack(spacing: 12) {
            sample("Not checked", 0, 0)
            sample("Quiet", 1, 0)
            sample("Light", 1, 0.1)
            sample("Moderate", 1, 0.3)
            sample("Heavy", 1, 0.65)
            Spacer(minLength: 0)
            Text(caption).foregroundStyle(.secondary).lineLimit(1)
        }.font(.caption)
         .help("Quiet means checked with no signal. Light is under 20%, moderate is 20% to under 50%, and heavy is 50% or more.")
    }
    private func sample(_ title: String, _ monitored: Double, _ active: Double) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 3)
                .fill(ActivityPalette.color(.init(monitored: monitored, active: active)))
                .frame(width: 13, height: 12)
            Text(title)
        }.fixedSize()
    }
}
