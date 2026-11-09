import Foundation

struct StereoFrame { var left: Float; var right: Float }

/// Pilot-locked 38 kHz difference-channel recovery and matched sum/difference filters.
struct FMStereoDecoder {
    var forceMono = false
    private(set) var stereoLocked = false
    private static let filter = FMDemodulator.taps(count: 193, cutoff: 15_000, rate: 256_000)
    private var sumRing = [Float](repeating: 0, count: 193)
    private var differenceRing = [Float](repeating: 0, count: 193)
    private var position = 0, outputPhase = 0, pilotClock = 0, confidence = 0
    private var phase = 0.0, correction = 0.0
    private var pilotI = [Double](repeating: 0, count: 3)
    private var pilotQ = [Double](repeating: 0, count: 3)
    private var sumDeemphasis: Float = 0, differenceDeemphasis: Float = 0, blend: Float = 0
    mutating func push(_ sample: Float) -> StereoFrame? {
        let sinPhase = sin(phase), cosPhase = cos(phase)
        var i = Double(sample)*cosPhase, q = Double(sample)*sinPhase
        let alpha = 1 - exp(-2 * Double.pi * 200 / 256_000)
        for k in 0..<3 {
            pilotI[k] += alpha*(i-pilotI[k]); pilotQ[k] += alpha*(q-pilotQ[k])
            i = pilotI[k]; q = pilotQ[k]
        }
        pilotClock += 1
        if pilotClock == 64 {
            pilotClock = 0
            let error = atan2(i,q)
            let amplitude = hypot(i,q)*2
            if amplitude > 0.025 {
                correction = max(-0.094, min(0.094, correction+0.000025*error))
                phase += 0.01*error
            }
            if amplitude > 0.025 && abs(error) < 0.20 { confidence = min(2000,confidence+1) }
            else { confidence = max(0,confidence-4) }
            if confidence >= 800 { stereoLocked = true }
            if confidence < 200 { stereoLocked = false }
        }
        // The standard's pilot and difference subcarrier share positive-going zero crossings.
        let difference = sample * Float(2 * sin(2*phase))
        phase += 2 * Double.pi * 19_000 / 256_000 + correction/64
        if phase >= 2 * Double.pi { phase -= 2 * Double.pi }
        if phase < 0 { phase += 2 * Double.pi }
        let deemphasis = Float(1-exp(-1/(256_000*75e-6)))
        sumDeemphasis += deemphasis*(sample-sumDeemphasis)
        differenceDeemphasis += deemphasis*(difference-differenceDeemphasis)
        sumRing[position] = sumDeemphasis
        differenceRing[position] = differenceDeemphasis
        position = (position+1)%193
        outputPhase += 48_000
        guard outputPhase >= 256_000 else { return nil }
        outputPhase -= 256_000
        let fraction = Float(outputPhase)/48_000
        var sum: Float = 0, differenceAudio: Float = 0
        for k in Self.filter.indices {
            let a = (position+192-k)%193, b = (position+191-k+193)%193
            sum += Self.filter[k]*(sumRing[a]*(1-fraction)+sumRing[b]*fraction)
            differenceAudio += Self.filter[k]*(differenceRing[a]*(1-fraction)+differenceRing[b]*fraction)
        }
        let target: Float = stereoLocked && !forceMono ? 1 : 0
        blend += Float(1-exp(-1/(48000*0.05)))*(target-blend)
        return StereoFrame(left: sum+blend*differenceAudio, right: sum-blend*differenceAudio)
    }
}
