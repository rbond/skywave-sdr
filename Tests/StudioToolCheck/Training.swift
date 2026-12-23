import AppKit
import SwiftUI
@testable import SkywaveSDR

/// Run only against a test fleet. Review, scoring and switching the appearance
/// must not label a sample, train a model, start collection or tune the radio.
@MainActor func checkTraining(_ session: RadioSession, fleet: DiscoveryFleet, prefs: UserDefaults) async throws {
    guard prefs !== UserDefaults.standard, let device = session.listeningReceiver else {
        throw RadioError.message("Training view tests require isolated preferences and a simulated receiver.")
    }
    let root = fleet.root.appendingPathComponent("TrainingFixture-\(UUID())")
    let store = TrainingStore(root: root)
    let collector = TrainingCollector()
    let tuned = session.radio.snapshot().tunedFrequency
    let snapshot = RadioSnapshot(tunedFrequency: 6_090_000, mode: .shortwaveAM, tunerOffset: 128_000)
    for index in 0..<4 {
        let target = SignalObservation(snapshot: snapshot, rows: [], frequency: 6_095_000 + Double(index * 5_000),
            frozen: true, device: device.id, generation: nil,
            capturedAt: Date(timeIntervalSince1970: 1_798_000_000 + Double(index)), receiverName: device.discoveryLabel)
        var measurement = SignalMeasurements()
        measurement.lower = -4_000
        measurement.upper = 4_000
        measurement.width = Double(1_500 + index * 500)
        measurement.margin = 22
        measurement.rows = (0..<48).map { time in
            var row = [Float](repeating: -94, count: 64)
            row[32] = -37
            for offset in 1...(6 + index * 2) {
                let level = -61 - offset + (time * (offset + 1)) % 15
                row[32 + offset] = Float(level)
                row[32 - offset] = Float(level)
            }
            return row
        }
        let entry = SignalDiscovery(target: target, measurements: measurement, filter: nil, suggestions: [])
        let media = SignalDiscoveryMedia(target: target, measurements: measurement, clip: nil)
        try await store.save(entry, media: media, tap: nil, run: nil, center: 6_218_000, rate: 2_048_000, reserveGB: 0)
    }
    let data = try await store.assess()
    let guided = await store.guidedQueue(data.items)
    guard guided.count == 4, let sample = guided.first else {
        throw RadioError.message("Missing synthetic training samples.")
    }
    let files = guided.map { store.folder($0.id).appendingPathComponent("Sample.json") }
    let saved = try files.map { try Data(contentsOf: $0) }
    let library = TrainingLibrary(collector: collector, store: store, receiver: device.discoveryLabel,
                                  reports: fleet.reports, loadSchedule: { nil })
        .environment(\.guidedTuning, GuidedTuning(session: session, fleet: fleet))
    try await render(library, "training", width: 948, height: 686, compare: true)
    let readiness = TrainingReadiness(items: data.items)
    try await render(TrainingReadinessView(summary: readiness) { _ in },
                     "training-readiness", width: 916, height: 530)
    try await render(TrainingQualityView(store: store, items: data.items, session: nil, runs: [],
                                         select: { _ in }, review: { _ in }),
                     "training-quality", width: 916, height: 530)
    _ = try await SignalModelRunner().run(data.items)
    try await render(SignalModelView(items: data.items, loading: false) {},
                     "training-model", width: 916, height: 530)
    try await render(SignalTrainingLabView(store: store, data: data, runs: [], loading: false, fitting: .constant(false)) {},
                     "training-lab", width: 916, height: 530)
    let catalog = SignalLibrary(folder: root.appendingPathComponent("Examples")) { _, _ in
        preconditionFailure("Unexpected network request during comparison")
    }
    let rows = try await store.media(sample.id).rows
    try await render(GuidedComparison(rows: rows, family: "AM", library: catalog),
                     "training-comparison", width: 600, height: 224)
    let detail = TrainingDetail(levels: rows[0], binHz: 125, lowerHz: sample.sample.entry.frequency - 4_000)
    guard let inspection = WaterfallInspection(entry: sample.sample.entry, rows: rows, detail: detail) else {
        throw RadioError.message("Cannot open the saved training waterfall.")
    }
    try await render(WaterfallInspectorView(capture: inspection), "waterfall-inspector",
                     width: 760, height: 560, compare: true)
    try await render(VStack { TrainingSpectrumView(detail: detail, observedHz: sample.sample.entry.frequency) },
                     "training-spectrum", width: 600, height: 188)
    let after = try files.map { try Data(contentsOf: $0) }
    guard saved == after, !collector.enabled, collector.saved == 0, session.radio.snapshot().tunedFrequency == tuned,
          !FileManager.default.fileExists(atPath: root.appendingPathComponent("Models").path) else {
        throw RadioError.message("The training review changed labels, collection, models or tuning.")
    }
}
