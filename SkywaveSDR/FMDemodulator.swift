import Foundation

/// Stateful stereo wideband FM: 2.048 MHz IQ -> 256 kHz channel -> 48 kHz audio.
struct FMDemodulator {
    static func taps(count: Int, cutoff: Double, rate: Double) -> [Float] {
        let middle = Double(count - 1) / 2
        var result = (0..<count).map { i -> Float in
            let x = Double(i) - middle
            let sinc = x == 0 ? 2 * cutoff / rate : sin(2 * .pi * cutoff / rate * x) / (.pi * x)
            return Float(sinc * (0.54 - 0.46 * cos(2 * .pi * Double(i) / Double(count - 1))))
        }
        let sum = result.reduce(0, +)
        for i in result.indices { result[i] /= sum }
        return result
    }
    let mode: ReceiverMode
    init(mode: ReceiverMode = .broadcastFM, frequency: UInt32 = 0, channelOffsetHz: Int? = nil) {
        self.mode = mode
        if let channelOffsetHz {
            // Offline channel selection. Mix the candidate back to baseband
            // before decimation without requantizing weak I/Q to 8 bits.
            mixer = Self.oscillator(cycles: -channelOffsetHz / Self.mixerStepHz, length: 16_384)
        } else {
            mixer = mode.tunerOffset == 0 ? [] : Self.deskMixer
        }
        narrow = NFMDemodulator(isAM: mode.isAM, narrow: mode.narrowVoice(at: frequency),
                                 personal: mode.isPersonalFM, sideband: mode.sideband,
                                 channelBandwidth: mode == .amateurAM || mode == .shortwaveAM
                                    ? mode.defaultDeskBandwidth(at: frequency) : nil)
    }
    private var blanker = ImpulseNoiseBlanker()
    mutating func setListeningFilters(_ settings: ListeningFilterSettings) {
        blanker.configure(settings, rate: 2_048_000)
    }
    private var narrow = NFMDemodulator()
    private var rds = RDSDecoder()
    var rdsInfo: RDSInfo { rds.info }
    private static let defaultChannel = taps(count: 161, cutoff: 100_000, rate: 2_048_000)
    private var channel = Self.defaultChannel

    mutating func setDeskBandwidth(_ bandwidth: Int?) {
        if mode == .broadcastFM {
            channel = bandwidth.map { Self.taps(count: 161, cutoff: Double($0) / 2, rate: 2_048_000) }
                ?? Self.defaultChannel
        } else {
            narrow.setDeskBandwidth(bandwidth)
        }
    }
    private var stereo = FMStereoDecoder()
    var forceMono: Bool { get { stereo.forceMono } set { stereo.forceMono = newValue } }
    var stereoLocked: Bool { mode == .broadcastFM && stereo.stereoLocked }
    private var iRing = [Float](repeating: 0, count: 161)
    private var qRing = [Float](repeating: 0, count: 161)
    private var position = 0, phase = 0, mixerPhase = 0
    // The live Desk still uses its 16-sample, +128 kHz oscillator. A separate
    // decoder can select any half-bin of the 8192-point discovery waterfall.
    private let mixer: [SIMD2<Float>]
    static let mixerStepHz = 2_048_000 / 16_384
    private static let deskMixer = oscillator(cycles: 1, length: 16)
    private static func oscillator(cycles: Int, length: Int) -> [SIMD2<Float>] {
        (0..<length).map {
            let angle = 2 * Double.pi * Double(cycles * $0) / Double(length)
            return SIMD2(Float(cos(angle)), Float(sin(angle)))
        }
    }
    private var previousI: Float = 0, previousQ: Float = 0
    mutating func process(_ bytes: [UInt8], count: Int) -> [Float] {
        var output: [Float] = []
        output.reserveCapacity(count / 40)
        for index in stride(from: 0, to: count - 1, by: 2) {
            let (real, imag) = blanker.process(i: (Float(bytes[index]) - 127.5) / 128,
                                                q: (Float(bytes[index+1]) - 127.5) / 128)
            if !mixer.isEmpty {
                let c = mixer[mixerPhase].x, s = mixer[mixerPhase].y
                iRing[position] = real*c-imag*s; qRing[position] = real*s+imag*c
                mixerPhase = (mixerPhase + 1) & (mixer.count - 1)
            } else { iRing[position] = real; qRing[position] = imag }
            position = (position + 1) % 161
            phase += 1
            if phase != 8 { continue }
            phase = 0
            var i: Float = 0, q: Float = 0
            for k in channel.indices {
                let p = (position + 160 - k) % 161
                i += channel[k] * iRing[p]; q += channel[k] * qRing[p]
            }
            if mode == .weather || mode.isAM || mode.isPersonalFM || mode.sideband != nil {
                output.append(contentsOf: narrow.push(i:i,q:q))
                continue
            }
            let cross = previousI*q - previousQ*i
            let dot = previousI*i + previousQ*q
            let sample = atan2(cross, dot) * Float(256_000 / (2 * Double.pi * 75_000))
            previousI = i; previousQ = q
            rds.push(sample)
            if let frame = stereo.push(sample) {
                output.append(frame.left); output.append(frame.right)
            }
        }
        return output
    }
}
