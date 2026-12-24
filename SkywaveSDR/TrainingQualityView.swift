import SwiftUI
import UniformTypeIdentifiers

struct TrainingQualityView: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let store: TrainingStore
    let items: [TrainingDataset.Item]
    let session: OvernightSession?
    let runs: [OvernightSession]
    let select: (UUID) -> Void
    let review: (TrainingFilter) -> Void

    @State private var message = ""
    @State private var exporting = false

    private var eligible: [TrainingDataset.Item] { items.filter(\.eligible) }

    private func helpStatus(queued: Int, exportable: Int) -> String {
        if items.isEmpty {
            return "No training samples in this selection. Choose All receivers and sessions, or enable collection in Samples. Journal traces are separate."
        }
        if exportable == 0 {
            return queued > 0
                ? "Choose Review samples and confirm a family you recognize. Only usable, confirmed examples with a label can be exported."
                : "No examples are ready to export. Check Quality notes for withheld traces or select a different session."
        }
        return "Export dataset writes the exportable examples from this selection to a local file. The original samples stay in the library."
    }

    var body: some View {
        let usable = items.filter { $0.waterfall != nil }
        let queue = TrainingDataset.reviewQueue(items)
        let labels = Dictionary(grouping: eligible, by: \.label)
        let notes = items.compactMap(\.warning)
        let decoded = TrainingFilter.decoderConfirmed.matching(items)
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: studio ? 8 : 14) {
                TrainingMetric("Samples", items.count)
                TrainingMetric("Usable waterfalls", usable.count)
                TrainingMetric("Unreviewed", items.filter { $0.sample.verdict == .pending }.count)
                TrainingMetric("Confirmed", items.filter { $0.sample.verdict == .accepted }.count)
                TrainingMetric("Rejected", items.filter { $0.sample.verdict == .rejected }.count)
                TrainingMetric("Exportable", eligible.count, highlighted: true)
            }.padding(studio ? 0 : 12).background(.quaternary.opacity(studio ? 0 : 0.6), in: RoundedRectangle(cornerRadius: 9))
            HStack {
                Text("Review queue").font(.headline)
                Text("\(queue.count) groups").foregroundStyle(.secondary)
                Spacer()
                Button("Quality notes (\(notes.count))") { review(.issues) }.disabled(notes.isEmpty)
                Button("Review samples", systemImage: "checklist") { review(.queue) }
                    .buttonStyle(.borderedProminent).disabled(queue.isEmpty)
                SkywaveHelpButton(.quality, status: helpStatus(queued: queue.count, exportable: eligible.count))
            }
            Text("Review one clear trace per session and frequency group. Use Quality notes to inspect low-contrast captures. Confirm only known signals or verified noise and interference.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let session {
                        sessionBreakdown(session)
                    } else if !runs.isEmpty {
                        sessionList
                    }
                    if items.isEmpty {
                        Text("No training samples in this selection. Journal traces are stored separately.")
                    } else {
                        HStack {
                            Text("Capture quality").font(.headline)
                            Spacer()
                            if !decoded.isEmpty {
                                Text("\(decoded.filter(\.eligible).count) exportable from decoders")
                                    .font(.callout).foregroundStyle(.secondary)
                                Button("Decoder confirmed (\(decoded.count))", systemImage: "checkmark.seal") {
                                    review(.decoderConfirmed)
                                }
                            }
                        }
                        Text("\(Set(items.map { $0.group.frequency }).count) frequency groups · \(items.filter { $0.sample.detail != nil }.count) fine spectra · \(items.filter(\.audio).count) audio clips · \(items.filter(\.iq).count) I/Q files")
                            .monospacedDigit()
                        let bins = Set(usable.compactMap { $0.waterfall?.effectiveBinHz })
                        if let bin = bins.first, bins.count == 1 {
                            Text("Waterfall resolution · \(SignalReference.hz(bin)) per stored bin. Finer tone spacing cannot be resolved.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        if session == nil && Set(usable.map { $0.group.session }).count == 1 {
                            Text("All usable waterfalls come from one session group. Collect a separate session to test a future model.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        if !notes.isEmpty {
                            let grouped = Dictionary(grouping: notes, by: { $0 })
                            ForEach(grouped.keys.sorted(), id: \.self) { reason in
                                Text("\(grouped[reason]?.count ?? 0) · " + reason).font(.callout).foregroundStyle(.secondary)
                            }
                        }
                        if !labels.isEmpty {
                            Text("Exportable examples by label").font(.headline)
                            ForEach(labels.keys.sorted(), id: \.self) { name in
                                let examples = labels[name] ?? []
                                let groups = Set(examples.map { $0.group.session }).count
                                HStack {
                                    Text(name).lineLimit(1).help(name)
                                    Spacer()
                                    Text("\(examples.count) examples · \(groups) session groups").monospacedDigit()
                                }
                                if groups == 1 {
                                    Text("Collect this class in another session for independent validation.")
                                        .font(.callout).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 10)
                    .studioToolPanel(studio)
            }
            if !studio { Divider() }
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(labels.isEmpty ? "No confirmed examples ready for export" :
                        "\(labels.count) labels · \(eligible.count) examples ready for export").font(.headline)
                    Text("Local JSON includes labels, confirming decoder mode when available, normalized 32 × 32 waterfalls, scale, sample and session IDs and frequency groups. Repeats and conflicting labels are withheld. Audio, raw I/Q, notes and profile names stay here.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if !message.isEmpty { Text(message).font(.callout) }
                }
                Spacer()
                Button("Export dataset…", systemImage: "square.and.arrow.up") { export() }
                    .disabled(exporting || eligible.isEmpty)
            }.studioToolPanel(studio)
        }
    }

    private var sessionList: some View {
        let samples = Dictionary(grouping: items, by: { $0.sample.runID })
        return VStack(alignment: .leading, spacing: 7) {
            Text("Overnight sessions").font(.headline)
            ForEach(runs) { run in
                Button { select(run.id) } label: {
                    HStack(spacing: 12) {
                        Text(run.start.formatted(date: .abbreviated, time: .shortened)).frame(width: 163, alignment: .leading)
                        Text(run.receiver).lineLimit(1)
                        Spacer()
                        Text("\(run.traces) journal traces").foregroundStyle(.secondary)
                        Text("\(samples[run.id]?.count ?? 0) samples").frame(width: 95, alignment: .trailing)
                        Image(systemName: "chevron.right").foregroundStyle(studio ? StudioDeskColors.highlight : Color.secondary)
                    }.font(.callout).monospacedDigit().contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Divider()
        }
    }

    @ViewBuilder private func sessionBreakdown(_ run: OvernightSession) -> some View {
        Text(run.mode.rawValue + " · " + run.dialLabel + " · \(run.traces) journal traces").font(.headline)
        if let patrol = run.patrol {
            ForEach(patrol) { stop in
                let matches = items.filter { stop.range.hz.contains($0.sample.entry.frequency) }
                HStack(spacing: 12) {
                    Text(stop.range.label).frame(width: 226, alignment: .leading)
                    ProgressView(value: Double(matches.count), total: Double(max(1, items.count)))
                        .tint(.mint).accessibilityLabel("Share of training samples")
                    Text("\(matches.count) samples").frame(width: 96, alignment: .trailing)
                    Text("\(Set(matches.map { $0.group.frequency }).count) groups").frame(width: 86, alignment: .trailing)
                    Text("\(stop.visits) visits").frame(width: 76, alignment: .trailing).foregroundStyle(.secondary)
                }.font(.callout).monospacedDigit()
            }
            Text("Grouped by observed frequency. Overlapping ranges can include the same sample.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "Skywave Waterfalls.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let ids = Set(eligible.map(\.id))
        exporting = true
        Task {
            let scoped = url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
                exporting = false
            }
            do {
                let count = try await store.exportDataset(to: url, only: ids)
                message = "Saved \(count) examples to \(url.lastPathComponent)."
            } catch { message = error.localizedDescription }
        }
    }
}

/// Keep the same count style in Dataset quality, Model check and Train & compare.
struct TrainingMetric: View {
    @Environment(\.receiverDeskLayout) private var layout
    let title: String
    let count: Int
    let highlighted: Bool

    init(_ title: String, _ count: Int, highlighted: Bool = false) {
        self.title = title
        self.count = count
        self.highlighted = highlighted
    }

    var body: some View {
        let studio = layout == .studio
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(count.formatted()).font(.title2.weight(.semibold)).monospacedDigit()
                .foregroundStyle(highlighted ? (studio ? StudioDeskColors.highlight : Color.mint) : Color.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioToolPanel(studio, padding: 9)
        .accessibilityElement(children: .combine)
    }
}
