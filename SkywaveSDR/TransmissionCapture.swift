import Foundation

struct TransmissionAudio: Sendable {
    let samples: [Int16]
    let sampleRate: Int

    var duration: TimeInterval {
        Double(samples.count / 2) / Double(sampleRate)
    }
}

/// A new capture buffer belongs to every tuner epoch. The radio queue supplies
/// decoded stereo samples; the scan controller starts and finishes each clip.
final class TransmissionCapture: @unchecked Sendable {
    static let preRollSeconds = 2
    static let maximumSeconds = 15

    private let lock = NSLock()
    private let sampleRate: Int
    private var history: [Int16]
    private var historyWrite = 0
    private var historyCount = 0
    private var recording: [Int16]?
    private var completed: [TransmissionAudio] = []

    init(sampleRate: Int) {
        precondition(sampleRate > 0)
        self.sampleRate = sampleRate
        history = [Int16](repeating: 0, count: sampleRate * 2 * Self.preRollSeconds)
    }

    func append(_ samples: [Float]) {
        guard samples.count.isMultiple(of: 2), !samples.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        if recording != nil {
            let segmentSize = sampleRate * 2 * Self.maximumSeconds
            var cursor = samples.startIndex
            while cursor < samples.endIndex {
                if recording?.count == segmentSize { queueCompletedSegment() }
                let remaining = segmentSize - (recording?.count ?? 0)
                guard remaining > 0 else { break }
                let end = min(samples.endIndex, cursor + remaining)
                for sample in samples[cursor..<end] { recording?.append(Self.pcm(sample)) }
                cursor = end
            }
            if recording?.count == segmentSize { queueCompletedSegment() }
        } else {
            for sample in samples.suffix(history.count) {
                history[historyWrite] = Self.pcm(sample)
                historyWrite += 1
                if historyWrite == history.count { historyWrite = 0 }
            }
            historyCount = min(historyCount + samples.count, history.count)
        }
    }

    // Keep at most two queued segments plus the current one if the consumer stalls.
    private func queueCompletedSegment() {
        guard completed.count < 2, let segment = recording else { return }
        completed.append(TransmissionAudio(samples: segment, sampleRate: sampleRate))
        recording = []
        recording?.reserveCapacity(sampleRate * 2 * Self.maximumSeconds)
    }

    func clearPreRoll() {
        lock.lock()
        defer { lock.unlock() }
        historyCount = 0
    }

    @discardableResult
    func begin() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        guard recording == nil else { return 0 }
        var samples: [Int16] = []
        samples.reserveCapacity(sampleRate * 2 * Self.maximumSeconds)
        let first = (historyWrite + history.count - historyCount) % history.count
        let firstPart = min(historyCount, history.count - first)
        samples.append(contentsOf: history[first..<(first + firstPart)])
        samples.append(contentsOf: history.prefix(historyCount - firstPart))
        recording = samples
        historyCount = 0
        return Double(samples.count / 2) / Double(sampleRate)
    }

    func takeCompletedSegments() -> [TransmissionAudio] {
        lock.lock()
        defer { lock.unlock() }
        var segments = completed
        completed.removeAll()
        if let segment = recording, segment.count == sampleRate * 2 * Self.maximumSeconds {
            segments.append(TransmissionAudio(samples: segment, sampleRate: sampleRate))
            recording = []
            recording?.reserveCapacity(sampleRate * 2 * Self.maximumSeconds)
        }
        return segments
    }

    func finish() -> TransmissionAudio? {
        lock.lock()
        defer { lock.unlock() }
        guard let samples = recording else { return nil }
        recording = nil
        guard !samples.isEmpty else { return nil }
        return TransmissionAudio(samples: samples, sampleRate: sampleRate)
    }

    private static func pcm(_ sample: Float) -> Int16 {
        guard sample.isFinite else { return 0 }
        return Int16(max(-1, min(1, sample)) * Float(Int16.max))
    }
}
