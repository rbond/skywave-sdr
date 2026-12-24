import Foundation
@testable import SkywaveSDR

func checkModel() {
    precondition(SignalClassifier.decision(["AM": 0.9, "Carrier": 0.1], binHz: 250) == "AM")
    precondition(SignalClassifier.decision(["AM": 0.76, "Carrier": 0.24], binHz: 250) == "Unknown")
    precondition(SignalClassifier.decision(["AM": 0.7, "Carrier": 0.1, "SSB": 0.2], binHz: 250) == "Unknown")
    precondition(SignalClassifier.decision(["Other": 0.95, "WFM": 0.05], binHz: 250) == "Unknown")
    precondition(SignalClassifier.decision(["WFM": 0.99, "FSK": 0.01], binHz: 8000) == "WFM")
    precondition(SignalClassifier.decision(["FSK": 0.99, "WFM": 0.01], binHz: 8000) == "Unknown")
    precondition(SignalClassifier.families == ["AM", "NFM", "WFM", "SSB", "FSK", "Carrier",
                                                 "FT4", "FT8", "WSPR", "MFSK", "Other"])
    for (label, limit) in [("FT4", 12_000.0 / 576), ("FT8", 6.25),
                           ("WSPR", 12_000.0 / 8_192), ("MFSK", 100.0)] {
        let scores = [label: 0.99, "Carrier": 0.01]
        precondition(SignalClassifier.decision(scores, binHz: limit) == label)
        for step in [0.249, limit.nextUp, 250, Double.infinity, .nan] {
            precondition(!SignalClassifier.supports(label, binHz: step))
            precondition(SignalClassifier.decision(scores, binHz: step) == "Unknown")
        }
    }
    precondition(SignalClassifier.decision(["AM": 0.99, "Carrier": 0.01], binHz: 2.9) == "Unknown")
    precondition(SignalClassifier.decision(["Bad": 0.99, "Carrier": 0.01], binHz: 250) == "Unknown")
    typealias Evaluation = SignalModelEvaluation
    precondition(Evaluation.canonicalLabel(" narrow  FM ") == "NFM")
    precondition(Evaluation.canonicalLabel("Broadcast FM") == "WFM")
    precondition(Evaluation.canonicalLabel("2-FSK") == "FSK")
    precondition(Evaluation.canonicalLabel("RTTY") == "FSK")
    precondition(Evaluation.canonicalLabel(" ft-4 ") == "FT4")
    precondition(Evaluation.canonicalLabel("8-GFSK") == "FT8")
    precondition(Evaluation.canonicalLabel("WSPR (4-FSK)") == "WSPR")
    precondition(Evaluation.canonicalLabel("MFSK16") == "MFSK")
    precondition(Evaluation.canonicalLabel("JT9") == "MFSK")
    precondition(Evaluation.canonicalLabel("Unmodulated carrier") == "Carrier")
    for label in [Evaluation.controlLabel, "noise/interference", " Noise ", "INTERFERENCE"] {
        precondition(Evaluation.canonicalLabel(label) == "Other")
    }
    for label in ["FM", "FM?", "AM or SSB", "FT8?", "4FSK", "4-FSK", "FT4 or FT8", "Unknown", "Other", "Noise?", ""] {
        precondition(Evaluation.canonicalLabel(label) == nil)
    }

    var predictions = [UUID: String]()
    func capture(_ label: String, _ guess: String?, _ verdict: TrainingSample.Verdict = .accepted,
                 usable: Bool = true, excluded: Bool = false, binHz: Double = 250) -> TrainingDataset.Item {
        let radio = RadioSnapshot(tunedFrequency: 105_300_000, mode: .broadcastFM)
        let target = SignalObservation(snapshot: radio, rows: [], frequency: 105_300_000,
                                       frozen: true, device: 0, generation: nil)
        var entry = SignalDiscovery(target: target, measurements: SignalMeasurements(),
                                    filter: nil, suggestions: ["WFM"])
        entry.status = .confirmed
        var sample = TrainingSample(entry: entry, runID: nil, centerHz: radio.tunedFrequency,
            rate: radio.inputRate, iqBytes: 0, iqFormat: nil, audioBytes: 0, waterfall: nil, spectrum: nil)
        sample.label = label
        sample.verdict = verdict
        predictions[sample.id] = guess
        let crop = TrainingWaterfall(pixels: [UInt8](repeating: 0, count: 1024), originalRows: 64,
                                     originalColumns: 24, effectiveBinHz: binHz)
        return TrainingDataset.Item(sample: sample, waterfall: usable ? crop : nil, audio: false, iq: false,
            problem: usable ? nil : "Unreadable", exclusion: excluded ? "Conflict" : nil)
    }

    let pending = [capture("WFM", "WFM", .pending), capture("", "Unknown", .pending)]
    let preview = Evaluation(items: pending, predictions: predictions)
    precondition(preview.preview == 2 && preview.attempted == 0 && preview.classes.isEmpty)
    let rows = pending + [
        capture("Shortwave AM", "AM"), capture("usb", "SSB"), capture("LSB", "NFM"),
        capture("SSB", "Unknown"), capture("FM", "WFM"), capture("WFM", "WFM", .rejected),
        capture("", "WFM"), capture("WFM", "WFM", excluded: true), capture("WFM", "WFM", usable: false),
        capture("AM", nil), capture("", "AM", .pending, usable: false)
    ]
    _ = capture("AM", "AM") // A prediction outside this session must have no effect.
    let result = Evaluation(items: rows, predictions: predictions)
    precondition(result.total == 13 && result.attempted == 4 && result.unsupported == 1 && result.unscored == 8)
    precondition(result.correct == 2 && result.incorrect == 1 && result.unknown == 1)
    precondition(result.previews == ["WFM": 1, "Unknown": 1])
    precondition(result.classes.map(\.label) == ["AM", "SSB"])
    let ssb = result.classes[1]
    precondition(ssb.attempted == 3 && ssb.correct == 1 && ssb.incorrect == 1 && ssb.unknown == 1)
    print("PASS: Reviewed model checks, aliases, abstentions, scope, unsupported labels and preview isolation")

    let mixed = [
        capture(Evaluation.controlLabel, "Unknown", binHz: 8_000), capture("noise", "Carrier", binHz: 100),
        capture("Interference", "Unknown", binHz: 8_001), capture("noise", "Unknown", binHz: 0.2),
        capture("noise", "Unknown", .pending), capture("noise", "Unknown", .rejected),
        capture("noise", nil), capture("noise", "Unknown", excluded: true),
        capture("noise", "Unknown", usable: false), capture("Unknown", "Unknown"),
        capture("SSB", "Unknown"), capture("NFM", "NFM")
    ]
    let comparison = Evaluation(items: mixed, predictions: predictions)
    precondition(comparison.controls == 2 && comparison.rejectedControls == 1 && comparison.controlsOutsideScale == 2)
    precondition(comparison.classes.map(\.label) == ["NFM", "SSB"] && comparison.attempted == 2)
    precondition(comparison.correct == 1 && comparison.unknown == 1 && comparison.incorrect == 0)
    precondition(comparison.unsupported == 1 && comparison.preview == 1 && comparison.unscored == 7)
    print("PASS: confirmed noise controls scored separately, unsupported scale, guesses and rejected labels excluded")

    let narrow = [capture("FT8", "Unknown"), capture("FT8", "FT8", binHz: 2.9296875),
                  capture("WSPR", "Unknown", binHz: 0.732421875), capture("RTTY", "FSK", binHz: 23.4375),
                  capture("noise", "Unknown", binHz: 0.732421875)]
    let digital = Evaluation(items: narrow, predictions: predictions)
    precondition(digital.correct == 2 && digital.unknown == 1 && digital.attempted == 3)
    precondition(digital.targetsOutsideScale == 1 && digital.unscored == 1 && digital.unsupported == 0)
    precondition(digital.controls == 1 && digital.rejectedControls == 1 && digital.controlsOutsideScale == 0)
    print("PASS: narrow digital modes, aliases and controls scored without credit for coarse labels")
}
