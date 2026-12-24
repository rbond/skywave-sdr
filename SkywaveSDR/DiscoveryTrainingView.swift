import SwiftUI

extension Notification.Name {
    static let decoderTrainingSaved = Notification.Name("Skywave.decoderTrainingSaved")
}

/// Keep reviews at the window level. A change of physical receiver replaces
/// the Live view, but must not tear down a draft or a training experiment.
@MainActor final class DiscoveryTrainingPresentation: ObservableObject {
    struct Request: Identifiable {
        let id = UUID()
        let hunt: SignalHunt?
        let run: UUID?
        let collector: TrainingCollector

        @MainActor init(hunt: SignalHunt? = nil, run: UUID? = nil) {
            self.hunt = hunt
            self.run = run
            collector = hunt?.training ?? TrainingCollector()
        }

        @MainActor func canCollect(_ devices: [RadioDevice]) -> Bool {
            guard run == nil, let device = hunt?.device else { return false }
            return devices.contains { $0.physicalIdentity == device.physicalIdentity }
        }
    }

    @Published var request: Request?
    @Published private(set) var revision = 0
    func dismissed() { revision += 1 }
}

struct DiscoveryTrainingSheet: View {
    @ObservedObject var session: RadioSession
    let fleet: DiscoveryFleet
    let request: DiscoveryTrainingPresentation.Request

    var body: some View {
        TrainingLibrary(collector: request.collector, store: fleet.journal.training,
            receiver: request.hunt?.discoverySource.label ?? "", reports: fleet.reports,
            initialRun: request.run, reviewOnly: !request.canCollect(session.receiverDevices))
    }
}

struct TrainingControls: View {
    @EnvironmentObject private var training: DiscoveryTrainingPresentation
    @Environment(\.receiverDeskLayout) private var layout
    @ObservedObject private var collector: TrainingCollector
    let hunt: SignalHunt

    init(hunt: SignalHunt) {
        self.hunt = hunt
        collector = hunt.training
    }

    var body: some View {
        HStack {
            Button("Training samples…", systemImage: "waveform.badge.plus") {
                training.request = .init(hunt: hunt)
            }
            Spacer()
            let status = collector.enabled ? "On · \(collector.saved) saved" : "Off"
            if layout == .studio {
                StudioStatus(label: status, color: collector.enabled ? .green : .secondary)
            } else {
                Text(status).foregroundStyle(collector.enabled ? Color.mint : .secondary).font(.caption)
            }
        }
    }
}

enum TrainingFilter: String, CaseIterable {
    case all = "All samples", guided = "Guided review", queue = "Review queue", priority = "Review priorities"
    case pending = "Unreviewed", confirmed = "Confirmed", decoderConfirmed = "Decoder confirmed"
    case rejected = "Rejected", issues = "Quality notes", export = "Exportable"

    case excluded = "Excluded confirmations"
    case controls = "Usable controls", lowContrast = "Low contrast"

    func matching(_ rows: [TrainingDataset.Item], readiness: TrainingReadiness? = nil) -> [TrainingDataset.Item] {
        switch self {
        case .all: return rows
        case .queue: return TrainingDataset.reviewQueue(rows)
        case .guided: return GuidedEvidence.queue(rows)
        case .priority:
            let ranked = readiness ?? TrainingReadiness(items: rows)
            let visible = Set(rows.map(\.id))
            return ranked.priorities.filter { visible.contains($0.id) }
        case .excluded: return rows.filter { $0.sample.verdict == .accepted && TrainingReadiness.family(for: $0) == nil }
        case .controls: return rows.filter { TrainingReadiness.family(for: $0) == "Other" }
        case .lowContrast:
            return rows.filter { $0.sample.verdict == .pending && $0.problem == TrainingWaterfall.Issue.lowContrast.rawValue }
        case .pending: return rows.filter { $0.sample.verdict == .pending }
        case .confirmed: return rows.filter { $0.sample.verdict == .accepted }
        case .decoderConfirmed: return rows.filter { $0.sample.isDecoderConfirmed }
        case .rejected: return rows.filter { $0.sample.verdict == .rejected }
        case .issues: return rows.filter { $0.warning != nil }
        case .export: return rows.filter(\.eligible)
        }
    }
}

