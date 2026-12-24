import Foundation
@testable import SkywaveSDR

enum DecodedWaterfallChecks {
    private static let rate = WSPRRecording.sampleRate
    private static let start = Date(timeIntervalSince1970: 1_680_000_000)
    private static let dial: UInt32 = 14_074_000

    static func run() throws {
        try checkSlot(.ft8, tones: 8, symbol: 1920, symbols: 79, fft: 4096)
        try checkSlot(.ft4, tones: 4, symbol: 576, symbols: 105, fft: 2048)
        try checkSlot(.jt9, tones: 9, symbol: 6912, symbols: 85, fft: 16384)
        try checkSlot(.wspr, tones: 4, symbol: 8192, symbols: 162, fft: 16384)
        checkRejectedSlots()
        try checkRTTY()
        checkDecodedRTTY()
    }

    private static func decode(_ mode: FTDigitalMode = .ft8, time: Date = start,
                               dial: UInt32 = dial, offset: Int = 1500,
                               dt: Double? = 0, message: String = "CQ K1ABC FN42") -> FTDecode {
        FTDecode(time: time, mode: mode, frequency: dial, snr: -10, audioOffset: offset,
                 timingOffset: dt, message: message, details: .init())
    }

    /// A deterministic, continuous-phase test signal. Each RF symbol occupies
    /// its own measured frequency. The first and last are on opposite edges.
    private static func samples(count: Int, onset: Int = 0, symbol: Int, symbols: Int,
                                low: Double, spacing: Double, tones: Int) -> [Int16] {
        var data = [Int16](repeating: 0, count: count)
        var phase = 0.0
        for i in 0..<symbols {
            let tone = i == symbols - 1 ? tones - 1 : i % tones
            let step = 2 * Double.pi * (low + Double(tone) * spacing) / Double(rate)
            let begin = onset + i * symbol
            for j in begin..<min(count, begin + symbol) {
                data[j] = Int16(8192 * sin(phase))
                phase += step
            }
        }
        return data
    }

    private static func checkSlot(_ mode: FTDigitalMode, tones: Int, symbol: Int,
                                  symbols: Int, fft: Int) throws {
        let wspr = mode == .wspr
        let dt = 0.2
        let count = wspr ? WSPRRecording.sampleCount : Int(mode.defaultPeriod * Double(rate))
        let onset = Int(((wspr || mode == .jt9 ? 1.0 : 0.5) + dt) * Double(rate))
        let spacing = Double(rate) / Double(symbol)
        let low = wspr ? 1500 - 1.5 * spacing : 1500
        let high = low + Double(tones - 1) * spacing
        let input = samples(count: count, onset: onset, symbol: symbol, symbols: symbols,
                            low: low, spacing: spacing, tones: tones)
        let recording = WSPRRecording(start: start, samples: input)
        let spot = WSPRSpot(time: start, callsign: "K1ABC", locator: "FN42", frequency: 14.0755,
                            snr: -12, power: 30, source: .live, timingOffset: dt)
        let result = wspr ? FTDecode.fromWSPR(spot, dial: dial) : decode(mode, dt: dt)
        guard let example = DecoderExample.select(recording, decoded: [result], mode: mode, dial: dial) else {
            preconditionFailure("No crop for \(mode)")
        }
        let crop = example.crop
        precondition(example.evidence.family == (mode == .jt9 ? "MFSK" : mode.rawValue))
        precondition(example.evidence.start == start && example.evidence.dial == dial)
        precondition(DecoderExample.select(recording, decoded: [result], mode: mode, dial: dial + 1) == nil)
        let neighbor = decode(mode, offset: result.audioOffset + 5, dt: dt)
        precondition(DecoderExample.select(recording, decoded: [result, neighbor], mode: mode, dial: dial) == nil)
        precondition(crop.rows.count == 64 && crop.rows.allSatisfy { $0.count == 48 })
        precondition(crop.binHz == Double(rate) / Double(fft))
        precondition(abs(crop.centerHz - Double(dial) - (low + high) / 2) < 0.0001)
        precondition(abs(crop.widthHz - spacing * Double(tones)) < 0.0001)
        precondition(crop.ages.count == 64 && crop.ages.first == 0)
        precondition(zip(crop.ages, crop.ages.dropFirst()).allSatisfy { $0 < $1 })
        precondition(crop.ages.last == Double((symbols - 1) * symbol) / Double(rate))
        for (row, expected) in [(crop.rows.first!, high), (crop.rows.last!, low)] {
            let peak = row.indices.max { row[$0] < row[$1] }!
            let hz = crop.firstHz + Double(peak) * crop.binHz
            precondition(abs(hz - Double(dial) - expected) <= crop.binHz * 0.51)
            precondition((-13 ... -12).contains(row[peak]))
        }
        _ = try TrainingWaterfall.prepare(crop.rows, binHz: crop.binHz)
        let partial = WSPRRecording(start: start, samples: Array(input.dropLast()))
        precondition(DecodedWaterfall.extract(recording: partial, decode: result) == nil)
        let shifted = decode(mode, offset: wspr ? 1550 : 1800, dt: dt)
        precondition(DecodedWaterfall.extract(recording: recording, decode: shifted) == nil)
    }

    private static func noise(_ count: Int) -> [Int16] {
        var state: UInt32 = 7
        return (0..<count).map { _ in
            state = 1664525 &* state &+ 1013904223
            return Int16(truncatingIfNeeded: state >> 16)
        }
    }

