import Foundation
@testable import SkywaveSDR

@MainActor func checkDecoderTraining(_ folder: URL) async throws {
    let old = MonitorCaptureSettings(training: true)
    let legacy = try JSONDecoder().decode(MonitorCaptureSettings.self, from: JSONEncoder().encode(old))
    precondition(legacy.trainingDigital == nil)
    let optedIn = MonitorCaptureSettings(training: true, trainingDigital: true)
    let restored = try JSONDecoder().decode(MonitorCaptureSettings.self, from: JSONEncoder().encode(optedIn))
    precondition(restored.trainingDigital == true && !restored.trainingPreview && !restored.trainingIQ && !restored.trainingAudio)
    let range = ActivityMonitorRange(lower: 7_070_000, upper: 7_100_000, step: 250, mode: .amateurLSB)
    let dials = DigitalMonitorChannel.dials(in: [range])
    precondition(dials == ["FT8 · " + SignalReference.hz(7_074_000)])
    let channels = DigitalMonitorChannel.channels(lower: 7_000_000, upper: 7_300_000, center: 7_150_000)
    precondition(channels.map(\.mode) == [.ft8, .ft4, .wspr])
    precondition(channels[0].dial == 7_074_000 && channels[0].offset == -76_000)
    precondition(channels[2].dial == 7_038_625 && channels.allSatisfy { $0.offset % FMDemodulator.mixerStepHz == 0 })
    precondition(DigitalMonitorChannel.channels(lower: 462_000_000, upper: 463_000_000, center: 462_500_000).isEmpty)
    precondition(DigitalMonitorChannel.channels(lower: 7_070_000, upper: 7_100_000, center: 9_500_000).isEmpty)
    let store = TrainingStore(root: folder.appendingPathComponent("decoder-training"))
    let setup = DiscoverySetup(site: "Home", antenna: "Dipole")
    let now = Date(timeIntervalSince1970: 1_680_000_000)
    let run = BackgroundMonitorRun(planID: UUID(), name: "Night", receiverID: "Receiver", receiverName: "RSP",
        setup: setup, isBandDiscovery: true, start: now, through: now, total: 1, frequency: 7_022_000,
        mode: .amateurLSB, lower: 7_000_000, upper: 7_300_000, ranges: [], notify: false, recordAudio: false, threshold: 10)
    let source = DecoderTrainingSource(name: run.receiverName, setup: run.setup, monitor: run)
    let rows = (0..<64).map { index -> [Float] in
        var row = [Float](repeating: -85, count: 48)
        row[14 + 3 * (index % 8)] = -45
        return row
    }
    let crop = DecodedWaterfall(rows: rows, ages: (0..<64).map { Double($0) * 0.2 },
        firstHz: 7_075_450, binHz: 3, centerHz: 7_075_522, widthHz: 50)
    let evidence = DecoderValidation(mode: "FT8", family: "FT8", start: now, dial: 7_074_000, audioHz: 1500,
                                     snr: -10, characters: nil, shift: nil, baud: nil)
    let example = DecoderExample(crop: crop, evidence: evidence)
    let sample = try await store.saveDecoded(example, source: source, reserveGB: 0)
    precondition(sample.isDecoderConfirmed && sample.entry.mode == .amateurUSB)
    precondition(sample.runID == run.id && sample.entry.monitorRunID == run.id && sample.entry.monitorPlanID == run.planID)
    precondition(sample.entry.monitorReceiverID == run.receiverID && sample.entry.setup == setup)
    precondition(sample.entry.frequency == crop.centerHz && sample.entry.dial == evidence.dial)
    let media = try await store.media(sample.id)
    precondition(media.rows == rows && media.audio == nil && sample.iqBytes == 0 && sample.previewFrequency == nil)
    let items = try await store.assess().items
    let plan = SignalTrainingPlan(items: items, runs: [])
    precondition(plan.summary.training == ["FT8": 1] && plan.scaleExcluded == 0)
    let restricted = TrainingStore(root: store.root, sampleLimit: 1)
    do {
        _ = try await restricted.saveDecoded(example, source: source, reserveGB: 0)
        preconditionFailure("Decoder captures bypassed the library quota")
    } catch RadioError.message { }
    var manual = sample
    manual.decoderValidation = nil
    manual.verdict = .pending
    try await store.review(manual)
    let original = try await store.list().samples.first!
    precondition(!original.isDecoderConfirmed && original.decoderValidation == evidence)
    print("PASS: digital monitoring dials, storage limits, training eligibility, run identity and review provenance")
}
