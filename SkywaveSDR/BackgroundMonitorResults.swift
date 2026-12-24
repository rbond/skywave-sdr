import SwiftUI

/// Both entry points observe the same plans. Opening or closing a results tab
/// has no effect on the receiver reservation or the lifetime of its worker.
struct BackgroundMonitorLive: View {
    let session: RadioSession
    let manage: (UUID) -> Void
    @ObservedObject private var manager: ActivityMonitorManager
    @ObservedObject private var history: BackgroundMonitorStore
    @Environment(\.receiverDeskLayout) private var layout
    @State private var issue: String?

    init(session: RadioSession, manage: @escaping (UUID) -> Void) {
        self.session = session
        self.manage = manage
        self.manager = session.activityMonitors
        self.history = session.activityMonitors.history
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            monitors(session.discoveryFleet.timedHunts)
        }
    }

    @ViewBuilder private func monitors(_ timed: [SignalHunt]) -> some View {
        let enabled = manager.plans.filter(\.enabled)
        if enabled.isEmpty && timed.isEmpty {
            ContentUnavailableView {
                Label("No active monitors", systemImage: "antenna.radiowaves.left.and.right.slash")
            } description: {
                Text("Enable a plan to see its receiver, progress and recent signals here.")
            } actions: {
                if let plan = manager.plans.first, manager.plans.count == 1 {
                    Button("Manage plan") { manage(plan.id) }
                }
            }
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let issue = history.issue {
                        Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                    ForEach(timed, id: \.discoverySource.key) { hunt in
                        if let run = hunt.overnight.report {
                            DeskMonitoringCard(session: session, hunt: hunt, run: run)
                                .padding(12)
                                .studioInsetBackground(layout == .studio, opacity: 0.2)
                        }
                    }
                    ForEach(enabled) { plan in
                        monitor(plan)
                            .padding(12)
                            .studioInsetBackground(layout == .studio, opacity: 0.2)
                    }
                }
            }
            .task { await session.transmissionInbox.reload() }
            .alert("Couldn’t pause monitoring", isPresented: Binding(
                get: { issue != nil }, set: { if !$0 { issue = nil } }
            )) {
                Button("OK") { issue = nil }
            } message: {
                Text(issue ?? "")
            }
        }
    }

    private func monitor(_ plan: ActivityMonitorPlan) -> some View {
        let running = manager.running.contains(plan.id)
        let status = manager.status[plan.id] ?? "Waiting"
        let run = history.live[plan.id]
        let profile = run?.setup.label ?? session.availableReceivers
            .first { $0.physicalIdentity == plan.receiverID }
            .map { session.discoveryFleet.receptionProfile(for: $0, cached: nil).setup.label }
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                Text(plan.name).font(.title3.bold()).lineLimit(1).help(plan.name)
                Text(plan.isBandDiscovery ? "Band Discovery" : "Channels").foregroundStyle(.secondary).fixedSize()
                Spacer(minLength: 0)
                if let run, run.journalIDs?.isEmpty == false {
                    MonitorCapturesButton(session: session, run: run)
                        .labelStyle(.iconOnly)
                }
                if let run, run.recordAudio {
                    MonitorClipsButton(inbox: session.transmissionInbox, runID: run.id)
                }
                Button("Pause", systemImage: "pause.fill") {
                    do { try manager.setEnabled(false, for: plan.id) }
                    catch { issue = error.localizedDescription }
                }
                .help("Disable this plan until you enable it again")
                Button("Manage plan") { manage(plan.id) }
            }
            .controlSize(.small)
            HStack {
                MonitorSource(receiver: run?.receiverName ?? plan.receiverName, profile: profile)
                Spacer()
                Text(plan.scheduleLabel).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    .help(plan.scheduleLabel)
            }
            if running {
                MonitorIndicators(plan: plan, run: run, operation: manager.operations[plan.id], now: .now)
                if plan.listenAlong == true { MonitorListeningControls(session: session, owner: plan.owner) }
                if let run {
                    MonitorProgress(run: run)
                    MonitorDCStatus(run: run)
                    if !run.signals.isEmpty {
                        HStack(spacing: 12) {
                            Text("Recent signals").foregroundStyle(.secondary)
                            ForEach(run.signals.sorted { $0.last > $1.last }.prefix(3)) { hit in
                                Text(hit.dial).fontWeight(.medium)
                                    .help("\(hit.mode.rawValue) · \(hit.last.formatted(date: .abbreviated, time: .standard))")
                            }
                        }
                        .font(.callout.monospacedDigit()).lineLimit(1)
                    }
                }
                MonitorPreview(telemetry: session.externalReceiverTelemetry, owner: plan.owner, status: status)
            } else {
                Label(status, systemImage: "clock").foregroundStyle(.orange).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct MonitorDCStatus: View {
    let run: BackgroundMonitorRun

    var body: some View {
        if run.dcSpikeChecks?.isEmpty == false || run.dcShift != nil {
            VStack(alignment: .leading, spacing: 4) {
                if let summary = run.dcSpikeSummary {
                    let label = Label(summary, systemImage: "line.3.horizontal.decrease.circle")
                    if (run.dcSpikeChecks?.count ?? 0) > 1 {
                        DisclosureGroup {
                            ForEach(run.dcSpikeDetails, id: \.self) { Text($0) }
                        } label: { label }
                    } else {
                        label
                    }
                }
                if let shift = run.dcShiftSummary {
                    Label(shift, systemImage: "arrow.left.arrow.right")
                }
            }
            .font(.callout.monospacedDigit())
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .help("A narrow peak at the RF center can come from the receiver. Skywave excludes suspected spikes from signals, alerts and automatic captures. Other signals in the same check still count.")
        }
    }
}

private extension BackgroundMonitorHit {
    var dial: String { PinnedStation(frequency: frequency, mode: mode, name: "").frequencyLabel }
}

private struct MonitorIndicators: View {
    let plan: ActivityMonitorPlan
    let run: BackgroundMonitorRun?
    let operation: MonitorOperation?
    let now: ContinuousClock.Instant

    private var changeLabel: String {
        switch operation?.transition {
        case .band: "Next band"
        case .slice: "Next slice"
        case .windowEnd: "Window ends"
        case .channel: "Next channel"
        case nil: "Next change"
        }
    }

    private var countdown: String {
        guard let seconds = operation?.secondsLeft(at: now) else {
            return operation?.transition == .channel ? "Variable" : "—"
        }
        if seconds == 0 { return operation?.transition == .windowEnd ? "Ending…" : "Tuning…" }
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        }
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    var body: some View {
        let training = plan.captures?.training == true
        let previews = training && plan.captures?.trainingPreview == true
        HStack(spacing: 10) {
            metric("Operation") {
                if let operation {
                    if operation == .hold {
                        Label("Hold", systemImage: "scope")
                    } else {
                        Label("Rotating", systemImage: "arrow.triangle.2.circlepath")
                    }
                } else {
                    Text("Starting…")
                }
            }
            metric(changeLabel) { Text(countdown) }
                .help("Time left in this visit. An active signal can extend a channel visit.")
            Divider().frame(height: 28)
            metric("Training") {
                HStack(spacing: 5) {
                    Circle().fill(training ? Color.green : Color.secondary).frame(width: 7, height: 7)
                    Text(training ? "Enabled" : "Off")
                }
            }
            metric("Samples") {
                if training && plan.isBandDiscovery && plan.captures?.trainingDigital == true {
                    Text("\(run?.trainingCount ?? 0) · \(run?.decoderSampleCount ?? 0) decoded")
                } else { Text((run?.trainingCount ?? 0).formatted()) }
            }
                .help("Training samples saved in this session")
            metric("Waterfalls") { Text((run?.journalIDs?.count ?? 0).formatted()) }
                .help("Waterfalls saved to the Signal Journal in this session")
            metric("Audio previews") {
                Text(previews ? (run?.trainingPreviewCount ?? 0).formatted() : "Off")
            }
            .help("Off-dial audio previews saved with training samples in this session")
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }

    private func metric(_ title: String, @ViewBuilder value: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            value().font(.body.monospacedDigit().weight(.semibold))
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

private struct MonitorProgress: View {
    let run: BackgroundMonitorRun

    private var measurements: String {
        let unit = run.isBandDiscovery ? "check" : "visit"
        let checks = "\(run.checks.formatted()) \(unit)\(run.checks == 1 ? "" : "s")"
        let signals = "\(run.signals.count.formatted())\(run.truncated ? "+" : "")"
        return "\(checks) · \(signals) \(run.signals.count == 1 ? "signal" : "signals")"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if run.total > 0 && run.position > 0 {
                    Text("\(run.isBandDiscovery ? "Slice" : "Channel") \(run.position) of \(run.total)")
                        .fontWeight(.medium)
                }
                if run.isBandDiscovery, let lower = run.lower, let upper = run.upper {
                    Text("\(SignalReference.hz(Double(lower))) – \(SignalReference.hz(Double(upper)))")
                }
                Spacer()
                Text(measurements).foregroundStyle(.secondary)
            }
            if run.total > 1 {
                ProgressView(value: min(1, max(0, Double(run.position) / Double(run.total))))
                    .accessibilityLabel("Current position in the scan")
            }
        }
        .font(.callout.monospacedDigit())
    }
}

private struct MonitorSource: View {
    let receiver: String
    let profile: String?

    var body: some View {
        HStack(spacing: 8) {
            Label(receiver, systemImage: "radio")
            if let profile {
                Divider().frame(height: 13)
                Label {
                    Text(profile)
                } icon: {
                    Image("YagiIcon").resizable().scaledToFit().frame(width: 16, height: 16)
                }
            }
        }
        .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
        .help([receiver, profile].compactMap { $0 }.joined(separator: " · "))
    }
}

/// Keep high-rate FFT updates local to the preview, away from run history.
private struct MonitorPreview: View {
    @ObservedObject var telemetry: ExternalReceiverTelemetry
    let owner: String
    let status: String

    var body: some View {
        if let activity = telemetry.activities[owner], activity.state.isReceiving {
            let dial = activity.frequencies.first
            HStack(spacing: 12) {
                if let dial {
                    Text("Dial \(SignalReference.hz(Double(dial)))")
                        .font(.title2.monospacedDigit().weight(.medium)).fixedSize()
                }
                StudioStatus(label: activity.detail, color: activity.rfOverload == true ? .orange : .green)
                    .help(status)
            }
            if activity.sharesSignal {
                ReceiverReadOnlySignalView(signal: activity.signal,
                    centerFrequency: activity.signal?.centerFrequency ?? dial, live: true, dialFrequency: dial)
            }
        } else {
            StudioStatus(label: status, color: .orange).help(status)
        }
    }
}

/// The history survives edits to a plan, profile switches and receiver removal.
/// Display only the source and measurements captured with the selected run.
struct BackgroundMonitorHistory: View {
    private let session: RadioSession
    @ObservedObject private var history: BackgroundMonitorStore
    @Environment(\.receiverDeskLayout) private var layout
    private let selection: UUID?
    private let selectedPlan: ((UUID?) -> Void)?
    @State private var selectedID: UUID?
    @State private var loading = true
    @State private var query = ""
    @State private var kind = Kind.all

    private enum Kind: String, CaseIterable {
        case all = "All", channels = "Channels", bands = "Bands"
    }

    init(session: RadioSession, selection: UUID? = nil, selectedPlan: ((UUID?) -> Void)? = nil) {
        self.session = session
        self.selectedPlan = selectedPlan
        self.history = session.activityMonitors.history
        self.selection = selection
        _selectedID = State(initialValue: selection)
    }

    private var runs: [BackgroundMonitorRun] {
        let live = history.live.values.sorted { $0.start > $1.start }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = live.isEmpty ? history.completed : live + history.completed
        if term.isEmpty && kind == .all { return all }
        return all.filter { run in
            guard kind == .all || run.isBandDiscovery == (kind == .bands) else { return false }
            return term.isEmpty || run.name.localizedStandardContains(term)
                || run.receiverName.localizedStandardContains(term)
                || run.setup.label.localizedStandardContains(term)
        }
    }

    private var missingLink: Bool {
        guard let selection, selectedID == selection, !loading else { return false }
        return !history.live.values.contains { $0.id == selection } && !history.completed.contains { $0.id == selection }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let issue = history.issue {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if loading && (selection != nil || (history.completed.isEmpty && history.live.isEmpty)) {
                ProgressView("Loading monitoring history…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if missingLink {
                ContentUnavailableView {
                    Label("Session unavailable", systemImage: "clock")
                } description: {
                    Text("This session is no longer in monitoring history. Saved audio stays in Transmission Inbox.")
                } actions: {
                    Button("Show all sessions") { selectedID = nil; clearFilters() }
                }
            } else if history.live.isEmpty && history.completed.isEmpty {
                ContentUnavailableView("No monitoring history", systemImage: "clock",
                    description: Text("When a Background Monitoring plan runs, its coverage and detected signals appear here."))
            } else {
                let filtered = runs
                let current = filtered.first { $0.id == selectedID } ?? filtered.first
                HStack(alignment: .top, spacing: 14) {
                    sidebar(filtered, current: current?.id)
                        .frame(width: 218)
                        .studioInsetBackground(layout == .studio, opacity: 0.2)
                    if let current {
                        MonitorRunDetail(run: current, session: session).id(current.id)
                            .onAppear { if selectedID == nil { selectedID = current.id } }
                    } else {
                        ContentUnavailableView {
                            Label("No matching runs", systemImage: "magnifyingglass")
                        } description: {
                            Text("Try another plan, receiver or antenna profile.")
                        } actions: {
                            Button("Clear filters") { clearFilters() }
                        }
                    }
                }
            }
        }
        .task {
            await history.load()
            loading = false
            await session.transmissionInbox.reload()
        }
        .onChange(of: selection) { _, requested in
            clearFilters()
            selectedID = requested
        }
    }

    private func clearFilters() {
        query = ""
        kind = .all
    }

    private func sidebar(_ runs: [BackgroundMonitorRun], current: UUID?) -> some View {
        VStack(spacing: 8) {
            Picker("Plan type", selection: $kind) {
                ForEach(Kind.allCases, id: \.self) { type in Text(type.rawValue).tag(type) }
            }
            .labelsHidden().pickerStyle(.segmented).controlSize(.small)
            TextField("Plan, SDR or profile", text: $query).textFieldStyle(.roundedBorder)
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(runs) { run in
                            Button { selectedID = run.id } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(run.name).font(.headline)
                                    Text(run.start, format: .dateTime.month().day().hour().minute().second())
                                        .monospacedDigit()
                                    Text(run.receiverName).foregroundStyle(.secondary).truncationMode(.middle)
                                    HStack {
                                        Text(run.isBandDiscovery ? "Band Discovery" : "Channels")
                                        if run.completion == nil {
                                            StudioStatus(label: "Live", color: .green)
                                        }
                                    }
                                }
                                .font(.caption).lineLimit(1).padding(9)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.accentColor.opacity(run.id == current ? 0.15 : 0),
                                            in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(run.id == current ? .isSelected : [])
                            .help("\(run.name) · \(run.receiverName)\n\(run.setup.label)")
                        }
                    }
                }
                .onChange(of: current, initial: true) { _, id in
                    selectedPlan?(runs.first { $0.id == id }?.planID)
                    if let id { reader.scrollTo(id) }
                }
            }
        }
        .padding(9)
    }
}