    private static func checkRejectedSlots() {
        let count = 15 * rate
        let useful = samples(count: count, onset: rate / 2, symbol: 1920, symbols: 79,
                             low: 1500, spacing: 6.25, tones: 8)
        let slot = WSPRRecording(start: start, samples: useful)
        precondition(DecodedWaterfall.extract(recording: slot, decode: decode()) != nil)
        for result in [decode(.jt4), decode(.ft4), decode(.wspr), decode(time: start.addingTimeInterval(15)),
                       decode(offset: -1), decode(offset: .max), decode(offset: 3200),
                       decode(dial: 0), decode(dial: .max), decode(dt: nil), decode(dt: .nan),
                       decode(dt: .infinity), decode(dt: 60), decode(message: "  "), decode(message: "CQ?")] {
            precondition(DecodedWaterfall.extract(recording: slot, decode: result) == nil)
        }
        let late = WSPRRecording(start: start.addingTimeInterval(1), samples: useful)
        precondition(DecodedWaterfall.extract(recording: late, decode: decode(time: late.start)) == nil)
        let carrier = samples(count: count, symbol: count, symbols: 1, low: 1500, spacing: 0, tones: 1)
        for input in [[], [Int16](repeating: 0, count: count), carrier, noise(count)] {
            let recording = WSPRRecording(start: start, samples: input)
            precondition(DecodedWaterfall.extract(recording: recording, decode: decode()) == nil)
        }
    }

    private static func checkRTTY() throws {
        let count = 6 * rate
        for shift in [85.0, 170, 200, 425, 850] {
            let input = samples(count: count, symbol: 264, symbols: 273, low: 2125 - shift,
                                spacing: shift, tones: 2)
            guard let crop = DecodedWaterfall.rtty(samples: input, dial: dial,
                                                  markHz: 2125, spaceHz: 2125 - shift) else {
                preconditionFailure("No RTTY crop for \(shift) Hz shift")
            }
            precondition(crop.centerHz == Double(dial) + 2125 - shift / 2)
            precondition(crop.widthHz == shift + 50 && crop.binHz == 23.4375)
            _ = try TrainingWaterfall.prepare(crop.rows, binHz: crop.binHz)
        }
        let carrier = samples(count: count, symbol: count, symbols: 1, low: 2125, spacing: 0, tones: 1)
        let other = samples(count: count, symbol: count, symbols: 1, low: 1955, spacing: 0, tones: 1)
        let simultaneous = zip(carrier, other).map(+)
        for input in [[], noise(count), [Int16](repeating: 0, count: count), carrier, simultaneous] {
            precondition(DecodedWaterfall.rtty(samples: input, dial: dial, markHz: 2125, spaceHz: 1955) == nil)
        }
        precondition(DecodedWaterfall.rtty(samples: carrier, dial: dial, markHz: .nan, spaceHz: 1955) == nil)
    }

    /// Numeric ITA2 frames, 45.45 baud, one start and 1.5 stop bits. Half a
    /// bit is 132 samples at 12 kHz. Unused time is mark idle.
    private static func teletype(_ words: [Int], corruptStops: Bool = false) -> WSPRRecording {
        var bits = [Bool](repeating: true, count: 8)
        for (index, word) in words.enumerated() {
            bits += [false, false]
            for bit in 0..<5 {
                let value = word & (1 << bit) != 0
                bits += [value, value]
            }
            let stop = !corruptStops || !index.isMultiple(of: 4)
            bits += [stop, stop, true]
        }
        var phase = 0.0
        let input = (0..<6 * rate).map { i -> Int16 in
            let half = i / 132
            let mark = half >= bits.count || bits[half]
            phase += 2 * .pi * (mark ? 2125 : 1955) / Double(rate)
            return Int16(8192 * sin(phase))
        }
        return WSPRRecording(start: start, samples: input)
    }

    private static func checkDecodedRTTY() {
        let codes = [14, 23, 4, 14, 23, 4, 16, 1, 5, 16, 4, 9, 1, 4, 15, 30, 3, 29,
                     4, 15, 30, 3, 29, 4, 22, 5, 1, 4, 15, 4, 14, 23]
        let input = teletype(codes)
        let decoder = RTTYDecoder(baud: .baud45, shift: 170, reversed: false)
        decoder.ingestMono12k(input.samples)
        precondition(decoder.drain() == "CQ CQ TEST DE KVAX KVAX PSE K CQ")
        precondition(decoder.validFrames == 32 && decoder.attemptedFrames == 32)
        func validate(_ recording: WSPRRecording) -> DecoderExample? {
            DecoderExample.rtty(recording, dial: dial, baud: .baud45, shift: 170, reversed: false)
        }
        guard let example = validate(input) else { preconditionFailure("Missing RTTY validation") }
        precondition(example.evidence.family == "FSK" && example.evidence.mode == "RTTY")
        precondition(example.evidence.characters == 32 && example.evidence.shift == 170)
        precondition(example.evidence.audioHz == 2125 && example.evidence.baud == "45.45")
        precondition(example.crop.centerHz == Double(dial) + 2040)
        let damaged = teletype(codes, corruptStops: true)
        precondition(validate(damaged) == nil)
        precondition(validate(teletype(Array(codes.prefix(12)))) == nil)
        precondition(validate(teletype([Int](repeating: 1, count: 32))) == nil)
        precondition(validate(WSPRRecording(start: start, samples: noise(6 * rate))) == nil)
    }
}
