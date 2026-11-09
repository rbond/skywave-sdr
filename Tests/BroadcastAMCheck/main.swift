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
var receiver=FMDemodulator(mode:.broadcastAM)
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
var whole=FMDemodulator(mode:.broadcastAM)
precondition(whole.process(bytes,count:bytes.count)==output,"AM block discontinuity")
print("PASS: broadcast AM offset-tuned envelope demodulation, carrier offset, tone pitch/level, 48 kHz dual mono, block continuity")
