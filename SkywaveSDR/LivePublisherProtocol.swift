import AVFoundation
import Foundation

/// A local sample. Only the explicitly encoded properties below leave the Mac.
struct LiveReceiverInput: Sendable {
    let frame: RemoteSpectrumFrame
    let timestamp: Date
    let audio: [Float]
    let sampleRate: Int
    let audioAvailable: Bool
    let tuneEpoch: Int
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

    init(_ input: LiveReceiverInput, slot: LiveSlot, streamID: String, sequence: Int, audio: Bool) {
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
    }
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
    let codec = "mulaw"
    let sampleRate = 8_000
    let data: Data
}

/// Used only on the publisher actor. The converter's filter must never retain
/// samples across a change in source, dial, mode or sharing permission.
final class LiveVoiceEncoder {
    private var converter: AVAudioConverter?
    private var epoch: Int?
    private var frequency: UInt32?
    private var mode: String?

    func reset() {
        converter = nil
        epoch = nil
    }

    func encode(_ input: LiveReceiverInput) -> Data {
        guard input.audioAvailable, input.audio.count >= 2,
              (8_000...192_000).contains(input.sampleRate) else { return Data() }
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
        // Bound conversion to the most recent quarter second of interleaved stereo.
        let count = min(input.sampleRate / 4, input.audio.count / 2)
        let first = input.audio.count / 2 - count
        guard let converter,
              let pcm = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: AVAudioFrameCount(count)),
              let mono = pcm.floatChannelData?[0],
              let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: 2_048),
              let samples = output.floatChannelData?[0] else { return Data() }
        var offset = 0
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { requested, state in
            let size = min(Int(requested), count - offset)
            guard size > 0 else { state.pointee = .noDataNow; return nil }
            pcm.frameLength = AVAudioFrameCount(size)
            for i in 0..<size {
                let index = (first + offset + i) * 2
                let value = (input.audio[index] + input.audio[index + 1]) * 0.5
                mono[i] = value.isFinite ? max(-1, min(1, value)) : 0
            }
            offset += size
            state.pointee = .haveData
            return pcm
        }
        guard status != .error else { reset(); return Data() }
        return Data((0..<Int(output.frameLength)).map { Self.muLaw(samples[$0]) })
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
