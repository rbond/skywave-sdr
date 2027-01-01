import Foundation
func require(_ ok: Bool, _ message: String) { if !ok { fatalError(message) } }
let ring = AudioSampleBuffer()
var output = [Float](repeating: 1, count: 480)
@discardableResult func pull() -> Bool { output.withUnsafeMutableBufferPointer { ring.render(into: $0.baseAddress!, frames: $0.count) } }
ring.write([Float](repeating: 0.5, count: 4800),volume:0.5)
pull(); require(output.allSatisfy{$0 == 0}, "Must wait for prebuffer")
require(!ring.stats().primed && ring.stats().longestGapFrames == 0, "Startup counted as an underrun gap")
ring.write([Float](repeating: 0.5, count: 2400),volume:0.5)
for _ in 0..<15 { pull(); require(output.allSatisfy{$0 == 0.25}, "Lost or reordered samples") }
require(ring.stats().primed && ring.stats().longestGapFrames == 0, "Draining the queue reported a gap before a missed pull")
pull(); require(ring.stats().underruns == 1, "Missing underrun")
require(!ring.stats().primed && ring.stats().longestGapFrames == 480, "Missed the first silent pull")
for _ in 0..<10 { pull() }; require(ring.stats().underruns == 1,"Counted startup silence as gaps")
require(ring.stats().longestGapFrames == 11 * 480, "An ongoing gap must include all rebuffering pulls")
ring.write([Float](repeating: 0.2, count: 6000),volume:1)
pull()
require(ring.stats().longestGapFrames == 12 * 480 && ring.stats().queuedFrames == 6000,
        "A partial refill ended the gap before audio resumed")
ring.write([Float](repeating: 0.2, count: 1200),volume:1)
pull(); require(output.allSatisfy{$0 == 0.2},"Failed to recover")
require(ring.stats().primed && ring.stats().longestGapFrames == 12 * 480, "Recovery changed the peak gap")
ring.reset()
require(pull() && output.allSatisfy{$0 == 0}, "Stale audio or missing filter reset after retune")
require(!pull(), "Repeated reset of playback filters")
ring.write([Float](repeating: 0, count: 48001),volume:1)
require(ring.stats().overruns == 1,"Missing overrun")
// Simulate 30 seconds with 32 ms producer blocks and 10 ms audio pulls.
let paced = AudioSampleBuffer()
for tick in 0..<3000 {
    if tick % 16 == 0 { for _ in 0..<5 { paced.write([Float](repeating:0.1,count:1536),volume:1) } }
    _ = output.withUnsafeMutableBufferPointer { paced.render(into:$0.baseAddress!,frames:$0.count) }
}
require(paced.stats().underruns == 0 && paced.stats().overruns == 0 && paced.stats().longestGapFrames == 0,
        "Jitter caused loss")
print("PASS: prebuffer, sample order/volume, underrun recovery, retune reset, overflow reporting, 30-second jitter simulation")
let stereo = AudioSampleBuffer(channels:2)
var interleaved: [Float] = []
for _ in 0..<7200 { interleaved += [0.2,-0.4] }
stereo.write(interleaved,volume:0.5)
var left = [Float](repeating:0,count:480), right = left
_ = left.withUnsafeMutableBufferPointer { l in
    right.withUnsafeMutableBufferPointer { r in stereo.render(into:l.baseAddress!,right:r.baseAddress!,frames:480) }
}
require(left.allSatisfy{$0 == 0.1} && right.allSatisfy{$0 == -0.2},"Stereo channel routing failed")
require(stereo.stats().queuedFrames == 6720,"Stereo queue measures samples instead of frames")
print("PASS: independent stereo routing, volume, frame accounting")

// Wrap a stereo history ring and verify replay survives a simultaneous live write.
let replay = AudioSampleBuffer(channels: 2, sampleRate: 4, prebufferSeconds: 0, replaySeconds: 1)
func playback(_ value: Float) -> [Float] {
    replay.write([value, -value], volume: 1)
    var l: Float = 0, r: Float = 0
    replay.render(into: &l, right: &r, frames: 1)
    return [l, r]
}
for i in 1...5 { _ = playback(Float(i) / 10) }
replay.startReplay()
for i in 2...5 {
    let expected = Float(i) / 10
    require(playback(0.8) == [expected, -expected], "Replay history was overwritten or out of order")
}
require(!replay.stats().replaying && playback(0.7) == [0.7, -0.7], "Replay did not return to live")
replay.startReplay()
replay.goLive()
require(playback(0.9) == [0.9, -0.9], "Go Live did not interrupt replay")
replay.reset()
require(replay.stats().historySeconds == 0, "Replay crossed a retune")
print("PASS: stereo replay, ring wrap, return to live and retune reset")

// During an underrun replay may cover a whole pull or just its first frames.
func pullStereo(_ frames: Int) {
    _ = left.withUnsafeMutableBufferPointer { l in
        right.withUnsafeMutableBufferPointer { r in
            replay.render(into: l.baseAddress!, right: r.baseAddress!, frames: frames)
        }
    }
}
for _ in 0..<3 { _ = playback(0.5) }
replay.startReplay()
pullStereo(2)
require(replay.stats().underruns == 1 && replay.stats().longestGapFrames == 0,
        "Replay covered the underrun, so no silent frames were rendered")
pullStereo(3)
require(left.prefix(3).elementsEqual([0.5, 0, 0]) && replay.stats().longestGapFrames == 2,
        "Partial replay should leave exactly two silent stereo frames")
pullStereo(2)
require(replay.stats().longestGapFrames == 4, "Variable-size renders did not extend the same gap")
replay.startReplay()
pullStereo(4)
pullStereo(3)
require(replay.stats().longestGapFrames == 4, "Replay did not break a contiguous gap")
_ = playback(0)
require(replay.stats().primed, "Silent PCM failed to prime the live stream")
pullStereo(2)
require(replay.stats().underruns == 2 && replay.stats().longestGapFrames == 4,
        "Separate underruns were added together across valid silent PCM")
replay.reset()
pullStereo(6)
require(!replay.stats().primed && replay.stats().longestGapFrames == 4,
        "Reset must finish an ongoing gap, preserve the maximum and exclude new startup silence")
print("PASS: priming, contiguous underrun gap lengths, recovery, replay coverage and reset")
