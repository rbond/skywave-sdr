import SwiftUI

/// Evidence attached to a new waterfall made from the very recording decoded.
/// No decoded payload, callsign, locator or recording is part of this record.
struct DecoderValidation: Codable, Sendable, Equatable {
    let mode: String
    let family: String
    let start: Date
    let dial: UInt32
    let audioHz: Int
    let snr: Int?
    let characters: Int?
    let shift: Int?
    let baud: String?

    var summary: String {
        let evidence = characters.map { "\($0) characters · \(baud ?? "") baud · \(shift ?? 0) Hz shift" }
            ?? snr.map { "\($0) dB SNR" } ?? ""
        return "\(mode) · \(SignalDiscovery.utc(start)) · +\(audioHz) Hz · \(evidence)"
    }
}

struct DecoderTrainingSource: Sendable {
    let name: String
    let setup: DiscoverySetup
    var monitor: BackgroundMonitorRun?

    @MainActor static func live(_ device: RadioDevice?, in session: RadioSession) -> Self {
        guard let device else { return Self(name: "Kenwood USB", setup: DiscoverySetup(antenna: "Kenwood")) }
        return Self(name: device.discoveryLabel, setup: session.discoveryFleet.monitoringOptions(for: device).setup)
    }
}

struct DecoderExample: Sendable {
    let crop: DecodedWaterfall
    let evidence: DecoderValidation

    static let modes: [FTDigitalMode] = [.ft8, .ft4, .wspr, .jt9]

    /// The preset is only a place to listen. Require a successful decode, a
    /// matching dial and slot, an isolated signal and a usable measured crop.
    static func select(_ recording: WSPRRecording, decoded: [FTDecode], mode: FTDigitalMode,
                       dial: UInt32) -> Self? {
        guard modes.contains(mode), dial > 0, (1...500).contains(decoded.count) else { return nil }
        let matches = decoded.filter {
            $0.time == recording.start && $0.mode == mode && $0.frequency == dial &&
            (100...3_200).contains($0.audioOffset) && !$0.message.trimmingCharacters(in: .whitespaces).isEmpty
        }
        let separation: Int
        switch mode {
        case .ft4: separation = 140
        case .ft8: separation = 80
        case .wspr: separation = 12
        default: separation = 32
        }
        let isolated = matches.filter { a in
            !matches.contains { b in a.id != b.id && abs(a.audioOffset - b.audioOffset) < separation }
        }
        for hit in isolated.sorted(by: { $0.snr > $1.snr }).prefix(4) {
            guard let crop = DecodedWaterfall.extract(recording: recording, decode: hit) else { continue }
            let validation = DecoderValidation(mode: mode.rawValue, family: mode == .jt9 ? "MFSK" : mode.rawValue,
                start: recording.start, dial: dial, audioHz: hit.audioOffset, snr: hit.snr,
                characters: nil, shift: nil, baud: nil)
            return Self(crop: crop, evidence: validation)
        }
        return nil
    }

    /// RTTY has no message checksum. Recheck the exact window with a fresh
    /// decoder so text queued from an earlier transmission cannot qualify it.
    static func rtty(_ recording: WSPRRecording, dial: UInt32, baud: RTTYBaud, shift: Int, reversed: Bool) -> Self? {
        guard dial > 0, recording.samples.count == WSPRRecording.sampleRate * 6, [85, 170, 200, 425, 850].contains(shift) else { return nil }
        let decoder = RTTYDecoder(baud: baud, shift: shift, reversed: reversed)
        decoder.ingestMono12k(recording.samples)
        let text = decoder.drain()
        let words = text.split(whereSeparator: { $0.isWhitespace })
        let letters = text.filter { $0.isLetter || $0.isNumber }
        let mark = Int(RTTYDecoder.markTone)
        guard decoder.validFrames >= 20, decoder.validFrames * 10 >= decoder.attemptedFrames * 9,
              letters.count >= 15, Set(letters).count >= 4, words.filter({ $0.count >= 2 }).count >= 2,
              let crop = DecodedWaterfall.rtty(samples: recording.samples, dial: dial,
                  markHz: Double(mark), spaceHz: Double(mark - shift)) else { return nil }
        return Self(crop: crop, evidence: DecoderValidation(mode: "RTTY", family: "FSK",
            start: recording.start, dial: dial, audioHz: mark, snr: nil,
            characters: text.count, shift: shift, baud: baud.rawValue))
    }

