import SwiftUI

/// A point-in-time library check. The archived trainingCount records writes,
/// whereas an entry may since have been reviewed, removed or superseded.
struct TrainingContributions: Sendable {
    struct Counts: Sendable {
        var present = 0
        var unreviewed = 0
        var signals = 0
        var controls = 0

        var description: String {
            "\(present) in library · \(unreviewed) unreviewed · \(signals) usable signals · \(controls) controls"
        }
    }

    let checked = Date()
    let unreadable: Int
    private let sessions: [UUID: Counts]

    init(_ data: TrainingDataset) {
        var counts = [UUID: Counts]()
        for item in data.items {
            guard let run = item.sample.runID else { continue }
            counts[run, default: Counts()].present += 1
            if item.sample.verdict == .pending { counts[run]?.unreviewed += 1 }
            if let family = TrainingReadiness.family(for: item) {
                if family == "Other" { counts[run]?.controls += 1 }
                else { counts[run]?.signals += 1 }
            }
        }
        sessions = counts
        unreadable = data.unreadable
    }

    func total(for runs: [OvernightSession]) -> Counts {
        runs.reduce(into: Counts()) { total, run in
            guard let row = sessions[run.id] else { return }
            total.present += row.present
            total.unreviewed += row.unreviewed
            total.signals += row.signals
            total.controls += row.controls
        }
    }

    var warning: String? {
        unreadable > 0 ? "Unreadable entries across the library · \(unreadable). Totals may be incomplete." : nil
    }

    func report(for runs: [OvernightSession]) -> String {
        var lines = ["", "", "Training library checked " + SignalDiscovery.utc(checked), total(for: runs).description]
        if runs.count > 1 {
            for run in runs {
                lines.append([run.receiver, SignalDiscovery.utc(run.start), total(for: [run]).description].joined(separator: " · "))
            }
        }
        if let warning { lines.append(warning) }
        return lines.joined(separator: "\n")
    }
}

extension TrainingStore {
    /// Read no audio or I/Q, and only prepare waterfalls for confirmed labels.
    /// Include manual confirmations in the assessment so exact duplicates and
    /// conflicting labels across the entire library match Train & compare.
    func reportContributions() throws -> TrainingContributions {
        var items = [TrainingDataset.Item]()
        var unreadable = 0
        _ = try visitSamples(stamps: false) { id, dir, _ in
            guard let sample = readSample(id, at: dir) else { unreadable += 1; return }
            guard sample.runID != nil || sample.verdict == .accepted else { return }
            let (image, problem) = sample.verdict == .accepted ? reviewedWaterfall(for: sample, in: dir) : (nil, nil)
            items.append(.init(sample: sample, waterfall: image, audio: false, iq: false, problem: problem))
        }
        try Task.checkCancellation()
        return TrainingContributions(TrainingDataset(items: items, unreadable: unreadable))
    }
}

struct TrainingContributionPanel: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let runs: [OvernightSession]
    let store: TrainingStore
    @EnvironmentObject private var training: DiscoveryTrainingPresentation
    @Binding var contributions: TrainingContributions?
    var reload = 0
    @State private var revision = 0
    @State private var loading = false
    @State private var error = ""

    // A running receiver's one-second ticks and new saves never trigger a
    // library scan. Recheck on completion (including late saves) or request.
    private struct Request: Equatable {
        let finished: [UUID: Int]
        let revision: Int
        let reload: Int
    }

    private var request: Request {
        var finished = [UUID: Int]()
        for run in runs where run.completion != nil {
            if let saved = run.trainingCount { finished[run.id] = saved }
        }
        return Request(finished: finished, revision: revision, reload: reload)
    }

    private var saved: String {
        let counts = runs.compactMap(\.trainingCount)
        if counts.isEmpty { return "No saves recorded" }
        return "\(counts.reduce(0, +)) saved"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                if studio {
                    StudioSectionHeader(title: "Training contribution", symbol: "waveform.badge.plus")
                        .foregroundStyle(StudioDeskColors.highlight)
                } else {
                    Text("Training contribution").font(.headline)
                }
                Text(saved).foregroundStyle(.secondary).monospacedDigit()
                    .help("Original saves recorded during these sessions. Deleting samples leaves this count unchanged.")
                Spacer()
                if loading { ProgressView().controlSize(.small) }
                Button(contributions == nil ? "Check library" : "Refresh") { revision += 1 }
                    .disabled(loading)
            }
            if let contributions {
                let total = contributions.total(for: runs)
                HStack {
                    metric("In library", total.present)
                    metric("Unreviewed", total.unreviewed)
                    metric("Usable signals", total.signals)
                    metric("Controls", total.controls)
                }
                if runs.count > 1 {
                    ForEach(runs) { run in
                        let counts = contributions.total(for: [run])
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(run.receiver + " · " + run.start.formatted(date: .omitted, time: .shortened) +
                                     (run.trainingCount.map { " · \($0) saved" } ?? " · No saves recorded")).font(.callout.bold())
                                Text(counts.description).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if counts.present > 0 { reviewButton(run) }
                        }
                    }
                }
                HStack {
                    Text("Library checked " + contributions.checked.formatted(date: .omitted, time: .standard))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if runs.count == 1, let run = runs.first, total.present > 0 { reviewButton(run) }
                }
                if let warning = contributions.warning { Text(warning).font(.caption).foregroundStyle(.orange) }
            }
            if !error.isEmpty { Text(error).font(.callout).foregroundStyle(.orange) }
        }
        .padding(10).background(.quaternary.opacity(studio ? 0 : 0.35), in: RoundedRectangle(cornerRadius: 8))
        .studioToolPanel(studio, padding: 0)
        .task(id: request) {
            let check = request
            guard !check.finished.isEmpty || check.revision > 0 || check.reload > 0 else {
                contributions = nil
                loading = false
                error = ""
                return
            }
            loading = true
            error = ""
            do {
                let next = try await store.reportContributions()
                guard !Task.isCancelled else { return }
                contributions = next
            } catch {
                guard !Task.isCancelled else { return }
                contributions = nil
                self.error = "Couldn’t check training samples. " + error.localizedDescription
            }
            loading = false
        }
        .onChange(of: training.revision) { _, _ in revision += 1 }
    }

    private func reviewButton(_ run: OvernightSession) -> some View {
        Button("Review samples…") { training.request = .init(run: run.id) }.controlSize(.small)
    }

    private func metric(_ title: String, _ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value.formatted()).font(.headline.monospacedDigit())
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
