import Accelerate
import Foundation

/// Only scalar readings leave the connection worker. PCM never goes to SwiftUI.
struct RemoteAudioDiagnostics: Equatable, Sendable {
    enum Quality: String, Sendable {
        case buffering = "Buffering", stable = "Stable", unsteady = "Unsteady"
    }
    struct Level: Equatable, Sendable {
        var peak: Float
        var held: Float
        var clipped: Bool
        var decibels: Double { peak > 0 ? 20 * log10(Double(peak)) : -.infinity }
        var heldDecibels: Double { held > 0 ? 20 * log10(Double(held)) : -.infinity }
    }

    var rate: Int?
    var channelCount = 1
    var level: Level?
    var rightLevel: Level?
    var quality: Quality = .buffering
    var bufferedMS = 0
    var scheduled = 0
    var missing: UInt64?
    var gaps = 0
    var longestGapMS = 0
    var overruns = 0
    var lastArrivalMS: Int?
    var packetAgeMS: Int?
    var delayMS: Int?
    var output = ""
    var volumeIsZero = false

    var format: String {
        guard let rate else { return "Waiting for audio" }
        let frequency = rate == 44_100 ? "44.1" : "48"
        let layout = channelCount == 2 ? "stereo" : "mono"
        return "PCM16 · \(frequency) kHz \(layout)"
    }
}

/// Updated on the connection worker, never in the audio render callback.
/// Expiration uses monotonic time. Device clocks are used only for the optional
/// estimate of transit time from Mac relay input to phone playback.
struct RemoteAudioMonitor {
    private var rate: Int?
    private var scheduled = 0
    private var missing: UInt64?
    private var sequence: UInt64?
    private var gaps = 0
    private var overruns = 0
    private var lastIssue = -Double.infinity
    private var lastArrival: TimeInterval?
    private var transit: TimeInterval?
    private var channelCount = 1
    private var left = Meter()
    private var right = Meter()

    mutating func record(_ chunk: RemoteAudioChunk, samples: [Float], stats: AudioBufferStats,
                         now: TimeInterval, receivedAt: Date) {
        if let rate, rate != chunk.sampleRate { self = Self() }
        rate = chunk.sampleRate
        if let next = chunk.sequence {
            if let previous = sequence, next > previous {
                let skipped = next - previous - 1
                if skipped > 0 {
                    let sum = (missing ?? 0).addingReportingOverflow(skipped)
                    missing = sum.overflow ? nil : sum.partialValue
                    lastIssue = now
                }
            } else { missing = 0 }
        } else { missing = nil }
        sequence = chunk.sequence
        if stats.underruns != gaps || stats.overruns != overruns { lastIssue = now }
        gaps = stats.underruns
        let rejected = stats.overruns > overruns
        overruns = stats.overruns
        // The buffer drops an entire over-capacity write. It wasn't scheduled.
        guard !rejected else { return }
        let stale = lastArrival.map { now - $0 >= 1 } ?? false
        if stale { lastIssue = now }
        if chunk.channelCount != channelCount || stale {
            channelCount = chunk.channelCount
            left = Meter()
            right = Meter()
        }
        scheduled += 1
        lastArrival = now
        transit = chunk.capturedAt.flatMap {
            let seconds = receivedAt.timeIntervalSince($0)
            // Avoid presenting clock skew or a malformed time as real latency.
            return (0...10).contains(seconds) ? seconds : nil
        }
        // Playback always takes interleaved L/R, including duplicated mono.
        // Measure the decoded channels independently, before the phone EQ.
        samples.withUnsafeBufferPointer { input in
            guard let base = input.baseAddress, input.count >= 2 else { return }
            let frames = vDSP_Length(input.count / 2)
            left.record(base, frames: frames, now: now)
            if channelCount == 2 { right.record(base + 1, frames: frames, now: now) }
        }
    }

    private struct Meter {
        private var peak: Float = 0
        private var clipUntil = -Double.infinity
        private var peaks: [(at: TimeInterval, amplitude: Float)] = []

        mutating func record(_ samples: UnsafePointer<Float>, frames: vDSP_Length, now: TimeInterval) {
            var magnitude: Float = 0
            vDSP_maxmgv(samples, 2, &magnitude, frames)
            // The transmitter quantizes both positive and negative full scale to
            // magnitude 32767, while the decoder divides by 32768.
            peak = magnitude >= 32767.0 / 32768.0 ? 1 : magnitude
            if peak >= 1 { clipUntil = now + 3 }
            // Only retain candidates for the maximum in the last two seconds.
            while let first = peaks.first, now - first.at >= 2 { peaks.removeFirst() }
            while let last = peaks.last, last.amplitude <= peak { peaks.removeLast() }
            if peak > 0 { peaks.append((now, peak)) }
        }

        func reading(at now: TimeInterval) -> RemoteAudioDiagnostics.Level {
            let held = peaks.first(where: { now - $0.at < 2 })?.amplitude ?? 0
            return .init(peak: peak, held: held, clipped: now < clipUntil)
        }
    }

    func snapshot(stats: AudioBufferStats, now: TimeInterval, outputLatency: TimeInterval) -> RemoteAudioDiagnostics {
        var result = RemoteAudioDiagnostics()
        guard let rate else { return result }
        result.rate = rate
        result.channelCount = channelCount
        let buffered = Double(stats.queuedFrames) / Double(rate)
        result.bufferedMS = Int((buffered * 1_000).rounded())
        result.scheduled = scheduled
        result.missing = missing
        result.gaps = stats.underruns
        result.longestGapMS = Int((Double(stats.longestGapFrames) * 1_000 / Double(rate)).rounded())
        result.overruns = stats.overruns
        guard let lastArrival, now >= lastArrival else { return result }
        let elapsed = now - lastArrival
        result.lastArrivalMS = Int((elapsed * 1_000).rounded())
        guard elapsed < 1 else { return result }
        result.level = left.reading(at: now)
        if channelCount == 2 { result.rightLevel = right.reading(at: now) }
        if let transit { result.packetAgeMS = Int(((transit + elapsed) * 1_000).rounded()) }
        if stats.primed {
            result.quality = now - lastIssue < 5 ? .unsteady : .stable
            // Estimate when the tail of the newest queued block reaches the
            // output. Without a Mac timestamp only the local delay is known.
            let hardware = (0...10).contains(outputLatency) ? outputLatency : 0
            let age = transit.map { $0 + elapsed } ?? 0
            result.delayMS = Int(((age + buffered + hardware) * 1_000).rounded())
        }
        return result
    }
}
