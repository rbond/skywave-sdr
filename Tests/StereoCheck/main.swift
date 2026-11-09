import Foundation
func require(_ value: Bool, _ message: String) { if !value { fatalError(message) } }
func amplitude(_ samples: [Float], _ hz: Double) -> Double {
    var real = 0.0, imag = 0.0
    for (n,sample) in samples.enumerated() { let phase = 2 * Double.pi * hz * Double(n)/48000; real += Double(sample)*cos(phase); imag += Double(sample)*sin(phase) }
    return 2*hypot(real,imag)/Double(samples.count)
}
for offset in [0.0, 2.0, -2.0] {
    var stereo = FMStereoDecoder()
    var left: [Float] = [], right: [Float] = []
    for n in 0..<512000 {
        let t = Double(n)/256000
        let l = 0.3*sin(2 * .pi * 1000*t), r = 0.3*sin(2 * .pi * 2300*t)
        let phase = 2 * Double.pi * (19000+offset)*t + 0.7
        let mpx = 0.5*(l+r) + 0.5*(l-r)*sin(2*phase) + 0.09*sin(phase)
        if let frame = stereo.push(Float(mpx)), n > 256000 { left.append(frame.left); right.append(frame.right) }
    }
    require(stereo.stereoLocked,"Pilot failed to lock: \(offset)")
    let lSeparation = 20*log10(amplitude(left,1000)/max(1e-9,amplitude(right,1000)))
    let rSeparation = 20*log10(amplitude(right,2300)/max(1e-9,amplitude(left,2300)))
    print("Pilot offset \(offset) Hz: left separation \(lSeparation), right \(rSeparation) dB")
    require(lSeparation > 25 && rSeparation > 25, "Insufficient channel separation")
    stereo.forceMono = true
    var last = StereoFrame(left:0,right:0)
    for n in 0..<256000 { if let frame = stereo.push(Float(0.1*sin(2 * .pi * 1000*Double(n)/256000))) { last = frame } }
    require(!stereo.stereoLocked,"Pilot loss did not fall back")
    require(abs(last.left-last.right)<0.00001,"Mono fallback did not converge")
}
print("PASS: stereo channel separation, pilot frequency offsets, loss-of-pilot mono fallback")
// Exercise the actual quantized USB IQ path, including the RF filter and FM discriminator.
var demod = FMDemodulator(), iq: [UInt8] = [], output: [Float] = []
var phase = 0.0
for n in 0..<4_096_000 {
    let t = Double(n)/2_048_000
    let l = 0.25*sin(2 * .pi * 1000*t), r = 0.25*sin(2 * .pi * 2300*t)
    let pilot = 2 * Double.pi * 19000*t + 0.4
    let mpx = 0.5*(l+r)+0.5*(l-r)*sin(2*pilot)+0.09*sin(pilot)
    phase += 2 * Double.pi * 75000*mpx/2_048_000
    iq.append(UInt8(max(0,min(255,127.5+100*cos(phase)))))
    iq.append(UInt8(max(0,min(255,127.5+100*sin(phase)))))
    if iq.count == 131072 { output += demod.process(iq,count:iq.count); iq.removeAll(keepingCapacity:true) }
}
if !iq.isEmpty { output += demod.process(iq,count:iq.count) }
let l = stride(from:96000,to:output.count,by:2).map { output[$0] }
let r = stride(from:96001,to:output.count,by:2).map { output[$0] }
let separation = 20*log10(amplitude(l,1000)/max(1e-9,amplitude(r,1000)))
require(demod.stereoLocked && separation > 25,"IQ-to-stereo separation failed: \(separation)")
print("PASS: full IQ-to-stereo path, separation \(separation) dB")
