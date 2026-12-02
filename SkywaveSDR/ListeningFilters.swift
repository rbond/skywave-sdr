import Accelerate
import Foundation

/// Native pulse blanker. Only the listening demodulator receives these samples;
/// spectrum, RF measurements and digital-decoder inputs retain the original I/Q.
struct ImpulseNoiseBlanker {
    private var average: Float = 0.01
    private var remaining = 0
    private var warmup = 0
    private var enabled = false
    private var limit: Float = 16
    private var smoothing: Float = 0
    private var warmupSamples = 0
    private var duration = 1

    mutating func configure(_ settings: ListeningFilterSettings, rate: Double) {
        enabled = settings.blanker
        limit = Float(pow(10, settings.blankerThreshold / 10))
        smoothing = Float(1 - exp(-1 / (rate * 0.02)))
        warmupSamples = Int(rate * 0.01)
        duration = max(1, Int(rate * Double(settings.blankerMicroseconds) / 1_000_000))
        remaining = 0
    }

    mutating func process(i: Float, q: Float) -> (Float, Float) {
        guard enabled else { return (i, q) }
        let power = i * i + q * q
        if warmup < warmupSamples {
            average += smoothing * (power - average)
            warmup += 1
            return (i, q)
        }
        if remaining == 0 && power > max(average, 1e-8) * limit {
            remaining = duration
        }
        if remaining > 0 { remaining -= 1; return (0, 0) }
        average += smoothing * (min(power, max(average, 1e-8) * limit) - average)
        return (i, q)
    }
}

/// Apple vDSP executes a standard RBJ biquad; Skywave supplies coefficients and controls.
private final class ListeningBiquad {
    enum Kind { case highPass, lowPass, notch }
    private let setup: vDSP_biquad_Setup
    private var delays = [[Float](repeating: 0, count: 4), [Float](repeating: 0, count: 4)]

    init?(kind: Kind, frequency: Double, width: Double = 80, rate: Double = 48_000) {
        let omega = 2 * Double.pi * min(rate * 0.45, frequency) / rate
        let c = cos(omega), s = sin(omega)
        let q = kind == .notch ? max(0.1, frequency / width) : sqrt(0.5)
        let alpha = s / (2 * q), a0 = 1 + alpha
        let numerator: [Double]
        switch kind {
        case .highPass: numerator = [(1 + c) / 2, -(1 + c), (1 + c) / 2]
        case .lowPass: numerator = [(1 - c) / 2, 1 - c, (1 - c) / 2]
        case .notch: numerator = [1, -2 * c, 1]
        }
        let coefficients = (numerator + [-2 * c, 1 - alpha]).map { $0 / a0 }
        guard let setup = vDSP_biquad_CreateSetup(coefficients, 1) else { return nil }
        self.setup = setup
    }

    deinit { vDSP_biquad_DestroySetup(setup) }

    func process(_ input: [Float]) -> [Float] {
        guard input.count >= 2 else { return input }
        var output = [Float](repeating: 0, count: input.count)
        input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { destination in
                for channel in 0..<2 {
                    vDSP_biquad(setup, &delays[channel], source.baseAddress! + channel, 2,
                                destination.baseAddress! + channel, 2, vDSP_Length(input.count / 2))
                }
            }
        }
        return output
    }
}

/// Persistent narrow-tone detection, deliberately slower than speech formants.
private final class ListeningToneDetector {
    private let count = 4096
    private let setup = vDSP_create_fftsetup(12, FFTRadix(kFFTRadix2))
    private var pending: [Float] = []
    private var candidate = 0.0
    private var matches = 0
    private var misses = 0
    private(set) var frequency: Double?

    deinit { if let setup { vDSP_destroy_fftsetup(setup) } }

    func observe(_ audio: [Float]) {
        for index in stride(from: 0, to: audio.count - 1, by: 2) {
            pending.append((audio[index] + audio[index + 1]) * 0.5)
            if pending.count == count { analyze(); pending.removeAll(keepingCapacity: true) }
        }
    }

    private func analyze() {
        guard let setup else { return }
        var real = pending.enumerated().map { index, sample in
            sample * Float(0.5 - 0.5 * cos(2 * Double.pi * Double(index) / Double(count - 1)))
        }
        var imaginary = [Float](repeating: 0, count: count)
        real.withUnsafeMutableBufferPointer { r in
            imaginary.withUnsafeMutableBufferPointer { i in
                var split = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!)
                vDSP_fft_zip(setup, &split, 1, 12, FFTDirection(FFT_FORWARD))
            }
        }
        let power = zip(real, imaginary).map { $0 * $0 + $1 * $1 }
        let lower = 9, upper = 850 // 105 Hz ... 10 kHz at 48 kHz.
        guard let peak = (lower...upper).max(by: { power[$0] < power[$1] }) else { return }
        let total = power[lower...upper].reduce(0, +)
        let local = (max(lower, peak - 12)...min(upper, peak + 12)).filter { abs($0 - peak) > 3 }
        let floor = local.reduce(Float(0)) { $0 + power[$1] } / Float(max(1, local.count))
        let tonal = power[peak - 1] + power[peak] + power[peak + 1]
        if total > 1e-8 && tonal > total * 0.25 && power[peak] > max(floor, 1e-12) * 20 {
            let a = log(max(power[peak - 1], 1e-12)), b = log(max(power[peak], 1e-12)), c = log(max(power[peak + 1], 1e-12))
            let denominator = a - 2 * b + c
            let offset = abs(denominator) > 1e-8 ? max(-0.5, min(0.5, 0.5 * Double(a - c) / Double(denominator))) : 0
            let detected = (Double(peak) + offset) * 48_000 / Double(count)
            matches = abs(detected - candidate) < 20 ? matches + 1 : 1
            candidate = detected; misses = 0
            if matches >= 4 { frequency = candidate }
        } else {
            matches = 0; misses += 1
            if misses >= 4 { frequency = nil }
        }
    }
}

