import Foundation

/// Narrow voice modes: 256 kHz IQ -> 32 kHz IQ -> 48 kHz dual mono.
struct NFMDemodulator {
    let isAM: Bool
    private let deviation: Float
    private let defaultChannelFilter: [Float]
    private var channelFilter: [Float]
    private var sideband: UpperSidebandDetector?
    init(isAM: Bool = false, narrow: Bool = false, personal: Bool = false, sideband: ReceiverSideband? = nil,
         channelBandwidth: Int? = nil) {
        self.isAM=isAM; deviation=narrow ? 2500:5000
        defaultChannelFilter = channelBandwidth.map(Self.channelTaps)
            ?? (narrow ? Self.narrowChannel : personal ? Self.wideChannel : Self.channel)
        channelFilter = defaultChannelFilter
        self.sideband = sideband.map { UpperSidebandDetector(invertQ: $0 == .lower) }
    }

    mutating func setDeskBandwidth(_ bandwidth: Int?) {
        if sideband != nil {
            sideband?.setBandwidth(bandwidth)
        } else {
            channelFilter = bandwidth.map(Self.channelTaps) ?? defaultChannelFilter
        }
    }

    private static func channelTaps(_ bandwidth: Int) -> [Float] {
        FMDemodulator.taps(count: ringSize, cutoff: Double(bandwidth) / 2, rate: 256_000)
    }
    private var carrierLevel: Float = 0
    private var dcInput: Float = 0, dcOutput: Float = 0
    private static let channel = FMDemodulator.taps(count:161, cutoff:8000, rate:256000)
    private static let narrowChannel = FMDemodulator.taps(count:257, cutoff:5000, rate:256000)
    private static let wideChannel = FMDemodulator.taps(count:161, cutoff:10000, rate:256000)
    private static let audio = FMDemodulator.taps(count:65, cutoff:3200, rate:32000)
    private static let ringSize = 513
    private var iRing = [Float](repeating: 0, count: Self.ringSize), qRing = [Float](repeating: 0, count: Self.ringSize)
    private var audioRing = [Float](repeating:0,count:65)
    private var position = 0, audioPosition = 0, decimation = 0, phase = 0
    private var previousI: Float = 0, previousQ: Float = 0, previousAudio: Float = 0
    mutating func push(i: Float, q: Float) -> [Float] {
        iRing[position] = i; qRing[position] = q
        let ringSize = Self.ringSize
        position += 1
        if position == ringSize { position = 0 }
        decimation += 1
        guard decimation == 8 else { return [] }
        decimation = 0
        var real: Float = 0, imag: Float = 0
        var index = position == 0 ? ringSize - 1 : position - 1
        for k in channelFilter.indices {
            real += channelFilter[k]*iRing[index]; imag += channelFilter[k]*qRing[index]
            index = index == 0 ? ringSize - 1 : index - 1
        }
        let sample: Float
        if let audio = sideband?.push(i: real, q: imag) {
            sample = audio
        } else if isAM {
            let magnitude = hypot(real,imag)
            if carrierLevel == 0 { carrierLevel = max(magnitude,0.0001) }
            carrierLevel += Float(1-exp(-1/(32000*0.1)))*(magnitude-carrierLevel)
            let normalized = magnitude/max(carrierLevel,0.0001)-1
            let highpass = normalized-dcInput+Float(exp(-2 * Double.pi * 20/32000))*dcOutput
            dcInput = normalized; dcOutput = highpass
            sample = highpass
        } else {
            sample = atan2(previousI*imag-previousQ*real,previousI*real+previousQ*imag)*Float(32000/(2 * Double.pi * Double(deviation)))
        }
        previousI = real; previousQ = imag
        audioRing[audioPosition] = sample
        audioPosition = (audioPosition+1)%65
        var filtered: Float = 0
        for k in Self.audio.indices { filtered += Self.audio[k]*audioRing[(audioPosition+64-k)%65] }
        var output: [Float] = []
        phase += 48000
        while phase >= 32000 {
            phase -= 32000
            let fraction = Float(phase)/48000
            let value = filtered*(1-fraction)+previousAudio*fraction
            output.append(value); output.append(value)
        }
        previousAudio = filtered
        return output
    }
}

/// Conjugates the I/Q signal for LSB, then extracts the positive-frequency voice sideband.
private struct UpperSidebandDetector {
    private static let count = 321
    private static let rate = 32_000.0
    private static let defaultTaps = makeTaps(bandwidth: 2_700)
    private var taps = Self.defaultTaps
    let invertQ: Bool

    mutating func setBandwidth(_ bandwidth: Int?) {
        taps = bandwidth.map(Self.makeTaps) ?? Self.defaultTaps
    }

    private static func makeTaps(bandwidth: Int) -> (i: [Float], q: [Float]) {
        // Keep the lower edge at 300 Hz to reject carrier leakage.
        let halfWidth = Double(bandwidth) / 2
        let base = FMDemodulator.taps(count: count, cutoff: halfWidth, rate: rate)
        let lowerEdge = Double(ReceiverSideband.upper.passband(width: bandwidth).lowerBound)
        let phaseStep = 2 * Double.pi * (lowerEdge + halfWidth) / rate
        let phases = base.indices.map { Double($0 - count / 2) * phaseStep }
        return (
            zip(base, phases).map { $0 * Float(cos($1)) },
            zip(base, phases).map { $0 * Float(-sin($1)) }
        )
    }
    private var iRing = [Float](repeating: 0, count: Self.count)
    private var qRing = [Float](repeating: 0, count: Self.count)
    private var position = 0
    private var level: Float = 0.004
    private static let attack = Float(1 - exp(-1 / (rate * 0.005)))
    private static let release = Float(1 - exp(-1 / (rate * 0.25)))

    mutating func push(i: Float, q: Float) -> Float {
        iRing[position] = i
        qRing[position] = invertQ ? -q : q
        var index = position
        var sample: Float = 0
        for tap in 0..<Self.count {
            sample += taps.i[tap] * iRing[index] + taps.q[tap] * qRing[index]
            index = index == 0 ? Self.count - 1 : index - 1
        }
        position += 1
        if position == Self.count { position = 0 }

        // Fast attack, slower release, and bounded gain for weak HF signals.
        let magnitude = abs(sample)
        let coefficient = magnitude > level ? Self.attack : Self.release
        level += coefficient * (magnitude - level)
        let gain = 0.25 / max(level, 0.003125)
        return min(0.8, max(-0.8, sample * gain))
    }
}
