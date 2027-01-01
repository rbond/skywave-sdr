import Foundation
@testable import SkywaveSDR

/// Exercise the actual wire quantization and playback channel layout. Both
/// the monotonic clock and the difference between the device clocks are fixed.
func checkAudioReadings() throws {
    var monitor = RemoteAudioMonitor()
    var stats = AudioBufferStats(queuedFrames: 16_800)
    func read(_ now: TimeInterval) -> RemoteAudioDiagnostics {
        monitor.snapshot(stats: stats, now: now, outputLatency: 0.012)
    }
    @discardableResult
    func feed(_ now: TimeInterval, _ samples: [Float], channels: Int = 2, rate: Int = 48_000,
              sequence: UInt64? = nil, transit: TimeInterval? = nil) throws -> RemoteAudioDiagnostics {
        guard var chunk = RemoteAudioChunk.encode(stereo: samples, sampleRate: rate, channels: channels) else {
            throw RadioError.message("Cannot encode test audio")
        }
        let received = Date(timeIntervalSinceReferenceDate: 10_000 + now)
        chunk.sequence = sequence
        chunk.capturedAt = transit.map { received.addingTimeInterval(-$0) }
        monitor.record(chunk, samples: try chunk.stereoSamples(), stats: stats, now: now, receivedAt: received)
        return read(now)
    }

    precondition(read(0).rate == nil && read(0).level == nil)
    let startup = try feed(0, [0, -0.25, -1, 0], sequence: 100, transit: 0.020)
    precondition(startup.channelCount == 2 && startup.quality == .buffering && startup.delayMS == nil)
    precondition(startup.level?.clipped == true && startup.level?.decibels == 0)
    precondition(startup.rightLevel?.peak == 0.25 && startup.rightLevel?.clipped == false)
    stats.primed = true
    let stable = read(0.005)
    precondition(stable.quality == .stable && stable.scheduled == 1 && stable.missing == 0)
    precondition(stable.lastArrivalMS == 5 && stable.packetAgeMS == 25)
    precondition(stable.bufferedMS == 350 && stable.delayMS == 387)

    let quieter = try feed(0.5, [0.5, 0], sequence: 103)
    precondition(quieter.level?.peak == 0.5 && quieter.level?.held == 1)
    precondition(quieter.rightLevel?.decibels == -.infinity && quieter.rightLevel?.held == 0.25)
    precondition(quieter.missing == 2 && quieter.quality == .unsteady)
    // Keep packets arriving while the two-second peak and three-second clip expire.
    for i in 1...6 {
        try feed(0.5 + Double(i) / 2, [0, 0], sequence: 103 + UInt64(i))
        if i == 3 {
            let held = read(2)
            precondition(held.level?.held == 0.5 && held.rightLevel?.held == 0)
            precondition(held.level?.clipped == true && held.rightLevel?.clipped == false)
        }
        if i == 4 { precondition(read(2.5).level?.held == 0 && read(2.5).level?.clipped == true) }
        if i == 5 { precondition(read(3).level?.clipped == false) }
    }
    let right = try feed(4, [0, 1], sequence: 110)
    precondition(right.level?.clipped == false && right.rightLevel?.clipped == true)
    let stale = read(5)
    precondition(stale.lastArrivalMS == 1_000 && stale.quality == .buffering && stale.delayMS == nil)
    precondition(stale.level == nil && stale.rightLevel == nil)
    let resumed = try feed(5.25, [0, 0], sequence: 111)
    precondition(resumed.quality == .unsteady && resumed.missing == 2)
    precondition(resumed.rightLevel?.clipped == false && resumed.rightLevel?.held == 0)

    // A real output gap, a rejected write and missing network blocks have distinct counts.
    stats.primed = false
    stats.underruns = 1
    stats.longestGapFrames = 3_600
    let gap = try feed(5.5, [0, 0], sequence: 112)
    precondition(gap.quality == .buffering && gap.gaps == 1 && gap.longestGapMS == 75)
    stats.primed = true
    stats.overruns = 1
    let rejected = try feed(6, [1, 1], sequence: 113)
    precondition(rejected.overruns == 1 && rejected.scheduled == gap.scheduled && rejected.missing == 2)
    precondition(rejected.level?.peak == 0 && rejected.rightLevel?.peak == 0)
    for i in 1...20 {
        let result = try feed(6 + Double(i) / 4, [0, 0], sequence: 113 + UInt64(i))
        precondition(result.quality == (i < 20 ? .unsteady : .stable))
        precondition(result.missing == 2 && result.scheduled == gap.scheduled + i)
    }

    // Older Macs have neither sequence nor clock data. Switching formats at
    // the same rate must clear the previous channel's peak and clip history.
    try feed(11.25, [1, 1], sequence: 134)
    let mono = try feed(11.5, [0.5, 0], channels: 1)
    precondition(mono.channelCount == 1 && mono.rightLevel == nil && mono.level?.peak == 0.25)
    precondition(mono.level?.held == 0.25 && mono.level?.clipped == false)
    precondition(mono.packetAgeMS == nil && mono.missing == nil && mono.delayMS == 362)
    let skewed = try feed(11.75, [0, 0], transit: -1)
    precondition(skewed.packetAgeMS == nil && skewed.delayMS == 362 && skewed.level?.held == 0)
    stats = AudioBufferStats(queuedFrames: 4_410, primed: true)
    let changed = try feed(12, [0, -0.5], rate: 44_100, sequence: 900)
    precondition(changed.rate == 44_100 && changed.bufferedMS == 100 && changed.rightLevel?.peak == 0.5)
    precondition(changed.scheduled == 1 && changed.missing == 0 && changed.quality == .stable)
    print("PASS  PCM channel meters, peak hold, clipping, stale reset, timing, loss and playback health")
}
