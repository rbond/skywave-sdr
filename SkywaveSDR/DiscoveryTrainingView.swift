import SwiftUI

struct TrainingControls: View {
    @ObservedObject var collector: TrainingCollector
    let store: TrainingStore
    let receiver: String
    let reports: DiscoveryReports
    @State private var show = false
    var body: some View {
        HStack {
            Button("Training samples…", systemImage: "waveform.badge.plus") { show = true }
            Spacer()
            Text(collector.enabled ? "On · \(collector.saved) saved" : "Off")
                .foregroundStyle(collector.enabled ? Color.mint : .secondary).font(.caption)
        }
        .sheet(isPresented: $show) {
            TrainingLibrary(collector: collector, store: store, receiver: receiver, reports: reports)
        }
    }
}

enum TrainingFilter: String, CaseIterable {
    case all = "All samples", queue = "Review queue", pending = "Unreviewed", confirmed = "Confirmed"
    case rejected = "Rejected", issues = "Quality notes", export = "Exportable"

    func matching(_ rows: [TrainingDataset.Item]) -> [TrainingDataset.Item] {
        switch self {
        case .all: return rows
        case .queue: return TrainingDataset.reviewQueue(rows)
        case .pending: return rows.filter { $0.sample.verdict == .pending }
        case .confirmed: return rows.filter { $0.sample.verdict == .accepted }
        case .rejected: return rows.filter { $0.sample.verdict == .rejected }
        case .issues: return rows.filter { $0.warning != nil }
        case .export: return rows.filter(\.eligible)
        }
    }
}

struct TrainingLibrary: View {
    @ObservedObject var collector: TrainingCollector
    let store: TrainingStore
    let receiver: String
    let reports: DiscoveryReports

    private enum Scope: Hashable { case all, session(UUID), manual }
    private enum Page { case samples, quality, model }
    @State private var scope = Scope.all
    @State private var data = TrainingDataset(items: [])
    @State private var runs = [OvernightSession]()
    @State private var selected: UUID?
    @State private var issue = ""
    @State private var search = ""
    @State private var filter = TrainingFilter.all
    @State private var page = Page.samples
    @State private var revision = 0
    @State private var loading = true
    @Environment(\.dismiss) private var dismiss

