import SwiftUI
@testable import SkywaveSDR

@MainActor func checkTrainingLab(_ folder: URL) async throws {
    let calendar = Calendar.current
    let noon = calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 12))!
    func night(_ offset: Int, _ device: UInt32) -> OvernightSession {
        let start = noon.addingTimeInterval(Double(offset) * 3600)
        return OvernightSession(start: start, deadline: start.addingTimeInterval(36_000), device: device,
            receiver: "PRIVATE SDR", dial: 9_395_000, mode: .shortwaveAM, keepAwake: false)
    }
    let previous = night(-1, 1), late = night(11, 1), early = night(13, 2)
    let runs = [previous, late, early]
    precondition(late.morning == early.morning && previous.morning != late.morning)
    func row(_ index: Int, _ run: OvernightSession, _ label: String,
             _ verdict: TrainingSample.Verdict = .accepted, binHz: Double = 250) -> TrainingDataset.Item {
        let radio = RadioSnapshot(tunedFrequency: run.dial, mode: run.mode)
        let target = SignalObservation(snapshot: radio, rows: [], frequency: Double(run.dial) + Double(index * 1000),
            frozen: true, device: run.device, generation: nil, capturedAt: run.start.addingTimeInterval(75),
            receiverName: run.receiver, antenna: "PRIVATE antenna")
        let entry = SignalDiscovery(target: target, measurements: SignalMeasurements(),
                                    filter: nil, suggestions: ["PRIVATE schedule"])
        var sample = TrainingSample(entry: entry, runID: run.id, centerHz: run.dial, rate: 2_048_000,
                                    iqBytes: 0, iqFormat: nil, audioBytes: 0, waterfall: nil, spectrum: nil)
        sample.label = label
        sample.verdict = verdict
        sample.notes = "PRIVATE notes"
        // A deterministic independent fixture, outside all RF simulator partitions.
        var pixels = [UInt8](repeating: 0, count: 1024)
        for i in 0..<32 {
            pixels[i * 32 + 15] = UInt8(220 - index)
            pixels[i * 32 + 16] = UInt8(170 + (i + index) % 48)
        }
        let image = TrainingWaterfall(pixels: pixels, originalRows: 32, originalColumns: 32, effectiveBinHz: binHz)
        return TrainingDataset.Item(sample: sample, waterfall: image, audio: false, iq: false, problem: nil)
    }
    let pending = row(1, previous, "AM", .pending)
    let rejected = row(2, previous, "NFM", .rejected)
    let unsupported = row(3, previous, "FM")
    let coarse = row(4, previous, "AM", binHz: 1001)
    let excluded = [pending, rejected, unsupported, coarse, row(20, previous, "FT8")]
    let empty = SignalTrainingPlan(items: excluded, runs: runs)
    precondition(empty.training.isEmpty && empty.unsupported == 1 && empty.scaleExcluded == 2 && empty.unreviewed == 1)
    let root = folder.appendingPathComponent("TrainingLab/Models")
    let lab = SignalTrainingLab()
    do {
        _ = try await lab.train(empty, in: root) { _ in }
        preconditionFailure("No model can be made from unchecked guesses")
    } catch { precondition(!FileManager.default.fileExists(atPath: root.path)) }

    let eligible = [row(5, previous, "Shortwave AM"), row(6, previous, "WFM", binHz: 8000),
                    row(7, late, "LSB"), row(8, early, "Narrow FM")]
    let single = SignalTrainingPlan(items: Array(eligible.suffix(2)), runs: runs)
    precondition(single.training.count == 2 && single.holdout.isEmpty && single.summary.reservedMorning == nil)
    let duplicate = row(5, early, "NFM")
    let conflicts = TrainingDataset(items: [eligible[0], duplicate])
    precondition(SignalTrainingPlan(items: conflicts.items, runs: runs).qualityExcluded == 2)
    let controls = [row(9, previous, SignalModelEvaluation.controlLabel, binHz: 8_000),
                    row(10, late, SignalModelEvaluation.controlLabel, binHz: 4_000)]
    let data = TrainingDataset(items: eligible + excluded + controls)
    let plan = SignalTrainingPlan(items: data.items, runs: runs)
    precondition(plan.summary.nights == 2 && plan.summary.reservedMorning == late.morning)
    precondition(plan.summary.training == ["AM": 1, "WFM": 1, "Other": 1])
    precondition(plan.summary.testing == ["SSB": 1, "NFM": 1, "Other": 1])
    precondition(plan.summary == SignalTrainingPlan(items: data.items.reversed(), runs: []).summary)
    let added = SignalTrainingPlan(items: data.items + [row(11, previous, "AM")], runs: runs)
    let replaced = SignalTrainingPlan(items: data.items.filter { $0.id != eligible[2].id } + [row(12, late, "SSB")],
                                      runs: runs)
    try await checkTrainingHistory(folder.appendingPathComponent("history"), original: plan.summary,
                                   added: added.summary, replaced: replaced.summary)
    print("PASS: eligibility, conflicting labels, resolution checks, deterministic whole-night split across two receivers")
    guard ProcessInfo.processInfo.environment["SIGNAL_MODEL_TRAIN"] == "1" else { return }

    let build = ProcessInfo.processInfo.environment["SKYWAVE_SIGNAL_BUILD"] ?? ".build/SignalID-Mac"
    let bundle = Bundle(url: URL(fileURLWithPath: build).appendingPathComponent("Build/Products/Debug/SkywaveSDR.app"))!
    let baseline = try SignalClassifier.Benchmark.load(in: bundle)
    let first = try await lab.train(single, in: root, bundle: bundle) { print($0) }
    precondition(first.report.matches(single.summary) && first.report.plan.testCount == 0)
    precondition(first.report.comparisons.map(\.bundled.name) == baseline.tests.map(\.name))
    precondition(first.report.comparisons.map(\.candidate.name) == baseline.tests.map(\.name))
    let firstModel = first.folder.appendingPathComponent(SignalTrainingLab.modelName)
    let original = try Data(contentsOf: firstModel)
    print("PASS: one-night training compares on synthetic tests only")
    let saved = try await lab.train(plan, in: root, bundle: bundle) { print($0) }
    let preservedModel = try Data(contentsOf: firstModel)
    precondition(first.folder != saved.folder && original == preservedModel)
    let result = saved.report
    precondition(result.matches(plan.summary) && !result.matches(single.summary))
    precondition(result.comparisons.count == 3)
    let local = result.comparisons[0]
    precondition(local.bundled.count == 3 && local.candidate.count == 3)
    precondition(local.bundled.controls == 1 && local.candidate.controls == 1)
    precondition(Set(local.bundled.matrix.keys) == ["NFM", "SSB", "Other"])
    precondition(Set(local.candidate.matrix.keys) == ["NFM", "SSB", "Other"])
    for (comparison, test) in zip(result.comparisons.dropFirst(), baseline.tests) {
        precondition(comparison.bundled.matrix == test.matrix)
        precondition(comparison.candidate.controls == 200 && comparison.candidate.count == 200 * SignalClassifier.families.count)
    }
    let restored = try await SignalTrainingLab().latest(in: root)
    precondition(restored?.folder.lastPathComponent == saved.folder.lastPathComponent)
    precondition(restored?.report.plan == plan.summary)
    let history = try await lab.history(in: root)
    precondition(history.unreadable == 0)
    precondition(history.runs.map(\.folder.lastPathComponent) == [saved.folder.lastPathComponent, first.folder.lastPathComponent])
    precondition(result.change(in: local, from: first.report) == nil)
    precondition(result.change(in: result.comparisons[1], from: first.report) != nil)
    let reportFile = saved.folder.appendingPathComponent(SignalTrainingLab.reportName)
    let text = try String(contentsOf: reportFile, encoding: .utf8)
    precondition(!text.contains("PRIVATE") && !text.contains("pixels"))
    let cancelled = Task { try await lab.train(plan, in: root, bundle: bundle) { _ in } }
    cancelled.cancel()
    do { _ = try await cancelled.value; preconditionFailure("Cancelled training completed") }
    catch is CancellationError {}
    let contents = try FileManager.default.contentsOfDirectory(atPath: root.path)
    precondition(Set(contents) == [first.folder.lastPathComponent, saved.folder.lastPathComponent])
    let ui = NSHostingView(rootView: VStack {
        SignalTrainingOverview(plan: plan)
        SignalComparisonResults(report: result, previous: first.report)
    }.padding().frame(width: 838).background(Color(nsColor: .windowBackgroundColor)))
    ui.setFrameSize(ui.fittingSize)
    ui.layoutSubtreeIfNeeded()
    precondition(ui.fittingSize.width <= 840)
    if let bitmap = ui.bitmapImageRepForCachingDisplay(in: ui.bounds) {
        ui.cacheDisplay(in: ui.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: ".build/training-comparison.png"))
    }
    try Data([0]).write(to: saved.folder.appendingPathComponent(SignalTrainingLab.modelName))
    do { _ = try await lab.latest(in: root); preconditionFailure("Mismatched model accepted") }
    catch { precondition(error.localizedDescription.contains("do not match")) }
    print("PASS: real Create ML fit on isolated fixtures, identical test sets, saved results, cancellation and model/report integrity")
}

