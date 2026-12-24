import CoreML
import CreateML
import Foundation
import TabularData

/// The Mac and the developer tool share the synthetic corpus, feature extraction,
/// tree parameters and prediction policy. Local examples never enter the app bundle.
enum SignalModelTrainer {
    static let version = "2.1-local"
    static let trainingPerClass = 1_200

    struct Example: Sendable {
        let label: String
        let image: TrainingWaterfall
    }

    struct Comparison: Codable, Sendable {
        let bundled: SignalClassifier.Benchmark.Test
        let candidate: SignalClassifier.Benchmark.Test
    }

    enum Failure: LocalizedError {
        case noTraining, invalidCapture, duplicate, destinationExists
        var errorDescription: String? {
            switch self {
            case .noTraining: "Confirm at least one supported, usable training sample."
            case .invalidCapture: "A capture has an unsupported family, resolution or waterfall."
            case .duplicate: "A waterfall repeats another training or test example. Review the selection before training."
            case .destinationExists: "A model already exists at this destination."
            }
        }
    }

    /// A caller supplies disjoint local sessions. Verify exact input independence
    /// again here, before creating any files. Only a fully tested model is kept.
    static func fit(training: [Example], holdout: [Example], bundle: Bundle, destination: URL,
                    progress: @Sendable (String) -> Void) throws -> [Comparison] {
        try Task.checkCancellation()
        guard !training.isEmpty else { throw Failure.noTraining }
        var localInputs = Set<[UInt8]>()
        for example in training + holdout {
            let image = example.image
            guard SignalClassifier.supports(example.label, binHz: image.effectiveBinHz),
                  image.pixels.count == TrainingWaterfall.rows * TrainingWaterfall.columns,
                  (6...64).contains(image.originalRows), (8...512).contains(image.originalColumns)
            else { throw Failure.invalidCapture }
            guard localInputs.insert(image.pixels).inserted else { throw Failure.duplicate }
        }
        let files = FileManager.default
        guard !files.fileExists(atPath: destination.path) else { throw Failure.destinationExists }
        let baseline = try SignalClassifier(bundle: bundle)
        let corpus = try syntheticCorpus(excluding: localInputs, progress: progress)
        let directory = destination.deletingLastPathComponent()
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        let pending = directory.appendingPathComponent(UUID().uuidString + ".mlmodel")
        defer { try? files.removeItem(at: pending) }
        progress("Training a local candidate with Create ML…")
        try writeModel(corpus.training + training, to: pending, version: version)
        try Task.checkCancellation()
        progress("Compiling the candidate with Core ML…")
        let compiled = try MLModel.compileModel(at: pending)
        defer { try? files.removeItem(at: compiled) }
        let candidate = try SignalClassifier(url: compiled, expectedVersion: version)

        var tests = corpus.tests
        if !holdout.isEmpty { tests.insert(("Your captures", holdout), at: 0) }
        var comparisons = [Comparison]()
        for (name, examples) in tests {
            progress("Comparing both models on \(name.lowercased())…")
            var old = SignalClassifier.Benchmark.Test(name: name)
            var new = SignalClassifier.Benchmark.Test(name: name)
            for example in examples {
                try Task.checkCancellation()
                let shape = SignalShape(example.image)
                let before = try baseline.predict(shape)
                let after = try candidate.predict(shape)
                old.matrix[example.label, default: [:]][before, default: 0] += 1
                new.matrix[example.label, default: [:]][after, default: 0] += 1
            }
            comparisons.append(Comparison(bundled: old, candidate: new))
        }
        try Task.checkCancellation()
        try files.moveItem(at: pending, to: destination)
        return comparisons
    }

    /// Reserve 1–9 for v1 and 10–12 for development. Keep the v2 partitions
    /// fixed so local runs and --check reproduce the same synthetic benchmark.
    static func syntheticCorpus(excluding localInputs: Set<[UInt8]> = [],
                                progress: @Sendable (String) -> Void = { _ in }) throws
        -> (training: [Example], tests: [(name: String, examples: [Example])]) {
        let generator = try SyntheticRadio()
        var inputs = Set<[UInt8]>()
        func batch(_ perClass: Int, partition: Int, challenge: Bool = false) throws -> [Example] {
            var result = [Example]()
            for (id, label) in SignalClassifier.families.enumerated() {
                let stage = partition == 13 ? "training" : "test"
                progress("Generating synthetic \(stage) samples · \(label)…")
                var kept = 0
                for attempt in 0..<(perClass * 10) {
                    try Task.checkCancellation()
                    if kept == perClass { break }
                    let seed = UInt64(partition) << 48 | UInt64(id) << 32 | UInt64(attempt + 1)
                    let sample = generator.generate(label: label, seed: seed, challenge: challenge)
                    guard let image = try? TrainingWaterfall.prepare(sample.rows, binHz: sample.binHz),
                          inputs.insert(image.pixels).inserted else { continue }
                    // Do not quietly change the benchmark to accommodate a copy
                    // of a generated example in the user's library.
                    guard !localInputs.contains(image.pixels) else { throw Failure.duplicate }
                    result.append(Example(label: label, image: image))
                    kept += 1
                }
                guard kept == perClass else { throw SignalClassifier.Failure.incompatible }
            }
            return result
        }
        let training = try batch(trainingPerClass, partition: 13)
        let heldOut = try batch(200, partition: 14)
        let changed = try batch(200, partition: 15, challenge: true)
        return (training, [("Held out", heldOut), ("Changed conditions", changed)])
    }

    static func writeModel(_ examples: [Example], to url: URL, version: String) throws {
        let shapes = try examples.map { example in
            try Task.checkCancellation()
            return SignalShape(example.image)
        }
        guard let first = shapes.first else { throw Failure.noTraining }
        var table = DataFrame()
        let names = first.features.keys.sorted()
        for name in names {
            let values = try shapes.map { shape -> Double in
                guard let value = shape.features[name], value.isFinite else { throw Failure.invalidCapture }
                return value
            }
            table.append(column: Column(name: name, contents: values))
        }
        table.append(column: Column(name: "family", contents: examples.map(\.label)))
        try Task.checkCancellation()
        let model = try MLBoostedTreeClassifier(trainingData: table, targetColumn: "family",
            featureColumns: names, parameters: .init(validation: .none, maxDepth: 5,
                maxIterations: 46, minChildWeight: 2, randomSeed: 142, stepSize: 0.18))
        try Task.checkCancellation()
        let description = version == Self.version
            ? "Local waterfall classifier trained on synthetic RF and confirmed captures."
            : "Experimental waterfall signal families. Trained only on synthetic RF samples."
        let metadata = MLModelMetadata(author: "Skywave SDR", shortDescription: description, version: version)
        try model.write(to: url, metadata: metadata)
    }
}