    private func refresh() async {
        loading = true
        var warnings = [String]()
        do {
            let next = try await store.assess()
            guard !Task.isCancelled else { return }
            data = next
            if next.unreadable > 0 { warnings.append("\(next.unreadable) unreadable training entries.") }
        } catch {
            guard !Task.isCancelled else { return }
            data = TrainingDataset(items: [])
            warnings.append(error.localizedDescription)
        }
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

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text("Training samples").font(.title2.bold())
                Picker("View", selection: $page) {
                    Text("Samples").tag(Page.samples)
                    Text("Dataset quality").tag(Page.quality)
                    Text("Model check").tag(Page.model)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button("Open folder") { NSWorkspace.shared.open(store.root) }.disabled(data.items.isEmpty)
                Button("Refresh") { revision += 1 }.disabled(loading)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack {
                Picker("Session", selection: $scope) {
                    Text("All receivers and sessions").tag(Scope.all)
                    Text("Outside overnight sessions").tag(Scope.manual)
                    ForEach(runs) { run in
                        Text(run.start.formatted(date: .abbreviated, time: .shortened) + " · " + run.receiver)
                            .tag(Scope.session(run.id))
                    }
                    ForEach(Set(data.items.compactMap(\.sample.runID)).subtracting(runs.map(\.id))
                        .sorted { $0.uuidString < $1.uuidString }, id: \.self) { id in
                        Text("Session " + id.uuidString.prefix(8)).tag(Scope.session(id))
                    }
                }.frame(maxWidth: 462)
                Spacer()
                Text("Library · \(data.items.count + data.unreadable)/500 · " +
                    String(format: "%.1f / 128 MB", Double(data.bytes)/1e6)).monospacedDigit().foregroundStyle(.secondary)
            }
            if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
            Divider()
            switch page {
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
        .frame(width: 806, height: 558).padding(18)
        .task(id: revision) { await refresh() }
        .onChange(of: collector.saved) { _, _ in revision += 1 }
        .onChange(of: scope) { _, _ in selected = nil; search = ""; filter = .all }
        .onChange(of: filter) { _, _ in selected = nil }
    }

    private func samplesHelp(visible: Int) -> String? {
        if loading { return "Reading samples from this Mac…" }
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
        if filter == .queue {
            return "The queue picks one trace per unconfirmed group. Click Save review before changing rows. Leave uncertain signals Unreviewed."
        }
        return collector.enabled
            ? "Collecting on \(receiver) while detection runs. The session picker changes which samples you see."
            : "Collection is off for \(receiver). You can still review saved samples and test the model offline."
    }

    private func samples(_ rows: [TrainingDataset.Item]) -> some View {
        let visible = filter.matching(rows).filter { item in
            let sample = item.sample
            return search.isEmpty || [sample.description, sample.label, sample.notes, sample.verdict.rawValue,
                sample.entry.title, item.warning ?? ""].contains { $0.localizedStandardContains(search) }
        }
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Collection · " + receiver).bold().lineLimit(1)
                Spacer()
                SkywaveHelpButton(.samples, status: samplesHelp(visible: visible.count))
            }
            HStack(spacing: 14) {
                Toggle("Collect while detecting", isOn: $collector.enabled)
                Toggle("Fine spectrum", isOn: $collector.fineDetail).disabled(!collector.enabled)
                    .help("Use a short I/Q buffer in memory for a narrow spectrum around the detected signal. Raw I/Q is saved only with the separate I/Q option.")
                Toggle("Dial audio (up to 3 s)", isOn: $collector.audio).disabled(!collector.enabled)
                Toggle("Raw I/Q (128 KiB max)", isOn: $collector.iq).disabled(!collector.enabled)
            }
            Text("Waterfalls, measurements and setup names stay local. Fine spectrum saves a narrow snapshot using temporary I/Q. Audio is dial-only. Raw I/Q saves the full span and may include other transmissions.")
                .fixedSize(horizontal: false, vertical: true)
            Text("After 5 s of activity · One per minute per SDR and one per frequency every 30 min · Stops at session end or the storage limit. The Overnight free-space reserve applies.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !collector.issue.isEmpty { Text(collector.issue).foregroundStyle(.orange) }
            HStack {
                Picker("Show", selection: $filter) {
                    ForEach(TrainingFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.frame(width: 214)
                Text("\(visible.count) of \(rows.count)").foregroundStyle(.secondary).monospacedDigit()
                TextField("Search labels, setup or frequency", text: $search).textFieldStyle(.roundedBorder)
            }
            if filter == .queue {
                Text("One usable trace per session and frequency group without a confirmation. A decision applies only to that sample.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            HStack(spacing: 14) {
                List(visible, selection: $selected) { item in
                    let sample = item.sample
                    VStack(alignment: .leading, spacing: 3) {
                        Text(sample.entry.observation.frequencyLabel + " · " + sample.verdict.rawValue).bold()
                        Text(sample.label.isEmpty ? item.measurements : sample.label).lineLimit(1)
                            .font(.callout).foregroundStyle(.secondary)
                        Text(SignalDiscovery.utc(sample.entry.date)).font(.caption).foregroundStyle(.secondary)
                    }.tag(item.id)
                }.frame(width: 274)
                if let item = visible.first(where: { $0.id == selected }) ?? visible.first {
                    TrainingReview(store: store, sample: item.sample, assessment: item) {
                        revision += 1
                    }.id(item.id)
                } else {
                    ContentUnavailableView("No matching samples", systemImage: "waveform",
                        description: Text(data.items.isEmpty ? "Enable collection and leave Detect Signals running on a live SDR." :
                            "Try All samples or select a different session."))
                }
            }
        }
    }
}

private extension TrainingDataset.Item {
    var measurements: String {
        let m = sample.entry.measurements
        return [m.width.map { SignalReference.hz($0) + " wide" },
                m.margin.map { String(format: "%.1f dB above noise", $0) }]
            .compactMap { $0 }.joined(separator: " · ")
    }
}

private struct TrainingReview: View {
    let store: TrainingStore
    @State var sample: TrainingSample
    let assessment: TrainingDataset.Item
    let refresh: () -> Void
    @State private var rows = [[Float]]()
    @State private var sound: NSSound?
    @State private var message = ""
    @State private var deleting = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 7) {
                Text(sample.description).font(.callout)
                if !rows.isEmpty { WaterfallView(rows: rows, historyDepth: rows.count).frame(height: 74) }
                if let detail = sample.detail { TrainingSpectrumView(detail: detail, observedHz: sample.entry.frequency) }
                if let note = assessment.warning { Text(note).font(.caption).foregroundStyle(.orange) }
                HStack {
                    Text(assessment.measurements).font(.callout)
                    if let crop = assessment.waterfall {
                        Text(SignalReference.hz(crop.effectiveBinHz) + "/bin").font(.callout)
                    }
                    Spacer()
                    Button("Files") { NSWorkspace.shared.open(store.folder(sample.id)) }
                }
                if sound != nil || assessment.iq {
                    HStack {
                        if let sound {
                            Button("Play audio") { sound.stop(); sound.play() }
                        }
                        if assessment.iq { Text("\(sample.iqBytes) bytes I/Q · \(sample.rate) S/s").font(.caption) }
                    }
                }
                if sample.entry.title != sample.entry.observation.frequencyLabel {
                    Text("Suggestion when captured · " + sample.entry.title).font(.callout).foregroundStyle(.secondary)
                }
                Picker("Decision", selection: $sample.verdict) {
                    ForEach(TrainingSample.Verdict.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                TextField("Classification to confirm or reject", text: $sample.label).textFieldStyle(.roundedBorder)
                TextField("Review notes", text: $sample.notes).textFieldStyle(.roundedBorder)
                HStack {
                    Button("Delete…", role: .destructive) { deleting = true }
                    Spacer()
                    Button("Save review") {
                        Task {
                            do { try await store.review(sample); message = "Review saved"; refresh() }
                            catch { message = error.localizedDescription }
                        }
                    }
                }
                if !message.isEmpty { Text(message).font(.callout) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .task {
            do {
                let media = try await store.media(sample.id)
                if let width = media.rows.first?.count, width > 0, media.rows.allSatisfy({ $0.count == width }) {
                    rows = media.rows
                }
                if assessment.audio { sound = media.audio.flatMap { NSSound(data: $0) } }
            } catch { message = error.localizedDescription }
        }
        .onDisappear { sound?.stop() }
        .alert("Delete this training sample and its media?", isPresented: $deleting) {
            Button("Delete", role: .destructive) {
                Task {
                    do { try await store.remove(sample.id); refresh() }
                    catch { message = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}
