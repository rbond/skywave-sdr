import SwiftUI

struct CombinedMorningView: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    let fleet: DiscoveryFleet
    @State private var history = [UUID: OvernightSession]()
    @State private var checkpoints = Set<UUID>()
    @State private var date = ""
    @State private var receiver: String?
    @State private var search = ""
    @State private var selected: DiscoverySummary.Entry?
    @State private var message = ""
    @State private var loading = true
    @State private var reload = 0
    @State private var contributions: TrainingContributions?

    init(session: RadioSession, fleet: DiscoveryFleet, morning: String = "") {
        self.session = session
        self.fleet = fleet
        _date = State(initialValue: morning)
    }

    private func refresh() async {
        do {
            let rows = try await fleet.reports.history()
            guard !Task.isCancelled else { return }
            history = DiscoverySummary.archived(rows)
            // archived() also gives unfinished checkpoints a display label.
            // Only finalized sessions are eligible for profile corrections.
            checkpoints = Set(rows.filter { $0.completion == nil }.map(\.id))
            message = ""
        } catch { message = error.localizedDescription }
        loading = false
    }

    private func helpStatus(_ summary: DiscoverySummary, filtered: Bool) -> String {
        if summary.runs.isEmpty {
            return loading ? "Reading local overnight reports…" :
                "No timed sessions found. Try Refresh or start a timer in All receivers or Overnight."
        }
        if !search.isEmpty {
            return "Search narrows the frequency rows. Clear the search to see them all. Totals and Copy report use the full morning and receiver selection."
        }
        if filtered { return "One receiver is selected. Choose All receivers to compare sessions for this morning." }
        return "Select a frequency to inspect that session’s captures, even with the receiver unplugged."
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let live = fleet.hunts.values.compactMap { $0.overnight.report }
            let all = history.merging(Dictionary(uniqueKeysWithValues: live.map { ($0.id, $0) })) { _, new in new }
            let dates = Set(all.values.map(\.morning)).sorted(by: >)
            let day = dates.contains(date) ? date : dates.first ?? ""
            let runs = all.values.filter { $0.morning == day }.sorted { $0.receiver < $1.receiver }
            let keys = Set(runs.map(\.receiverGroup))
            let filter = receiver.flatMap { keys.contains($0) ? $0 : nil }
            let summary = DiscoverySummary(runs, morning: day, receiver: filter)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    if studio {
                        StudioToolHeading(title: "Combined morning report", symbol: "sunrise.fill",
                            subtitle: day.isEmpty ? "Overnight sessions" : day)
                    } else {
                        Label("Combined morning report", systemImage: "sunrise.fill").font(.title2.bold())
                    }
                    Spacer()
                    SkywaveHelpButton(.combined, status: helpStatus(summary, filtered: filter != nil))
                    Button("Refresh", systemImage: "arrow.clockwise") { reload += 1 }
                    Button("Copy report", systemImage: "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        let report = summary.text + (contributions?.report(for: summary.runs) ?? "")
                        NSPasteboard.general.setString(report, forType: .string)
                        message = "Copied the selected report."
                    }.disabled(runs.isEmpty)
                    Button("Reports", systemImage: "folder") {
                        let folder = fleet.reports.folder
                        NSWorkspace.shared.open(FileManager.default.fileExists(atPath: folder.path) ? folder : fleet.root)
                    }
                }
                if !message.isEmpty { Text(message).font(.callout) }
                if dates.isEmpty {
                    if loading { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                    else { ContentUnavailableView("No timed sessions yet", systemImage: "moon.stars",
                        description: Text("Start a timer in All receivers or Overnight. Completed and running sessions appear here.")) }
                } else {
                    HStack {
                        Picker("Morning", selection: Binding(get: { day }, set: { date = $0; receiver = nil })) {
                            ForEach(dates, id: \.self) { Text($0).tag($0) }
                        }.frame(width: 200)
                        Picker("Receiver", selection: Binding(get: { filter }, set: { receiver = $0 })) {
                            Text("All receivers").tag(nil as String?)
                            ForEach(keys.sorted(), id: \.self) { key in
                                Text(runs.first { $0.receiverGroup == key }?.receiver ?? "SDR").tag(Optional(key))
                            }
                        }.frame(maxWidth: 320)
                        TextField("Frequency, signal or receiver", text: $search).textFieldStyle(.roundedBorder)
                    }.studioToolPanel(studio)
                    Text("Sessions starting between local noon and the following noon. Coverage weights each receiver by its monitored and missing time.")
                        .font(.caption).foregroundStyle(.secondary)
                    summaryView(summary, unfinished: checkpoints.subtracting(live.map(\.id)))
                }
            }.padding(16)
        }
        .task(id: reload) { await refresh() }
        .sheet(item: $selected) { entry in
            CombinedSignalReview(session: session, fleet: fleet, entry: entry)
        }
    }

    private var availableSetups: [DiscoverySetup] {
        let receivers = fleet.hunts.values.flatMap { $0.options.saved + [$0.options.setup] }
        return receivers + history.values.compactMap(\.setup)
    }

    private func summaryView(_ summary: DiscoverySummary, unfinished: Set<UUID>) -> some View {
        let setups = availableSetups
        let rows = summary.ranked.filter { entry in
            let s = entry.signal
            return search.isEmpty || [String(s.frequency), SignalReference.hz(Double(s.frequency)), entry.run.receiver,
                s.station ?? "", s.suggestion ?? "", s.context ?? ""].contains { $0.localizedStandardContains(search) }
        }
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    metric("Receivers", "\(summary.receivers)")
                    metric("Coverage", String(format: "%.1f%%", summary.coverage))
                    metric("Distinct groups", "\(summary.frequencies)")
                    metric("Audio clips", "\(summary.clips)")
                    metric("Waterfalls", "\(summary.traces)")
                }.padding(12).discoverySurface(studio, classicOpacity: 0.5, radius: 10)
                TrainingContributionPanel(runs: summary.runs, store: fleet.journal.training,
                    contributions: $contributions, reload: reload)
                ForEach(summary.runs) { run in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(run.receiver).bold()
                            Text(run.mode.rawValue + " · " + run.dialLabel)
                            Spacer()
                            Text(run.completion ?? "Monitoring").foregroundStyle(run.completion == nil ? Color.mint : .secondary)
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
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 6)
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
