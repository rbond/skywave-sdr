import Foundation
var bytes:[UInt8]=[]
for n in 0..<1_024_000 {
    let t=Double(n)/2048000
    let envelope=0.55*(1+0.5*sin(2 * Double.pi * 1000*t))
    // A small carrier offset checks that AM reception does not require exact phase lock.
    let phase=2 * Double.pi * (-126900)*t
    bytes.append(UInt8(max(0,min(255,127.5+127*(envelope*cos(phase)+0.1)))))
    bytes.append(UInt8(max(0,min(255,127.5+127*envelope*sin(phase)))))
}
var receiver=FMDemodulator(mode:.cbAM)
var output:[Float]=[]
for offset in stride(from:0,to:bytes.count,by:131072) {
    let block=Array(bytes[offset..<min(offset+131072,bytes.count)])
    output += receiver.process(block,count:block.count)
}
precondition(output.count==48000,"Incorrect AM output rate")
precondition(stride(from:0,to:output.count,by:2).allSatisfy{output[$0]==output[$0+1]},"AM channel mismatch")
let voice=stride(from:14400,to:output.count,by:2).map{output[$0]}
let crossings=zip(voice,voice.dropFirst()).filter{$0<0 && $1>=0}.count
let frequency=Double(crossings)*48000/Double(voice.count)
let rms=sqrt(voice.reduce(0.0){$0+Double($1*$1)}/Double(voice.count))
precondition(abs(frequency-1000)<5 && rms>0.2 && rms<0.5,"AM tone decode incorrect: \(frequency) Hz, RMS \(rms)")
precondition(!receiver.stereoLocked && receiver.rdsInfo.pi==nil,"AM retained FM metadata")
var whole=FMDemodulator(mode:.cbAM)
precondition(whole.process(bytes,count:bytes.count)==output,"AM block discontinuity")
print("PASS: CB AM offset-tuned envelope demodulation, carrier offset, tone pitch/level, 48 kHz dual mono, block continuity")

var amateur = FMDemodulator(mode: .amateurAM, frequency: 3_885_000)
let amateurAudio = amateur.process(bytes, count: bytes.count)
precondition(amateurAudio.count == output.count, "Incorrect Amateur AM output rate")
let amateurVoice = stride(from: 14_400, to: amateurAudio.count, by: 2).map { amateurAudio[$0] }
let amateurCrossings = zip(amateurVoice, amateurVoice.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
let amateurPitch = Double(amateurCrossings) * 48_000 / Double(amateurVoice.count)
let amateurRMS = sqrt(amateurVoice.reduce(0.0) { $0 + Double($1 * $1) } / Double(amateurVoice.count))
precondition(abs(amateurPitch - 1_000) < 5 && amateurRMS > 0.15, "Amateur AM did not recover the voice tone")
print("PASS: Amateur AM envelope detection and 1 kHz audio with an offset carrier")

precondition(CBChannel.all.count==40 && Set(CBChannel.all.map(\.frequency)).count==40)
precondition(CBChannel.all[0].frequency==26_965_000 && CBChannel.all[39].frequency==27_405_000)
precondition(CBChannel.all[18].frequency==27_185_000 && CBChannel.all[22].frequency==27_255_000 && CBChannel.all[23].frequency==27_235_000 && CBChannel.all[24].frequency==27_245_000,"Nonlinear channel mapping incorrect")
var gate=CBSquelch()
let constant=[Float](repeating:0.5,count:960)
let closed=gate.process(constant,margin:0,threshold:15)
precondition(!gate.open && closed.allSatisfy{$0==0},"Squelch leaks while closed")
let opened=gate.process(constant,margin:20,threshold:15)
precondition(gate.open && opened.first!<opened.last!,"Squelch does not ramp open")
_ = gate.process(constant,margin:13,threshold:15)
precondition(gate.open,"Hysteresis did not hold")
for _ in 0..<10 { _ = gate.process(constant,margin:0,threshold:15) }
precondition(gate.open,"Hang time ended prematurely")
for _ in 0..<20 { _ = gate.process(constant,margin:0,threshold:15) }
precondition(!gate.open,"Squelch did not close")
for _ in 0..<10 { _ = gate.process(constant,margin:0,threshold:0) }
precondition(gate.open,"Squelch off still mutes")
print("PASS: CB channel map, AM output, squelch gate/ramp/hysteresis/hang/off")
