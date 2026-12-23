import Accelerate
import Foundation

struct SignalMeasurements: Codable, Sendable {
    var width, peakOffset, margin, toneSpacing, period, burst: Double?
    var lowEdge, highEdge, centerOffset: Double?
    var waterfallBinHz: Double?
    // Seconds before the newest saved row, in the same order as the media.
    // The measured signal duration can exclude pre-roll or exceed the crop.
    var waterfallAges: [Double]?
    var clipped = false
    var seconds = 0.0
    var rows: [[Float]] = []
    var lower = 0.0, upper = 0.0
    var dropped = 0

    var focusedRange: ClosedRange<Double>? {
        guard let lowEdge, let highEdge, let width, !rows.isEmpty,
              width > 0, width < (upper - lower) * 0.25 else { return nil }
        let padding = max(width, (upper - lower) / 40)
        return max(lower, lowEdge - padding)...min(upper, highEdge + padding)
    }
}

/// Single consumer, off the USB thread. Frequency offsets are always relative to the
/// inspected frequency, including when the inspected trace is away from the dial.
final class SignalAnalyzer {
    private let setup: FFTSetup
    private let logSize: vDSP_Length
    private let n: Int
    private let rate, step, residual: Double
    private let audioOnly: Bool
    var frameSize: Int { n }
    private let center: Int
    private let range: ClosedRange<Int>
    private var window, real, imaginary, powers: [Float]
    private var input: [UInt8] = []
    private var average: [Float]
    private var tones: [Int] = []
    private var starts: [Double] = []
    private var lastActive: Double?
    private var contiguousRows = 0
    private(set) var result = SignalMeasurements()

    init?(rate: Double, targetOffset: Double, span: ClosedRange<Double>, audioOnly: Bool = false) {
        guard rate.isFinite, rate > 0, targetOffset.isFinite, abs(targetOffset) <= rate / 2 else { return nil }
        self.audioOnly = audioOnly
        logSize = audioOnly ? vDSP_Length(max(10, min(15, round(log2(rate / 7)))))
            : (span.upperBound - span.lowerBound < 10_000 ? 18 : 16)
        n = 1 << logSize
        self.rate = rate
        step = rate / Double(n)
        center = Int((targetOffset / step).rounded())
        residual = Double(center) * step - targetOffset
        let low = max(-n / 2 - center, Int((span.lowerBound / step).rounded()))
        let high = min(n / 2 - 1 - center, Int((span.upperBound / step).rounded()))
        guard high - low >= 20, let fft = vDSP_create_fftsetup(logSize, FFTRadix(kFFTRadix2)) else { return nil }
        setup = fft
        range = low...high
        window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: n, isHalfWindow: false)
        real = [Float](repeating: 0, count: n)
        imaginary = real
        powers = real
        average = [Float](repeating: 0, count: range.count)
        input.reserveCapacity(n * 2)
        result.lower = Double(low) * step + residual
        result.upper = Double(high) * step + residual
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    func consume(_ bytes: [UInt8], gap: Bool = false) {
        if gap {
            input.removeAll(keepingCapacity: true)
            contiguousRows = 0
            starts.removeAll()
            lastActive = nil
            result.period = nil
            result.burst = nil
            result.dropped += 1
        }
        var start = 0
        while start < bytes.count {
            let end = min(start + n * 2 - input.count, bytes.count)
            input.append(contentsOf: bytes[start..<end])
            start = end
            if input.count == n * 2 {
                process()
                input.removeAll(keepingCapacity: true)
            }
        }
    }

    private func process() {
        let count = vDSP_Length(n)
        input.withUnsafeBufferPointer { p in
            vDSP_vfltu8(p.baseAddress!, 2, &real, 1, count)
            vDSP_vfltu8(p.baseAddress! + 1, 2, &imaginary, 1, count)
        }
        transform()
    }

    func consumeAudio(_ mono: [Float]) {
        guard audioOnly, mono.count == n else { return }
        real = mono
        vDSP_vclr(&imaginary, 1, vDSP_Length(n))
        transform()
    }

