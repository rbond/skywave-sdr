import SwiftUI

struct SignalTrainingLabView: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let store: TrainingStore
    let data: TrainingDataset
    let runs: [OvernightSession]
    let loading: Bool
    @Binding var fitting: Bool
    let review: () -> Void
    @State private var plan: SignalTrainingPlan?
    @State private var history: SignalTrainingLab.History?
    @State private var selectedRun: URL?
    @State private var historyIssue = ""
    @State private var work: Task<Void, Never>?
    @State private var status = ""
    @State private var problem = ""
    @State private var cancelling = false

    private var root: URL { store.root.appendingPathComponent("Models", isDirectory: true) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Local model training", systemImage: "chart.xyaxis.line").font(.title3.bold())
                    .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
                Spacer()
                Button("Review samples", systemImage: "checklist", action: review)
                    .disabled(loading || fitting || data.items.isEmpty)
                if fitting {
                    Button(cancelling ? "Cancelling…" : "Cancel") {
                        cancelling = true
                        work?.cancel()
                    }.disabled(cancelling)
                } else {
                    Button("Train & compare", action: train).buttonStyle(.borderedProminent)
                        .disabled(loading || plan?.training.isEmpty != false)
                }
            }
            let synthetic = SignalModelTrainer.trainingPerClass * SignalClassifier.families.count
            Text("Create ML trains on this Mac using \(synthetic.formatted()) synthetic examples and usable waterfalls confirmed by you or a decoder. Each run saves a model and comparison. The bundled classifier stays active.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if fitting {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(cancelling ? "Stopping at the next training step…" : status)
                }
            } else if !problem.isEmpty {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            } else if !status.isEmpty {
                Text(status).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let plan {
                        SignalTrainingOverview(plan: plan)
                    } else { ProgressView("Checking confirmed waterfalls…") }
                    if !studio { Divider() }
                    if !historyIssue.isEmpty {
                        Label(historyIssue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    } else if let history, !loading {
                        SignalTrainingHistoryView(history: history, plan: plan?.summary, selectedRun: $selectedRun)
                            .frame(maxWidth: .infinity, alignment: .leading).studioToolPanel(studio, padding: 12)
                            .disabled(fitting)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 8)
            }
        }
        .task(id: loading) {
            guard !loading, !fitting else { return }
            let next = await SignalTrainingLab.shared.plan(items: data.items, runs: runs)
            guard !Task.isCancelled else { return }
            plan = next
            do {
                let previous = try await SignalTrainingLab.shared.history(in: root)
                if !Task.isCancelled {
                    historyIssue = ""
                    history = previous
                }
            } catch {
                if !Task.isCancelled {
                    history = nil
                    historyIssue = "Couldn’t read training history. " + error.localizedDescription
                }
            }
        }
        .onDisappear { work?.cancel() }
    }

    private func train() {
        guard !fitting, let plan, !plan.training.isEmpty else { return }
        problem = ""
        cancelling = false
        fitting = true
        status = "Checking current reviews and waterfalls…"
        work = Task { @MainActor in
            defer { fitting = false; work = nil }
            do {
                // Re-read before fitting. A decision made in another window may
                // have changed the displayed split since this view was opened.
                let fresh = try await store.assess()
                let checked = await SignalTrainingLab.shared.plan(items: fresh.items, runs: runs)
                try Task.checkCancellation()
                guard checked.summary == plan.summary else {
                    throw RadioError.message("Reviews changed. Check the updated selection and start again.")
                }
                let completed = try await SignalTrainingLab.shared.train(checked, in: root) { step in
                    Task { @MainActor in if fitting { status = step } }
                }
                selectedRun = completed.folder
                history?.runs.insert(completed, at: 0)
                status = "Comparison saved. Model check still uses the bundled model."
            } catch is CancellationError {
                status = "Training cancelled. Previous results are unchanged."
            } catch {
                status = ""
                problem = error.localizedDescription
            }
        }
    }
}

