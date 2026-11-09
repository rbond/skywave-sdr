import Foundation
let root=FileManager.default.currentDirectoryPath
let library = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : root+"/Vendor/hd-runtime/libskywavehd.dylib"
let receiver = try HDDecoder(libraryPath:library)
let queue = AudioSampleBuffer(channels:2,sampleRate:44100,prebufferSeconds:0.5,capacitySeconds:3)
receiver.onDiscontinuity = { queue.reset() }
var count=0, power=0.0, peak:Float=0
receiver.onAudio = { samples in
    queue.write(samples,volume:1)
    count += samples.count
    for s in samples { power += Double(s*s); peak=max(peak,abs(s)) }
}
let file=try FileHandle(forReadingFrom:URL(fileURLWithPath:root+"/.build/hd-sample.cu8"))
defer { try? file.close() }
let start=Date()
var blocks=0, inputBytes=0, rendered=0
var left=[Float](repeating:0,count:441),right=left
while let bytes=try file.read(upToCount:131072),!bytes.isEmpty {
    try receiver.process(Array(bytes)); blocks += 1; inputBytes += bytes.count
    let target=Int(Double(inputBytes)/2/1488375*44100)
    while rendered+441<=target {
        left.withUnsafeMutableBufferPointer { l in right.withUnsafeMutableBufferPointer { r in queue.render(into:l.baseAddress!,right:r.baseAddress!,frames:441) } }
        rendered += 441
    }
}
let info=receiver.info
print("Station: \(info.station), programs: \(info.programs), lock: \(info.synchronized), decoded frames: \(info.audioFrames), damaged: \(info.damagedFrames), title: \(info.title)")
print("Samples \(count), RMS \(sqrt(power/Double(max(1,count)))), peak \(peak), elapsed \(Date().timeIntervalSince(start)) sec, blocks \(blocks)")
precondition(count>44100 && power>0,"No audible digital audio decoded")
precondition(!info.station.isEmpty,"Station metadata not decoded")
precondition(info.programs.count>1,"Supplemental programs not discovered")
print("PASS: recorded RF -> HD synchronization, program discovery, station metadata and HDC digital audio")

print("Simulated live playback: gaps \(queue.stats().underruns), dropped blocks \(queue.stats().overruns)")
precondition(queue.stats().underruns == 0 && queue.stats().overruns == 0,"HD playback cannot handle decoder bursts")
try file.seek(toOffset:0)
receiver.select(1)
let before=count
while let bytes=try file.read(upToCount:131072),!bytes.isEmpty { try receiver.process(Array(bytes)) }
precondition(count>before,"HD2 program selection did not produce audio")
print("PASS: HD2 switching and live-rate burst buffering")
