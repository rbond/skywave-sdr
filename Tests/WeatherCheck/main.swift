import Foundation
func require(_ ok: Bool,_ message:String) { if !ok { fatalError(message) } }
func tone(_ values:[Float],_ frequency:Double)->Double {
    var i=0.0,q=0.0
    for (n,v) in values.enumerated() { let p=2 * Double.pi * frequency*Double(n)/48000; i += Double(v)*cos(p); q += Double(v)*sin(p) }
    return 2*hypot(i,q)/Double(values.count)
}
var receiver = FMDemodulator(mode:.weather)
var phase=0.0, adjacentPhase=0.0
var bytes:[UInt8]=[], output:[Float]=[]
for n in 0..<1_024_000 {
    let t=Double(n)/2048000
    phase += 2 * Double.pi * 3000*sin(2 * Double.pi * 1000*t)/2048000
    adjacentPhase += 2 * Double.pi * (25000+3000*sin(2 * Double.pi * 1700*t))/2048000
    let i=0.7*cos(phase)+0.2*cos(adjacentPhase), q=0.7*sin(phase)+0.2*sin(adjacentPhase)
    bytes.append(UInt8(max(0,min(255,127.5+127*i))))
    bytes.append(UInt8(max(0,min(255,127.5+127*q))))
}
for offset in stride(from:0,to:bytes.count,by:131072) {
    let block=Array(bytes[offset..<min(offset+131072,bytes.count)])
    output += receiver.process(block,count:block.count)
}
require(output.count == 48000,"Wrong weather output rate")
require(stride(from:0,to:output.count,by:2).allSatisfy{output[$0] == output[$0+1]},"Weather not dual mono")
let audio=stride(from:4800,to:output.count,by:2).map{output[$0]}
let wanted=tone(audio,1000), adjacent=tone(audio,1700)
require(wanted>0.4 && wanted<0.7,"Weather tone gain/pitch incorrect: \(wanted)")
require(20*log10(wanted/max(1e-9,adjacent))>25,"Adjacent-channel interference")
require(!receiver.stereoLocked && receiver.rdsInfo.pi == nil,"Weather mode decoding broadcast metadata")
var whole=FMDemodulator(mode:.weather)
require(whole.process(bytes,count:bytes.count)==output,"Weather decoder loses state at USB boundaries")
print("PASS: weather IQ -> 48 kHz dual mono, pitch/level, adjacent-channel rejection, block continuity, no stale FM metadata")
