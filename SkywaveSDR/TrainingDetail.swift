import Accelerate
import Foundation

/// One narrow RF spectrum for inspection, separate from the training waterfall.
/// Levels are dBFS per bin in ascending RF order. A 2.048 MS/s capture yields
/// 7.8125 Hz spacing across at most 4 kHz, using 128 ms of contiguous I/Q.
struct TrainingDetail: Codable, Sendable {
    let levels: [Float]
    let binHz: Double
    let lowerHz: Double

    private static let logSize: vDSP_Length = 18
    private static let count = 1 << logSize
    static let byteCount = 2 * count

    /// Called by the training store after detaching the tap. Never zero-pad
    /// an interrupted capture or fold the opposite RF edge into the crop.
    static func spectrum(_ iq: Data, center: UInt32, rate: UInt32, observedHz: Double) -> Self? {
        let offset = observedHz - Double(center)
        let halfRate = Double(rate) / 2
        guard !Task.isCancelled, iq.count == byteCount, rate > 0, observedHz >= 0,
              offset >= -halfRate, offset < halfRate,
              let setup = vDSP_create_fftsetup(logSize, FFTRadix(kFFTRadix2)) else { return nil }
        defer { vDSP_destroy_fftsetup(setup) }

        let binHz = Double(rate) / Double(count)
        let target = Int((offset / binHz).rounded())
        let first = max(-count / 2, Int(ceil(-Double(center) / binHz)), target - 256)
        let last = min(count / 2 - 1, target + 256)
        guard first <= last else { return nil }

        let window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: count, isHalfWindow: false)
        var real = [Float](repeating: 0, count: count)
        var imag = [Float](repeating: 0, count: count)
        iq.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for i in 0..<count {
                real[i] = (Float(bytes[2 * i]) - 127.5) * window[i]
                imag[i] = (Float(bytes[2 * i + 1]) - 127.5) * window[i]
            }
        }
        guard !Task.isCancelled else { return nil }
        real.withUnsafeMutableBufferPointer { r in
            imag.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_fft_zip(setup, &split, 1, logSize, FFTDirection(FFT_FORWARD))
            }
        }
        let scale: Float = 1 / (127.5 * vDSP.sum(window))
        let levels: [Float] = (first...last).map { bin in
            let index = bin < 0 ? count + bin : bin
            let x = real[index] * scale
            let y = imag[index] * scale
            return 10 * log10f(max(1e-16, x * x + y * y))
        }
        return Self(levels: levels, binHz: binHz, lowerHz: Double(center) + Double(first) * binHz)
    }
}