    private func transform() {
        let count = vDSP_Length(n)
        // Remove tuner DC before windowing. A constant I/Q bias would otherwise
        // appear as a very strong narrow signal exactly at capture center.
        func prepare(_ samples: UnsafeMutableBufferPointer<Float>) {
            let ptr = samples.baseAddress!
            var mean: Float = 0
            vDSP_meanv(ptr, 1, &mean, count)
            mean = -mean
            vDSP_vsadd(ptr, 1, &mean, ptr, 1, count)
            vDSP_vmul(ptr, 1, window, 1, ptr, 1, count)
        }
        real.withUnsafeMutableBufferPointer { prepare($0) }
        imaginary.withUnsafeMutableBufferPointer { prepare($0) }
        real.withUnsafeMutableBufferPointer { r in
            imaginary.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_fft_zip(setup, &split, 1, logSize, FFTDirection(FFT_FORWARD))
                vDSP_zvmags(&split, 1, &powers, 1, count)
            }
        }
        // Sample adjacent spectrum for a noise estimate even when the channel is full.
        let noiseBins = (0..<512).map { k in
            powers[audioOnly ? range.lowerBound + k * range.count / 512 : k * n / 512]
        }.sorted()
        let floor = max(audioOnly ? Float(n * n) * 1e-10 : 1, noiseBins[256])
        let frame = range.map { powers[(center + $0 + n) % n] / floor }
        let level = 10 * log10(Double(max(1, frame.max() ?? 0)))
        let time = result.seconds
        result.seconds += 1 / step
        let active = level >= 14
        if active {
            if lastActive == nil {
                starts.append(time)
                starts = Array(starts.suffix(4))
                if starts.count >= 3 {
                    let intervals = zip(starts.dropFirst(), starts).map { $0 - $1 }
                    let mean = intervals.reduce(0,+) / Double(intervals.count)
                    result.period = intervals.allSatisfy { abs($0 - mean) < max(0.25, mean * 0.05) } ? mean : nil
                }
            }
            lastActive = time
            for k in frame.indices {
                let energy = max(0, frame[k] - 8)
                // Integrate the whole recording. Live RF follows recent activity.
                average[k] = audioOnly ? average[k] + energy : average[k] * 0.90 + energy * 0.10
            }
            measureWidth(frame)
        } else if let lastActive, time - lastActive > 0.20, let start = starts.last {
            result.burst = lastActive + 1 / step - start
            self.lastActive = nil
        }
        let strideSize = max(1, (frame.count + 511) / 512)
        let row = stride(from: 0, to: frame.count, by: strideSize).map { i -> Float in
            let value = frame[i..<min(i + strideSize, frame.count)].max() ?? 0
            return 10 * log10f(max(1, value)) - 85
        }
        result.rows.insert(row, at: 0)
        if result.rows.count > 100 { result.rows.removeLast() }
        // Each FFT consumes one contiguous block. A dropped block has unknown
        // length, so wait for it to leave the retained history before timing it.
        contiguousRows = min(result.rows.count, contiguousRows + 1)
        if contiguousRows < result.rows.count {
            result.waterfallAges = nil
        } else if result.waterfallAges?.count != result.rows.count {
            result.waterfallAges = result.rows.indices.map { Double($0) / step }
        }
    }

    private func measureWidth(_ frame: [Float]) {
        // Separate disjoint groups before integrating the 99% energy interval.
        // Keep paired tones and sidebands together, favoring the selected trace.
        guard let strongest = average.max(), strongest > 0 else { return }
        var band = 0...(average.count - 1)
        let span = result.upper - result.lower
        if !audioOnly && span < 100_000 {
            let threshold = max(1.5, strongest * 0.00001)
            let gap = Int((span > 5_000 ? 2_000 : 350) / step)
            let focus = max(0, min(average.count - 1, -range.lowerBound))
            let bins = average.indices.filter { average[$0] >= threshold }
            if let nearest = bins.min(by: { abs($0 - focus) < abs($1 - focus) }) {
                var left = nearest, right = nearest
                for i in bins.reversed() where i < nearest {
                    if left - i > gap { break }
                    left = i
                }
                for i in bins where i > nearest {
                    if i - right > gap { break }
                    right = i
                }
                band = max(0, left - 2)...min(average.count - 1, right + 2)
            }
        }
        // Peak, tone spacing and edges must describe the same signal.
        if let peak = band.max(by: { frame[$0] < frame[$1] }), frame[peak] >= 25 {
            let margin = 10 * log10(Double(frame[peak]))
            if !audioOnly || margin > (result.margin ?? 0) {
                result.margin = margin
                result.peakOffset = result.lower + Double(peak) * step
            }
            tones.append(peak)
            if tones.count > 80 { tones.removeFirst() }
        }
        let total = average[band].reduce(0,+)
        guard total > 0 else { return }
        var lo = band.lowerBound, hi = band.upperBound
        var tail = total * 0.005
        while lo < hi, average[lo] < tail { tail -= average[lo]; lo += 1 }
        tail = total * 0.005
        while hi > lo, average[hi] < tail { tail -= average[hi]; hi -= 1 }
        // A clipped signal cannot provide a reliable occupied width.
        result.clipped = lo == 0 || hi == average.count - 1
        result.lowEdge = result.clipped ? nil : result.lower + (Double(lo) - 0.5) * step
        result.highEdge = result.clipped ? nil : result.lower + (Double(hi) + 0.5) * step
        result.width = result.clipped ? nil : Double(hi - lo + 1) * step
        result.centerOffset = nil
        if !audioOnly, !result.clipped, result.seconds >= 0.20,
           let peak = (lo...hi).max(by: { average[$0] < average[$1] }) {
            // A dominant carrier is a better center than asymmetric audio sidebands.
            let middle = Double(lo + hi) / 2
            let index = average[peak] > total * 0.30 ? Double(peak) : middle
            result.centerOffset = result.lower + index * step
        }
        let histogram = Dictionary(grouping: tones.filter(band.contains), by: { $0 }).mapValues(\.count)
        let peaks = histogram.keys.filter { histogram[$0]! >= 3 }.sorted {
            histogram[$0] == histogram[$1] ? $0 < $1 : histogram[$0]! > histogram[$1]!
        }
        result.toneSpacing = nil
        if let first = peaks.first, let next = peaks.first(where: { abs(first - $0) >= 3 }) {
            result.toneSpacing = Double(abs(next - first)) * step
        }
    }
}

