import Accelerate
import Foundation

/// One detector per tuned stream. The noise estimate only sees bins outside
/// the wanted signal, even if the station was already on when we tuned in.
struct ListeningSquelch {
    private var gate = CBSquelch()
    private var baseline: Float?
    private var lastMargin: Float?
    private var previousMode: ReceiverSquelchSettings.Mode = .off
    var open: Bool { gate.open }

    mutating func process(_ samples: [Float], bins: [Float], mode: ReceiverMode, bandwidth: Int,
                          settings: ReceiverSquelchSettings) -> [Float] {
        if previousMode != settings.mode {
            baseline = nil
            lastMargin = nil
            previousMode = settings.mode
        }
        guard settings.mode != .off, mode.supportsListeningFilters else {
            return gate.process(samples, margin: 0, threshold: 0)
        }

        let adaptive = settings.mode == .adaptive
        let threshold = Float(adaptive ? settings.margin : settings.threshold)
        if let level = Self.measure(bins, mode: mode, bandwidth: bandwidth) {
            if adaptive {
                // An upper noise percentile accounts for the peaks that occur
                // naturally in a wider passband. Follow a rising floor immediately
                // and settle after a drop over roughly 350 ms of received audio.
                let noise = level.noisePeak
                let previous = baseline ?? noise
                let seconds = Float(samples.count) / 96_000
                let floor = noise + max(0, previous - noise) * exp(-seconds / 0.35)
                baseline = floor
                lastMargin = level.signal - floor
            } else {
                lastMargin = level.signal - level.median
            }
        }
        // Small USB reads can split a spectrum frame. Stay closed until the
        // first complete measurement and hold the last reading between frames.
        return gate.process(samples, margin: lastMargin ?? 0, threshold: threshold)
    }

    private static func measure(_ bins: [Float], mode: ReceiverMode, bandwidth: Int)
        -> (signal: Float, median: Float, noisePeak: Float)? {
        guard bins.count == 8192, let range = mode.deskFilterRange, range.contains(bandwidth) else { return nil }
        let step = Int(mode.radioRate) / bins.count
        let center = bins.count / 2 - Int(mode.tunerOffset) / step
        let halfWidth = bandwidth / (2 * step)
        let signalBins: ClosedRange<Int>
        let reference: ClosedRange<Int>
        if let sideband = mode.sideband {
            let passband = sideband.passband(width: bandwidth)
            let low = Int(ceil(Double(passband.lowerBound) / Double(step)))
            let high = Int(floor(Double(passband.upperBound) / Double(step)))
            signalBins = low...high
            reference = 16...56
        } else if mode == .broadcastFM {
            // Sample the FM program, leaving the skirts for the noise estimate.
            let radius = halfWidth * 4 / 5
            signalBins = -radius...radius
            reference = (halfWidth * 9 / 10)...(halfWidth * 6 / 5)
        } else if mode.isAM && mode.tunerOffset != 0 {
            signalBins = -1...1
            let edge = max(20, halfWidth + 2)
            reference = edge...(edge + 32)
        } else {
            let radius = mode.isPersonalFM ? min(16, halfWidth) : halfWidth
            signalBins = -radius...radius
            reference = mode.isPersonalFM ? 100...160 : (halfWidth + 4)...(halfWidth + 48)
        }

        // Zero-IF receivers can produce a DC spur and two Hann-window neighbors.
        // For airband AM, use the modulation on either side of the carrier.
        let signal = signalBins.compactMap { offset -> Float? in
            if mode.tunerOffset == 0 && abs(offset) <= 1 { return nil }
            return bins[center + offset]
        }
        guard !signal.isEmpty else { return nil }
        let noise = reference.flatMap { [bins[center - $0], bins[center + $0]] }.sorted()
        let median = noise[noise.count / 2]
        let upper = noise[noise.count * 9 / 10]
        // A single narrow spur is insufficient evidence for a broadcast FM station.
        let peak = mode == .broadcastFM ? signal.sorted()[signal.count * 98 / 100] : signal.max()!
        let factor: Float = signal.count <= 3 ? 1 : signal.count <= 12 ? 1.25 : 1.5
        return (peak, median, median + factor * (upper - median))
    }
}

/// Reuse the 8192-bin, 250 Hz spectrum layout used by the channel meters.
/// Keep the FFT plan and scratch buffers off the per-block allocation path.
final class ListeningSpectrum {
    private static let size = 8192
    private let setup = vDSP_create_fftsetup(13, FFTRadix(kFFTRadix2))
    private var pending: [UInt8] = []
    private var real = [Float](repeating: 0, count: size)
    private var imaginary = [Float](repeating: 0, count: size)
    private static let window = (0..<size).map {
        Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(size - 1))) / 128
    }

    deinit { if let setup { vDSP_destroy_fftsetup(setup) } }

    func spectrum(_ bytes: [UInt8]) -> [Float] {
        let count = Self.size * 2
        if bytes.count >= count {
            pending.removeAll(keepingCapacity: true)
            return transform(bytes)
        }
        pending.append(contentsOf: bytes)
        guard pending.count >= count else { return [] }
        let result = transform(pending)
        pending.removeFirst(count)
        return result
    }

    private func transform(_ bytes: [UInt8]) -> [Float] {
        let n = Self.size
        guard let setup else { return ReceiverRadio.spectrum(bytes, fftSize: n, binCount: n) }
        let window = Self.window
        for i in 0..<n {
            real[i] = (Float(bytes[2 * i]) - 127.5) * window[i]
            imaginary[i] = (Float(bytes[2 * i + 1]) - 127.5) * window[i]
        }
        real.withUnsafeMutableBufferPointer { r in
            imaginary.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_fft_zip(setup, &split, 1, 13, FFTDirection(FFT_FORWARD))
            }
        }
        let scale = Float(n * n)
        return (0..<n).map { index in
            let i = (index + n / 2) % n
            let power = (real[i] * real[i] + imaginary[i] * imaginary[i]) / scale
            return 10 * log10(max(1e-12, power))
        }
    }
}
