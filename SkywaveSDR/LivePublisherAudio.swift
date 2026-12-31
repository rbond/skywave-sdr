import Foundation

/// A single trim for the selected receiver's Live encoder. Compute the
/// multiplier when the setting changes, outside the sample loop.
struct LivePublisherGain: Equatable, Sendable {
    static let range = -24.0...0.0
    static let defaultDB = -6.0
    let decibels: Double
    private let multiplier: Float

    init(_ dB: Double = defaultDB) {
        decibels = dB.isFinite ? min(Self.range.upperBound, max(Self.range.lowerBound, dB.rounded())) : Self.defaultDB
        multiplier = Float(pow(10, decibels / 20))
    }

    /// Measure before saturating the converter input. A value beyond full
    /// scale must remain distinguishable from one that just touched it.
    func apply(_ sample: Float, peak: inout Float) -> Float {
        let trimmed = sample.isFinite ? sample * multiplier : 0
        peak = max(peak, abs(trimmed))
        return max(-1, min(1, trimmed))
    }
}

/// One sample-peak reading per publisher poll, independent of network delivery.
/// Silence is valid PCM (-∞ dBFS). No recent PCM means no meter at all.
struct LivePublisherMeter: Equatable, Sendable {
    struct Channel: Equatable, Sendable {
        let dbFS: Float
        let heldDBFS: Float
        private let heldAt: ContinuousClock.Instant
        private let fullScaleAt: ContinuousClock.Instant?
        private let clippedAt: ContinuousClock.Instant?
        var fullScale: Bool { fullScaleAt != nil }
        var clipped: Bool { clippedAt != nil }

        fileprivate init(peak: Float, previous: Self?, at now: ContinuousClock.Instant) {
            dbFS = peak > 0 ? 20 * log10(peak) : -.infinity
            if let previous, previous.heldDBFS > dbFS, now - previous.heldAt < .seconds(2) {
                heldDBFS = previous.heldDBFS
                heldAt = previous.heldAt
            } else {
                heldDBFS = dbFS
                heldAt = now
            }
            func warning(_ hit: Bool, since last: ContinuousClock.Instant?) -> ContinuousClock.Instant? {
                if hit { return now }
                guard let last, now - last < .seconds(3) else { return nil }
                return last
            }
            fullScaleAt = warning(peak >= 1, since: previous?.fullScaleAt)
            clippedAt = warning(peak > 1, since: previous?.clippedAt)
        }
    }

    let left: Channel
    let right: Channel?
    private let measuredAt: ContinuousClock.Instant
    let codec: LiveAudioCodec

    init(left: Float, right: Float? = nil, previous: Self? = nil, at now: ContinuousClock.Instant = .now) {
        codec = right == nil ? .mulaw : .opus
        let prior = previous?.codec == codec ? previous : nil
        self.left = Channel(peak: left, previous: prior?.left, at: now)
        self.right = right.map { Channel(peak: $0, previous: prior?.right, at: now) }
        measuredAt = now
    }

    func stale(at now: ContinuousClock.Instant) -> Bool {
        now - measuredAt >= .milliseconds(600)
    }
}
