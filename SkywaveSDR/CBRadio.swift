import Foundation

struct CBChannel: Identifiable {
    let id: Int
    let frequency: UInt32
    var label: String { String(format:"%.3f MHz",Double(frequency)/1_000_000) }
    static let all: [CBChannel] = {
        let khz: [UInt32] = [26965,26975,26985,27005,27015,27025,27035,27055,27065,27075,27085,27105,27115,27125,27135,27155,27165,27175,27185,27205,27215,27225,27255,27235,27245,27265,27275,27285,27295,27305,27315,27325,27335,27345,27355,27365,27375,27385,27395,27405]
        return khz.enumerated().map { CBChannel(id:$0.offset+1,frequency:$0.element*1000) }
    }()
}
/// Shared by the 48 kHz stereo listening modes. Hold short speech gaps, then
/// fade both channels together. A low threshold must still release on silence.
struct CBSquelch {
    private(set) var open = false
    private var hangFrames = 0
    private var gain: Float = 0
    mutating func process(_ samples: [Float], margin: Float, threshold: Float) -> [Float] {
        if threshold <= 0 {
            open = true
            gain = 1
            hangFrames = 0
            return samples
        }
        let frames = samples.count / 2
        let release = max(threshold * 0.5, threshold - 3)
        if margin >= threshold || (open && hangFrames > 0 && margin >= release) {
            open = true
            hangFrames = 12_000
        } else {
            hangFrames = max(0, hangFrames - frames)
            open = hangFrames > 0
        }
        if open && gain == 1 { return samples }
        if !open && gain == 0 { return Array(repeating: 0, count: samples.count) }
        let target: Float = open ? 1 : 0
        var output = samples
        for frame in 0..<frames {
            gain += 0.004 * (target - gain)
            if abs(target - gain) < 0.00001 { gain = target }
            output[frame * 2] *= gain
            output[frame * 2 + 1] *= gain
        }
        return output
    }
}