struct SignalTrainingOverview: View {
    @Environment(\.receiverDeskLayout) private var layout
    let plan: SignalTrainingPlan
    var body: some View {
        let summary = plan.summary
        let studio = layout == .studio
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: studio ? 8 : 22) {
                TrainingMetric("For training", summary.trainCount)
                TrainingMetric("For comparison", summary.testCount)
                TrainingMetric("Reception nights", summary.nights)
                TrainingMetric("Unreviewed", plan.unreviewed)
            }
            if summary.trainCount == 0 {
                Text("In Samples, choose Confirmed, select a family you recognize and click Save review. Digital Modes can also collect decoder-confirmed examples. Model predictions never supply training labels.")
            } else {
                Text("Training · " + counts(summary.training)).font(.callout)
                if let night = summary.reservedMorning {
                    Text("Reserved for testing · \(night) · " + counts(summary.testing)).font(.callout)
                    Text("Both models see the same test cases. The latest night with usable labels is held out across all receivers, using the morning report’s local noon boundary.")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("One night available. The comparison will use synthetic tests only. Confirm signals from another night to test against independent reception.").foregroundStyle(.secondary)
                }
            }
            if plan.qualityExcluded + plan.scaleExcluded + plan.unsupported > 0 {
                Text("Excluded confirmations · \(plan.qualityExcluded) quality or duplicate · \(plan.unsupported) unsupported label · \(plan.scaleExcluded) outside model resolution")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(studio ? 0 : 14).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(studio ? 0 : 0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    private func counts(_ families: [String: Int]) -> String {
        SignalClassifier.families.compactMap { label in
            families[label].map { "\(label == "Other" ? SignalModelEvaluation.controlLabel : label) \($0)" }
        }
            .joined(separator: "  ·  ")
    }
}

struct SignalTrainingHistoryView: View {
    let history: SignalTrainingLab.History
    let plan: SignalTrainingPlan.Summary?
    @Binding var selectedRun: URL?

    var body: some View {
        let runs = history.runs
        let index = runs.firstIndex { $0.folder == selectedRun } ?? 0
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Training history", systemImage: "clock.arrow.circlepath").font(.headline)
                if !runs.isEmpty {
                    Picker("Run", selection: Binding(get: { runs[index].folder }, set: { selectedRun = $0 })) {
                        ForEach(runs.indices, id: \.self) { i in
                            let report = runs[i].report
                            Text("\(runs.count - i) of \(runs.count) · " +
                                 report.created.formatted(date: .abbreviated, time: .standard) +
                                 " · \(report.plan.trainCount) trained · \(report.plan.testCount) reserved")
                                .tag(runs[i].folder)
                        }
                    }.frame(maxWidth: 448)
                    Spacer()
                    Button("Open model folder", systemImage: "folder") { NSWorkspace.shared.open(runs[index].folder) }
                }
            }
            if history.unreadable > 0 {
                Label("Skipped unreadable comparisons · \(history.unreadable)", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if runs.isEmpty {
                Text(history.unreadable == 0 ? "No completed local training runs yet" : "No readable comparisons")
                    .foregroundStyle(.secondary)
            } else {
                VerifiedComparison(saved: runs[index], preceding: index + 1 < runs.count ? runs[index + 1] : nil,
                                   plan: plan).id(runs[index].folder)
            }
        }
    }

    private struct VerifiedComparison: View {
        let saved: SignalTrainingLab.Saved
        let preceding: SignalTrainingLab.Saved?
        let plan: SignalTrainingPlan.Summary?
        @State private var verified = false
        @State private var previous: SignalTrainingReport?
        @State private var issue = ""

        var body: some View {
            VStack(alignment: .leading, spacing: 9) {
                if !issue.isEmpty {
                    Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                if verified {
                    if let plan, !saved.report.matches(plan) {
                        Text("The model or eligible captures changed since this run.").foregroundStyle(.secondary)
                    }
                    SignalComparisonResults(report: saved.report, previous: previous)
                } else if issue.isEmpty {
                    ProgressView("Verifying saved model…").controlSize(.small)
                }
            }
            .task {
                do {
                    try await SignalTrainingLab.shared.verify(saved)
                    guard !Task.isCancelled else { return }
                    verified = true
                    if let preceding {
                        try await SignalTrainingLab.shared.verify(preceding)
                        if !Task.isCancelled { previous = preceding.report }
                    }
                } catch {
                    issue = (verified ? "Cannot compare with the prior run. " : "Cannot verify this run. ") +
                        error.localizedDescription
                }
            }
        }
    }
}

struct SignalComparisonResults: View {
    @Environment(\.receiverDeskLayout) private var layout
    let report: SignalTrainingReport
    var previous: SignalTrainingReport? = nil
    typealias Score = SignalClassifier.Benchmark.Test

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("\(report.plan.trainCount) local training examples · \(report.plan.testCount) reserved for testing" +
                 (report.plan.reservedMorning.map { " · Morning of " + $0 } ?? " · Synthetic comparison only"))
                .font(.callout).foregroundStyle(.secondary)
            if let previous {
                Text("Local model changes since " + previous.created.formatted(date: .abbreviated, time: .standard) +
                     " · Accuracy in percentage points · Controls in counts")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(report.comparisons, id: \.bundled.name) { result in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(result.bundled.name).bold()
                            .foregroundStyle(layout == .studio ? StudioDeskColors.highlight : Color.primary)
                        if let previous {
                            if let change = report.change(in: result, from: previous) {
                                if let points = change.accuracyPoints {
                                    Text(String(format: "Accuracy %+.1f", points))
                                }
                                if let controls = change.controlsRejected {
                                    Text(String(format: "Controls rejected %+d", controls))
                                }
                            } else {
                                Text("Different test data or model version").foregroundStyle(.secondary)
                            }
                        }
                    }.monospacedDigit()
                    Grid(alignment: .trailing, horizontalSpacing: 20, verticalSpacing: 6) {
                        GridRow {
                            Text("Classifier").gridColumnAlignment(.leading)
                            Text("Correct")
                            Text("Incorrect")
                            Text("Unknown")
                            Text("Accuracy")
                            Text("Controls rejected")
                        }.foregroundStyle(.secondary)
                        row("Bundled " + report.bundledVersion, result.bundled)
                        row("Local " + report.candidateVersion, result.candidate)
                    }.monospacedDigit()
                    if result.bundled.count > result.bundled.controls {
                        familyDetails(result)
                    }
                }.padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(layout == .studio ? 8 : 0)
                    .background(StudioDeskColors.accent.opacity(layout == .studio ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 8))
            }
            Text("Accuracy counts Unknown as a missed target. The separate controls test whether the model declines noise and interference. A small test set can give misleading results.")
                .foregroundStyle(.secondary).font(.callout)
        }
    }

