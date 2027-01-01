import Foundation

struct AudioBufferStats {
    var underruns = 0
    var overruns = 0
    var queuedFrames = 0
    var historySeconds = 0
    var replaying = false
    var primed = false
    var longestGapFrames = 0
}

/// Preallocated sample queue. Producer and renderer share only short bounded copies.
final class AudioSampleBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Float]
    private let channels: Int
    private let sampleRate: Int
    private var history: [Float]
    private var historyHead = 0, historyCount = 0
    private var replayHead = 0, replayRemaining = 0
    init(channels: Int = 1, sampleRate: Int = 48_000, prebufferSeconds: Double = 0.15,
         capacitySeconds: Int = 1, replaySeconds: Int = 0) {
        precondition(channels == 1 || channels == 2)
        self.channels = channels
        self.sampleRate = sampleRate
        prebuffer = Int(Double(sampleRate) * prebufferSeconds)
        storage = [Float](repeating: 0, count: sampleRate * channels * capacitySeconds)
        history = [Float](repeating: 0, count: sampleRate * channels * replaySeconds)
    }

    func enableReplay(seconds: Int) {
        // Allocate before taking the audio render lock.
        let buffer = [Float](repeating: 0, count: sampleRate * channels * seconds)
        lock.lock(); defer { lock.unlock() }
        if history.isEmpty { history = buffer }
    }

    func startReplay() {
        lock.lock(); defer { lock.unlock() }
        guard historyCount > 0 else { return }
        replayHead = (historyHead + history.count - historyCount) % history.count
        replayRemaining = historyCount
        resetPending = true
    }

    func goLive() {
        lock.lock(); defer { lock.unlock() }
        if replayRemaining > 0 { resetPending = true }
        replayRemaining = 0
    }

    private var head = 0, tail = 0, count = 0
    private var primed = false
    private var resetPending = false
    private var underruns = 0, overruns = 0
    // Non-nil only while rebuffering after an underrun. Startup and retune
    // silence do not count. Like underruns, the maximum survives a reset.
    private var gapFrames: Int?
    private var longestGapFrames = 0
    private let prebuffer: Int // 150 ms at the active audio rate
    func reset() {
        lock.lock(); defer { lock.unlock() }
        head = 0; tail = 0; count = 0; primed = false
        gapFrames = nil
        resetPending = true
        historyHead = 0; historyCount = 0; replayRemaining = 0
    }
    func write(_ samples: [Float], volume: Float) {
        lock.lock(); defer { lock.unlock() }
        guard samples.count % channels == 0 else { return }
        guard samples.count <= storage.count - count else { overruns += 1; return }
        for sample in samples {
            storage[tail] = max(-1, min(1, sample * volume))
            tail = (tail + 1) % storage.count
        }
        count += samples.count
    }
    /// Return discontinuities with the samples so output filters can clear their
    /// history on the render thread, even when a player is reused across tunes.
    @discardableResult
    func render(into output: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>? = nil, frames: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if !primed && count >= max(prebuffer, frames)*channels {
            primed = true
            gapFrames = nil
        }
        if primed && count < frames*channels {
            underruns += 1
            primed = false
            gapFrames = 0
        }
        if let previous = gapFrames, frames > 0 {
            // Replay covers the start of this pull, breaking any prior gap.
            // Only its uncovered tail will be filled with underrun silence.
            let gap = replayRemaining > 0 ? max(0, frames - replayRemaining / channels) : previous + frames
            gapFrames = gap
            longestGapFrames = max(longestGapFrames, gap)
        }
        for i in 0..<frames {
            let liveLeft = primed ? storage[head] : 0
            if primed { head = (head + 1) % storage.count }
            let liveRight = primed && channels == 2 ? storage[head] : 0
            if primed && channels == 2 { head = (head + 1) % storage.count }

            if replayRemaining > 0 {
                output[i] = history[replayHead]
                if channels == 2 { right?[i] = history[replayHead + 1] }
                replayHead = (replayHead + channels) % history.count
                replayRemaining -= channels
            } else {
                output[i] = liveLeft
                if channels == 2 { right?[i] = liveRight }
            }

            // Read replay before overwriting the oldest sample when the ring is full.
            if primed && !history.isEmpty {
                history[historyHead] = liveLeft
                if channels == 2 { history[historyHead + 1] = liveRight }
                historyHead = (historyHead + channels) % history.count
                historyCount = min(history.count, historyCount + channels)
            }
        }
        if primed { count -= frames * channels }
        defer { resetPending = false }
        return resetPending
    }

    func stats() -> AudioBufferStats {
        lock.lock(); defer { lock.unlock() }
        return AudioBufferStats(underruns: underruns, overruns: overruns, queuedFrames: count/channels,
                                historySeconds: historyCount / channels / sampleRate, replaying: replayRemaining > 0,
                                primed: primed, longestGapFrames: longestGapFrames)
    }
}
