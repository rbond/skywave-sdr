import SwiftUI

/// Created only when opening Model check. Core ML and feature extraction
/// run on this actor, away from the receiver and the UI.
actor SignalModelRunner {
    struct Results: Sendable {
        let benchmark: SignalClassifier.Benchmark
        let demonstrations: [String: String]
        let evaluation: SignalModelEvaluation
        let decoderTargets: Int
    }

    func run(_ items: [TrainingDataset.Item], bundle: Bundle = .main) throws -> Results {
        let model = try SignalClassifier(bundle: bundle)
        let benchmark = try SignalClassifier.Benchmark.load(in: bundle)
        var demos = [String: String]()
        for example in benchmark.examples {
            demos[example.family] = try model.predict(SignalShape(example.image()))
        }
        var predictions = [UUID: String]()
        var decoderTargets = 0
        for item in items where item.eligible || item.sample.verdict == .pending {
            try Task.checkCancellation()
            if let image = item.waterfall {
                predictions[item.id] = try model.predict(SignalShape(image))
                if item.sample.isDecoderConfirmed, let label = TrainingReadiness.family(for: item), label != "Other" {
                    decoderTargets += 1
                }
            }
        }
        return Results(benchmark: benchmark, demonstrations: demos,
                       evaluation: SignalModelEvaluation(items: items, predictions: predictions), decoderTargets: decoderTargets)
    }
}

