import AVFoundation
import Foundation

/// Public information for a single settled visit. Keep channel descriptions,
/// schedule names, IDs, notes and saved discoveries out of the live feed.
struct LiveMonitor: Encodable, Equatable, Sendable {
    enum State: String, Encodable, Sendable { case hold, rotation }
    enum DC: String, Encodable, Sendable { case off, checking, filtered, shifted }
    let v = 1
    let state: State
    let reliable: Bool
    let dc: DC
    let signalsHz: [UInt32]

    init(state: State, reliable: Bool, dc: DC = .off, signalsHz: [UInt32] = []) {
        self.state = state
        self.reliable = reliable
        self.dc = dc
        self.signalsHz = reliable ? Array(Set(signalsHz.filter { $0 > 0 }.prefix(8))).sorted() : []
    }

    func within(_ frame: RemoteSpectrumFrame) -> Self {
        Self(state: state, reliable: reliable, dc: dc, signalsHz: signalsHz.filter {
            (frame.lowerHz...frame.upperHz).contains(Double($0))
        })
    }
}

/// A local sample. Only the explicitly encoded properties below leave the Mac.
struct LiveReceiverInput: Sendable {
    let frame: RemoteSpectrumFrame
    let timestamp: Date
    let dial: LiveDialBuffer?
    let sampleRate: Int
    let tuneEpoch: Int
    var monitor: LiveMonitor? = nil
    var hdProgram: UInt32? = nil

    var audioAvailable: Bool {
        (8_000...192_000).contains(sampleRate) && dial?.generation == tuneEpoch && dial?.rate == sampleRate
    }
}

enum LiveSlot: String, CaseIterable, Sendable {
    case rtl, rsp

    var title: String { self == .rtl ? "RTL-SDR" : "SDRplay" }
}

enum LiveDestination: String, CaseIterable, Sendable {
    case local = "This Mac"
    case staging = "Staging"
    case production = "Production"

    var host: String {
        switch self {
        case .local: "127.0.0.1:3001"
        case .staging: "dev.skywavelive.com"
        case .production: "skywavelive.com"
        }
    }
    var publisher: URL { URL(string: (self == .local ? "ws://" : "wss://") + host + "/publish")! }
    var dashboard: URL { URL(string: (self == .local ? "http://" : "https://") + host + "/live")! }
}

/// The spectrum fields are the native RemoteSpectrumFrame schema. Sequence
/// belongs to this WebSocket, independent of the radio's own frame counter.
struct LiveSpectrumMessage: Encodable {
    let v = 1
    let type = "spectrum"
    let receiver: String
    let streamId: String
    let sequence: Int
    let timestampMs: Int64
    let frequency: UInt32
    let mode: String
    let lowerHz: Double
    let upperHz: Double
    let levels: Data
    let audioEnabled: Bool
    let monitor: LiveMonitor?

    init(_ input: LiveReceiverInput, slot: LiveSlot, streamID: String, sequence: Int, audio: Bool, monitoring: Bool = false) {
        receiver = slot.rawValue
        streamId = streamID
        self.sequence = sequence
        timestampMs = Int64(input.timestamp.timeIntervalSince1970 * 1000)
        frequency = input.frame.frequency
        mode = input.frame.mode
        lowerHz = input.frame.lowerHz
        upperHz = input.frame.upperHz
        levels = input.frame.levels
        audioEnabled = audio && input.audioAvailable
        monitor = monitoring ? input.monitor?.within(input.frame) : nil
    }
}

enum LiveAudioCodec: String, Encodable, Sendable {
    case mulaw, opus

    var sampleRate: Int { self == .opus ? 48_000 : 8_000 }
    var label: String { self == .opus ? "Opus · 48 kHz stereo" : "μ-law · 8 kHz mono" }

    // Match the exact v1 receiver modes. Narrowband FM stays on the voice path.
    static func isBroadcast(_ mode: String) -> Bool {
        mode == "Broadcast FM" || mode == "HD Radio / IBOC"
    }
}

/// One bounded, timestamped audio message. Compressed byte counts are not durations.
struct LiveAudioBlock: Sendable {
    let codec: LiveAudioCodec
    let timestampMs: Int64
    let frames: Int
    let data: Data

