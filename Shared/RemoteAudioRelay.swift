import Foundation

/// A bounded FIFO preserves every audio block across brief scheduling stalls.
/// Encoding and delivery never depend on the main actor. A very slow connection
/// is bounded by RemoteConnection as well as this two-second producer queue.
final class RemoteAudioRelay: @unchecked Sendable {
    typealias Sink = @Sendable (RemoteAudioChunk) -> Void
    private struct Block {
        let samples: [Float]
        let sampleRate: Int
        let stereo: Bool
        let sequence: UInt64
        let capturedAt: Date
    }
    private struct Listeners {
        let mono: Sink?
        let stereo: Sink?
    }
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "skywave.remote.audio", qos: .userInitiated)
    private var blocks: [Block] = []
    private var queuedFrames = 0
    private var sequence: UInt64 = 0
    private var scheduled = false
    private var stopped = false
    private var listeners: Listeners
    private var discardedFrames = 0
    var droppedFrames: Int { lock.withLock { discardedFrames } }

    init(deliver: @escaping Sink) { listeners = Listeners(mono: deliver, stereo: nil) }
    func setDelivery(_ deliver: @escaping Sink) { setListeners(mono: deliver, stereo: nil) }
    func setListeners(mono: Sink?, stereo: Sink?) {
        lock.withLock { listeners = Listeners(mono: mono, stereo: stereo) }
    }
    func stop() { lock.withLock { stopped = true; blocks = []; queuedFrames = 0 } }

    func receive(_ samples: [Float], sampleRate: Int, stereo: Bool = false) {
        guard !samples.isEmpty, samples.count.isMultiple(of: 2), samples.count <= 96_000,
              [44_100, 48_000].contains(sampleRate) else { return }
        let start = lock.withLock { () -> Bool in
            guard !stopped else { return false }
            // Count before admission so a full FIFO leaves a visible gap.
            // Updating the recipients of this relay keeps its sequence intact.
            let first = sequence &+ 1
            // Use the same packet boundaries for all clients, even if the
            // audience changes before the encoder drains this block.
            sequence &+= UInt64(1 + (samples.count / 2 - 1) / RemoteAudioChunk.maximumStereoFrames)
            let capturedAt = Date()
            guard queuedFrames + samples.count / 2 <= 96_000, blocks.count < 128 else {
                discardedFrames += samples.count / 2; return false
            }
            blocks.append(Block(samples: samples, sampleRate: sampleRate, stereo: stereo, sequence: first, capturedAt: capturedAt))
            queuedFrames += samples.count / 2
            if scheduled { return false }
            scheduled = true
            return true
        }
        if start { queue.async { [self] in drain() } }
    }

    private func drain() {
        while true {
            let next = lock.withLock { () -> (Block, Listeners)? in
                guard !stopped, !blocks.isEmpty else { scheduled = false; return nil }
                let block = blocks.removeFirst()
                queuedFrames -= block.samples.count / 2
                return (block, listeners)
            }
            guard let (block, recipients) = next else { return }
            let limit = RemoteAudioChunk.maximumStereoFrames * 2
            for start in stride(from: 0, to: block.samples.count, by: limit) {
                let samples = block.samples.count <= limit ? block.samples
                    : Array(block.samples[start..<min(start + limit, block.samples.count)])
                func packet(channels: Int) -> RemoteAudioChunk? {
                    var chunk = RemoteAudioChunk.encode(stereo: samples, sampleRate: block.sampleRate, channels: channels)
                    chunk?.sequence = block.sequence &+ UInt64(start / limit)
                    chunk?.capturedAt = block.capturedAt
                    return chunk
                }
                // Encode once per requested format, never once per phone.
                if (recipients.mono != nil || !block.stereo), let mono = packet(channels: 1) {
                    recipients.mono?(mono)
                    if !block.stereo { recipients.stereo?(mono) }
                }
                if block.stereo, let send = recipients.stereo, let stereo = packet(channels: 2) {
                    send(stereo)
                }
            }
        }
    }
}
