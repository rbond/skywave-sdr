import CoreML
import Foundation

/// Shared by the offline benchmark and the on-demand Mac check. Raw tree
/// scores have not been calibrated against real receiver data.
struct SignalClassifier {
    static let name = "SkywaveModulation"
    static let version = "2.0"
    static let families = ["AM", "NFM", "WFM", "SSB", "FSK", "Carrier", "FT4", "FT8", "WSPR", "MFSK", "Other"]
    static let binRange = 0.25...8_000.0
    static let minimumScore = 0.75
    static let minimumLead = 0.55

    /// A mode-specific crop must sample at least once per tone spacing.
    /// Resizing a wide waterfall cannot recover missing frequency detail.
    /// Apply these same limits to training, evaluation and prediction.
    static func supports(_ label: String, binHz: Double) -> Bool {
        guard binRange.contains(binHz) else { return false }
        switch label {
        case "WSPR": return binHz <= 12_000.0 / 8_192
        case "FT8": return binHz <= 6.25
        case "FT4": return binHz <= 12_000.0 / 576
        case "MFSK": return binHz <= 100
        case "FSK", "Carrier": return binHz <= 1_000
        case "AM", "NFM", "SSB": return (100...1_000).contains(binHz)
        case "WFM": return binHz >= 100
        case "Other": return true
        default: return false
        }
    }

    enum Failure: LocalizedError {
        case missing, incompatible
        var errorDescription: String? {
            switch self {
            case .missing: "The bundled signal model or its test report is missing."
            case .incompatible: "This model does not match the waterfall features or test report."
            }
        }
    }

    struct Benchmark: Codable, Sendable {
        struct Example: Codable, Sendable, Equatable {
            let family: String
            let pixels: Data
            let columns: Int
            let rows: Int
            let binHz: Double

            func image() throws -> TrainingWaterfall {
                guard pixels.count == TrainingWaterfall.rows * TrainingWaterfall.columns,
                      (8...512).contains(columns), (6...64).contains(rows),
                      binRange.contains(binHz) else { throw Failure.incompatible }
                return TrainingWaterfall(pixels: Array(pixels), originalRows: rows,
                    originalColumns: columns, effectiveBinHz: binHz)
            }
        }

        struct Test: Codable, Sendable {
            let name: String
            var matrix: [String: [String: Int]] = [:]
            var count: Int { matrix.values.flatMap(\.values).reduce(0, +) }
            var correct: Int { matrix.reduce(0) { $0 + ($1.value[$1.key] ?? 0) } }
            var unknown: Int { matrix.values.reduce(0) { $0 + ($1["Unknown"] ?? 0) } }
            // Unknown is an abstention on a target family and the desired
            // response to a negative control. Report the two separately.
            var controls: Int { matrix["Other"]?.values.reduce(0, +) ?? 0 }
            var rejectedControls: Int { matrix["Other"]?["Unknown"] ?? 0 }
        }
        let version: String
        let training: Int
        let minimumScore: Double
        let minimumLead: Double
        let tests: [Test]
        let examples: [Example]

        static func load(in bundle: Bundle) throws -> Self {
            guard let url = bundle.url(forResource: SignalClassifier.name + "Report", withExtension: "json") else {
                throw Failure.missing
            }
            let report = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
            guard report.version == SignalClassifier.version, report.minimumScore == SignalClassifier.minimumScore,
                  report.minimumLead == SignalClassifier.minimumLead, report.tests.count == 2,
                  report.examples.map(\.family) == SignalClassifier.families else {
                throw Failure.incompatible
            }
            return report
        }
    }

    private let model: MLModel
    private let probabilities: String

    init(bundle: Bundle = .main) throws {
        guard let url = bundle.url(forResource: Self.name, withExtension: "mlmodelc") else { throw Failure.missing }
        try self.init(url: url)
    }

    init(url: URL, expectedVersion: String = SignalClassifier.version) throws {
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        model = try MLModel(contentsOf: url, configuration: configuration)
        let description = model.modelDescription
        guard let key = description.predictedProbabilitiesName,
              description.metadata[.versionString] as? String == expectedVersion else { throw Failure.incompatible }
        probabilities = key
    }

    static func decision(_ scores: [String: Double], binHz: Double) -> String {
        let ranked = scores.sorted { $0.value > $1.value }
        guard ranked.count >= 2, let top = ranked.first, top.key != "Other",
              top.value >= minimumScore, top.value - ranked[1].value >= minimumLead,
              supports(top.key, binHz: binHz) else { return "Unknown" }
        return top.key
    }

    func predict(_ shape: SignalShape) throws -> String {
        Self.decision(try scores(shape), binHz: shape.binHz)
    }

    /// Guided review shows a raw score only after the ordinary decision gates pass.
    func scores(_ shape: SignalShape) throws -> [String: Double] {
        guard Self.binRange.contains(shape.binHz), shape.features.values.allSatisfy(\.isFinite) else { return [:] }
        let input = try MLDictionaryFeatureProvider(dictionary: shape.features)
        let output = try model.prediction(from: input)
        guard let distribution = output.featureValue(for: probabilities)?.dictionaryValue else { throw Failure.incompatible }
        var scores = [String: Double]()
        for family in Self.families {
            guard let score = distribution[family]?.doubleValue, score.isFinite else { throw Failure.incompatible }
            scores[family] = score
        }
        return scores
    }
}
