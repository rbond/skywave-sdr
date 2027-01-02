import Foundation

/// Called directly from the connection's worker queue. Audio has its own state
/// and sample buffer; neither SwiftUI invalidation nor spectrum drawing feeds it.
final class RemoteAudioPlayback: @unchecked Sendable {
    private let lock = NSLock()
    private var active = false
    private var player: RadioAudio?
    private var equalizer: PlaybackEqualizerControls?
    private var sampleRate: Int?
    #if os(iOS)
    private var sstv: AsyncStream<SSTVAudioBlock>.Continuation?

    func setSSTVInput(_ input: AsyncStream<SSTVAudioBlock>.Continuation?) {
        lock.withLock {
            sstv?.finish()
            sstv = input
        }
    }
    #endif
    #if !os(tvOS)
    private var monitor = RemoteAudioMonitor()
    #endif
    var onFailure: (@Sendable (String) -> Void)?

    func setActive(_ value: Bool, equalizer: PlaybackEqualizerControls? = nil) {
        lock.withLock {
            if !value || self.equalizer !== equalizer { resetLocked() }
            active = value
            self.equalizer = value ? equalizer : nil
        }
    }
    func reset() { lock.withLock { resetLocked() } }
    private func resetLocked() {
        #if os(iOS)
        // Never join two tunings or sample rates into one picture.
        if player != nil {
            sstv?.finish()
            sstv = nil
        }
        #endif
        player?.stop()
        player = nil
        sampleRate = nil
        #if !os(tvOS)
        monitor = RemoteAudioMonitor()
        #endif
    }

    func receive(_ chunk: RemoteAudioChunk) {
        var failure: String?
        lock.withLock {
            guard active else { return }
            #if !os(tvOS)
            let receivedAt = Date()
            let arrival = ProcessInfo.processInfo.systemUptime
            #endif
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
                #if os(iOS)
                if let sstv {
                    SSTVAudioBlock(samples: samples, rate: Double(chunk.sampleRate), sequence: chunk.sequence,
                                   stereo: true).send(to: sstv)
                }
                #endif
                #if !os(tvOS)
                if let player {
                    monitor.record(chunk, samples: samples, stats: player.stats(), now: arrival, receivedAt: receivedAt)
                }
                #endif
            } catch {
                active = false; equalizer = nil; resetLocked()
                failure = error.localizedDescription
            }
        }
        if let failure { onFailure?(failure) }
    }

    #if !os(tvOS)
    func liveDiagnostics(outputLatency: TimeInterval) -> RemoteAudioDiagnostics? {
        // A redraw can skip a frame if the worker is starting or feeding the player.
        guard lock.try() else { return nil }
        defer { lock.unlock() }
        guard active, let player else { return RemoteAudioDiagnostics() }
        return monitor.snapshot(stats: player.stats(), now: ProcessInfo.processInfo.systemUptime,
                                outputLatency: outputLatency)
    }
    #endif

    func diagnostics() -> String {
        lock.withLock {
            guard let player, let sampleRate else { return "Buffering live audio…" }
            let stats = player.stats()
            return "Buffer \(stats.queuedFrames * 1000 / sampleRate) ms · gaps \(stats.underruns) · overruns \(stats.overruns)"
        }
    }
}