private struct MonitorRunDetail: View {
    let run: BackgroundMonitorRun
    let session: RadioSession
    @Environment(\.receiverDeskLayout) private var layout
    @Environment(\.openWindow) private var openWindow
    @State private var sort = Order.recent

    private enum Order: String, CaseIterable {
        case recent = "Most recent", dial = "Frequency", peak = "Strongest", hits = "Most frequent"
    }

    private var sortedSignals: [BackgroundMonitorHit] {
        run.signals.sorted { a, b in
            switch sort {
            case .recent where a.last != b.last: return a.last > b.last
            case .peak where a.peak != b.peak: return (a.peak ?? -.infinity) > (b.peak ?? -.infinity)
            case .hits where a.count != b.count: return a.count > b.count
            default: return a.frequency < b.frequency
            }
        }
    }

    private var sameDay: Bool { Calendar.current.isDate(run.start, inSameDayAs: run.through) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                summary.padding(12).studioInsetBackground(layout == .studio, opacity: 0.2)
                if let coverage = run.coverage, !coverage.buckets.isEmpty {
                    MonitorCoverageView(run: run, coverage: coverage)
                        .padding(12).studioInsetBackground(layout == .studio, opacity: 0.2)
                }
                if run.signals.isEmpty {
                    Label(run.checks == 0 ? "No valid measurements" : "No signals detected",
                          systemImage: "waveform").foregroundStyle(.secondary)
                } else {
                    HStack {
                        Text("Detected signals (\(run.signals.count))").font(.headline)
                        Spacer()
                        Picker("Sort signals", selection: $sort) {
                            ForEach(Order.allCases, id: \.self) { order in Text(order.rawValue).tag(order) }
                        }
                        .labelsHidden().controlSize(.small).fixedSize()
                    }
                    if run.truncated {
                        Text("This run lists the first 2,048 frequencies detected.").foregroundStyle(.orange)
                    }
                    signalRow(nil)
                    LazyVStack(alignment: .leading, spacing: 7) {
                        ForEach(sortedSignals) { hit in
                            Divider()
                            signalRow(hit)
                        }
                    }
                }
            }
            .padding(.trailing, 4)
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(run.name).font(.title3.bold()).lineLimit(1).help(run.name)
                Spacer()
                if let source = run.startedBy {
                    Text(source).foregroundStyle(.secondary).lineLimit(1)
                }
                Text(run.isBandDiscovery ? "Band Discovery" : "Channels").foregroundStyle(.secondary).fixedSize()
                Button("Morning report", systemImage: "sunrise.fill") {
                    session.activityMonitors.request = .init(tab: .morning, morning: OvernightSession.morning(for: run.start))
                    openWindow(id: "background-monitoring")
                }
                .controlSize(.small)
                .help("Open the combined morning report that includes this session")
            }
            MonitorSource(receiver: run.receiverName, profile: run.setup.label)
            if !run.ranges.isEmpty {
                let summary = run.ranges.map { range in
                    SignalReference.hz(Double(range.lower)) + " – " + SignalReference.hz(Double(range.upper))
                }.joined(separator: " · ")
                Text(summary).lineLimit(2).help(summary).monospacedDigit()
            } else if run.total == 1 {
                Text(PinnedStation(frequency: run.frequency, mode: run.mode, name: "").frequencyLabel + " · " + run.mode.rawValue)
                    .monospacedDigit()
            }
            HStack {
                Text("\(run.start.formatted(date: .abbreviated, time: .standard)) – \(run.through.formatted(date: sameDay ? .omitted : .abbreviated, time: .standard))")
                    .monospacedDigit()
                Spacer()
                if run.completion == nil { StudioStatus(label: "Live", color: .green) }
            }
            if let completion = run.completion {
                Text(completion).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack(spacing: 12) {
                metric("Coverage", run.covered > 0 ? ActivityPalette.duration(run.covered) : "0 s")
                    .help("Time with fresh receiver measurements across the whole plan")
                metric(run.isBandDiscovery ? "Slices" : "Channels", "\(run.visited.count) of \(run.total)")
                    .help("Positions with at least one valid measurement")
                metric(run.isBandDiscovery ? "Checks" : "Visits", run.checks.formatted())
                metric("Full passes", run.cycles.formatted())
                metric("Interruptions", run.gaps.formatted())
                    .foregroundStyle(run.gaps > 0 ? Color.orange : .primary)
            }
            HStack(spacing: 12) {
                Text("Threshold \(run.threshold.formatted(.number.precision(.fractionLength(0...1)))) dB")
                Label(run.notify ? "Alerts on" : "Alerts off", systemImage: run.notify ? "bell" : "bell.slash")
                if run.listenAlong == true { Label("Listen Along", systemImage: "headphones") }
                if !run.isBandDiscovery {
                    Label(run.recordAudio ? "Audio enabled" : "Audio off",
                          systemImage: run.recordAudio ? "waveform" : "speaker.slash")
                    if run.recordAudio {
                        MonitorClipsButton(inbox: session.transmissionInbox, runID: run.id)
                    }
                }
            }
            .foregroundStyle(.secondary)
            MonitorDCStatus(run: run)
            if run.journalIDs?.isEmpty == false || (run.trainingCount ?? 0) > 0 {
                HStack(spacing: 12) {
                    if run.journalIDs?.isEmpty == false { MonitorCapturesButton(session: session, run: run) }
                    MonitorTrainingButton(run: run)
                }
            }
        }
        .font(.callout)
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline.monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// Share column widths across the heading and lazy rows to keep clocks
    /// and levels aligned even when a long channel name needs truncation.
    private func signalRow(_ hit: BackgroundMonitorHit?) -> some View {
        HStack(spacing: 9) {
            VStack(alignment: .leading, spacing: 2) {
                Text(hit?.dial ?? "Frequency").fontWeight(.medium)
                if let hit {
                    let detail = [hit.mode.rawValue, hit.name].compactMap { $0 }.joined(separator: " · ")
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).help(detail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if run.journalIDs?.isEmpty == false {
                Group {
                    if let hit {
                        MonitorCapturesButton(session: session, run: run, frequency: hit.frequency, mode: hit.mode)
                    } else { Text("Journal") }
                }
                .frame(width: 64, alignment: .trailing)
            }
            if run.recordAudio {
                Group {
                    if let hit {
                        MonitorClipsButton(inbox: session.transmissionInbox, runID: run.id,
                                           frequency: hit.frequency, mode: hit.mode)
                    } else {
                        Text("Clips")
                    }
                }
                .frame(width: 62, alignment: .trailing)
            }
            Text(hit?.count.formatted() ?? (run.isBandDiscovery ? "Checks" : "Visits"))
                .frame(width: 65, alignment: .trailing)
                .help(run.isBandDiscovery ? "Checks with this signal" : "Visits with this signal")
            Text(hit == nil ? "Peak" : hit?.peak.map { String(format: "%.1f dB", $0) } ?? "—")
                .frame(width: 72, alignment: .trailing).help("Highest measured margin above the noise floor")
            clock(hit?.first, heading: "First")
            clock(hit?.last, heading: "Last")
        }
        .font(.callout.monospacedDigit())
        .foregroundStyle(hit == nil ? Color.secondary : .primary)
        .accessibilityElement(children: run.recordAudio || run.journalIDs?.isEmpty == false ? .contain : .combine)
    }

    private func clock(_ date: Date?, heading: String) -> some View {
        VStack(alignment: .trailing, spacing: 2) {
            Text(date?.formatted(date: .omitted, time: .standard) ?? heading)
            if let date, !sameDay {
                Text(date, format: .dateTime.month().day()).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(width: 94, alignment: .trailing)
    }
}