private func checkTrainingHistory(_ root: URL, original: SignalTrainingPlan.Summary, added: SignalTrainingPlan.Summary,
                                  replaced: SignalTrainingPlan.Summary) async throws {
    typealias Test = SignalClassifier.Benchmark.Test
    typealias Comparison = SignalModelTrainer.Comparison
    // A fixed baseline, then one additional correct target and one more
    // rejected control on exactly the same three real-world test cases.
    let baseline = Test(name: "Your captures", matrix: ["SSB": ["Unknown": 1], "NFM": ["NFM": 1], "Other": ["AM": 1]])
    let better = Test(name: baseline.name, matrix: ["SSB": ["SSB": 1], "NFM": ["NFM": 1], "Other": ["Unknown": 1]])
    let synthetic = ["Held out", "Changed conditions"].map { name in
        let test = Test(name: name, matrix: Dictionary(uniqueKeysWithValues: SignalClassifier.families.map {
            ($0, ["Unknown": 200])
        }))
        return Comparison(bundled: test, candidate: test)
    }
    func report(_ summary: SignalTrainingPlan.Summary, _ score: Test) -> SignalTrainingReport {
        SignalTrainingReport(created: Date(), bundledVersion: SignalClassifier.version,
            candidateVersion: SignalModelTrainer.version, plan: summary,
            comparisons: [Comparison(bundled: baseline, candidate: score)] + synthetic, modelDigest: Data(count: 32))
    }
    let old = report(original, baseline), next = report(added, better), different = report(replaced, better)
    let oldTests = synthetic.map { pair in
        let labels = ["AM", "NFM", "WFM", "SSB", "FSK", "Carrier", "Other"]
        let test = Test(name: pair.bundled.name, matrix: pair.bundled.matrix.filter { labels.contains($0.key) })
        return Comparison(bundled: test, candidate: test)
    }
    let v1 = SignalTrainingReport(created: old.created, bundledVersion: "1.0", candidateVersion: "1.1-local",
        plan: original, comparisons: [old.comparisons[0]] + oldTests, modelDigest: old.modelDigest)
    precondition(v1.isConsistent && !v1.matches(original))
    precondition(next.change(in: next.comparisons[0], from: v1) == nil)
    let delta = next.change(in: next.comparisons[0], from: old)
    precondition(delta?.accuracyPoints == 50 && delta?.controlsRejected == 1)
    precondition(replaced.testing == original.testing && replaced.reservedMorning == original.reservedMorning)
    precondition(different.change(in: different.comparisons[0], from: old) == nil)
    precondition(different.change(in: different.comparisons[1], from: old)?.accuracyPoints == 0)

    // Old reports had only a fingerprint for the entire plan. Keep them
    // readable and prefer missing deltas to comparing an uncertain split.
    var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String: Any]
    var fields = object["plan"] as! [String: Any]
    fields.removeValue(forKey: "testFingerprint")
    object["plan"] = fields
    let legacy = try JSONSerialization.data(withJSONObject: object)
    let invalid = Test(name: baseline.name, matrix: ["SSB": ["Unknown": Int.max]])
    let fixtures = ["Run-1": legacy, "Run-2": try JSONEncoder().encode(next),
                    "Run-3": try JSONEncoder().encode(report(added, invalid)), "Run-4": Data([0]), ".pending-ignored": Data()]
    for (name, json) in fixtures {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try json.write(to: folder.appendingPathComponent(SignalTrainingLab.reportName))
    }
    let history = try await SignalTrainingLab().history(in: root)
    precondition(history.runs.map(\.folder.lastPathComponent) == ["Run-2", "Run-1"] && history.unreadable == 2)
    let prior = history.runs[1].report
    precondition(prior.matches(original) && prior.plan.testFingerprint == nil)
    precondition(next.change(in: next.comparisons[0], from: prior) == nil)
    precondition(old.change(in: old.comparisons[0], from: prior)?.accuracyPoints == 0)
    print("PASS: history order, malformed and legacy reports, holdout identity, local accuracy and control changes")
}
