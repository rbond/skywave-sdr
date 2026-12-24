import Foundation
@testable import SkywaveSDR

func checkGuidedEvidence() async throws {
    typealias Item = TrainingDataset.Item
    let day = ShortwaveSchedule.utc.date(from: DateComponents(year: 2026, month: 12, day: 17))!
    let time = day.addingTimeInterval(5 * 3600 + 120)
    let run = UUID()

    func image(_ seed: Int, bin: Double = 250, wings: Bool = false) -> TrainingWaterfall {
        var pixels = [UInt8](repeating: 0, count: 1024)
        for y in 0..<32 {
            pixels[y * 32 + 16] = 255
            if wings {
                pixels[y * 32 + 11] = 120
                pixels[y * 32 + 21] = 121
            }
        }
        pixels[0] = UInt8(seed)
        return TrainingWaterfall(pixels: pixels, originalRows: 32, originalColumns: 32, effectiveBinHz: bin)
    }
    func item(_ crop: TrainingWaterfall?, _ hz: UInt32 = 6_147_750, audio: Bool = false, fine: Bool = false,
              verdict: TrainingSample.Verdict = .pending, hints: [String] = [], session: UUID? = nil) -> Item {
        let radio = RadioSnapshot(tunedFrequency: 6_090_000, mode: .shortwaveAM)
        let target = SignalObservation(snapshot: radio, rows: [], frequency: Double(hz), frozen: true, device: 1,
            generation: nil, capturedAt: time)
        var measurements = SignalMeasurements()
        measurements.width = 3_250
        measurements.margin = 16.1
        let entry = SignalDiscovery(target: target, measurements: measurements, filter: 5_000, suggestions: hints)
        var sample = TrainingSample(entry: entry, runID: session ?? run, centerHz: radio.tunedFrequency,
            rate: 2_048_000, iqBytes: 0, iqFormat: nil, audioBytes: audio ? 600 : 0, waterfall: nil, spectrum: nil)
        if fine { sample.detail = TrainingDetail(levels: [-98, -60, -97], binHz: 8, lowerHz: Double(hz) - 8) }
        sample.verdict = verdict
        if verdict != .pending { sample.label = "AM" }
        return Item(sample: sample, waterfall: crop, audio: audio, iq: false,
            problem: crop == nil ? TrainingWaterfall.Issue.lowContrast.rawValue : nil)
    }

    let audio = item(image(1), audio: true)
    let detail = item(image(2), 6_150_000, fine: true)
    let station = item(image(3), 6_155_000, hints: ["HFCC · Fixture"])
    let plain = item(image(4), 6_160_000)
    let duplicate = item(image(1), 6_170_000)
    let sameGroup = item(image(5))
    let confirmed = item(image(6), 6_175_000, verdict: .accepted)
    let held = item(image(7), 6_175_000, audio: true)
    let repeated = item(image(6), 6_180_000)
    let rejected = item(image(8), 6_185_000, verdict: .rejected)
    let faint = item(nil, 6_190_000)
    let rows = [faint, held, rejected, confirmed, repeated, plain, station, detail, duplicate, sameGroup, audio]
    let ordered = [audio, detail, station, plain].map(\.id)
    precondition(GuidedEvidence.queue(rows).map(\.id) == ordered)
    precondition(GuidedEvidence.queue(rows.reversed()).map(\.id) == ordered)
    precondition(GuidedEvidence.queue([sameGroup]).map(\.id) == [sameGroup.id])
    precondition(GuidedEvidence.reason(audio).contains("Audio") && GuidedEvidence.reason(detail).contains("spectrum"))
    precondition(GuidedEvidence.reason(station).contains("HFCC"))

    func listing(_ id: Int, _ hz: UInt32, _ start: Int) -> ShortwaveBroadcast {
        ShortwaveBroadcast(id: id, frequency: hz, startMinute: start, endMinute: start + 60, firstDay: day,
            lastDay: day, weekdays: "1234567", broadcaster: "Station \(id)", site: "Test", languages: [],
            target: "", zones: [], modulation: "D")
    }
    let schedule = ShortwaveSchedule(season: ShortwaveSchedule.season(at: time), downloaded: day,
        broadcasts: [listing(1, 6_148_000, 300), listing(2, 6_147_000, 300),
                     listing(3, 6_147_000, 360), listing(4, 6_149_000, 300)])
    func text(_ evidence: GuidedEvidence, _ title: String) -> String {
        evidence.clues.first { $0.title == title }?.detail ?? ""
    }
    let unavailable = await GuidedEvidence.analyze(faint, schedule: schedule)
    precondition(unavailable.score == nil && unavailable.family == nil)
    let unsupported = await GuidedEvidence.analyze(item(image(9, bin: 0.1)), schedule: schedule)
    precondition(unsupported.family == nil && unsupported.model.contains("resolution"))
    precondition(text(unsupported, "Schedule").contains("Station 1") && text(unsupported, "Schedule").contains("+1 more"))
    precondition(text(unsupported, "Band").contains("49 m"))
    let conflict = GuidedEvidence(family: "NFM", score: 0.79, model: "Possible NFM", clues: unsupported.clues)
    precondition(conflict.caution?.contains("Compare AM") == true)
    let noListing = await GuidedEvidence.analyze(faint)
    precondition(GuidedEvidence(family: "WFM", score: 0.90, model: "", clues: noListing.clues).caution == nil)
    precondition(GuidedEvidence(family: "AM", score: 0.99, model: "", clues: unsupported.clues).caution == nil)
    let wrong = ShortwaveSchedule(season: "A01", downloaded: day, broadcasts: schedule.broadcasts)
    let stale = await GuidedEvidence.analyze(audio, schedule: wrong)
    precondition(text(stale, "Schedule").contains("different season"))
    let saved = await GuidedEvidence.analyze(station)
    precondition(text(saved, "Schedule").contains("Fixture"))
    let other = await GuidedEvidence.analyze(item(image(10), 162_550_000), schedule: schedule)
    precondition(text(other, "Schedule").isEmpty && text(other, "Band").contains("weather"))
    let carrier = await GuidedEvidence.analyze(audio, schedule: schedule)
    precondition(text(carrier, "Waterfall").contains("carrier"))
    precondition(text(carrier, "Width").contains("13 saved columns"))
    let paired = await GuidedEvidence.analyze(item(image(11, wings: true)))
    precondition(text(paired, "Waterfall").contains("both sides"))

    let build = ProcessInfo.processInfo.environment["SKYWAVE_SIGNAL_BUILD"] ?? ".build/SignalID-Mac"
    let app = URL(fileURLWithPath: build).appendingPathComponent("Build/Products/Debug/SkywaveSDR.app")
    guard let bundle = Bundle(url: app) else { throw SignalClassifier.Failure.missing }
    let classifier = try SignalClassifier(bundle: bundle)
    let samples = try SignalClassifier.Benchmark.load(in: bundle).examples
    var shown = 0
    var fineFamilies = Set<String>()
    for demo in samples {
        let crop = try demo.image()
        let row = item(crop, hints: ["HFCC · Fixture", "Possible AM"])
        let guided = await GuidedEvidence.analyze(row, schedule: schedule, bundle: bundle)
        let shape = SignalShape(crop)
        if shape.binHz < 100 { fineFamilies.insert(demo.family) }
        let decision = try classifier.predict(shape)
        if decision == "Unknown" {
            precondition(guided.family == nil && guided.score == nil && guided.model.contains("Unknown"))
        } else {
            let distribution = try classifier.scores(shape)
            precondition(guided.family == decision && guided.score == distribution[decision])
            precondition(guided.model.contains("uncalibrated"))
            shown += 1
        }
        precondition(row.sample.label.isEmpty && row.sample.verdict == .pending && !row.eligible)
    }
    precondition(shown > 0)
    precondition(fineFamilies.isSuperset(of: ["FT4", "FT8", "WSPR"]))
    print("PASS: Guided review ordering, waterfall clues, capture-time HFCC, Core ML scores and review isolation")
}