struct SignalModelView: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let items: [TrainingDataset.Item]
    let loading: Bool
    var bundle: Bundle = .main
    let review: () -> Void
    @State private var synthetic = false
    @State private var family: String?
    @State private var preview = false
    @State private var results: SignalModelRunner.Results?
    @State private var error = ""

    private var helpStatus: String? {
        if !error.isEmpty { return error }
        guard let data = results?.evaluation else { return "Checking the bundled model and local waterfalls…" }
        if synthetic {
            if let family { return "The counts under the traces show how the model classified generated examples in \(family). Select the highlighted trace again to close the breakdown." }
            return "Choose a synthetic waterfall to see its family’s test results. These tests are independent of the session picker."
        }
        if data.controls > 0 {
            return "Unknown counts as a miss for a signal and a correct rejection for confirmed noise or interference. Controls are scored separately."
        }
        if data.attempted == 0 {
            if data.targetsOutsideScale > 0 {
                return "The confirmed signals have the wrong waterfall resolution for their labels. Keep the reviews and collect finer digital samples in Digital Modes."
            }
            if data.preview > 0 {
                return "The preview includes \(data.preview) unreviewed \(data.preview == 1 ? "trace" : "traces"). Comparison needs an exportable sample with a confirmed, supported label. Review independently before revealing predictions."
            }
            if data.unsupported > 0 {
                return "The exportable labels here fall outside the supported families. Keep accurate labels and try another session."
            }
            return "There are no comparable confirmations in this selection. Check Dataset quality or try Synthetic tests without any captures."
        }
        return "Targets compared includes Unknown results. Unsupported labels and unreviewed previews are counted separately."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                let version = "Core ML · v\(SignalClassifier.version) · Experimental"
                if studio {
                    StudioToolHeading(title: "Waterfall classifier", symbol: "waveform.path.ecg", subtitle: version)
                } else {
                    Label("Waterfall classifier", systemImage: "waveform.path.ecg").font(.headline)
                    Text(version).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Test set", selection: $synthetic) {
                    Text("Your captures").tag(false)
                    Text("Synthetic tests").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                SkywaveHelpButton(synthetic ? .synthetic : .modelCheck, status: helpStatus)
            }
            if !error.isEmpty {
                ContentUnavailableView("Model unavailable", systemImage: "exclamationmark.triangle", description: Text(error))
            } else if let results {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if synthetic { benchmark(results) } else { local(results.evaluation) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 8)
                }
            } else {
                ProgressView("Checking waterfalls locally…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if !studio { Divider() }
            HStack(spacing: 12) {
                Text("Only the waterfall shape and frequency scale enter the model. It never changes your labels, tunes the receiver or uploads data. Unknown covers interference, unsupported resolution and inconclusive predictions.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                SkywaveHelpButton(.classifier, label: "How it works")
            }.studioToolPanel(studio, padding: 8)
        }
        .task(id: loading) {
            results = nil
            error = ""
            guard !loading else { return }
            do {
                let check = try await SignalModelRunner().run(items, bundle: bundle)
                if !Task.isCancelled { results = check }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    @ViewBuilder private func local(_ data: SignalModelEvaluation) -> some View {
        HStack {
            TrainingMetric("Targets compared", data.attempted)
            TrainingMetric("Correct", data.correct, highlighted: true)
            TrainingMetric("Incorrect", data.incorrect)
            TrainingMetric("Unknown", data.unknown)
            TrainingMetric("Unsupported labels", data.unsupported)
        }.padding(studio ? 0 : 12).background(.quaternary.opacity(studio ? 0 : 0.6), in: RoundedRectangle(cornerRadius: 9))
        HStack {
            Text(data.attempted == 0 ? "No confirmed targets to compare" : "Results by confirmed family").font(.headline)
            Spacer()
            Button("Review samples", systemImage: "checklist", action: review)
                .disabled(TrainingDataset.reviewQueue(items).isEmpty)
        }
        if data.attempted > 0 {
            Grid(alignment: .leading, horizontalSpacing: 30, verticalSpacing: 6) {
                GridRow { Text("Family"); Text("Total"); Text("Correct"); Text("Incorrect"); Text("Unknown") }
                    .foregroundStyle(.secondary)
                ForEach(data.classes) { row in
                    GridRow {
                        Text(row.label).bold()
                        Text("\(row.attempted)")
                        Text("\(row.correct)")
                        Text("\(row.incorrect)")
                        Text("\(row.unknown)")
                    }
                }
            }.monospacedDigit()
                .frame(maxWidth: .infinity, alignment: .leading).studioToolPanel(studio)
        }
        if let decoded = results?.decoderTargets, decoded > 0 {
            Label("\(decoded) of \(data.attempted) targets confirmed by a decoder", systemImage: "checkmark.seal")
                .font(.callout)
        }
        if data.targetsOutsideScale > 0 {
            Text("\(data.targetsOutsideScale) confirmed signals excluded because the waterfall resolution doesn’t support the label.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Text("Supported signals include AM, NFM, WFM, SSB, FSK (two tones, including RTTY), Carrier, FT4, FT8, WSPR and MFSK. A comparison requires an exportable waterfall at a suitable resolution. Unknown stays in the total.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        Divider()
        Text("Noise / interference controls").font(.headline)
        if data.controls > 0 {
            HStack {
                TrainingMetric("Controls compared", data.controls)
                TrainingMetric("Correctly rejected", data.rejectedControls, highlighted: true)
                TrainingMetric("False identifications", data.controls - data.rejectedControls)
            }.padding(studio ? 0 : 12).background(.quaternary.opacity(studio ? 0 : 0.6), in: RoundedRectangle(cornerRadius: 9))
            Text("Unknown is correct for a control. A family prediction is a false identification. These results stay separate from signal accuracy.")
                .font(.callout).foregroundStyle(.secondary)
        } else {
            Text("For verified noise or interference, choose Family → Noise / interference in Samples, then Confirmed and Save review. A rejected label or an Unknown prediction never creates a control.")
                .font(.callout).foregroundStyle(.secondary)
        }
        if data.controlsOutsideScale > 0 {
            Text("Outside the model’s resolution range · \(data.controlsOutsideScale) controls excluded")
                .font(.callout).foregroundStyle(.secondary)
        }
        Divider()
        HStack {
            Text("Unreviewed preview").font(.headline)
            Text("\(data.preview) usable").foregroundStyle(.secondary)
            Spacer()
            Button(preview ? "Hide predictions" : "Show predictions") { preview.toggle() }.disabled(data.preview == 0)
        }
        if preview && data.preview > 0 {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 126), spacing: 10)], spacing: 10) {
                ForEach(Array(SignalClassifier.families.dropLast()) + ["Unknown"], id: \.self) { family in
                    TrainingMetric(family, data.previews[family] ?? 0)
                }
            }
        }
        Text("These are guesses across the selected captures, including repeats. Review independently before viewing predictions if you plan to measure accuracy.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func benchmark(_ result: SignalModelRunner.Results) -> some View {
        let report = result.benchmark
        Text("Trained on \(report.training) synthetic signals and noise examples").font(.headline)
        Text("Both tests use fresh signals. The second changes the audio, fading, drift and interference. Real reception can differ substantially.")
            .font(.callout).foregroundStyle(.secondary)
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 7) {
            GridRow {
                Text("Test"); Text("Correct"); Text("Incorrect"); Text("Unknown"); Text("Controls rejected")
            }.foregroundStyle(.secondary)
            ForEach(report.tests, id: \.name) { test in
                let total = test.count - test.controls
                let unknown = test.unknown - test.rejectedControls
                GridRow {
                    Text(test.name).bold()
                    Text("\(test.correct) / \(total)")
                    Text("\(total - test.correct - unknown)")
                    Text("\(unknown)")
                    Text("\(test.rejectedControls) / \(test.controls)")
                }
            }
        }.monospacedDigit()
            .frame(maxWidth: .infinity, alignment: .leading).studioToolPanel(studio)
        Text("Controls are noise and interference. Returning Unknown is the desired result for those examples.")
            .font(.caption).foregroundStyle(.secondary)
        Divider()
        HStack {
            Text("Synthetic waterfalls").font(.headline)
            Spacer()
            Text("Select a trace for its test results").font(.callout).foregroundStyle(.secondary)
        }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 126), spacing: 10)], spacing: 10) {
            ForEach(report.examples, id: \.family) { example in
                let guess = result.demonstrations[example.family] ?? "Unknown"
                let match = guess == (example.family == "Other" ? "Unknown" : example.family)
                Button {
                    family = family == example.family ? nil : example.family
                } label: {
                    VStack(spacing: 5) {
                        Text(example.family).font(.callout.bold())
                        WaterfallView(trainingPixels: example.pixels)
                            .frame(height: 73)
                            .overlay(RoundedRectangle(cornerRadius: 8)
                                .stroke(family == example.family ? Color.mint : .clear, lineWidth: 2))
                        Text(guess).foregroundStyle(match ? Color.mint : .orange).font(.callout)
                    }.studioToolPanel(studio, padding: 6).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("\(example.family), predicted \(guess). Show test results.")
                    .accessibilityAddTraits(family == example.family ? .isSelected : [])
            }
        }
        if let family {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(report.tests, id: \.name) { test in
                    let counts = test.matrix[family] ?? [:]
                    let breakdown = counts.keys.sorted().map { "\($0) \(counts[$0] ?? 0)" }.joined(separator: " · ")
                    Text(test.name + "  →  " + breakdown).font(.caption.monospacedDigit())
                }
            }.frame(maxWidth: .infinity, alignment: .leading).studioToolPanel(studio)
        } else {
            Text("Top · generated family     Bottom · local Core ML prediction for the first held-out example in each class.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

}

extension WaterfallView {
    init(trainingPixels: Data) {
        let width = TrainingWaterfall.columns
        let rows = stride(from: 0, to: trainingPixels.count, by: width).map { start in
            trainingPixels.dropFirst(start).prefix(width).map { -95 + Float($0) * 0.23 }
        }
        self.init(rows: rows, historyDepth: TrainingWaterfall.rows)
    }
}
