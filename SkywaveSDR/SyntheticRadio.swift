import Accelerate
import Foundation

/// Synthetic complex RF snapshots for the Mac and command-line trainers. Each row is a short
/// observation of a channelized stream, separated by a receiver display interval.
final class SyntheticRadio {
    private enum Kind: String { case AM, NFM, WFM, SSB, FSK, Carrier, FT4, FT8, WSPR, MFSK, Other }

    // SplitMix64 gives repeatable examples even when the caller changes generation order.
    private struct Random {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9e3779b97f4a7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58476d1ce4e5b9
            z = (z ^ (z >> 27)) &* 0x94d049bb133111eb
            return z ^ (z >> 31)
        }
        mutating func unit() -> Double { Double(next() >> 11) * 0x1p-53 }
        mutating func range(_ a: Double, _ b: Double) -> Double { a + (b - a) * unit() }
        mutating func index(_ n: Int) -> Int { Int(next() % UInt64(n)) }
        mutating func sign() -> Double { next() & 1 == 0 ? -1 : 1 }
    }

    /// Match the duration and frequency scale of narrow decoder crops. Simulate
    /// baseband at a lower sample rate with the same time window, bin spacing
    /// and zero padding ratio. No messages, decoder results or RF dial hints.
    private struct Narrow {
        let tones: Int
        let spacing: Double
        let baud: Double
        let symbols: Int
        let binHz: Double
        let columns: Int

        init?(_ kind: Kind, _ rng: inout Random, challenge: Bool) {
            let mode: Kind
            switch kind {
            case .FT4, .FT8, .WSPR, .MFSK: mode = kind
            case .FSK where rng.unit() < 0.45: mode = .FSK
            case .Carrier, .Other:
                // Include controls and unmodulated signals at the very same
                // scales so a narrow crop alone is never a digital label.
                guard rng.unit() < 0.4 else { return nil }
                mode = [Kind.FT4, .FT8, .WSPR, .MFSK, .FSK][rng.index(5)]
            default: return nil
            }
            let step: Double
            switch mode {
            case .FT4:
                tones = 4; spacing = 12_000.0 / 576; symbols = 105; step = 12_000.0 / 2_048
            case .FT8:
                tones = 8; spacing = 6.25; symbols = 79; step = 12_000.0 / 4_096
            case .WSPR:
                tones = 4; spacing = 12_000.0 / 8_192; symbols = 162; step = 12_000.0 / 16_384
            case .FSK:
                tones = 2; spacing = [85, 170, 200, 425, 850][rng.index(5)]
                symbols = 160 + rng.index(320); step = 12_000.0 / 512
            case .MFSK where rng.unit() < 0.24:
                tones = 9; spacing = 12_000.0 / 6_912; symbols = 85; step = 12_000.0 / 16_384
            case .MFSK:
                // Other multitone signals span a range of widths and tone counts.
                tones = [4, 8, 9, 16, 16][rng.index(5)]
                spacing = [1.736, 3.125, 7.8125, 15.625, 31.25, 62.5, 125][rng.index(7)]
                symbols = 72 + rng.index(154); step = spacing / 2
            default: return nil
            }
            baud = mode == .FSK ? 45.45 : spacing
            // Vary the observation grid independently of each transmitted mode.
            let jitter = challenge || rng.unit() < 0.45 ? rng.range(0.82, 1.35) : 1
            binHz = step * jitter
            let span = Double(tones - 1) * spacing / binHz
            columns = max(48, Int(ceil(span)) + 10)
        }
    }

    private let setup: FFTSetup
    private let tau = 2 * Double.pi
    init() throws {
        guard let plan = vDSP_create_fftsetup(9, FFTRadix(kFFTRadix2)) else {
            throw SignalClassifier.Failure.incompatible
        }
        setup = plan
    }
    deinit { vDSP_destroy_fftsetup(setup) }

    /// Add a complex sinusoid by rotating a phasor once per sample.
    private func tone(_ hz: Double, _ level: Double, _ phase: Double, _ rate: Double,
                      _ i: inout [Float], _ q: inout [Float]) {
        let angle = tau * hz / rate
        let c = cos(angle), s = sin(angle)
        var x = level * cos(phase), y = level * sin(phase)
        for j in i.indices {
            i[j] += Float(x)
            q[j] += Float(y)
            (x, y) = (x * c - y * s, x * s + y * c)
        }
    }

    func generate(label: String, seed: UInt64, challenge: Bool) -> (rows: [[Float]], binHz: Double) {
        guard let kind = Kind(rawValue: label) else { preconditionFailure("Unknown synthetic label") }
        var rng = Random(state: seed)
        let narrow = Narrow(kind, &rng, challenge: challenge)
        let wide = kind == .WFM
        let deviation = wide ? rng.range(challenge ? 16_000 : 23_000, 75_000) : rng.range(1_800, 5_500)
        // The broadcast display pools four 2 kHz bins into each 8 kHz column.
        // A channelized FFT can reproduce that display with fewer input samples.
        let coarse = narrow == nil && (wide || kind == .Carrier || kind == .Other) && rng.unit() < (wide ? 0.38 : 0.08)
        let pool = coarse ? 4 : 1
        let step: Double
        if let narrow { step = narrow.binHz }
        else if coarse { step = 2_000 }
        else if wide { step = deviation < 27_000 ? 250 : deviation < 56_000 ? 500 : 1_000 }
        else { step = rng.unit() < 0.85 ? 250 : (challenge || rng.unit() < 0.5 ? 125 : 500) }
        let logSize = coarse ? 8 : wide ? 9 : step == 125 ? 8 : 7
        let n = 1 << logSize
        let rate = step * Double(n)
        let count = narrow == nil ? 32 + rng.index(33) : 64
        let samples = narrow.map { Int((rate / ($0.tones == 2 ? 50 : $0.baud)).rounded()) } ?? n
        var window = vDSP.window(ofType: Float.self, usingSequence: .hanningDenormalized, count: samples, isHalfWindow: false)
        window += [Float](repeating: 0, count: n - samples)
        var i = [Float](repeating: 0, count: n), q = i, power = i
        var frames = [[Float]]()
        var profile = [Float](repeating: 0, count: n / pool)

        let offset = rng.range(-0.5, 0.5) * step
        let drift = rng.range(0.03, challenge ? 1.25 : 1.0) * min(250, step) * rng.sign()
        let cadence = rng.range(0.05, 0.14)
        let fade = rng.range(0.5, challenge ? 12 : 10), fadeRate = rng.range(0.15, 1.9)
        let gainDB = Float(rng.range(-52, -26))
        let snr = rng.range(challenge ? 17 : 18, challenge ? 42 : 49)
        // A Hann window has 1.5 bins of equivalent noise bandwidth. The two
        // differences of independent uniforms below each have variance 1/6.
        let noise = Float(sqrt(2 * Double(samples)) * pow(10, -snr / 20) / 65_536)
        let neighbor = rng.unit() < (challenge ? 0.42 : 0.28)
        let adjacentHz = rng.sign() * min(rate * 0.42, wide ? deviation * 1.1 : step * rng.range(6, 22))
        let adjacentLevel = rng.range(0.05, challenge ? 0.45 : 0.25)
        let depth = rng.range(challenge ? 0.15 : 0.28, 0.96)
        let pilot = wide && rng.unit() < 0.62
        let side = rng.sign()
        let shift = rng.range(max(800, step * 3.5), 3_000)
        let baud = rng.range(42, challenge ? 320 : 165)
        let interferer = rng.index(5)
        let spacing = step * rng.range(3.2, 8.5)
        let pitch = rng.range(challenge ? 78 : 90, challenge ? 360 : 325)
        let syllables = rng.range(1.8, 5.6), start = rng.unit() * tau
        // Vary the source spectrum independently of modulation. The stress set
        // uses a fixed unfamiliar envelope, faster keying and stronger fading.
        let tilt = rng.range(-0.24, 0.5)
        let parts = (0..<5).map { rng.range(0.5, 1.5) * exp(-tilt * Double($0)) }
        let total = parts.reduce(0, +)
        let weights = challenge ? [0.14, 0.21, 0.18, 0.3, 0.17] : parts.map { $0 / total }
        let sequence = narrow.map { spec in
            (0..<(spec.symbols + 2)).map { _ in
                (Double(rng.index(spec.tones)) - Double(spec.tones - 1) / 2) * spec.spacing
            }
        } ?? []

        for row in 0..<count {
            let t = Double(row) * cadence
            let loudness = 0.68 + 0.32 * sin(tau * syllables * t + start)
            let level = Float(pow(10, (fade * sin(tau * fadeRate * t + start) + rng.range(-1, 1)) / 20))
            let carrier = offset + drift * sin(2 * t + start)
            vDSP.clear(&i)
            vDSP.clear(&q)
            switch kind {
            case .AM, .NFM, .WFM, .SSB:
                // A changing harmonic stack with a few independently moving
                // higher partials. For SSB the analytic audio is the RF signal.
                let fundamental = pitch * (1 + 0.13 * sin(3 * t + start))
                let frequencies = [fundamental * 3, fundamental * 5, fundamental * 8,
                    rng.range(1_300, 2_600), rng.range(2_200, wide ? 9_000 : 3_200)]
                for k in frequencies.indices {
                    tone(side * frequencies[k], weights[k], rng.unit() * tau, rate, &i, &q)
                }
                if pilot { tone(19_000, 0.075, rng.unit() * tau, rate, &i, &q) }
                var phase = 0.0
                for j in i.indices {
                    if kind == .AM {
                        i[j] = 1 + Float(loudness * depth) * i[j]
                        q[j] = 0
                    } else if kind == .SSB {
                        i[j] *= Float(loudness * 2)
                        q[j] *= Float(loudness * 2)
                    } else {
                        phase += tau * deviation * loudness * Double(i[j]) / rate
                        i[j] = Float(cos(phase))
                        q[j] = Float(sin(phase))
                    }
                }
            case .FSK where narrow == nil:
                var phase = 0.0, symbol = rng.unit(), mark = rng.sign()
                for j in i.indices {
                    symbol += baud / rate
                    if symbol >= 1 { symbol -= 1; mark = rng.sign() }
                    phase += mark * Double.pi * shift / rate
                    i[j] = Float(cos(phase))
                    q[j] = Float(sin(phase))
                }
            case .FSK, .FT4, .FT8, .WSPR, .MFSK:
                // Sample one symbol window at regular intervals across the
                // transmission. Preserve continuous phase across symbol edges.
                // FT4 and FT8 use an approximate smooth frequency transition.
                guard let spec = narrow else { preconditionFailure("Missing digital mode") }
                let first = Double(row * (spec.symbols - 1)) / Double(count - 1)
                let smooth = kind == .FT4 || kind == .FT8
                var phase = 0.0
                for j in 0..<samples {
                    let time = first + Double(j) * spec.baud / rate
                    let index = Int(time)
                    var hz = sequence[index + 1]
                    if smooth {
                        let fraction = time - Double(index)
                        let edge = max(0, 1 - min(fraction, 1 - fraction) * 4)
                        let next = sequence[fraction < 0.5 ? index : index + 2]
                        hz += (next - hz) * edge * edge * 0.5
                    }
                    phase += tau * hz / rate
                    i[j] = Float(cos(phase))
                    q[j] = Float(sin(phase))
                }
            case .Carrier:
                vDSP.fill(&i, with: 1)
            case .Other:
                switch interferer {
                case 0: break // Receiver noise only
                case 1: // Simultaneous spurs
                    for k in [-2, -1, 1, 2] {
                        tone(Double(k) * spacing, rng.range(0.25, 0.65), rng.unit() * tau, rate, &i, &q)
                    }
                case 2: // Hopping interferer with several distinct channels
                    tone(Double(rng.index(7) - 3) * spacing, 1, 0, rate, &i, &q)
                case 3: // Swept tone
                    tone(spacing * 3 * sin(4 * t + start), 1, 0, rate, &i, &q)
                default: // Random keyed symbols
                    let samples = 5 + rng.index(16)
                    for j in stride(from: 0, to: n, by: samples) {
                        let sign = Float(rng.sign())
                        for k in j..<min(n, j + samples) { i[k] = sign }
                    }
                }
            }
            if neighbor && rng.unit() < 0.35 {
                tone(adjacentHz, adjacentLevel, rng.unit() * tau, rate, &i, &q)
            }
            let angle = tau * carrier / rate
            let c = Float(cos(angle)), s = Float(sin(angle))
            let phase = rng.unit() * tau
            var a = level * Float(cos(phase)), b = level * Float(sin(phase))
            for j in i.indices {
                let bits = rng.next()
                let x = Float(bits & 65535) - Float((bits >> 16) & 65535)
                let y = Float((bits >> 32) & 65535) - Float(bits >> 48)
                let real = i[j] * a - q[j] * b + noise * x
                let imag = i[j] * b + q[j] * a + noise * y
                i[j] = real * window[j]
                q[j] = imag * window[j]
                (a, b) = (a * c - b * s, a * s + b * c)
            }
            i.withUnsafeMutableBufferPointer { re in
                q.withUnsafeMutableBufferPointer { im in
                    var split = DSPSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                    vDSP_fft_zip(setup, &split, 1, vDSP_Length(logSize), FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(n))
                }
            }
            var bins = [Float](repeating: -120, count: n / pool)
            for k in bins.indices {
                let base = (k * pool + n / 2) % n
                var peak = power[base]
                if pool > 1 { for p in 1..<pool { peak = max(peak, power[base + p]) } }
                bins[k] = max(-120, gainDB + 10 * log10f(max(1e-15, peak / Float(n * n))))
                profile[k] += bins[k] / Float(count)
            }
            frames.append(bins)
        }

        if let narrow {
            let start = (n - narrow.columns) / 2
            return (frames.reversed().map { Array($0[start..<(start + narrow.columns)]) }, step)
        }

        // The detected span, rather than a class-specific box, determines the
        // crop. Jitter models small changes in the detector's latest edges.
        let floor = profile.sorted()[profile.count / 4]
        let threshold = floor + Float(rng.range(5, 9))
        let left = profile.firstIndex { $0 > threshold } ?? (profile.count / 2 - rng.index(12))
        let right = profile.lastIndex { $0 > threshold } ?? (profile.count / 2 + rng.index(12))
        let pad = max(8, (right - left + 1) / 2)
        let lo = max(0, left - pad + rng.index(5) - 2)
        let hi = min(profile.count, right + 1 + pad + rng.index(5) - 2)
        return (frames.reversed().map { Array($0[lo..<hi]) }, step * Double(pool))
    }
}
