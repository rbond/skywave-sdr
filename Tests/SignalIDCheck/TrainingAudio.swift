import Foundation
@testable import SkywaveSDR

@MainActor func checkTrainingAudio() async throws {
    let collector = TrainingCollector()
    precondition(!collector.enabled && !collector.audio && !collector.candidateAudio && !collector.iq)
    collector.candidateAudio = true
    precondition(!collector.audio && !collector.iq && !collector.fineDetail)

    let root = FileManager.default.temporaryDirectory.appendingPathComponent("TrainingAudio-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = TrainingStore(root: root)
    let start = Date()
    func detection(_ mode: ReceiverMode, offset: Int, rate: UInt32 = 2_048_000) -> WaterfallSignal {
        let dial: UInt32 = switch mode {
        case .weather: 162_500_000
        case .broadcastFM: 99_500_000
        case .amateurUSB: 14_100_000
        case .amateurLSB: 7_050_000
        default: 9_580_000
        }
        let snapshot = RadioSnapshot(inputRate: rate, tunedFrequency: dial, mode: mode, tunerOffset: mode.tunerOffset)
        let peak = 4096 + offset / 250
        return WaterfallSignal(source: snapshot, binCount: 8192, first: start, last: start.addingTimeInterval(6),
            startRow: 1, endRow: 14, bins: (peak - 6)..<(peak + 6), peak: peak, level: -30, margin: 20, confirmed: true)
    }
    precondition(TrainingAudio(detection(.shortwaveAM, offset: -128_000)) == nil, "On-dial audio needs its own opt-in")
    precondition(TrainingAudio(detection(.shortwaveAM, offset: 1_022_000)) == nil, "Do not wrap a clipped channel")
    precondition(TrainingAudio(detection(.shortwaveAM, offset: 64_000, rate: 1_024_000)) == nil)
    for mode in [ReceiverMode.hdRadio, .adsb, .ais] {
        precondition(TrainingAudio(detection(mode, offset: 64_000)) == nil)
    }
    for mode in [ReceiverMode.amateurUSB, .amateurLSB] {
        let signal = detection(mode, offset: 64_000)
        let preview = TrainingAudio(signal)!
        let audioHz = Int(signal.observedHz) - Int(preview.frequency)
        precondition(mode.sideband!.passband(width: 2700).contains(audioHz))
    }
    precondition(TrainingAudio(detection(.broadcastFM, offset: 800_000)) != nil)
    precondition(TrainingAudio(detection(.broadcastFM, offset: 980_000)) == nil)

    func save(_ signal: WaterfallSignal, tap: TrainingTap, mismatch: Bool = false) async throws -> TrainingSample {
        let target = SignalObservation(snapshot: signal.source, rows: [], frequency: signal.observedHz,
            frozen: true, device: 0, generation: nil)
        var line = [Float](repeating: -85, count: 32)
        line[16] = -32
        var m = SignalMeasurements()
        m.lower = -4_000
        m.upper = 4_000
        m.rows = Array(repeating: line, count: 16)
        let entry = SignalDiscovery(target: target, measurements: m, filter: nil, suggestions: [])
        let center = signal.source.tunedFrequency + signal.source.tunerOffset
        try await store.save(entry, media: SignalDiscoveryMedia(target: target, measurements: m, clip: nil),
            tap: tap, run: nil, center: mismatch ? center + 1 : center, rate: signal.source.inputRate, reserveGB: 0)
        return try await store.list().samples.first { $0.id == entry.id }!
    }

    // Two simultaneous channels at opposite offsets. The intended tone is
    // 1 kHz, the stronger mirror is 1.5 kHz. Desk audio is unrelated DC.
    for (mode, offset) in [(ReceiverMode.shortwaveAM, 216_250), (.weather, -63_250)] {
        let signal = detection(mode, offset: offset)
        let plan = TrainingAudio(signal)!
        precondition(Double(plan.frequency) == signal.observedHz)
        var block = [UInt8]()
        for n in 0..<32_768 {
            let t = Double(n) * 2 * Double.pi / 2_048_000
            let phase = Double(offset) * t
            let a = sin(1000 * t)
            let b = sin(1500 * t)
            let wanted = mode.isAM ? 28 * (1 + 0.45 * a) : 28
            let mirror = mode.isAM ? 49 * (1 + 0.45 * b) : 49
            let x = mode.isAM ? phase : phase + 2 * a
            let y = mode.isAM ? -phase : -phase + 2 * b
            block.append(UInt8((127.5 + wanted * cos(x) + mirror * cos(y)).rounded()))
            block.append(UInt8((127.5 + wanted * sin(x) + mirror * sin(y)).rounded()))
        }
        let tap = TrainingTap(audioRate: 0, includeIQ: false, fineDetail: true, preview: plan)
        for _ in 0..<(mode.isAM ? 200 : 40) { tap.append(block, [0.4, 0.4]) }
        let item = try await save(signal, tap: tap)
        let files = try FileManager.default.contentsOfDirectory(atPath: store.folder(item.id).path)
        precondition(files.sorted() == ["Audio.wav", "Sample.json", "Waterfall.json"])
        precondition(item.iqBytes == 0 && item.detail != nil && item.previewFrequency == plan.frequency)
        precondition(item.verdict == .pending && item.label.isEmpty && item.audioDescription.contains(mode.rawValue))
        let wav = try await store.media(item.id).audio!
        precondition(wav.count == 44 + (mode.isAM ? 144_000 : 30_720) * 4)
        func amplitude(_ frequency: Double) -> Double {
            wav.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                var i = 0.0, q = 0.0
                for n in 0..<12_000 {
                    let value = Double(bytes.loadUnaligned(fromByteOffset: 44 + (n + 14_400) * 4, as: Int16.self))
                    let phase = 2 * Double.pi * frequency * Double(n) / 48_000
                    i += value * cos(phase)
                    q += value * sin(phase)
                }
                return hypot(i, q) / 12_000 / 16_384
            }
        }
        let wanted = amplitude(1000)
        precondition(wanted > 0.1 && wanted > 20 * amplitude(1500), "Wrong off-dial channel or audio")

        if mode.isAM {
            let combined = TrainingTap(audioRate: 0, includeIQ: true, fineDetail: true, preview: plan)
            for _ in 0..<40 { combined.append(block, []) }
            combined.cancelDetail()
            let both = try await save(signal, tap: combined)
            precondition(both.audioBytes > 44 && both.iqBytes == TrainingTap.iqLimit && both.detail == nil)
            let raw = try Data(contentsOf: store.folder(both.id).appendingPathComponent("Capture.cu8"))
            precondition(raw.count == TrainingTap.iqLimit && raw.starts(with: block))
        }
        for test in ["cancelled", "short", "mismatch"] {
            let other = TrainingTap(audioRate: 48_000, includeIQ: false, preview: plan)
            for _ in 0..<(test == "short" ? 1 : 40) { other.append(block, [0.4, 0.4]) }
            if test == "cancelled" { other.cancel() }
            let skipped = try await save(signal, tap: other, mismatch: test == "mismatch")
            precondition(skipped.audioBytes == 0 && skipped.iqBytes == 0 && skipped.previewFrequency == nil)
        }
    }
    let dial = TrainingTap(audioRate: 48_000, includeIQ: true)
    dial.append([128, 127], [0.5, 0.5])
    dial.cancel()
    dial.append([129, 126], [0.5, 0.5])
    let revoked = try await save(detection(.shortwaveAM, offset: -128_000), tap: dial)
    precondition(revoked.audioBytes == 0 && revoked.iqBytes == 0)
    let assessed = try await store.assess()
    precondition(assessed.items.filter(\.audio).count == 3 && !assessed.items.contains(where: \.eligible))
    print("PASS: in-span AM and NFM audio, signed offsets, limits, opt-ins, cancellation and unreviewed labels")
}
