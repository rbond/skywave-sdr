import Combine
import Foundation
import os

enum PlaybackEqualizerPreset: String, CaseIterable {
    case flat = "Flat", speech = "Speech", music = "Music", softHighs = "Soft highs"

    var gains: [Int] {
        switch self {
        case .flat: [0, 0, 0, 0, 0]
        case .speech: [-6, -3, 2, 4, -2]
        case .music: [3, 0, -1, 1, 3]
        case .softHighs: [0, 1, 0, -3, -6]
        }
    }
}

struct PlaybackEqualizerSettings: Equatable {
    static let frequencies: [Double] = [100, 350, 1_000, 2_500, 8_000]
    var enabled = false
    var gains = PlaybackEqualizerPreset.flat.gains

    var preset: PlaybackEqualizerPreset? {
        PlaybackEqualizerPreset.allCases.first { $0.gains == gains }
    }

    func trim(sampleRate: Double) -> Int {
        guard enabled else { return 0 }
        return Self.frequencies.indices.reduce(0) {
            Self.frequencies[$1] < sampleRate / 2 ? max($0, gains[$1]) : $0
        }
    }
}

/// One control per listening source. Each player owns separate filter history.
@MainActor final class PlaybackEqualizer: ObservableObject {
    nonisolated let controls = PlaybackEqualizerControls()
    @Published private(set) var settings = PlaybackEqualizerSettings() {
        didSet { controls.update(settings) }
    }

    func setEnabled(_ enabled: Bool) { settings.enabled = enabled }
    func apply(_ preset: PlaybackEqualizerPreset) {
        settings = PlaybackEqualizerSettings(enabled: true, gains: preset.gains)
    }
    func setGain(_ gain: Int, at index: Int) {
        guard settings.gains.indices.contains(index) else { return }
        var updated = settings
        updated.enabled = true
        updated.gains[index] = min(12, max(-12, gain))
        settings = updated
    }
}

/// Copy only fixed-size gain values into the audio callback. If an edit is
/// in progress the renderer keeps its last target until the next block.
final class PlaybackEqualizerControls: Sendable {
    private let gains = OSAllocatedUnfairLock(initialState: SIMD8<Double>.zero)

    fileprivate func update(_ settings: PlaybackEqualizerSettings) {
        var next = SIMD8<Double>.zero
        if settings.enabled {
            for i in settings.gains.indices { next[i] = Double(settings.gains[i]) }
        }
        gains.withLock { [next] in $0 = next }
    }

    fileprivate func read() -> SIMD8<Double>? { gains.withLockIfAvailable { $0 } }
}

/// Skywave Live's five Web Audio biquads. Each SIMD lane is one channel.
/// Only the audio source node renders this instance, after the replay ring.
final class PlaybackEqualizerFilter {
    private let controls: PlaybackEqualizerControls
    private let sampleRate: Double
    private var target: SIMD8<Double>
    private var current: SIMD8<Double>
    private var bands: [Band]
    private var trim: Double
    private var targetTrim: Double

    init(sampleRate: Double, controls: PlaybackEqualizerControls) {
        self.controls = controls
        self.sampleRate = sampleRate
        let frequencies = PlaybackEqualizerSettings.frequencies.prefix { $0 < sampleRate / 2 }
        bands = frequencies.map { Band(hz: $0, sampleRate: sampleRate) }
        var gains = controls.read() ?? .zero
        for index in frequencies.count..<gains.scalarCount { gains[index] = 0 }
        current = gains
        target = gains
        trim = pow(10, -gains.max() / 20)
        targetTrim = trim
    }

    func reset() {
        for i in bands.indices { bands[i].reset() }
    }

    func process(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>, frames: Int) {
        if var gains = controls.read() {
            for index in bands.count..<gains.scalarCount { gains[index] = 0 }
            if target != gains {
                target = gains
                // Unused lanes are zero, so cuts alone never increase preamp gain.
                targetTrim = pow(10, -target.max() / 20)
            }
        }
        guard current != .zero || target != .zero else { return }

        var start = 0
        while start < frames {
            var end = frames
            if current != target {
                // Match Live's 15 ms time constant. Recalculate at short intervals
                // while moving, then use constant coefficients for whole blocks.
                end = min(frames, start + 32)
                let amount = 1 - exp(-Double(end - start) / (sampleRate * 0.015))
                current += (target - current) * amount
                trim += (targetTrim - trim) * amount
                let error = current - target
                if max(error.max(), -error.min()) < 0.001 {
                    current = target
                    trim = targetTrim
                }
            }
            if trim != 1 {
                let gain = Float(trim)
                for i in start..<end { left[i] *= gain; right[i] *= gain }
            }
            for index in bands.indices {
                bands[index].process(left, right, start..<end, gain: current[index])
            }
            start = end
        }
    }

    private struct Band {
        let hz: Double
        let sine: Double
        let cosine: Double
        var gain = 0.0
        var b0 = 1.0, b1 = 0.0, b2 = 0.0, a1 = 0.0, a2 = 0.0
        var z1 = SIMD2<Double>.zero, z2 = SIMD2<Double>.zero

        init(hz: Double, sampleRate: Double) {
            self.hz = hz
            let omega = 2 * Double.pi * hz / sampleRate
            sine = sin(omega)
            cosine = cos(omega)
        }

        mutating func reset() { z1 = .zero; z2 = .zero }

        mutating func process(_ left: UnsafeMutablePointer<Float>, _ right: UnsafeMutablePointer<Float>,
                              _ frames: Range<Int>, gain: Double) {
            if self.gain != gain {
                self.gain = gain
                if gain == 0 { reset() } else { configure(gain) }
            }
            guard gain != 0 else { return }
            for i in frames {
                let x = SIMD2(Double(left[i]), Double(right[i]))
                let y = b0 * x + z1
                z1 = b1 * x - a1 * y + z2
                z2 = b2 * x - a2 * y
                left[i] = Float(y.x)
                right[i] = Float(y.y)
            }
        }

        // Normalized RBJ coefficients with shelf slope S = 1 and peak Q = 1.
        private mutating func configure(_ db: Double) {
            let a = pow(10, db / 40)
            let c = cosine
            if hz == 100 || hz == 8_000 {
                let sign = hz == 100 ? 1.0 : -1.0
                let p = a + 1, m = a - 1
                let beta = sqrt(2 * a) * sine
                let a0 = p + sign * m * c + beta
                b0 = a * (p - sign * m * c + beta) / a0
                b1 = 2 * a * (sign * m - p * c) / a0
                b2 = a * (p - sign * m * c - beta) / a0
                a1 = -2 * (sign * m + p * c) / a0
                a2 = (p + sign * m * c - beta) / a0
            } else {
                let alpha = sine / 2
                let a0 = 1 + alpha / a
                b0 = (1 + alpha * a) / a0
                b1 = -2 * c / a0
                b2 = (1 - alpha * a) / a0
                a1 = b1
                a2 = (1 - alpha / a) / a0
            }
        }
    }
}