    func sample(source: DecoderTrainingSource) throws -> TrainingSample {
        var snapshot = RadioSnapshot()
        snapshot.mode = .amateurUSB
        snapshot.tunedFrequency = evidence.dial
        snapshot.inputRate = snapshot.mode.radioRate
        snapshot.tunerOffset = snapshot.mode.tunerOffset
        let target = SignalObservation(snapshot: snapshot, rows: [], frequency: crop.centerHz, frozen: true,
            device: 0, generation: nil, capturedAt: evidence.start, receiverName: source.name, antenna: source.setup.antenna)
        var m = SignalMeasurements()
        m.rows = crop.rows
        m.width = crop.widthHz
        m.lower = crop.firstHz - crop.centerHz
        m.upper = m.lower + Double(m.rows.first?.count ?? 0) * crop.binHz
        m.lowEdge = -crop.widthHz / 2
        m.highEdge = crop.widthHz / 2
        m.waterfallBinHz = crop.binHz
        m.waterfallAges = crop.ages
        m.seconds = crop.ages.last ?? 0
        let waterfall = try TrainingWaterfall.prepare(crop.rows, measurements: m)
        guard SignalClassifier.supports(evidence.family, binHz: waterfall.effectiveBinHz) else {
            throw TrainingWaterfall.Issue.measurements
        }
        var entry = SignalDiscovery(target: target, measurements: m, filter: nil, suggestions: [])
        entry.setup = source.setup
        entry.title = "\(evidence.mode) · \(target.frequencyLabel)"
        if let run = source.monitor {
            entry.monitorRunID = run.id
            entry.monitorPlanID = run.planID
            entry.monitorPlanName = run.name
            entry.monitorReceiverID = run.receiverID
            entry.monitorBand = run.isBandDiscovery
            entry.monitorFrequency = evidence.dial
        }
        return TrainingSample(entry: entry, runID: source.monitor?.id, centerHz: evidence.dial,
            rate: UInt32(WSPRRecording.sampleRate), iqBytes: 0, iqFormat: nil, audioBytes: 0,
            waterfall: SignalWaterfallPrint(rows: crop.rows), spectrum: nil, decoderValidation: evidence,
            verdict: .accepted, label: evidence.family)
    }
}

@MainActor final class DecoderTraining: ObservableObject {
    @Published var enabled = false
    @Published private(set) var saved = 0
    @Published private(set) var issue: String?
    private var last = [String: Date]()
    private var busy = false

    func receive(_ recording: WSPRRecording, decoded: [FTDecode], mode: FTDigitalMode, dial: UInt32,
                 source: DecoderTrainingSource, store: TrainingStore) {
        guard !decoded.isEmpty, DecoderExample.modes.contains(mode) else { return }
        collect(key: "\(mode.rawValue)-\(dial)", date: recording.start, source: source, store: store) {
            DecoderExample.select(recording, decoded: decoded, mode: mode, dial: dial)
        }
    }

    func rttyCapture(dial: UInt32, baud: RTTYBaud, shift: Int, reversed: Bool,
                     source: DecoderTrainingSource, store: TrainingStore) -> WSPRCapture? {
        guard enabled else { return nil }
        return WSPRCapture(slotSeconds: 6, captureSeconds: 6, clockTolerance: 0.25) { [weak self] recording in
            Task { @MainActor in
                self?.collect(key: "RTTY-\(dial)", date: recording.start, source: source, store: store) {
                    DecoderExample.rtty(recording, dial: dial, baud: baud, shift: shift, reversed: reversed)
                }
            }
        }
    }

    private func collect(key: String, date: Date, source: DecoderTrainingSource, store: TrainingStore,
                         extract: @escaping @Sendable () -> DecoderExample?) {
        guard enabled, !busy, date.timeIntervalSince(last[key] ?? .distantPast) >= 60 else { return }
        busy = true
        Task {
            defer { busy = false }
            guard let example = await Task.detached(priority: .utility, operation: extract).value, enabled else { return }
            do {
                _ = try await store.saveDecoded(example, source: source, reserveGB: 2)
                last[key] = date
                saved += 1
                issue = nil
            } catch {
                issue = error.localizedDescription
                enabled = false
            }
        }
    }
}

struct DecoderTrainingControl: View {
    @ObservedObject var training: DecoderTraining
    let running: Bool

    var body: some View {
        HStack {
            Toggle("Save decoder-confirmed training samples", isOn: $training.enabled)
                .disabled(running)
                .help("Opt in before starting on this Mac. Saves a narrow waterfall and decoder evidence in Signal Discovery → Saved → Training samples. No message, audio or I/Q is saved with it.")
            if let issue = training.issue { Text(issue).foregroundStyle(.orange) }
            else if training.enabled || training.saved > 0 { Text("\(training.saved) saved · Waterfalls only").foregroundStyle(.secondary) }
        }.font(.callout)
    }
}
