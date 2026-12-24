import Foundation
import CoreML

@main
struct Train {
    static func main() {
        do { try run() }
        catch {
            FileHandle.standardError.write(Data("Signal model check failed. \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func run() throws {
        let args = CommandLine.arguments
        let verify = args.count == 3 && args[1] == "--check"
        guard args.count == 2 || verify else {
            print("Usage: train <output directory> | --check <built SkywaveSDR.app>")
            exit(2)
        }
        let folder = URL(fileURLWithPath: args.last!, isDirectory: true)
        let corpus = try SignalModelTrainer.syntheticCorpus()
        let classifier: SignalClassifier
        var expected: SignalClassifier.Benchmark?
        var temporary: URL?
        defer { if let temporary { try? FileManager.default.removeItem(at: temporary) } }
        if verify {
            guard let app = Bundle(url: folder) else { throw SignalClassifier.Failure.missing }
            expected = try .load(in: app)
            classifier = try SignalClassifier(bundle: app)
        } else {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(SignalClassifier.name + ".mlmodel")
            try SignalModelTrainer.writeModel(corpus.training, to: url, version: SignalClassifier.version)
            let compiled = try MLModel.compileModel(at: url)
            temporary = compiled
            classifier = try SignalClassifier(url: compiled)
        }

        var tests = [SignalClassifier.Benchmark.Test]()
        var examples = [SignalClassifier.Benchmark.Example]()
        // Keep the first held-out example of each family for the bundled demonstration.
        for (name, items) in corpus.tests {
            var test = SignalClassifier.Benchmark.Test(name: name)
            for item in items {
                if tests.isEmpty, test.matrix[item.label] == nil {
                    examples.append(.init(family: item.label, pixels: Data(item.image.pixels),
                        columns: item.image.originalColumns, rows: item.image.originalRows, binHz: item.image.effectiveBinHz))
                }
                let result = try classifier.predict(SignalShape(item.image))
                test.matrix[item.label, default: [:]][result, default: 0] += 1
            }
            print("\(test.name) · \(test.correct)/\(test.count - test.controls) correct, " +
                  "\(test.unknown - test.rejectedControls) target abstentions, \(test.rejectedControls)/\(test.controls) controls rejected")
            for label in SignalClassifier.families {
                print(label, test.matrix[label]!.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
            }
            tests.append(test)
        }
        let report = SignalClassifier.Benchmark(version: SignalClassifier.version, training: corpus.training.count,
            minimumScore: SignalClassifier.minimumScore, minimumLead: SignalClassifier.minimumLead,
            tests: tests, examples: examples)
        if let expected {
            guard corpus.training.count == expected.training, examples == expected.examples,
                  tests.map(\.matrix) == expected.tests.map(\.matrix) else {
                throw SignalClassifier.Failure.incompatible
            }
            print("PASS: bundled Core ML predictions reproduce both test matrices")
        } else {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: folder.appendingPathComponent(SignalClassifier.name + "Report.json"), options: .atomic)
            try recordHelpExamples(classifier, examples: examples, folder: folder)
        }
    }

    /// Replay the original AM-depth sweep and the current held-out examples.
    /// The sweep pixels are fixed demonstration inputs and never enter training.
    private static func recordHelpExamples(_ model: SignalClassifier, examples: [SignalClassifier.Benchmark.Example],
                                           folder: URL) throws {
        struct Source: Decodable {
            struct Frame: Decodable { let pixels: Data }
            let sweep: [Frame]
        }
        let filename = "ClassifierExamples.json"
        let original = URL(fileURLWithPath: "SkywaveSDR").appendingPathComponent(filename)
        let input = try JSONDecoder().decode(Source.self, from: Data(contentsOf: original))
        guard input.sweep.count == 51 else { throw SignalClassifier.Failure.incompatible }
        func replay(_ image: TrainingWaterfall) throws -> [String: Any] {
            let scores = try model.scores(SignalShape(image))
            let ranked = scores.sorted { $0.value > $1.value }
            guard ranked.count >= 2 else { throw SignalClassifier.Failure.incompatible }
            return ["pixels": Data(image.pixels).base64EncodedString(),
                    "span": Int(Double(image.originalColumns) * image.effectiveBinHz),
                    "first": ranked[0].key, "second": ranked[1].key,
                    "top": ranked[0].value, "next": ranked[1].value,
                    "result": SignalClassifier.decision(scores, binHz: image.effectiveBinHz)]
        }
        var archive = [String: Any]()
        archive["sweep"] = try input.sweep.map { frame in
            try replay(SignalClassifier.Benchmark.Example(family: "AM", pixels: frame.pixels,
                                                         columns: 32, rows: 32, binHz: 250).image())
        }
        for example in examples { archive[example.family] = try replay(example.image()) }
        let data = try JSONSerialization.data(withJSONObject: archive,
                                              options: [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes])
        try data.write(to: folder.appendingPathComponent(filename), options: .atomic)
    }
}
