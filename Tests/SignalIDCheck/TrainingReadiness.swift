import SwiftUI
@testable import SkywaveSDR

@MainActor func checkTrainingReadiness() throws {
    typealias Item = TrainingDataset.Item
    let early = UUID(), late = UUID()
    func row(_ number: Int, _ label: String, _ frequency: UInt32, _ choice: TrainingSample.Verdict = .accepted,
             bin: Double = 500, run: UUID? = nil, problem: String? = nil) -> Item {
        let vhf = frequency > 30_000_000
        let time = Date(timeIntervalSince1970: 1_800_000_000 + Double(number) * 3600)
        let snapshot = RadioSnapshot(tunedFrequency: frequency, mode: .shortwaveAM)
        let target = SignalObservation(snapshot: snapshot, rows: [], frequency: Double(frequency), frozen: true,
            device: vhf ? 2 : 1, generation: nil, capturedAt: time, receiverName: vhf ? "RTL-SDR" : "SDRplay", antenna: "Port A")
        var measurements = SignalMeasurements()
        measurements.margin = Double(4 + number % 24)
        measurements.width = 2700
        var entry = SignalDiscovery(target: target, measurements: measurements, filter: nil, suggestions: ["AM"])
        entry.setup = DiscoverySetup(site: "Test", antenna: vhf ? "Attic" : "Dipole")
        var sample = TrainingSample(entry: entry, runID: run ?? (vhf ? late : early), centerHz: frequency,
            rate: 2_048_000, iqBytes: 0, iqFormat: nil, audioBytes: 0, waterfall: nil, spectrum: nil)
        sample.verdict = choice
        sample.label = label
        var pixels = [UInt8](repeating: 0, count: 1024)
        pixels[0] = UInt8(truncatingIfNeeded: number)
        pixels[1] = UInt8(truncatingIfNeeded: number >> 8)
        let image = TrainingWaterfall(pixels: pixels, originalRows: 32, originalColumns: 32, effectiveBinHz: bin)
        return Item(sample: sample, waterfall: problem == nil ? image : nil, audio: false, iq: false, problem: problem)
    }

    let empty = TrainingReadiness()
    precondition(empty.credited == 0 && empty.suggestions.count == 6 && empty.priorities.isEmpty)
    var rows = (1...103).map { row($0, "Shortwave AM", 5_900_000 + UInt32($0 * 1000)) }
    rows += [row(104, "Narrow FM", 162_450_000), row(105, "USB", 14_300_000),
             row(106, SignalModelEvaluation.controlLabel, 14_305_000, bin: 2_000),
             row(107, "NFM", 146_520_000, bin: 1_001), row(108, "WFM", 98_400_000, bin: 8_000),
             row(109, "AM", 6_100_000, .rejected), row(110, "FT8", 14_074_000),
             row(111, "Other", 7_100_000), row(112, "AM", 6_000_000, .pending),
             row(113, "", 7_090_000, .pending, problem: TrainingWaterfall.Issue.lowContrast.rawValue),
             row(114, "", 7_100_000, .pending, bin: 99), row(1, "", 50_000_000, .pending)]
    let first = row(115, "", 14_085_000, .pending)
    let second = row(116, "", 14_085_000, .pending)
    let third = row(117, "", 14_086_000, .pending)
    let fourth = row(118, "", 88_300_000, .pending)
    rows += [first, second, third, fourth]
    let data = TrainingDataset(items: rows)
    let metrics = TrainingReadiness(items: data.items)
    precondition(metrics.counts == ["AM": 103, "NFM": 1, "SSB": 1, "WFM": 1, "Other": 1])
    precondition(metrics.targets == 106 && metrics.credited == 103 && metrics.controls == 1)
    precondition(metrics.excluded == 3 && metrics.lowContrast == 1 && metrics.pending == 8)
    precondition(metrics.suggestions.count == 5 && metrics.suggestions.first?.missing == 100)
    precondition(!metrics.suggestions.contains { $0.id == "AM" })
    precondition(metrics.suggestions.first { $0.id == "NFM" }?.range == "462.550–462.725")
    precondition(metrics.diversity[.receiver]?["RTL-SDR"]?.usable == 2)
    precondition(metrics.diversity[.antenna]?["Dipole"]?.usable == 105)
    for axis in TrainingReadiness.Dimension.allCases {
        let values = metrics.diversity[axis]!.values
        precondition(values.reduce(0) { $0 + $1.saved } == rows.count)
        precondition(values.reduce(0) { $0 + $1.usable } == metrics.targets + metrics.controls)
    }
    precondition(metrics.priorities.count == 3 && metrics.reasons.count == 3)
    precondition(Set(metrics.priorities.prefix(2).map(TrainingReadiness.Dimension.band.value)).count == 2)
    precondition(metrics.priorities.map(\.id) == TrainingReadiness(items: data.items.reversed()).priorities.map(\.id))
    precondition(TrainingFilter.priority.matching([fourth], readiness: metrics).map(\.id) == [fourth.id])
    precondition(TrainingFilter.controls.matching(rows).count == 1 && TrainingFilter.lowContrast.matching(rows).count == 1)
    let excluded = TrainingFilter.excluded.matching(data.items)
    precondition(excluded.count == metrics.excluded && excluded.allSatisfy { TrainingReadiness.exclusion(for: $0) != nil })
    let full = (0..<600).map { row($0, TrainingReadiness.families[$0 % 6], 9_300_000 + UInt32($0 * 1000)) }
    let complete = TrainingReadiness(items: TrainingDataset(items: full).items)
    precondition(complete.credited == 600 && complete.suggestions.isEmpty)
    let start = TrainingReadiness(items: [first, second, fourth])
    precondition(start.credited == 0 && start.priorities.count == 2 && start.pending == 3)
    print("PASS: balanced readiness, per-family goals, adaptive windows, priority ordering, diversity and explicit controls")

    if ProcessInfo.processInfo.environment["SIGNAL_ID_LIVE_LAYOUT"] == "1" {
        for (name, summary) in [("mixed", metrics), ("fresh", start), ("complete", complete)] {
            let view = NSHostingView(rootView: TrainingReadinessView(summary: summary, review: { _ in })
                .frame(width: 840, height: 455).padding().background(Color(nsColor: .windowBackgroundColor)))
            view.setFrameSize(view.fittingSize)
            view.layoutSubtreeIfNeeded()
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { preconditionFailure() }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: ".build/readiness-" + name + ".png"))
        }
    }
}
