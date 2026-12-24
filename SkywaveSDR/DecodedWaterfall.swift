import Accelerate
import Foundation

/// Measured, narrowband spectra of a decoded USB signal. Bin centers increase
/// in RF order, rows run newest first and ages are seconds before the last row.
struct DecodedWaterfall: Sendable {
    let rows: [[Float]]
    let ages: [Double]
    let firstHz: Double
    let binHz: Double
    let centerHz: Double
    let widthHz: Double

    private static let rate = WSPRRecording.sampleRate
    private static let rowCount = 64
    private static let columns = 48

    /// The caller must supply a decode from this recording at the original
    /// USB dial. Audio alone cannot verify the dial, source or antenna.
    static func extract(recording: WSPRRecording, decode: FTDecode) -> Self? {
        let window: Int, fft: Int, symbols: Int, tones: Int
        switch decode.mode {
        case .ft8: (window, fft, symbols, tones) = (1920, 4096, 79, 8)
        case .ft4: (window, fft, symbols, tones) = (576, 2048, 105, 4)
        case .jt9: (window, fft, symbols, tones) = (6912, 16384, 85, 9)
        case .wspr: (window, fft, symbols, tones) = (8192, 16384, 162, 4)
        default: return nil
        }
        let wspr = decode.mode == .wspr
        let period = decode.mode.defaultPeriod
        let count = wspr ? WSPRRecording.sampleCount : Int(period * Double(rate))
        let start = recording.start.timeIntervalSince1970
        guard recording.samples.count == count, start.isFinite,
              start.remainder(dividingBy: period) == 0, decode.time == recording.start,
              let dt = decode.timingOffset, dt.isFinite, abs(dt) <= (wspr ? 5 : 2),
              (-80...80).contains(decode.snr),
              !decode.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !decode.message.contains("?"),
              (wspr ? 1350...1650 : 100...3200).contains(decode.audioOffset) else { return nil }

        // jt9 reports the lowest tone, wsprd the center. DT is relative
        // to the mode's nominal start. Only use complete, recorded windows.
        let spacing = Double(rate) / Double(window)
        let low = Double(decode.audioOffset) - (wspr ? 1.5 * spacing : 0)
        let nominal = wspr || decode.mode == .jt9 ? 1.0 : 0.5
        let onset = Int(((dt + nominal) * Double(rate)).rounded())
        let active = max(0, onset)..<min(count, onset + symbols * window)
        return crop(samples: recording.samples, dial: decode.frequency, active: active,
                    window: window, fft: fft, low: low, spacing: spacing, tones: tones)
    }

    /// RTTY has no UTC slot. The decoder supplies a contiguous, bounded
    /// interval containing the validated text and the pair it demodulated.
    static func rtty(samples: [Int16], dial: UInt32, markHz: Double, spaceHz: Double) -> Self? {
        let shift = abs(markHz - spaceHz)
        guard (3 * rate...15 * rate).contains(samples.count),
              (100...3200).contains(markHz), (100...3200).contains(spaceHz),
              [85, 170, 200, 425, 850].contains(shift) else { return nil }
        return crop(samples: samples, dial: dial, active: samples.indices, window: 240, fft: 512,
                    low: min(markHz, spaceHz), spacing: shift, tones: 2)
    }

    private static func crop(samples: [Int16], dial: UInt32, active: Range<Int>, window: Int,
                             fft: Int, low: Double, spacing: Double, tones: Int) -> Self? {
        let binHz = Double(rate) / Double(fft)
        let span = spacing * Double(tones - 1)
        let center = low + span / 2
        let first = Int((center / binHz - Double(columns - 1) / 2).rounded())
        let bins = first..<(first + columns)
        let upper = Double(bins.upperBound - 1) * binHz
        let logSize = vDSP_Length(fft.trailingZeroBitCount)
        guard !Task.isCancelled, dial > 0, Double(first) * binHz >= 100, upper <= 3200,
              Double(dial) + upper <= Double(UInt32.max),
              let setup = vDSP_create_fftsetup(logSize, FFTRadix(kFFTRadix2)) else { return nil }
        defer { vDSP_destroy_fftsetup(setup) }

        // A Hann window about one symbol long keeps tone changes visible.
        // Zero padding only samples the spectrum more finely. It never fills
        // missing audio or generates a trace from the decoded message.
        let hann = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized,
                               count: window, isHalfWindow: false)
        let scale: Float = 2 / (32768 * vDSP.sum(hann))
        var rows = [[Float]](), ages = [Double]()
        var hits = [Int](repeating: 0, count: tones)
        for row in 0..<rowCount {
            guard !Task.isCancelled else { return nil }
            let age = row * (active.count - window) / (rowCount - 1)
            let start = active.upperBound - window - age
            var real = [Float](repeating: 0, count: fft)
            var imag = [Float](repeating: 0, count: fft)
            for i in 0..<window { real[i] = Float(samples[start + i]) * hann[i] }
            real.withUnsafeMutableBufferPointer { r in
                imag.withUnsafeMutableBufferPointer { i in
                    var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                    vDSP_fft_zip(setup, &split, 1, logSize, FFTDirection(FFT_FORWARD))
                }
            }
            let levels = bins.map { bin in
                let x = real[bin] * scale, y = imag[bin] * scale
                return 10 * log10f(max(1e-16, x * x + y * y))
            }
            rows.append(levels)
            ages.append(Double(age) / Double(rate))

            // A successful decode can be buried under another station. Count
            // only rows whose dominant peak stands above the local background
            // and falls on one of the decoder's tones.
            let peak = levels.indices.max { levels[$0] < levels[$1] }!
            let hz = Double(first + peak) * binHz
            let tone = Int(((hz - low) / spacing).rounded())
            guard hits.indices.contains(tone),
                  abs(hz - low - Double(tone) * spacing) <= min(0.55 * spacing, 30),
                  levels[peak] > -110, levels[peak] >= levels.sorted()[columns / 2] + 8 else { continue }
            if tones == 2 {
                // RTTY alternates mark and space. Two simultaneous, steady
                // carriers can both look strong but cannot verify this switch.
                let opposite = low + Double(1 - tone) * spacing
                let index = Int((opposite / binHz).rounded()) - first
                guard levels.indices.contains(index), levels[peak] >= levels[index] + 3 else { continue }
            }
            hits[tone] += 1
        }
        // Require repeated, distinct tones on both sides of center. Reject
        // silence, broadband noise, isolated transients and steady carriers.
        let edge = max(1, tones / 4)
        guard hits.reduce(0, +) >= rowCount / 3,
              hits.filter({ $0 >= 2 }).count >= min(3, tones),
              hits.prefix(edge).reduce(0, +) >= 3, hits.suffix(edge).reduce(0, +) >= 3 else { return nil }
        return Self(rows: rows, ages: ages, firstHz: Double(dial) + Double(first) * binHz,
                    binHz: binHz, centerHz: Double(dial) + center,
                    widthHz: span + Double(rate) / Double(window))
    }
}