/// Limits pending USB callbacks. A dropped block resets continuity instead of blocking reception.
final class SignalAnalysisStream: @unchecked Sendable {
    private let queue = DispatchQueue(label: "skywave.signal-id", qos: .utility)
    private let slots = DispatchSemaphore(value: 4)
    private let analyzer: SignalAnalyzer
    private var gap = false // single radio producer
    private var audio: [Float] = []
    private let publish: @Sendable (SignalMeasurements) -> Void
    private var lastSent = 0.0

    init(analyzer: SignalAnalyzer, publish: @escaping @Sendable (SignalMeasurements) -> Void) {
        self.analyzer = analyzer
        self.publish = publish
    }

    func receive(_ iq: [UInt8], _ stereo: [Float]) {
        guard slots.wait(timeout: .now()) == .success else { gap = true; return }
        let reset = gap
        gap = false
        queue.async { [self] in
            defer { slots.signal() }
            if reset { audio.removeAll(keepingCapacity: true) }
            if audio.count < 48_000 * 2 * 10 {
                audio.append(contentsOf: stereo.prefix(48_000 * 2 * 10 - audio.count))
            }
            analyzer.consume(iq, gap: reset)
            if analyzer.result.seconds - lastSent >= 0.24 {
                lastSent = analyzer.result.seconds
                publish(analyzer.result)
            }
        }
    }

    func finish() async -> (SignalMeasurements, [Float]) {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: (self.analyzer.result, self.audio)) }
        }
    }
}
