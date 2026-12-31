import AVFoundation
import Foundation

/// Owned by one publisher actor for one uninterrupted broadcast. Apple’s
/// converter keeps the HD Radio resampler and Opus predictor continuous across
/// polls. Only an incomplete 20 ms PCM packet survives between calls.
final class LiveStereoEncoder {
    private static let framesPerPacket = 960
    private let converter: AVAudioConverter
    private let pcm: AVAudioPCMBuffer
    private let compressed: AVAudioCompressedBuffer
    private let rate: Int
    private var firstSampleMs: Int64 = 0
    // Carry the peak of a partial packet with its PCM. Only report samples
    // actually supplied to the converter, even across a live gain change.
    private var pendingPeaks = SIMD2<Float>.zero
    private(set) var peaks = SIMD2<Float>.zero

    init?(rate: Int) {
        guard rate == 44_100 || rate == 48_000,
              let source = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2),
              let pcm = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(rate / 50))
        else { return nil }
        var description = AudioStreamBasicDescription()
        description.mFormatID = kAudioFormatOpus
        description.mSampleRate = 48_000
        description.mChannelsPerFrame = 2
        description.mFramesPerPacket = UInt32(Self.framesPerPacket)
        guard let opus = AVAudioFormat(streamDescription: &description),
              let converter = AVAudioConverter(from: source, to: opus) else { return nil }
        converter.primeMethod = .none
        // Keep airtime predictable on busy stations. At 96 kb/s each 20 ms
        // packet occupies 240 bytes before its two-byte length prefix.
        converter.bitRateStrategy = AVAudioBitRateStrategy_Constant
        converter.bitRate = 96_000
        self.rate = rate
        self.pcm = pcm
        self.converter = converter
        compressed = AVAudioCompressedBuffer(format: opus, packetCapacity: 1,
            maximumPacketSize: converter.maximumOutputPacketSize)
    }

    var pendingDuration: Double { Double(pcm.frameLength) / Double(rate) }

    /// Do not join the two sides of a gap, even if the receiver hasn't retuned.
    func interrupted(by chunk: LiveDialBuffer.Chunk) -> Bool {
        if chunk.discardedFrames != 0 { return true }
        guard firstSampleMs != 0, !chunk.samples.isEmpty else { return false }
        let expected = firstSampleMs + Int64(pcm.frameLength) * 1_000 / Int64(rate)
        return abs(chunk.timestampMs - expected) > 100
    }

    /// Each v1 message contains up to ten length-prefixed, raw 20 ms packets.
    /// nil means the system encoder failed, [] means more PCM is needed.
    func blocks(_ chunk: LiveDialBuffer.Chunk, gain: LivePublisherGain = .init()) -> [LiveAudioBlock]? {
        peaks = .zero
        let samples = chunk.samples
        let count = samples.count / 2
        guard samples.count.isMultiple(of: 2), count <= rate * LiveDialBuffer.windowMS / 1_000,
              let channels = pcm.floatChannelData else { return nil }
        if pcm.frameLength == 0 { firstSampleMs = chunk.timestampMs }
        var offset = 0
        var blocks: [LiveAudioBlock] = []
        var bytes = Data()
        var packets = 0
        var timestamp = firstSampleMs
        func flush() {
            guard packets > 0 else { return }
            blocks.append(LiveAudioBlock(codec: .opus, timestampMs: timestamp,
                frames: packets * Self.framesPerPacket, data: bytes))
            timestamp += Int64(packets * 20)
            packets = 0
            bytes = Data()
        }
        while offset < count {
            let start = Int(pcm.frameLength)
            let length = min(Int(pcm.frameCapacity) - start, count - offset)
            pcm.frameLength += AVAudioFrameCount(length)
            for channel in 0..<2 {
                let output = channels[channel]
                var peak = pendingPeaks[channel]
                for i in 0..<length {
                    let value = samples[(offset + i) * 2 + channel]
                    output[start + i] = gain.apply(value, peak: &peak)
                }
                pendingPeaks[channel] = peak
            }
            offset += length
            guard pcm.frameLength == pcm.frameCapacity else { continue }
            guard encodePacket() else { return nil }
            peaks = pointwiseMax(peaks, pendingPeaks)
            pendingPeaks = .zero
            let size = Int(compressed.byteLength)
            if packets == 10 || bytes.count + 2 + size > 5_500 { flush() }
            bytes.append(UInt8(size >> 8))
            bytes.append(UInt8(size & 255))
            bytes.append(compressed.data.assumingMemoryBound(to: UInt8.self), count: size)
            packets += 1
            pcm.frameLength = 0
            firstSampleMs += 20
        }
        flush()
        return blocks
    }

    private func encodePacket() -> Bool {
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: compressed, error: &error) { [pcm] requested, state in
            guard !supplied, requested == pcm.frameLength else {
                state.pointee = .noDataNow
                return nil
            }
            supplied = true
            state.pointee = .haveData
            return pcm
        }
        return status == .haveData && supplied && compressed.packetCount == 1 &&
            (1...1_275).contains(compressed.byteLength)
    }
}