/// One instance per reception epoch, on the acquisition queue. The denoiser
/// consumes exact 10 ms mono frames and preserves the caller's stereo frame count.
final class ListeningAudioFilters {
    private var settings = ListeningFilterSettings()
    private var voice = false
    private var highPass: ListeningBiquad?
    private var lowPass: ListeningBiquad?
    private var manual: ListeningBiquad?
    private var automatic: ListeningBiquad?
    private var detector = ListeningToneDetector()
    private var automaticFrequency: Double?
    private var denoiser: OpaquePointer?
    private var noiseInput = [Int16](repeating: 0, count: 480)
    private var noiseOutput = [Int16](repeating: 0, count: 480)
    private var noisePosition = 0
    private var fade: Float = 1
    private(set) var error: String?

    deinit { if let denoiser { speex_preprocess_state_destroy(denoiser) } }

    func configure(_ value: ListeningFilterSettings, voice: Bool) {
        guard value != settings || voice != self.voice else { return }
        settings = value; self.voice = voice; error = nil
        highPass = value.highPass > 0 ? ListeningBiquad(kind: .highPass, frequency: value.highPass) : nil
        lowPass = value.lowPass > 0 ? ListeningBiquad(kind: .lowPass, frequency: value.lowPass) : nil
        manual = value.manualNotch ? ListeningBiquad(kind: .notch, frequency: value.notchFrequency, width: value.notchWidth) : nil
        detector = ListeningToneDetector(); automatic = nil; automaticFrequency = nil
        if let denoiser { speex_preprocess_state_destroy(denoiser) }
        denoiser = nil; noisePosition = 0
        noiseInput = [Int16](repeating: 0, count: 480); noiseOutput = noiseInput
        if voice && value.noiseReduction != .off {
            denoiser = speex_preprocess_state_init(480, 48_000)
            if let denoiser {
                var enabled: Int32 = 1, disabled: Int32 = 0, attenuation = value.noiseReduction.attenuation
                _ = speex_preprocess_ctl(denoiser, SPEEX_PREPROCESS_SET_DENOISE, &enabled)
                _ = speex_preprocess_ctl(denoiser, SPEEX_PREPROCESS_SET_AGC, &disabled)
                // Upstream defaults VAD off; SET_VAD logs a warning even when disabling it.
                _ = speex_preprocess_ctl(denoiser, SPEEX_PREPROCESS_SET_DEREVERB, &disabled)
                _ = speex_preprocess_ctl(denoiser, SPEEX_PREPROCESS_SET_NOISE_SUPPRESS, &attenuation)
            } else { error = "Noise reduction could not start. Other listening filters remain available." }
        }
        fade = 0
    }

    func process(_ input: [Float]) -> [Float] {
        guard input.count >= 2 else { return input }
        guard denoiser != nil || manual != nil || (voice && settings.autoNotch) || highPass != nil || lowPass != nil else { return input }
        var audio = input
        if voice && settings.autoNotch {
            detector.observe(input)
            if detector.frequency != automaticFrequency {
                // Avoid replacing the filter on tiny estimator fluctuations.
                if detector.frequency == nil || automaticFrequency == nil || abs(detector.frequency! - automaticFrequency!) > 8 {
                    automaticFrequency = detector.frequency
                    automatic = automaticFrequency.flatMap { ListeningBiquad(kind: .notch, frequency: $0, width: 60) }
                }
            }
        }
        if let denoiser {
            for index in stride(from: 0, to: audio.count - 1, by: 2) {
                let sample = (audio[index] + audio[index + 1]) * 0.5
                noiseInput[noisePosition] = Int16(max(-32767, min(32767, (sample.isFinite ? sample : 0) * 32767)))
                let out = Float(noiseOutput[noisePosition]) / 32767
                audio[index] = out; audio[index + 1] = out
                noisePosition += 1
                if noisePosition == 480 {
                    _ = speex_preprocess_run(denoiser, &noiseInput)
                    noiseOutput = noiseInput; noisePosition = 0
                }
            }
        }
        if let manual { audio = manual.process(audio) }
        if voice, let automatic {
            let filtered = automatic.process(audio)
            let dry = Float(pow(10, -settings.autoNotchDepth / 20))
            audio = zip(audio, filtered).map { dry * $0 + (1 - dry) * $1 }
        }
        if let highPass { audio = highPass.process(audio) }
        if let lowPass { audio = lowPass.process(audio) }
        for index in stride(from: 0, to: audio.count - 1, by: 2) {
            fade = min(1, fade + 1 / 240)
            for channel in 0..<2 {
                let sample = input[index + channel] * (1 - fade) + audio[index + channel] * fade
                audio[index + channel] = sample.isFinite ? max(-1, min(1, sample)) : 0
            }
        }
        return audio
    }
}
