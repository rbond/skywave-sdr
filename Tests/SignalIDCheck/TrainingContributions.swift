import Foundation
@testable import SkywaveSDR

func checkTrainingContributions(_ folder: URL) async throws {
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let dial: UInt32 = 9_580_000
    func run(_ device: UInt32) -> OvernightSession {
        OvernightSession(start: start, deadline: start.addingTimeInterval(28_800), device: device,
                         receiver: "SDR \(device)", dial: dial, mode: .shortwaveAM, keepAwake: false)
    }
    var a = run(1), b = run(2)
    a.trainingCount = 6
    b.trainingCount = 2
    let other = run(1)
    let store = TrainingStore(root: folder.appendingPathComponent("contributions"))

    @discardableResult
    func capture(_ id: UUID?, _ bin: Int, _ name: String,
                 _ verdict: TrainingSample.Verdict = .accepted) async throws -> UUID {
        let target = SignalObservation(snapshot: RadioSnapshot(tunedFrequency: dial, mode: .shortwaveAM),
            rows: [], frequency: Double(dial) + Double(bin) * 500, frozen: true, device: 1, generation: nil,
            capturedAt: start, receiverName: "Same name", antenna: "Same antenna")
        var levels = [Float](repeating: -80, count: 32)
        levels[bin] = name == SignalModelEvaluation.controlLabel ? -79 : -50
        var m = SignalMeasurements()
        m.lower = -8_000
        m.upper = 8_000
        m.rows = Array(repeating: levels, count: 12)
        let entry = SignalDiscovery(target: target, measurements: m, filter: nil, suggestions: [])
        try await store.save(entry, media: SignalDiscoveryMedia(target: target, measurements: m, clip: nil),
                             tap: nil, run: id, center: dial, rate: 2_048_000, reserveGB: 0)
        var saved = try await store.list().samples.first { $0.id == entry.id }!
        saved.label = name
        saved.verdict = verdict
        saved.notes = "PRIVATE notes"
        try await store.review(saved)
        return entry.id
    }
    let am = try await capture(a.id, 1, "AM")
    try await capture(a.id, 2, "", .pending)
    try await capture(a.id, 3, "AM", .rejected)
    try await capture(a.id, 4, "FT8")
    try await capture(a.id, 5, "AM")
    try await capture(nil, 5, "NFM") // Conflicting manual confirmation, excluded globally.
    try await capture(b.id, 6, "NFM")
    try await capture(b.id, 7, SignalModelEvaluation.controlLabel)
    try await capture(other.id, 8, "SSB") // Same SDR and time, different run.
    let snapshot = try await store.reportContributions()
    let single = snapshot.total(for: [a])
    precondition(single.present == 5 && single.unreviewed == 1 && single.signals == 1 && single.controls == 0)
    let combined = snapshot.total(for: [a, b])
    precondition(combined.present == 7 && combined.signals == 2 && combined.controls == 1)
    let full = try await store.assess()
    precondition(TrainingContributions(full).total(for: [a, b]).description == combined.description)
    let copied = snapshot.report(for: [a])
    precondition(copied.contains(single.description) && !copied.contains("PRIVATE"))
    let report = snapshot.report(for: [a, b])
    precondition(report.contains(a.receiver) && report.contains(b.receiver) && report.contains(combined.description))
    try await store.remove(am)
    let after = try await store.reportContributions().total(for: [a])
    precondition(after.signals == 0 && after.present == 4 && a.trainingCount == 6)
    print("PASS: training contributions by exact session, cross-library conflicts, controls, copy and removal")
}
