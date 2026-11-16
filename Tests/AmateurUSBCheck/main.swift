import Foundation

let rate = 2_048_000.0
let sampleCount = Int(rate / 2)
let offset = Double(ReceiverMode.amateurUSB.tunerOffset)
// A weaker USB signal sits beside a stronger lower sideband and carrier.
let tones: [(frequency: Double, level: Double)] = [
    (700, 0.07), (1_700, 0.06), (-1_100, 0.30), (-2_100, 0.06), (0, 0.16), (6_000, 0.18)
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
func amplitude(at frequency: Double, in voice: [Double]) -> Double {
    let phaseStep = 2 * Double.pi * frequency / 48_000
    var i = 0.0
    var q = 0.0
    for (frame, sample) in voice.enumerated() {
        i += sample * cos(Double(frame) * phaseStep)
        q += sample * sin(Double(frame) * phaseStep)
    }
    return 2 * hypot(i, q) / Double(voice.count)
}

let wanted = min(amplitude(at: 700, in: voice), amplitude(at: 1_700, in: voice))
let unwanted = max(amplitude(at: 1_100, in: voice), amplitude(at: 6_000, in: voice), amplitude(at: 0, in: voice))
precondition(wanted > 0.06, "USB voice too weak: \(wanted)")
precondition(unwanted < wanted / 32, "Lower sideband, carrier, or out-of-band tone leaked: \(unwanted) vs \(wanted)")

var whole = FMDemodulator(mode: .amateurUSB, frequency: 14_300_000)
precondition(whole.process(iq, count: iq.count) == samples, "USB audio discontinuity across input blocks")
print("PASS: 14.300 MHz USB, 48 kHz dual mono, carrier/LSB rejection, USB pitch, and block continuity")

whole.setDeskBandwidth(900)
let narrowed = whole.process(iq, count: iq.count)
let narrowVoice = stride(from: 19_200, to: narrowed.count, by: 2).map { Double(narrowed[$0]) }
let passedTone = amplitude(at: 700, in: narrowVoice)
precondition(narrowed.count == samples.count && passedTone > 0.06)
precondition(amplitude(at: 1_700, in: narrowVoice) < passedTone / 32,
             "Live USB bandwidth adjustment did not reject the adjacent tone")
whole.setDeskBandwidth(nil)
let restored = whole.process(iq, count: iq.count)
let restoredVoice = stride(from: 19_200, to: restored.count, by: 2).map { Double(restored[$0]) }
precondition(amplitude(at: 1_700, in: restoredVoice) > 0.06, "Default USB filter did not recover after changing bandwidth")
print("PASS: live USB narrowing rejects the adjacent tone and resetting restores the default passband")

var lsb = FMDemodulator(mode: .amateurLSB, frequency: 7_200_000)
let lowerSideband = lsb.process(iq, count: iq.count)
let lowerVoice = stride(from: 19_200, to: lowerSideband.count, by: 2).map { Double(lowerSideband[$0]) }
let lowerTone = amplitude(at: 1_100, in: lowerVoice)
let adjacentTone = amplitude(at: 2_100, in: lowerVoice)
precondition(lowerSideband.count == samples.count && lowerTone > 0.10 && adjacentTone > 0.02)
precondition(amplitude(at: 700, in: lowerVoice) < lowerTone / 32 &&
             amplitude(at: 1_700, in: lowerVoice) < lowerTone / 32,
             "Amateur LSB leaked the upper sideband")
lsb.setDeskBandwidth(1_200)
let narrowedLSB = lsb.process(iq, count: iq.count)
let narrowedVoice = stride(from: 19_200, to: narrowedLSB.count, by: 2).map { Double(narrowedLSB[$0]) }
precondition(amplitude(at: 1_100, in: narrowedVoice) > 0.10 &&
             amplitude(at: 2_100, in: narrowedVoice) < adjacentTone / 16,
             "Amateur LSB filter did not narrow on the lower sideband")
print("PASS: Amateur LSB voice pitch, upper sideband rejection, and live passband adjustment")