    var duration: Double { Double(frames) / Double(codec.sampleRate) }
}

struct LiveAudioMessage: Encodable {
    let v = 1
    let type = "audio"
    let receiver: String
    let streamId: String
    let sequence: Int
    let timestampMs: Int64
    let frequency: UInt32
    let mode: String
    let codec: LiveAudioCodec
    let sampleRate: Int
    let channels: Int?
    let data: Data

    init(frame: LiveSpectrumMessage, sequence: Int, block: LiveAudioBlock) {
        receiver = frame.receiver
        streamId = frame.streamId
        self.sequence = sequence
        timestampMs = block.timestampMs
        frequency = frame.frequency
        mode = frame.mode
        codec = block.codec
        sampleRate = block.codec.sampleRate
        channels = block.codec == .opus ? 2 : nil
        data = block.data
    }
}

/// Used only on the publisher actor. The converter's filter must never retain
/// samples across a change in source, dial, mode or sharing permission.
final class LiveVoiceEncoder {
    private var converter: AVAudioConverter?
    private var epoch: Int?
    private var frequency: UInt32?
    private var mode: String?
    private(set) var peak: Float = 0

    func reset() {
        converter = nil
        epoch = nil
        peak = 0
    }

    func blocks(_ chunk: LiveDialBuffer.Chunk, for input: LiveReceiverInput, gain: LivePublisherGain) -> [LiveAudioBlock] {
        let sound = encode(chunk.samples, for: input, gain: gain)
        return stride(from: 0, to: sound.count, by: 1_600).map { offset in
            let end = min(sound.count, offset + 1_600)
            return LiveAudioBlock(codec: .mulaw, timestampMs: chunk.timestampMs + Int64(offset / 8),
                frames: end - offset, data: sound.subdata(in: offset..<end))
        }
    }

    func encode(_ samples: [Float], for input: LiveReceiverInput, gain: LivePublisherGain = .init()) -> Data {
        peak = 0
        guard input.audioAvailable, samples.count >= 2, samples.count.isMultiple(of: 2) else { return Data() }
        if epoch != input.tuneEpoch || frequency != input.frame.frequency || mode != input.frame.mode ||
            converter?.inputFormat.sampleRate != Double(input.sampleRate) {
            reset()
            guard let source = AVAudioFormat(standardFormatWithSampleRate: Double(input.sampleRate), channels: 1),
                  let output = AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1) else { return Data() }
            converter = AVAudioConverter(from: source, to: output)
            converter?.primeMethod = .none
            epoch = input.tuneEpoch
            frequency = input.frame.frequency
            mode = input.frame.mode
        }
        let count = samples.count / 2
        guard count <= input.sampleRate * LiveDialBuffer.windowMS / 1_000 else { return Data() }
        guard let converter,
              let pcm = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: AVAudioFrameCount(count)),
              let mono = pcm.floatChannelData?[0],
              let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: 4_096),
              let encoded = output.floatChannelData?[0] else { return Data() }
        var offset = 0
        var monoPeak: Float = 0
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { requested, state in
            let size = min(Int(requested), count - offset)
            guard size > 0 else { state.pointee = .noDataNow; return nil }
            pcm.frameLength = AVAudioFrameCount(size)
            for i in 0..<size {
                let index = (offset + i) * 2
                let value = samples[index] * 0.5 + samples[index + 1] * 0.5
                mono[i] = gain.apply(value, peak: &monoPeak)
            }
            offset += size
            state.pointee = .haveData
            return pcm
        }
        guard status != .error else { reset(); return Data() }
        peak = monoPeak
        return Data((0..<Int(output.frameLength)).map { Self.muLaw(encoded[$0]) })
    }

    /// G.711 μ-law, 16-bit linear input with bias 132 and clip point 32635.
    static func muLaw(_ sample: Float) -> UInt8 {
        let value = sample.isFinite ? Int(max(-1, min(1, sample)) * 32767) : 0
        let magnitude = min(32635, abs(value)) + 132
        let exponent = Int.bitWidth - magnitude.leadingZeroBitCount - 8
        let mantissa = (magnitude >> (exponent + 3)) & 15
        return ~UInt8((value < 0 ? 128 : 0) | (exponent << 4) | mantissa)
    }
}
