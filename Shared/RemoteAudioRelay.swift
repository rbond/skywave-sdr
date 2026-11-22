import Foundation

/// A bounded FIFO preserves every audio block across brief scheduling stalls.
/// Encoding and delivery never depend on the main actor. A very slow connection
/// is bounded by RemoteConnection as well as this two-second producer queue.
final class RemoteAudioRelay: @unchecked Sendable {
    private struct Block { let samples: [Float]; let sampleRate: Int }
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "skywave.remote.audio", qos: .userInitiated)
    private var blocks: [Block] = []
    private var queuedFrames = 0
    private var scheduled = false
    private var stopped = false
    private var deliver: @Sendable (RemoteAudioChunk) -> Void
    private var discardedFrames = 0
    var droppedFrames: Int { lock.withLock { discardedFrames } }

    init(deliver: @escaping @Sendable (RemoteAudioChunk) -> Void) { self.deliver = deliver }
    func setDelivery(_ deliver: @escaping @Sendable (RemoteAudioChunk) -> Void) { lock.withLock { self.deliver = deliver } }
    func stop() { lock.withLock { stopped = true; blocks = []; queuedFrames = 0 } }

    func receive(_ samples: [Float], sampleRate: Int) {
        guard !samples.isEmpty, samples.count.isMultiple(of: 2), samples.count <= 96_000,
              [44_100, 48_000].contains(sampleRate) else { return }
        let start = lock.withLock { () -> Bool in
            guard !stopped else { return false }
            guard queuedFrames + samples.count / 2 <= 96_000, blocks.count < 128 else {
                discardedFrames += samples.count / 2; return false
            }
            blocks.append(Block(samples: samples, sampleRate: sampleRate))
            queuedFrames += samples.count / 2
            if scheduled { return false }
            scheduled = true
            return true
        }
        if start { queue.async { [self] in drain() } }
    }

    private func drain() {
        while true {
            let next = lock.withLock { () -> (Block, @Sendable (RemoteAudioChunk) -> Void)? in
                guard !stopped, !blocks.isEmpty else { scheduled = false; return nil }
                let block = blocks.removeFirst()
                queuedFrames -= block.samples.count / 2
                return (block, deliver)
            }
            guard let (block, send) = next else { return }
            if let chunk = RemoteAudioChunk.encode(stereo: block.samples, sampleRate: block.sampleRate) { send(chunk) }
        }
    }
}
