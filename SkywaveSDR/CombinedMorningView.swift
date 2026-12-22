import SwiftUI
import UniformTypeIdentifiers

struct CombinedMorningView: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let session: RadioSession
    let fleet: DiscoveryFleet
    let morning: String
    let embedded: Bool
    @ObservedObject private var monitoring: BackgroundMonitorStore
    @ObservedObject private var inbox: TransmissionInbox
    @State private var history = [UUID: OvernightSession]()
    @State private var checkpoints = Set<UUID>()
    @State private var date = ""
    @State private var receiver: String?
    @State private var search = ""
    @State private var selected: DiscoverySummary.Entry?
    @State private var archive: OvernightSession?
    @State private var message = ""
    @State private var loading = true
    @State private var reload = 0
    @State private var contributions: TrainingContributions?

    @State private var loadIssue: String?
    @State private var exporting = false

    init(session: RadioSession, fleet: DiscoveryFleet, morning: String = "", embedded: Bool = false) {
        self.session = session
        self.fleet = fleet
        self.morning = morning
        self.embedded = embedded
        monitoring = session.activityMonitors.history
        inbox = session.transmissionInbox
        _date = State(initialValue: morning)
    }

    private func refresh() async {
        await monitoring.load()
        await inbox.reload()
        do {
            let rows = try await fleet.reports.history()
            guard !Task.isCancelled else { return }
            history = DiscoverySummary.archived(rows)
            // archived() also gives unfinished checkpoints a display label.
            // Only finalized sessions are eligible for profile corrections.
            checkpoints = Set(rows.filter { $0.completion == nil }.map(\.id))
            loadIssue = nil
        } catch { loadIssue = error.localizedDescription }
        loading = false
    }

    private func helpStatus(_ summary: DiscoverySummary, filtered: Bool) -> String {
        if summary.sessions == 0 {
            return loading ? "Reading local sessions…" :
                "Try Refresh or enable a plan in Background Monitoring → Plans."
        }
        if !search.isEmpty {
            return "Search narrows the frequency rows. Totals, Copy report and Save use the full morning and receiver selection."
        }
        if filtered { return "One receiver is selected. Choose All receivers to compare sessions for this morning." }
        return "Open a background session in History or select a frequency to inspect its captures, even with the receiver unplugged."
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let live = fleet.hunts.values.compactMap { $0.overnight.report }
            let report = MonitoringMorning(overnight: history, active: live, completed: monitoring.completed,
                                           live: Array(monitoring.live.values), inbox: inbox.clips,
                                           morning: date, receiver: receiver)
            VStack(alignment: .leading, spacing: 10) {
                header(report.summary, filtered: report.filter != nil)
                if let issue = loadIssue ?? monitoring.issue ?? inbox.error {
                    Label(issue, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
                }
                if !message.isEmpty { Text(message).font(.callout) }
                if report.dates.isEmpty {
                    if loading { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                    else { ContentUnavailableView("No sessions yet", systemImage: "sunrise",
                        description: Text("Enable a plan in Background Monitoring → Plans. Running and completed sessions appear here.")) }
                } else {
                    filters(report)
                    Text("Sessions start between local noon and the following noon. Coverage counts fresh time on each receiver.")
                        .font(.caption).foregroundStyle(.secondary)
                    summaryView(report.summary, unfinished: checkpoints.subtracting(live.map(\.id)))
                }
            }.padding(embedded ? 0 : 16)
        }
        .onChange(of: morning) { _, next in
            date = next
            receiver = nil
            search = ""
            message = ""
        }
        .task(id: reload) { await refresh() }
        .sheet(item: $archive) { run in
            ArchivedDiscoveryReport(run: run, session: session, fleet: fleet)
        }
        .sheet(item: $selected) { entry in
            CombinedSignalReview(session: session, fleet: fleet, entry: entry)
        }
    }

    private func header(_ summary: DiscoverySummary, filtered: Bool) -> some View {
        HStack {
            if embedded {
                Label("Morning report", systemImage: "sunrise.fill").font(.headline)
            } else if studio {
                StudioToolHeading(title: "Combined morning report", symbol: "sunrise.fill",
                    subtitle: summary.morning.isEmpty ? "All sessions" : summary.morning)
            } else {
                Label("Combined morning report", systemImage: "sunrise.fill").font(.title2.bold())
            }
            Spacer()
            SkywaveHelpButton(.combined, status: helpStatus(summary, filtered: filtered))
            Button("Refresh", systemImage: "arrow.clockwise") { message = ""; reload += 1 }
            Button("Copy report", systemImage: "doc.on.doc") { export(summary, save: false) }
                .disabled(summary.sessions == 0 || exporting || loading)
            Button("Save…", systemImage: "square.and.arrow.down") { export(summary, save: true) }
                .disabled(summary.sessions == 0 || exporting || loading)
                .help("Save a text copy of the selected morning and receiver")
            if !summary.runs.isEmpty {
                Button("Reports", systemImage: "folder") {
                    let folder = fleet.reports.folder
                    NSWorkspace.shared.open(FileManager.default.fileExists(atPath: folder.path) ? folder : fleet.root)
                }.labelStyle(.iconOnly).help("Show archived Signal Discovery reports in Finder")
            }
        }
    }

    private func filters(_ report: MonitoringMorning) -> some View {
        HStack {
            Picker("Morning", selection: Binding(get: { report.summary.morning }, set: {
                date = $0
                receiver = nil
                message = ""
            })) {
                ForEach(report.dates, id: \.self) { Text($0).tag($0) }
            }.frame(width: 200)
            Picker("Receiver", selection: Binding(get: { report.filter }, set: { receiver = $0; message = "" })) {
                Text("All receivers").tag(nil as String?)
                ForEach(report.receiverNames.keys.sorted(), id: \.self) { key in
                    Text(report.receiverNames[key] ?? "SDR").tag(Optional(key))
                }
            }.frame(maxWidth: 320)
            TextField("Frequency, plan or receiver", text: $search).textFieldStyle(.roundedBorder)
        }.studioToolPanel(studio)
    }

    // Background sessions expire with Activity History. The automatic Overnight
    // archive stays independent. A permanent copy of both is an explicit export.
    private func export(_ summary: DiscoverySummary, save: Bool) {
        let destination: URL?
        if save {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.plainText]
            panel.nameFieldStringValue = "Skywave Morning " + summary.morning + ".txt"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            destination = url
        } else { destination = nil }
        let notes = summary.runs.isEmpty ? "" : contributions?.report(for: summary.runs) ?? ""
        exporting = true
        Task {
            defer { exporting = false }
            do {
                let text = try await Task.detached(priority: .userInitiated) {
                    let text = summary.text + notes
                    if let destination {
                        let scoped = destination.startAccessingSecurityScopedResource()
                        defer { if scoped { destination.stopAccessingSecurityScopedResource() } }
                        try Data(text.utf8).write(to: destination, options: .atomic)
                    }
                    return text
                }.value
                if let destination { message = "Saved " + destination.lastPathComponent }
                else {
                    NSPasteboard.general.clearContents()
                    message = NSPasteboard.general.setString(text, forType: .string)
                        ? "Copied the selected report." : "Couldn’t copy the report."
                }
            } catch { message = error.localizedDescription }
        }
    }

    private var availableSetups: [DiscoverySetup] {
        let receivers = fleet.hunts.values.flatMap { $0.options.saved + [$0.options.setup] }
        return receivers + history.values.compactMap(\.setup)
    }

    private func summaryView(_ summary: DiscoverySummary, unfinished: Set<UUID>) -> some View {
        let setups = availableSetups
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let exact = SignalDial.parseMHz(term, within: nil)
        let rows = summary.ranked.filter { entry in
            let s = entry.signal
            return term.isEmpty || s.frequency == exact || [String(s.frequency), SignalReference.hz(Double(s.frequency)),
                entry.run.receiver, entry.run.setup?.label ?? "", s.station ?? "", s.suggestion ?? "",
                s.context ?? ""].contains { $0.localizedStandardContains(term) }
        }
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    metric("Receivers", "\(summary.receivers)")
                    metric("Sessions", "\(summary.sessions)")
                    metric("Coverage", summary.elapsed > 0 ? String(format: "%.1f%%", summary.coverage) : "—")
                        .help(OvernightSession.duration(summary.covered) + " received of " + OvernightSession.duration(summary.elapsed))
                    metric("Frequencies", "\(summary.frequencies)").help("Shared frequencies count once across sessions.")
                    metric("Interruptions", "\(summary.interruptions)")
                    metric("Audio clips", "\(summary.clips)").help("Journal recordings and linked clips still in Transmission Inbox")
                    if !summary.runs.isEmpty || summary.traces > 0 { metric("Waterfalls", "\(summary.traces)") }
                }.padding(12).discoverySurface(studio, classicOpacity: 0.5, radius: 10)
                if !summary.monitors.isEmpty {
                    MonitoringMorningViews(session: session, summary: summary, query: term, embedded: embedded)
                }
                if !summary.runs.isEmpty {
                    if !summary.monitors.isEmpty {
                        Divider()
                        Text("Signal Discovery · Timed sessions").font(.headline)
                    }
                    TrainingContributionPanel(runs: summary.runs, store: fleet.journal.training,
                        contributions: $contributions, reload: reload)
                    overnightSessions(summary, unfinished: unfinished, setups: setups)
                    overnightSignals(rows)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 6)
        }
    }

    private func overnightSessions(_ summary: DiscoverySummary, unfinished: Set<UUID>,
                                   setups: [DiscoverySetup]) -> some View {
        ForEach(summary.runs) { run in
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(run.receiver).bold()
                    Text(run.mode.rawValue + " · " + run.dialLabel)
                    Spacer()
                    Text(run.completion ?? "Monitoring").foregroundStyle(run.completion == nil ? Color.mint : .secondary)
                    Button("Details") { archive = run }.controlSize(.small)
                }
                PatrolReportView(run: run, notebook: fleet.notebook, training: fleet.journal.training) {
                    selected = DiscoverySummary.Entry(run: run, signal: $0)
                }
                HistoricalProfileRow(run: run, notebook: fleet.notebook, journal: fleet.journal,
                                     setups: setups, isCheckpoint: unfinished.contains(run.id), pending: { id in
                    fleet.hunts.values.contains { $0.overnight.hasPendingSaves(for: id) }
                }) { result in
                    for hunt in fleet.hunts.values { hunt.overnight.updateHistoricalProfile(result) }
                    history[result.run.id] = result.run
                    reload += 1
                }
                Text(run.start.formatted(date: .abbreviated, time: .shortened) + " – " + run.through.formatted(date: .omitted, time: .shortened) +
                     String(format: "   ·   %.1f%% covered", run.coverage) + "   ·   \(run.gapCount) gaps   ·   \(run.clips) clips   ·   \(run.traces) traces")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }.padding(10).discoverySurface(studio, classicOpacity: 0.3, radius: 8)
        }
    }

    private func overnightSignals(_ rows: [DiscoverySummary.Entry]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            Text("Ranked by time observed · \(rows.count) results").font(.headline)
            Text("Shared frequencies count once above. Each row shows one session’s observations. Select a frequency to inspect its captures.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Text("Frequency").frame(width: 125, alignment: .leading)
                Text("Possible match").frame(maxWidth: .infinity, alignment: .leading)
                Text("Receiver").frame(width: 190, alignment: .leading)
                Text("Observed").frame(width: 70)
                Text("Visits").frame(width: 55)
                Text("Peak").frame(width: 77)
                Text("Confidence").frame(width: 60)
            }.font(.caption).foregroundStyle(.secondary)
                .padding(.vertical, studio ? 6 : 0)
                .background(studio ? StudioDeskColors.rail : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            LazyVStack(alignment: .leading, spacing: 9) {
                ForEach(rows) { entry in
                    let signal = entry.signal
                    HStack {
                        Button(SignalReference.hz(Double(signal.frequency))) { selected = entry }
                            .buttonStyle(.link).frame(width: 125, alignment: .leading)
                        Text(signal.station ?? signal.context ?? signal.suggestion ?? "Unknown")
                            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        Text(entry.run.receiver).lineLimit(1).frame(width: 190, alignment: .leading)
                            .help(entry.run.start.formatted())
                        Text(OvernightSession.duration(signal.duration)).frame(width: 70)
                        Text("×\(signal.appearances)").frame(width: 55)
                        Text(String(format: "%+.1f dB", signal.peak)).foregroundStyle(.mint).frame(width: 77)
                        Text(signal.confidence).frame(width: 60)
                    }.font(.callout.monospacedDigit())
                }
            }
        }
    }

    private func metric(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.bold().monospacedDigit())
                .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CombinedSignalReview: View {
    @ObservedObject var session: RadioSession
    let fleet: DiscoveryFleet
    let entry: DiscoverySummary.Entry
    @State private var records = [SignalDiscovery]()
    @State private var error = ""

    var body: some View {
        let device = session.receiverDevices.first { $0.discoveryKey == entry.run.receiverKey }
        let hunt = fleet.hunt(for: device)
        VStack {
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            ReportFrequency(run: entry.run, row: entry.signal, records: records, session: session,
                            hunt: hunt, reviewOnly: device == nil)
        }.task {
            do { records = entry.run.discoveries(in: try await fleet.journal.list().records) }
            catch { self.error = error.localizedDescription }
        }
    }
}
