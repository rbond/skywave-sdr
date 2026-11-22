import Accelerate
import Foundation

/// Tags recordings before they reach the main actor, rejecting in-flight results from an old stream.
final class FTStreamContinuity: @unchecked Sendable {
    private let lock = NSLock()
    private var generation = UUID()
    var current: UUID { lock.withLock { generation } }
    func reset() { lock.withLock { generation = UUID() } }
    func contains(_ token: UUID) -> Bool { lock.withLock { generation == token } }
}

struct FTAudioSpectrumFrame: Sendable {
    let end: Date
    let levels: [Float]
    let waterfall: [UInt8]

    static let maximumFrequency = 3_200
    static let frequencyStep = 10
    static let rowDuration = 0.2
    static let historyDepth = 300
    static let width = maximumFrequency / frequencyStep + 1
}

/// One receiver callback produces frames. The UI drains the bounded queue independently.
final class FTAudioSpectrum: @unchecked Sendable {
    private static let sampleRate = 12_000
    private static let samplesPerRow = 2_400
    private static let fftSize = 2_048
    private static let fftLog2: vDSP_Length = 11

    private let setup: FFTSetup
    private let window: [Float]
    private let normalization: Float
    private var samples: [Float] = []
    private var nextSample = 0
    private var previousEnd: Date?
    private let lock = NSLock()
    private var pending: [FTAudioSpectrumFrame] = []
    private var latestFrame: FTAudioSpectrumFrame?
    var latest: FTAudioSpectrumFrame? { lock.withLock { latestFrame } }

    init?() {
        guard let setup = vDSP_create_fftsetup(Self.fftLog2, FFTRadix(kFFTRadix2)) else { return nil }
        self.setup = setup
        let window = (0..<Self.fftSize).map {
            Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(Self.fftSize - 1)))
        }
        self.window = window
        let coherentGain = window.reduce(0, +)
        normalization = 4 / (coherentGain * coherentGain)
        samples.reserveCapacity(Self.samplesPerRow)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// Call after the acquisition queue has drained; append has a single producer.
    func reset() {
        samples.removeAll(keepingCapacity: true)
        nextSample = 0; previousEnd = nil
        lock.withLock { pending.removeAll(keepingCapacity: true); latestFrame = nil }
    }

    func append(_ stereo: [Float], endingAt end: Date) {
        let sampleCount = stereo.count & ~1
        guard sampleCount > 0 else { return }
        var index = nextSample
        // The receiver's USB audio filter allows the same 4:1 downsample as WSPRCapture.
        while index < sampleCount {
            let sample = stereo[index]
            samples.append(sample.isFinite ? sample : 0)
            if samples.count == Self.samplesPerRow {
                let remainingFrames = (sampleCount - index) / 2 - 1
                let estimatedEnd = end.addingTimeInterval(-Double(remainingFrames) / Double(4 * Self.sampleRate))
                let expectedEnd = previousEnd?.addingTimeInterval(FTAudioSpectrumFrame.rowDuration)
                let frameEnd = expectedEnd.flatMap {
                    abs($0.timeIntervalSince(estimatedEnd)) < 0.25 ? $0 : nil
                } ?? estimatedEnd
                previousEnd = frameEnd
                let levels = spectrum()
                let ordered = levels[30...300].sorted()
                let floor = ordered[ordered.count / 2]
                let colors = levels.map { level in
                    UInt8((min(1, max(0, (level - floor - 2) / 38)) * 255).rounded())
                }
                let frame = FTAudioSpectrumFrame(end: frameEnd, levels: levels, waterfall: colors)
                lock.withLock {
                    latestFrame = frame
                    pending.append(frame)
                    if pending.count > FTAudioSpectrumFrame.historyDepth { pending.removeFirst() }
                }
                samples.removeAll(keepingCapacity: true)
            }
            index += 8
        }
        nextSample = index - sampleCount
    }

    func drain() -> [FTAudioSpectrumFrame] {
        lock.withLock {
            let frames = pending
            pending.removeAll(keepingCapacity: true)
            return frames
        }
    }

    private func spectrum() -> [Float] {
        var real = zip(samples.suffix(Self.fftSize), window).map { $0 * $1 }
        var imaginary = [Float](repeating: 0, count: Self.fftSize)
        real.withUnsafeMutableBufferPointer { realBuffer in
            imaginary.withUnsafeMutableBufferPointer { imaginaryBuffer in
                var split = DSPSplitComplex(realp: realBuffer.baseAddress!, imagp: imaginaryBuffer.baseAddress!)
                vDSP_fft_zip(setup, &split, 1, Self.fftLog2, FFTDirection(FFT_FORWARD))
            }
        }
        func power(at index: Int) -> Float {
            let power = real[index] * real[index] + imaginary[index] * imaginary[index]
            return index == 0 ? power / 4 : power
        }
        return (0..<FTAudioSpectrumFrame.width).map { bin in
            let frequency = bin * FTAudioSpectrumFrame.frequencyStep
            let position = Float(frequency * Self.fftSize) / Float(Self.sampleRate)
            let index = Int(position)
            let fraction = position - Float(index)
            let interpolated = power(at: index) * (1 - fraction) + power(at: index + 1) * fraction
            return 10 * log10f(max(1e-12, interpolated * normalization))
        }
    }
}
