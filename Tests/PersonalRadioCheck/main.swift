import Foundation
let shared=PersonalRadioChannel.shared
precondition(shared.count==22 && Set(shared.map(\.frequency)).count==22)
precondition(shared[0].frequency==462_562_500 && shared[7].frequency==467_562_500 && shared[14].frequency==462_550_000 && shared[21].frequency==462_725_000)
precondition(PersonalRadioChannel.inputs.count==8 && PersonalRadioChannel.inputs[0].frequency==467_550_000 && PersonalRadioChannel.inputs[7].frequency==467_725_000)
precondition(PersonalRadioChannel.murs.map(\.frequency)==[151820000,151880000,151940000,154570000,154600000])
precondition(ReceiverMode.gmrsFM.narrowVoice(at:467562500) && !ReceiverMode.gmrsFM.narrowVoice(at:467575000))
precondition(ReceiverMode.mursFM.narrowVoice(at:151820000) && !ReceiverMode.mursFM.narrowVoice(at:154600000))
precondition(PersonalRadioChannel.railroad.count==91 && Set(PersonalRadioChannel.railroad.map(\.frequency)).count==91)
precondition(PersonalRadioChannel.railroad.first?.id==7 && PersonalRadioChannel.railroad.first?.frequency==160_215_000 && PersonalRadioChannel.railroad.last?.frequency==161_565_000)
precondition(PersonalRadioChannel.railroad.first(where:{$0.id==70})?.frequency==161_160_000)
precondition(ReceiverMode.railroadFM.narrowVoice(at:161_160_000))
let marine = PersonalRadioChannel.marine
precondition(marine.count == 56 && Set(marine.map(\.frequency)).count == marine.count)
precondition(marine.first?.title == "CH 16" && marine.first?.frequency == 156_800_000)
precondition(marine.contains { $0.title == "CH 1022 (22A)" && $0.frequency == 157_100_000 })
precondition(marine.contains { $0.title == "CH 26 Ship" && $0.frequency == 157_300_000 })
precondition(marine.contains { $0.title == "CH 26 Coast" && $0.frequency == 161_900_000 })
precondition(marine.allSatisfy { ![156_525_000, 161_975_000, 162_025_000].contains($0.frequency) })
let marineBands = ActivityService.marine.bands
precondition(marineBands.count == 2 && marineBands.flatMap(\.channels).count == marine.count)
for band in marineBands {
    let center = band.tuneFrequency + ReceiverMode.marineFM.tunerOffset
    let half = ReceiverMode.marineFM.radioRate / 2
    precondition(band.waterfallFrequencies.lowerBound > center - half && band.waterfallFrequencies.upperBound < center + half)
    precondition(band.channels.allSatisfy { abs(Int($0.frequency) - Int(center)) >= 12_500 })
    var snapshot = RadioSnapshot()
    snapshot.tunedFrequency = band.tuneFrequency
    snapshot.tunerOffset = ReceiverMode.marineFM.tunerOffset
    snapshot.activitySpectrum = [Float](repeating: -80, count: 8192)
    let edges = [band.channels.first!, band.channels.last!]
    for channel in edges {
        let bin = 4096 + (Int(channel.frequency) - Int(center)) / 250
        snapshot.activitySpectrum[bin] = -35
    }
    let levels = band.levels(in: snapshot)
    precondition(edges.allSatisfy { (levels[$0.frequency] ?? 0) >= ActivityBand.activeThreshold })
    precondition(band.waterfallRow(in: snapshot).max() == -35)
}
for (mode,frequency) in [(ReceiverMode.frsFM,UInt32(462562500)),(.gmrsFM,462562500),(.gmrsFM,467562500),(.mursFM,151820000),(.mursFM,154600000),(.railroadFM,161160000),(.marineFM,156800000)] {
    let deviation=mode.narrowVoice(at:frequency) ? 1500.0:3000.0
    var phase=0.0, bytes:[UInt8]=[], output:[Float]=[]
    for n in 0..<512000 {
        let t=Double(n)/2048000
        phase += 2 * Double.pi * (-128000+deviation*sin(2 * Double.pi * 1000*t))/2048000
        bytes += [UInt8(max(0,min(255,127.5+100*cos(phase)))),UInt8(max(0,min(255,127.5+100*sin(phase))))]
    }
    var receiver=FMDemodulator(mode:mode,frequency:frequency)
    for offset in stride(from:0,to:bytes.count,by:131072) {
        let chunk=Array(bytes[offset..<min(offset+131072,bytes.count)])
        output += receiver.process(chunk,count:chunk.count)
    }
    precondition(output.count==24000 && output.allSatisfy(\.isFinite),"Invalid audio rate/samples")
    let voice=stride(from:2400,to:output.count,by:2).map{output[$0]}
    let crossings=zip(voice,voice.dropFirst()).filter{$0<0 && $1>=0}.count
    let hz=Double(crossings)*48000/Double(voice.count)
    let rms=sqrt(voice.reduce(0.0){$0+Double($1*$1)}/Double(voice.count))
    precondition(abs(hz-1000)<10 && rms>0.25 && rms<0.6,"FM voice failed: \(mode) \(frequency) \(hz) \(rms)")
    precondition(stride(from:0,to:output.count,by:2).allSatisfy{output[$0]==output[$0+1]},"Channel mismatch")
    precondition(!receiver.stereoLocked && receiver.rdsInfo.pi==nil)
    print("PASS: \(mode.rawValue) \(frequency), \(hz) Hz voice, RMS \(rms)")
}
var meter=[Float](repeating:-80,count:8192); meter[4096] = -10
precondition(VoiceSignalMeter.margin(meter)==0,"DC spur opens FM squelch")
meter[3584] = -35
precondition(VoiceSignalMeter.margin(meter)==45,"Quiet FM carrier not detected")
print("PASS: channel maps, repeater inputs, profile selection, 48 kHz voice and signal screening")
