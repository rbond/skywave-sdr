import Foundation

/// Bell 202 AFSK demodulator for the native 48 kHz FM audio stream.
final class APRSDecoder: @unchecked Sendable {
    static let frequency: UInt32 = 144_390_000
    private static let tones = (0..<60).map { index -> (Float, Float, Float, Float) in
        let phase = Double(index) * 2 * .pi / 12_000
        return (Float(cos(phase * 1200)), Float(sin(phase * 1200)),
                Float(cos(phase * 2200)), Float(sin(phase * 2200)))
    }

    private struct Correlation {
        var markI: Float = 0, markQ: Float = 0, spaceI: Float = 0, spaceQ: Float = 0
    }
    private var decimationPhase = 0
    private var clock = 0
    private var position = 0
    private var history = Array(repeating: Correlation(), count: 10)
    private var sum = Correlation()
    private var paths = Array(repeating: HDLCFrameDecoder(requireTraining: false), count: 10)
    private var lastFrame: [UInt8] = []
    private var lastTime = Date.distantPast
    private let onPacket: @Sendable (APRSPacket) -> Void

    init(onPacket: @escaping @Sendable (APRSPacket) -> Void) { self.onPacket = onPacket }

    func append(_ stereo: [Float], endingAt time: Date) {
        let frames = stereo.count / 2
        for frame in stride(from: decimationPhase, to: frames, by: 4) {
            let input = stereo[frame * 2]
            let sample = input.isFinite ? input : 0
            let (mi, mq, si, sq) = Self.tones[clock]
            let next = Correlation(markI: sample * mi, markQ: sample * mq, spaceI: sample * si, spaceQ: sample * sq)
            let previous = history[position]
            history[position] = next
            position = (position + 1) % 10
            sum.markI += next.markI - previous.markI
            sum.markQ += next.markQ - previous.markQ
            sum.spaceI += next.spaceI - previous.spaceI
            sum.spaceQ += next.spaceQ - previous.spaceQ
            let markPower = sum.markI * sum.markI + sum.markQ * sum.markQ
            let spacePower = sum.spaceI * sum.spaceI + sum.spaceQ * sum.spaceQ
            if let decoded = paths[clock % 10].push(mark: markPower > spacePower),
               decoded != lastFrame || abs(time.timeIntervalSince(lastTime)) > 0.12,
               let packet = APRSPacket(ax25: decoded, time: time) {
                lastFrame = decoded
                lastTime = time
                onPacket(packet)
            }
            clock = (clock + 1) % 60
        }
        decimationPhase = (decimationPhase + 4 - frames % 4) % 4
    }
}
