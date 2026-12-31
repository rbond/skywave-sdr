import Foundation

/// Called directly from the connection's worker queue. Audio has its own state
/// and sample buffer; neither SwiftUI invalidation nor spectrum drawing feeds it.
final class RemoteAudioPlayback: @unchecked Sendable {
    private let lock = NSLock()
    private var active = false
    private var player: RadioAudio?
    private var equalizer: PlaybackEqualizerControls?
    private var sampleRate: Int?
    var onFailure: (@Sendable (String) -> Void)?

    func setActive(_ value: Bool, equalizer: PlaybackEqualizerControls? = nil) {
        lock.withLock {
            if !value || self.equalizer !== equalizer { resetLocked() }
            active = value
            self.equalizer = value ? equalizer : nil
        }
    }
    func reset() { lock.withLock { resetLocked() } }
    private func resetLocked() { player?.stop(); player = nil; sampleRate = nil }

    func receive(_ chunk: RemoteAudioChunk) {
        var failure: String?
        lock.withLock {
            guard active else { return }
            do {
                let samples = try chunk.stereoSamples()
                if sampleRate != chunk.sampleRate {
                    resetLocked()
                    let audio = RadioAudio(sampleRate: Double(chunk.sampleRate), prebufferSeconds: 0.35,
                                           capacitySeconds: 2, equalizer: equalizer)
                    try audio.start()
                    player = audio; sampleRate = chunk.sampleRate
                }
                player?.write(samples, volume: 0.7)
            } catch {
                active = false; equalizer = nil; resetLocked()
                failure = error.localizedDescription
            }
        }
        if let failure { onFailure?(failure) }
    }

    func diagnostics() -> String {
        lock.withLock {
            guard let player, let sampleRate else { return "Buffering live audio…" }
            let stats = player.stats()
            return "Buffer \(stats.queuedFrames * 1000 / sampleRate) ms · gaps \(stats.underruns) · overruns \(stats.overruns)"
        }
    }
}
