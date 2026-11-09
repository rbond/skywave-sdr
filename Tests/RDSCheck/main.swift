import Foundation
func require(_ condition: Bool, _ message: String) { if !condition { fatalError(message) } }
func block(_ data: UInt16, offset: UInt32) -> [Bool] {
    let value = UInt32(data) << 10
    let word = value | (RDSGroupSynchronizer.remainder(value) ^ offset)
    return (0..<26).reversed().map { word & (1 << $0) != 0 }
}
func encode(_ words: [UInt16]) -> [Bool] {
    words.enumerated().flatMap { block($0.element, offset: $0.offset == 2 && words[1] & 0x0800 != 0 ? 0x350 : RDSGroupSynchronizer.offsets[$0.offset]) }
}
let ps = Array("SKYWAVE ".utf8)
var groups: [[UInt16]] = []
for _ in 0..<8 {
    for n in 0..<4 { groups.append([0x1234, UInt16(n), 0, UInt16(ps[2*n]) << 8 | UInt16(ps[2*n+1])]) }
    groups.append([0x1234, 0x2000, 0x4845, 0x4C4C]) // HELL
    groups.append([0x1234, 0x2001, 0x4F0D, 0x2020]) // O CR
}
var bits = groups.flatMap { encode($0) }
var sync = RDSGroupSynchronizer(), decoded: [[UInt16]] = []
for bit in [true,false,true,true,false] + bits { if let group = sync.push(bit) { decoded.append(group) } }
require(decoded == groups,"Group alignment or CRC failed")
var corrupt = encode(groups[0]); corrupt[40].toggle()
var bad = RDSGroupSynchronizer(), accepted = 0
for bit in corrupt { if bad.push(bit) != nil { accepted += 1 } }
require(accepted == 0,"Corrupted block accepted")
var metadata = RDSMetadata()
for group in groups { metadata.accept(group) }
require(metadata.info.station == "SKYWAVE" && metadata.info.text == "HELLO", "Metadata assembly failed")
metadata.accept([0x1234,0x2010,0x4E45,0x570D])
require(metadata.info.text == "NEW", "RadioText AB change failed")
metadata.accept([0x5678,0,0,0x4142]); require(metadata.info.station.isEmpty && metadata.info.text.isEmpty,"PI change retained old text")
let versionB: [UInt16] = [0x1234,0x2800,0x1234,0x410D]
var bSync = RDSGroupSynchronizer(), bDecoded: [UInt16]?
for bit in encode(versionB) { if let group = bSync.push(bit) { bDecoded = group } }
require(bDecoded == versionB,"C-prime CRC failed")
// Independent differential biphase encoder, arbitrary phase, fractional timing and carrier offset.
var symbols: [Float] = [], polarity: Float = 1
for bit in bits { if bit { polarity = -polarity }; symbols += [polarity, -polarity] }
for offset in [0.0, 0.37] {
    var receiver = RDSDecoder()
    let length = Int(Double(bits.count) / 1187.5 * 256000)
    for n in 0..<length {
        let t = Double(n)/256000
        let symbol = Int((t*2375 + offset).rounded(.down))
        let value = symbol < symbols.count ? symbols[symbol] : 0
        let mpx = 0.08 * value * Float(cos(2 * .pi * 57001.5*t + 0.83)) + 0.1 * Float(sin(2 * .pi * 1000*t))
        receiver.push(mpx)
    }
    require(receiver.info.pi == 0x1234 && receiver.info.station == "SKYWAVE" && receiver.info.text == "HELLO", "MPX decode failed at timing \(offset): \(receiver.info)")
}
print("PASS: group alignment, CRC rejection, PS, RadioText AB, PI reset, C-prime, MPX carrier/timing offsets")

var endToEnd = FMDemodulator()
var phase = 0.0
var iq: [UInt8] = []
let total = Int(Double(bits.count)/1187.5*2_048_000)
for n in 0..<total {
    let t = Double(n)/2_048_000
    let k = Int(t*2375)
    let data = k < symbols.count ? Double(symbols[k]) : 0
    let mpx = 0.08*data*cos(2 * .pi * 57000*t+0.4) + 0.1*sin(2 * .pi * 1000*t)
    phase += 2 * .pi * 75000 * mpx / 2_048_000
    iq.append(UInt8(max(0,min(255,127.5+100*cos(phase)))))
    iq.append(UInt8(max(0,min(255,127.5+100*sin(phase)))))
    if iq.count == 131072 { _ = endToEnd.process(iq,count:iq.count); iq.removeAll(keepingCapacity:true) }
}
if !iq.isEmpty { _ = endToEnd.process(iq,count:iq.count) }
require(endToEnd.rdsInfo.station == "SKYWAVE" && endToEnd.rdsInfo.text == "HELLO", "IQ-to-RDS integration failed: \(endToEnd.rdsInfo)")
print("PASS: full quantized IQ -> FM discriminator -> RDS station and text")