    private func familyDetails(_ result: SignalModelTrainer.Comparison) -> some View {
        DisclosureGroup("By signal family") {
            Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 5) {
                GridRow {
                    Text("Family").gridColumnAlignment(.leading)
                    Text("Targets")
                    Text("Bundled correct")
                    Text("Local correct")
                    Text("Bundled unknown")
                    Text("Local unknown")
                }.foregroundStyle(.secondary)
                ForEach(SignalClassifier.families.dropLast(), id: \.self) { label in
                    if let counts = result.bundled.matrix[label] {
                        let local = result.candidate.matrix[label] ?? [:]
                        GridRow {
                            Text(label)
                            Text("\(counts.values.reduce(0, +))")
                            Text("\(counts[label] ?? 0)")
                            Text("\(local[label] ?? 0)")
                            Text("\(counts["Unknown"] ?? 0)")
                            Text("\(local["Unknown"] ?? 0)")
                        }
                    }
                }
            }.font(.callout).monospacedDigit().padding(.top, 6)
        }
    }

    private func row(_ title: String, _ score: Score) -> some View {
        let targets = score.count - score.controls
        let unknown = score.unknown - score.rejectedControls
        return GridRow {
            Text(title)
            Text("\(score.correct)")
            Text("\(targets - score.correct - unknown)")
            Text("\(unknown)")
            Text(targets == 0 ? "—" : String(format: "%.1f%%", 100 * Double(score.correct) / Double(targets)))
            Text(score.controls == 0 ? "—" : "\(score.rejectedControls) / \(score.controls)")
        }
    }
}