struct TrainingLibrary: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    @ObservedObject var collector: TrainingCollector
    let store: TrainingStore
    let receiver: String
    let reports: DiscoveryReports
    private let loadSchedule: @Sendable () async -> ShortwaveSchedule?

    private enum Scope: Hashable { case all, session(UUID), manual }
    private enum Page: String, CaseIterable {
        case samples = "Samples", readiness = "Readiness", quality = "Dataset quality"
        case model = "Model check", train = "Train & compare"

        var symbol: String {
            switch self {
            case .samples: "waveform"
            case .readiness: "chart.bar"
            case .quality: "checklist"
            case .model: "cpu"
            case .train: "chart.xyaxis.line"
            }
        }
    }
    private let reviewOnly: Bool

    init(collector: TrainingCollector, store: TrainingStore, receiver: String, reports: DiscoveryReports,
         initialRun: UUID? = nil, reviewOnly: Bool = false,
         loadSchedule: @escaping @Sendable () async -> ShortwaveSchedule? = { await ShortwaveSchedule.cached() }) {
        self.collector = collector
        self.store = store
        self.receiver = receiver
        self.reports = reports
        self.loadSchedule = loadSchedule
        self.reviewOnly = reviewOnly || initialRun != nil
        _filter = State(initialValue: initialRun == nil ? .guided : .all)
        _scope = State(initialValue: initialRun.map(Scope.session) ?? .all)
    }

    @State private var readiness = TrainingReadiness()
    @State private var scope = Scope.all
    @State private var data = TrainingDataset(items: [])
    @State private var runs = [OvernightSession]()
    @State private var selected: UUID?
    @State private var issue = ""
    @State private var search = ""
    @State private var filter: TrainingFilter
    @State private var schedule: ShortwaveSchedule?
    @State private var hintPreference: Bool?
    private var showHints: Binding<Bool> {
        Binding(get: { hintPreference ?? (filter == .guided) }, set: { hintPreference = $0 })
    }
    @State private var navigation = ReviewNavigation()
    @State private var dataVersion = 0
    @State private var ranking: Ranking?
    @State private var mediaOptions = false

    private struct RankKey: Hashable {
        let scope: Scope
        let version: Int
    }

    private struct Ranking {
        let key: RankKey
        let items: [TrainingDataset.Item]
    }
    @State private var page = Page.samples
    @State private var revision = 0
    @State private var editingReview = false
    @State private var deferredCapture = false
    @State private var loading = true
    @State private var fullRefresh = true
    @State private var fitting = false
    @Environment(\.dismiss) private var dismiss

    private func captureSaved() {
        guard !fitting else { return } // Finishing a fit already refreshes the library.
        if editingReview { deferredCapture = true }
        else { revision += 1 }
    }

    private func refresh() async {
        loading = true
        var warnings = [String]()
        if fullRefresh {
            schedule = await loadSchedule()
            guard !Task.isCancelled else { return }
        }
        do {
            let next = try await store.assess(reusing: fullRefresh ? nil : data)
            guard !Task.isCancelled else { return }
            let dashboard = await store.readiness(next.items)
            guard !Task.isCancelled else { return }
            // A decoder can confirm the same group while someone is typing.
            // Don't let a new queue ranking unmount their draft.
            if editingReview && !fullRefresh {
                deferredCapture = true
                loading = false
                return
            }
            readiness = dashboard
            fullRefresh = false
            data = next
            if next.unreadable > 0 { warnings.append("\(next.unreadable) unreadable training entries.") }
        } catch {
            guard !Task.isCancelled else { return }
            data = TrainingDataset(items: [])
            readiness = TrainingReadiness()
            warnings.append(error.localizedDescription)
        }
        dataVersion += 1
        do {
            let history = try await reports.history()
            guard !Task.isCancelled else { return }
            runs = history.sorted { $0.start > $1.start }
        } catch { warnings.append("Overnight reports unavailable. " + error.localizedDescription) }
        guard !Task.isCancelled else { return }
        issue = warnings.joined(separator: " ")
        loading = false
    }

    private var scopedItems: [TrainingDataset.Item] {
        switch scope {
        case .all: return data.items
        case .manual: return data.items.filter { $0.sample.runID == nil }
        case .session(let id): return data.items.filter { $0.sample.runID == id }
        }
    }

    private var session: OvernightSession? {
        if case .session(let id) = scope { return runs.first { $0.id == id } }
        return nil
    }

    private var libraryStatus: String {
        "\((data.items.count + data.unreadable).formatted()) / \(TrainingStore.maximumSamples.formatted()) · " +
            String(format: "%.1f MiB / %d GiB", Double(data.bytes) / 1_048_576, TrainingStore.maximumBytes / 1_073_741_824)
    }

    @ViewBuilder private var pagePicker: some View {
        if studio {
            StudioToolTabs("Training", selection: $page, items: Page.allCases,
                           title: { $0.rawValue }, symbol: { $0.symbol })
        } else {
            Picker("View", selection: $page) {
                ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).controlSize(.small).labelsHidden()
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 8 : 10) {
            HStack(spacing: 12) {
                if studio {
                    StudioToolHeading(title: "Training samples", symbol: "waveform.badge.plus", subtitle: libraryStatus)
                        .help("All receivers share this library. Collection stops at either limit or at the free-space reserve.")
                } else {
                    Text("Training samples").font(.title2.bold())
                    Text(libraryStatus).monospacedDigit().foregroundStyle(.secondary)
                        .help("All receivers share this library. Collection stops at either limit or at the free-space reserve.")
                }
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button("Open folder") { NSWorkspace.shared.open(store.root) }.disabled(data.items.isEmpty)
                Button("Refresh") { fullRefresh = true; revision += 1 }.disabled(loading || fitting)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).disabled(fitting)
            }
            HStack {
                pagePicker.fixedSize().disabled(fitting)
                Spacer()
                if page == .train || page == .readiness {
                    Text("All receivers and sessions").foregroundStyle(.secondary)
                    SkywaveHelpButton(page == .readiness ? .readiness : .retraining)
                } else { sessionPicker }
            }
            if data.items.count + data.unreadable >= TrainingStore.maximumSamples || data.bytes >= TrainingStore.maximumBytes {
                Label("Library full. Back up the Training folder and remove unwanted samples before collecting more.",
                      systemImage: "externaldrive.badge.exclamationmark").foregroundStyle(.orange).font(.callout)
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
            if !studio { Divider() }
            switch page {
            case .readiness:
                TrainingReadinessView(summary: readiness) { newFilter in
                    scope = .all
                    filter = newFilter
                    search = ""
                    selected = nil
                    page = .samples
                }.disabled(loading)
            case .train:
                SignalTrainingLabView(store: store, data: data, runs: runs, loading: loading, fitting: $fitting) {
                    scope = .all
                    filter = .queue
                    search = ""
                    selected = nil
                    page = .samples
                }
            case .quality:
                TrainingQualityView(store: store, items: scopedItems, session: session,
                    runs: scope == .all ? runs : [], select: { scope = .session($0) },
                    review: { filter = $0; search = ""; selected = nil; page = .samples })
                    .id(scope)
            case .model:
                SignalModelView(items: scopedItems, loading: loading) {
                    filter = .queue
                    search = ""
                    selected = nil
                    page = .samples
                }
                .id(scope)
            case .samples:
                samples(scopedItems)
            }
        }
        .frame(width: 916, height: min(654, max(550, (NSScreen.main?.visibleFrame.height ?? 800) - 100))).padding(16)
        .studioDetailCanvas(studio)
        .interactiveDismissDisabled(fitting)
        .task(id: revision) { await refresh() }
        .onChange(of: collector.saved) { _, _ in captureSaved() }
        .onReceive(NotificationCenter.default.publisher(for: .decoderTrainingSaved, object: store)
            .receive(on: RunLoop.main)) { _ in captureSaved() }
        .onChange(of: editingReview) { _, editing in
            if !editing && deferredCapture {
                deferredCapture = false
                captureSaved()
            }
        }
        .onChange(of: fitting) { _, running in if !running { revision += 1 } }
        .task(id: RankKey(scope: scope, version: dataVersion)) {
            // Ranking only uses previously assessed metadata. Don't repeat it
            // when the selection, draft, search string or collector changes.
            let key = RankKey(scope: scope, version: dataVersion)
            let rows = scopedItems
            let sorted = await store.guidedQueue(rows)
            guard !Task.isCancelled else { return }
            ranking = Ranking(key: key, items: sorted)
        }
        .onChange(of: scope) { _, _ in selected = nil; navigation = ReviewNavigation(); search = "" }
        .onChange(of: filter) { _, _ in selected = nil; navigation = ReviewNavigation() }
        .onChange(of: search) { _, _ in navigation = ReviewNavigation() }
    }

    private struct SampleSession: Identifiable {
        let id: UUID
        let date: Date
        let name: String
    }

    /// Samples can outlive the report. Keep the plan name and first sample
    /// time available even when an archived session can no longer be loaded.
    private var sampleSessions: [SampleSession] {
        let archived = Set(runs.map(\.id))
        var sessions = [UUID: SampleSession]()
        for item in data.items {
            guard let id = item.sample.runID, !archived.contains(id) else { continue }
            let entry = item.sample.entry
            if let previous = sessions[id], previous.date <= entry.date { continue }
            let label = entry.monitorPlanName ?? entry.receiver
            sessions[id] = SampleSession(id: id, date: entry.date, name: label)
        }
        return sessions.values.sorted { $0.date > $1.date }
    }

    private var sessionPicker: some View {
        Picker("Session", selection: Binding(get: { scope }, set: { scope = $0; filter = .all })) {
            Text("All receivers and sessions").tag(Scope.all)
            Text("Outside monitoring sessions").tag(Scope.manual)
            ForEach(runs) { run in
                Text(run.start.formatted(date: .abbreviated, time: .shortened) + " · " + run.receiver)
                    .tag(Scope.session(run.id))
            }
            ForEach(sampleSessions) { run in
                Text(run.date.formatted(date: .abbreviated, time: .shortened) + " · " + run.name)
                    .tag(Scope.session(run.id))
            }
        }.labelsHidden().frame(maxWidth: 318)
            .help(session.map { $0.start.formatted() + " · " + $0.receiver } ?? "Filter by receiver and monitoring session")
    }

    private func samplesHelp(visible: Int) -> String? {
        if loading { return "Reading samples from this Mac…" }
        if visible == 0 && !navigation.skipped.isEmpty {
            return "Skipped samples are still in your library. Choose Restore skipped to see them again."
        }
        if visible == 0 && filter == .guided && !data.items.isEmpty {
            if readiness.decoderConfirmed > 0 {
                return "Guided review shows unreviewed samples. Choose Show → Decoder confirmed to inspect saved decodes."
            }
            return "Guided review needs a distinct, usable, unreviewed waterfall. Try All samples, clear the search or change the session."
        }
        if visible == 0 && filter == .decoderConfirmed {
            return "No decoder confirmations match this selection. Check the session and search. A dial frequency or short audio preview alone cannot confirm a mode."
        }
        if reviewOnly { return "Review saved samples here. For scheduled collection, choose Automatic Captures in Background Monitoring. Live collection is under Watchlist." }
        if !collector.issue.isEmpty && !collector.enabled { return collector.issue }
        if visible == 0 {
            if !data.items.isEmpty {
                return "Clear the search and choose All samples and All receivers and sessions. The review queue skips groups with a usable confirmation."
            }
            if !collector.enabled {
                return "Collection is off. Enable Collect while detecting and run Detect Signals on a live SDR to start a library."
            }
            return "Collection is on. Keep a live signal in view for at least five seconds. A journal save alone does not create a training sample."
        }
        if filter == .guided { return "Start with samples that have more evidence. Compare a reference, listen or skip. Only Save review changes a label." }
        if filter == .priority { return "Priorities favor underrepresented setups and bands. A search range cannot confirm a signal family." }
        if filter == .queue {
            return "The queue picks one trace per unconfirmed group. Click Save review before changing rows. Leave uncertain signals Unreviewed."
        }
        return collector.enabled
            ? "Collecting on \(receiver) while detection runs. The session picker changes which samples you see."
            : "Collection is off for \(receiver). You can still review saved samples and test the model offline."
    }

    private var collectionControls: some View {
        HStack(spacing: 12) {
            if reviewOnly {
                Label("Saved samples", systemImage: "internaldrive").bold()
                Text("Review and train locally. Choose Automatic Captures in a plan or Training samples under Watchlist.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Toggle("Collect while detecting", isOn: $collector.enabled)
                    .toggleStyle(.switch).controlSize(.small)
                    .help("Save local training samples while Detect Signals runs on this SDR. Collection stops when detection or the timed session ends.")
                Button("Media options…", systemImage: "slider.horizontal.3") { mediaOptions = true }
                    .popover(isPresented: $mediaOptions) { TrainingMediaOptions(collector: collector) }
                Text(receiver).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary).help(receiver)
            }
            Spacer(minLength: 0)
            if !reviewOnly && collector.enabled {
                Text(TrainingMediaOptions.summary(collector)).font(.caption).fixedSize()
            }
            SkywaveHelpButton(.samples, status: samplesHelp(visible: scopedItems.count))
        }
    }

    private func samples(_ rows: [TrainingDataset.Item]) -> some View {
        let waiting = filter == .guided && ranking?.key.scope != scope
        // Keep the existing rows mounted while a background save is assessed
        // so a draft or a playing clip is not discarded on each refresh.
        let candidates = filter == .guided ? (waiting ? [] : ranking?.items ?? [])
            : filter.matching(rows, readiness: readiness)
        let visible = candidates.filter { item in
            let sample = item.sample
            return !navigation.skipped.contains(item.id) && (search.isEmpty ||
                [sample.description, sample.label, sample.notes, sample.verdict.rawValue,
                 sample.entry.title, sample.decoderValidation?.summary ?? "", item.warning ?? ""]
                    .contains { $0.localizedStandardContains(search) })
        }
        let item = visible.first { $0.id == selected } ?? visible.first
        return VStack(alignment: .leading, spacing: 9) {
            collectionControls.studioToolPanel(studio, padding: 8)
            if !reviewOnly && !collector.issue.isEmpty { Text(collector.issue).foregroundStyle(.orange) }
            HStack {
                Picker("Show", selection: $filter) {
                    ForEach(TrainingFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.frame(width: 225)
                Text("\(visible.count) of \(rows.count)").foregroundStyle(.secondary).monospacedDigit()
                if !navigation.skipped.isEmpty {
                    Button("Restore skipped (\(navigation.skipped.count))") {
                        selected = navigation.last
                        navigation = ReviewNavigation()
                    }.controlSize(.small)
                }
                TextField("Search labels, setup or frequency", text: $search).textFieldStyle(.roundedBorder)
                SkywaveHelpButton(.guidedReview, label: "Review help")
            }
            if filter == .guided {
                Text("More evidence first · One example per group. Skip anything you can’t identify.").font(.callout).foregroundStyle(.secondary)
            } else if filter == .priority {
                Text("One trace per group, favoring gaps in coverage. A band alone cannot identify a signal.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if filter == .queue {
                Text("One usable trace per session and frequency group without a confirmation. A decision applies only to that sample.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if filter == .decoderConfirmed {
                Text("A decoder identified these transmissions. You can change the family or decision and save your review.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: studio ? 10 : 14) {
                if !studio || !visible.isEmpty {
                    List(visible, selection: $selected) { row in sampleRow(row).tag(row.id) }
                        .scrollContentBackground(studio ? .hidden : .automatic)
                        .frame(width: 268)
                        .studioToolPanel(studio, padding: 2)
                        .onChange(of: item?.id, initial: true) { _, id in
                            if let id, selected != id { selected = id }
                        }
                }
                if let item {
                    TrainingReview(store: store, assessment: item, schedule: schedule,
                                   showHints: showHints, editingReview: $editingReview, refresh: {
                        deferredCapture = false
                        editingReview = false
                        revision += 1
                    }) {
                        selected = navigation.skip(item.id, in: visible)
                    }.id(item.id).studioToolPanel(studio, padding: 9)
                } else if loading || waiting {
                    ProgressView("Reading training samples…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView {
                        Label(navigation.skipped.isEmpty ? "No matching samples" : "End of this list", systemImage: "waveform")
                    } description: {
                        Text(samplesHelp(visible: 0) ?? "Try a different session.")
                    } actions: {
                        if !rows.isEmpty {
                            Button("Show all samples") { filter = .all; search = ""; navigation = ReviewNavigation() }
                        }
                    }.studioToolPanel(studio)
                }
            }.frame(maxHeight: .infinity)
        }
    }

    private func sampleRow(_ row: TrainingDataset.Item) -> some View {
        let sample = row.sample
        return VStack(alignment: .leading, spacing: 3) {
            if studio {
                HStack {
                    Text(sample.entry.observation.frequencyLabel).bold().monospacedDigit()
                    Spacer(minLength: 3)
                    Text(sample.verdict.rawValue).font(.caption.weight(.medium))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.primary.opacity(0.08), in: Capsule())
                }.lineLimit(1)
            } else {
                Text(sample.entry.observation.frequencyLabel + " · " + sample.verdict.rawValue).bold().lineLimit(1)
            }
            HStack(spacing: 6) {
                Text(sample.label.isEmpty ? row.measurements : sample.label).lineLimit(1)
                if sample.isDecoderConfirmed {
                    Label("Decoder", systemImage: "checkmark.seal").font(.caption)
                        .fixedSize().foregroundStyle(Color.accentColor)
                }
            }.font(.callout).foregroundStyle(.secondary)
            Text(SignalDiscovery.utc(sample.entry.date)).font(.caption).foregroundStyle(.secondary)
            if filter == .guided {
                Text(GuidedEvidence.reason(row)).font(.caption).lineLimit(2)
            } else if filter == .priority, let reason = readiness.reasons[row.id] {
                Text(reason).font(.caption).foregroundStyle(Color.accentColor)
            }
        }.padding(.vertical, studio ? 4 : 0)
    }
}

extension TrainingStore {
    func guidedQueue(_ items: [TrainingDataset.Item]) -> [TrainingDataset.Item] {
        GuidedEvidence.queue(items)
    }
}

/// Skip is a view operation. Never save, reject or reclassify a sample.
struct ReviewNavigation {
    private(set) var skipped = Set<UUID>()
    private(set) var last: UUID?

    mutating func skip(_ id: UUID, in visible: [TrainingDataset.Item]) -> UUID? {
        guard let index = visible.firstIndex(where: { $0.id == id }) else { return nil }
        skipped.insert(id)
        last = id
        return visible.dropFirst(index + 1).first?.id ?? visible.prefix(index).first?.id
    }
}

extension TrainingDataset.Item {
    var measurements: String {
        let m = sample.entry.measurements
        return [m.width.map { SignalReference.hz($0) + " wide" },
                m.margin.map { String(format: "%.1f dB above noise", $0) }]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

private struct TrainingMediaOptions: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    @ObservedObject var collector: TrainingCollector
    @Environment(\.dismiss) private var dismiss

    static func summary(_ collector: TrainingCollector) -> String {
        let media = [collector.fineDetail ? "Fine spectrum" : nil, collector.audio ? "Dial" : nil,
                     collector.candidateAudio ? "Off-dial" : nil, collector.iq ? "I/Q" : nil].compactMap { $0 }
        return media.isEmpty ? "Waterfalls only" : media.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if studio {
                    StudioToolHeading(title: "Training media", symbol: "slider.horizontal.3")
                } else {
                    Text("Training media").font(.headline)
                }
                Spacer()
                SkywaveHelpButton(.samples)
                Button("Done") { dismiss() }
            }
            Text("Waterfalls, measurements and setup names stay on this Mac. Each option applies to future samples on this receiver.")
            VStack(alignment: .leading, spacing: 10) {
                Toggle("Fine spectrum", isOn: $collector.fineDetail)
                Text("Keep a narrow spectrum plot from a temporary I/Q buffer.").foregroundStyle(.secondary)
                Toggle("Dial audio (up to 3 s)", isOn: $collector.audio)
                Toggle("Off-dial audio (up to 3 s)", isOn: $collector.candidateAudio)
                Text("Save a clip from elsewhere in this SDR’s live span using temporary I/Q. The dial stays put. The current analog mode may not match the signal, so a clip can sound garbled.").foregroundStyle(.secondary)
                Toggle("Raw I/Q (128 KiB max)", isOn: $collector.iq)
                Text("Stores a separate copy from the full span. It may include other transmissions. Audio and fine spectrum work with this off.").foregroundStyle(.secondary)
            }.studioToolPanel(studio)
            Divider()
            Text("After 5 s of activity · One sample per minute per SDR and one per group every 30 min. The library limits and free-space reserve apply.").font(.caption)
            if !collector.enabled { Text("Turn on Collect while detecting to start saving samples.").foregroundStyle(.orange) }
        }.frame(width: studio ? 410 : 370, alignment: .leading).fixedSize(horizontal: false, vertical: true).padding()
            .studioDetailCanvas(studio)
    }
}
