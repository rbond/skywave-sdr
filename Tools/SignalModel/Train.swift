import Foundation
import CoreML
import CreateML
import TabularData

@main
struct Train {
    private struct Example {
        let label: String
        let image: TrainingWaterfall
        let shape: SignalShape
    }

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
        let generator = SyntheticRadio()
        var inputs = Set<[UInt8]>()
        func batch(_ perClass: Int, partition: Int, challenge: Bool = false) throws -> [Example] {
            var result = [Example]()
            for (id, label) in SignalClassifier.families.enumerated() {
                var kept = 0
                // Different seed namespaces and an exact-input check across all splits.
                for attempt in 0..<(perClass * 10) {
                    if kept == perClass { break }
                    let seed = UInt64(partition) << 48 | UInt64(id) << 32 | UInt64(attempt + 1)
                    let sample = generator.generate(label: label, seed: seed, challenge: challenge)
                    guard let image = try? TrainingWaterfall.prepare(sample.rows, binHz: sample.binHz),
                          inputs.insert(image.pixels).inserted else { continue }
                    result.append(Example(label: label, image: image, shape: SignalShape(image)))
                    kept += 1
                }
                guard kept == perClass else {
                    print("Insufficient usable examples for \(label) in partition \(partition): \(kept)")
                    throw SignalClassifier.Failure.incompatible
                }
            }
            return result
        }

        let training = try batch(1200, partition: 5)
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
            var table = DataFrame()
            let names = training[0].shape.features.keys.sorted()
            for name in names {
                table.append(column: Column(name: name, contents: training.map { $0.shape.features[name]! }))
            }
            table.append(column: Column(name: "family", contents: training.map(\.label)))
            let model = try MLBoostedTreeClassifier(trainingData: table, targetColumn: "family",
                featureColumns: names, parameters: .init(validation: .none, maxDepth: 5,
                    maxIterations: 46, minChildWeight: 2, randomSeed: 142, stepSize: 0.18))
            let url = folder.appendingPathComponent(SignalClassifier.name + ".mlmodel")
            let metadata = MLModelMetadata(author: "Skywave SDR",
                shortDescription: "Experimental waterfall signal families. Trained only on synthetic RF samples.",
                version: SignalClassifier.version)
            try model.write(to: url, metadata: metadata)
            let compiled = try MLModel.compileModel(at: url)
            temporary = compiled
            classifier = try SignalClassifier(url: compiled)
        }

        var tests = [SignalClassifier.Benchmark.Test]()
        var examples = [SignalClassifier.Benchmark.Example]()
        // Partitions 1–4 and 6–7 were used for development. Always take the
        // first held-out example of each family for the in-app demonstration.
        for partition in 8...9 {
            var test = SignalClassifier.Benchmark.Test(name: partition == 8 ? "Held out" : "Changed conditions")
            for item in try batch(200, partition: partition, challenge: partition == 9) {
                if partition == 8, test.matrix[item.label] == nil {
                    examples.append(.init(family: item.label, pixels: Data(item.image.pixels),
                        columns: item.image.originalColumns, rows: item.image.originalRows, binHz: item.image.effectiveBinHz))
                }
                let result = try classifier.predict(item.shape)
                test.matrix[item.label, default: [:]][result, default: 0] += 1
            }
            print("\(test.name) · \(test.correct)/\(test.count - test.controls) correct, " +
                  "\(test.unknown - test.rejectedControls) target abstentions, \(test.rejectedControls)/\(test.controls) controls rejected")
            for label in SignalClassifier.families {
                print(label, test.matrix[label]!.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))
            }
            tests.append(test)
        }
        let report = SignalClassifier.Benchmark(version: SignalClassifier.version, training: training.count,
            minimumScore: SignalClassifier.minimumScore, minimumLead: SignalClassifier.minimumLead,
            tests: tests, examples: examples)
        if let expected {
            guard training.count == expected.training, examples == expected.examples,
                  tests.map(\.matrix) == expected.tests.map(\.matrix) else {
                throw SignalClassifier.Failure.incompatible
            }
            print("PASS: bundled Core ML predictions reproduce both test matrices")
        } else {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(report).write(to: folder.appendingPathComponent(SignalClassifier.name + "Report.json"), options: .atomic)
        }
    }
}
