import Foundation

/// Live stereo from one tuning generation. The acquisition callback only
/// retains an immutable array. Resampling and network I/O stay off that queue.
final class LiveDialBuffer: @unchecked Sendable {
    struct Chunk {
        let samples: [Float]
        let timestampMs: Int64
        let discardedFrames: Int
    }

    // Two normal 200 ms ticks and a small scheduling margin. Never save an
    // unbounded backlog while a writer stalls or the publisher reconnects.
    static let windowMS = 450
    let generation: Int
    let rate: Int
    private let lock = NSLock()
    private var blocks: [(end: ContinuousClock.Instant, samples: [Float])] = []
    private var count = 0
    private var discarded = 0

    init(generation: Int, rate: Int) {
        self.generation = generation
        self.rate = rate
    }

    func append(_ samples: [Float]) {
        guard rate > 0, !samples.isEmpty, samples.count.isMultiple(of: 2), lock.try() else { return }
        defer { lock.unlock() }
        let capacity = rate * Self.windowMS / 1_000 * 2
        guard samples.count <= capacity else {
            discarded += samples.count / 2
            return
        }
        while count + samples.count > capacity {
            let old = blocks.removeFirst().samples.count
            count -= old
            discarded += old / 2
        }
        blocks.append((.now, samples))
        count += samples.count
    }

    /// Only the publisher drains this buffer, after reserving a free writer.
    /// Use the capture time of the first PCM frame, independent of the FFT.
    func drain() -> Chunk {
        let (pending, lost) = lock.withLock {
            defer { blocks = []; count = 0; discarded = 0 }
            return (blocks, discarded)
        }
        let now = ContinuousClock.now
        let nowMS = Int64(Date().timeIntervalSince1970 * 1_000)
        var samples: [Float] = []
        var timestamp = nowMS
        var discarded = lost
        for block in pending {
            let frames = block.samples.count / 2
            let age = block.end.duration(to: now)
            guard age < .milliseconds(Self.windowMS) else {
                discarded += frames
                continue
            }
            if samples.isEmpty {
                timestamp -= age.components.attoseconds / 1_000_000_000_000_000 + Int64(frames * 1_000 / rate)
            }
            samples.append(contentsOf: block.samples)
        }
        return Chunk(samples: samples, timestampMs: timestamp, discardedFrames: discarded)
    }
}
