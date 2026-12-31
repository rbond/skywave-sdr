import AVFoundation

/// The audio engine pulls samples at its own cadence instead of scheduling USB-sized buffers.
final class RadioAudio {
    private let engine: AVAudioEngine
    private let samples: AudioSampleBuffer
    private var source: AVAudioSourceNode?
    init(sampleRate: Double = 48_000, replaySeconds: Int = 0,
         prebufferSeconds: Double? = nil, capacitySeconds: Int? = nil,
         equalizer: PlaybackEqualizerControls? = nil, engine: AVAudioEngine = AVAudioEngine()) {
        self.engine = engine
        samples = AudioSampleBuffer(channels: 2, sampleRate: Int(sampleRate),
            prebufferSeconds: prebufferSeconds ?? (sampleRate == 44_100 ? 0.5 : 0.15),
            capacitySeconds: capacitySeconds ?? (sampleRate == 44_100 ? 3 : 1), replaySeconds: replaySeconds)
        let buffer = samples
        let filter = equalizer.map { PlaybackEqualizerFilter(sampleRate: sampleRate, controls: $0) }
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        let node = AVAudioSourceNode(format: format) { _, _, frames, audioBuffers in
            let buffers = UnsafeMutableAudioBufferListPointer(audioBuffers)
            if buffers.count == 2, let left = buffers[0].mData?.assumingMemoryBound(to: Float.self),
               let right = buffers[1].mData?.assumingMemoryBound(to: Float.self) {
                if buffer.render(into: left, right: right, frames: Int(frames)) { filter?.reset() }
                filter?.process(left: left, right: right, frames: Int(frames))
            }
            return noErr
        }
        source = node
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
    }
    func start() throws { try engine.start() }
    func stop() { engine.stop(); samples.reset() }
    func flush() { samples.reset() }
    func write(_ audio: [Float], volume: Float) { samples.write(audio, volume: volume) }
    func setPlaybackVolume(_ volume: Float) { engine.mainMixerNode.outputVolume = max(0, min(1, volume)) }
    func enableReplay() { samples.enableReplay(seconds: 60) }
    func startReplay() { samples.startReplay() }
    func goLive() { samples.goLive() }
    func stats() -> AudioBufferStats { samples.stats() }
}
