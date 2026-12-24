import Foundation

/// Compare the model with independently reviewed captures in the selected scope.
/// The dataset has already withheld repeats and conflicting confirmations.
struct SignalModelEvaluation: Sendable {
    static let controlLabel = "Noise / interference"

    struct ClassResult: Identifiable, Sendable {
        var id: String { label }
        let label: String
        var correct = 0
        var incorrect = 0
        var unknown = 0
        var attempted: Int { correct + incorrect + unknown }
    }

    let total: Int
    let classes: [ClassResult]
    let unsupported: Int
    let controls: Int
    let rejectedControls: Int
    let controlsOutsideScale: Int
    let targetsOutsideScale: Int
    let previews: [String: Int]
    var preview: Int { previews.values.reduce(0, +) }
    var correct: Int { classes.reduce(0) { $0 + $1.correct } }
    var incorrect: Int { classes.reduce(0) { $0 + $1.incorrect } }
    var unknown: Int { classes.reduce(0) { $0 + $1.unknown } }
    // Abstentions count against coverage. Missing predictions do not count as attempts.
    var attempted: Int { correct + incorrect + unknown }
    var unscored: Int { total - attempted - controls - unsupported }

    init(items: [TrainingDataset.Item], predictions: [UUID: String]) {
        total = items.count
        var results = [String: ClassResult]()
        var pending = [String: Int]()
        var unsupported = 0
        var controls = 0, rejectedControls = 0, controlsOutsideScale = 0, targetsOutsideScale = 0
        for item in items {
            guard item.eligible else {
                if item.sample.verdict == .pending, item.waterfall != nil, let guess = predictions[item.id] {
                    pending[guess, default: 0] += 1
                }
                continue
            }
            guard let label = Self.canonicalLabel(item.label) else {
                unsupported += 1
                continue
            }
            guard let guess = predictions[item.id], let image = item.waterfall else { continue }
            // Out-of-scale captures cannot demonstrate target recognition or
            // control rejection. A coarse FT8 label is still a valid review.
            guard SignalClassifier.supports(label, binHz: image.effectiveBinHz) else {
                if label == "Other" { controlsOutsideScale += 1 }
                else { targetsOutsideScale += 1 }
                continue
            }
            if label == "Other" {
                controls += 1
                if guess == "Unknown" { rejectedControls += 1 }
                continue
            }
            var result = results[label] ?? ClassResult(label: label)
            switch guess {
            case "Unknown": result.unknown += 1
            case label: result.correct += 1
            default: result.incorrect += 1
            }
            results[label] = result
        }
        self.unsupported = unsupported
        self.controls = controls
        self.rejectedControls = rejectedControls
        self.controlsOutsideScale = controlsOutsideScale
        self.targetsOutsideScale = targetsOutsideScale
        previews = pending
        classes = results.values.sorted { $0.label < $1.label }
    }

    /// Full labels only. A bare 4-FSK label cannot establish WSPR. "Other"
    /// is a model key only. A reviewer may have used it for an unfamiliar mode.
    static func canonicalLabel(_ value: String) -> String? {
        switch value.uppercased().split(whereSeparator: \.isWhitespace).joined(separator: " ") {
        case "AM", "AMPLITUDE MODULATION", "BROADCAST AM", "SHORTWAVE AM": "AM"
        case "NFM", "NBFM", "NARROW FM", "NARROWBAND FM": "NFM"
        case "WFM", "WBFM", "WIDE FM", "WIDEBAND FM", "BROADCAST FM", "FM BROADCAST": "WFM"
        case "SSB", "USB", "LSB", "SINGLE SIDEBAND", "UPPER SIDEBAND", "LOWER SIDEBAND": "SSB"
        case "FSK", "2FSK", "2-FSK", "BFSK", "BINARY FSK", "FREQUENCY SHIFT KEYING",
             "RTTY", "RADIOTELETYPE", "FSK · 2-FSK / RTTY": "FSK"
        case "FT4", "FT-4", "4-GFSK", "4GFSK", "FT4 · 4-GFSK", "FT4 (4-GFSK)": "FT4"
        case "FT8", "FT-8", "8-GFSK", "8GFSK", "FT8 · 8-GFSK", "FT8 (8-GFSK)": "FT8"
        case "WSPR", "WSPR · 4-FSK", "WSPR (4-FSK)", "WEAK SIGNAL PROPAGATION REPORTER": "WSPR"
        case "MFSK", "MFSK16", "MFSK32", "JT9", "JT65", "MULTIPLE FREQUENCY SHIFT KEYING",
             "MULTITONE FSK", "MFSK · OTHER MULTITONE": "MFSK"
        case "CARRIER", "CARRIER ONLY", "UNMODULATED CARRIER": "Carrier"
        case "NOISE / INTERFERENCE", "NOISE/INTERFERENCE", "NOISE", "INTERFERENCE": "Other"
        default: nil
        }
    }
}
