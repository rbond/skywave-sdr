import Foundation

let rate = 2_048_000.0
let sampleCount = Int(rate / 2)
let offset = Double(ReceiverMode.amateurUSB.tunerOffset)
// A weaker USB signal sits beside a stronger lower sideband and carrier.
let tones: [(frequency: Double, level: Double)] = [
    (700, 0.07), (1_700, 0.06), (-1_100, 0.35), (0, 0.16), (6_000, 0.18)
]
var iq: [UInt8] = []
iq.reserveCapacity(sampleCount * 2)
func quantize(_ sample: Double) -> UInt8 {
    UInt8(max(0, min(255, (127.5 + 127 * sample).rounded())))
}
for frame in 0..<sampleCount {
    let time = Double(frame) / rate
    var i = 0.06
    var q = -0.05
    for tone in tones {
        let phase = 2 * Double.pi * (tone.frequency - offset) * time
        i += tone.level * cos(phase)
        q += tone.level * sin(phase)
    }
    iq.append(quantize(i))
    iq.append(quantize(q))
}

var receiver = FMDemodulator(mode: .amateurUSB, frequency: 14_300_000)
var samples: [Float] = []
for start in stride(from: 0, to: iq.count, by: 131_072) {
    let block = Array(iq[start..<min(start + 131_072, iq.count)])
    samples += receiver.process(block, count: block.count)
}
precondition(samples.count == 48_000 && samples.allSatisfy(\.isFinite), "USB audio rate or samples are invalid")
precondition(stride(from: 0, to: samples.count, by: 2).allSatisfy { samples[$0] == samples[$0 + 1] })
precondition(!receiver.stereoLocked && receiver.rdsInfo.pi == nil)

let voice = stride(from: 19_200, to: samples.count, by: 2).map { Double(samples[$0]) }
func amplitude(at frequency: Double) -> Double {
    let phaseStep = 2 * Double.pi * frequency / 48_000
    var i = 0.0
    var q = 0.0
    for (frame, sample) in voice.enumerated() {
        i += sample * cos(Double(frame) * phaseStep)
        q += sample * sin(Double(frame) * phaseStep)
    }
    return 2 * hypot(i, q) / Double(voice.count)
}

let wanted = min(amplitude(at: 700), amplitude(at: 1_700))
let unwanted = max(amplitude(at: 1_100), amplitude(at: 6_000), amplitude(at: 0))
precondition(wanted > 0.06, "USB voice too weak: \(wanted)")
precondition(unwanted < wanted / 32, "Lower sideband, carrier, or out-of-band tone leaked: \(unwanted) vs \(wanted)")

var whole = FMDemodulator(mode: .amateurUSB, frequency: 14_300_000)
precondition(whole.process(iq, count: iq.count) == samples, "USB audio discontinuity across input blocks")
print("PASS: 14.300 MHz USB, 48 kHz dual mono, carrier/LSB rejection, USB pitch, and block continuity")
