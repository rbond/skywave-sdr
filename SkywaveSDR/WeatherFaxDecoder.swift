import Foundation

struct WeatherFaxStation: Identifiable, CaseIterable {
    let name: String
    let call: String
    let carriers: [UInt32]
    let startMinutesUTC: [Int]
    var id: String { call }

    // NOAA Marine Weather Broadcasts from the USCG, in Hz and UTC.
    static let allCases: [Self] = [
        .init(name: "Boston", call: "NMF", carriers: [4_235_000, 6_340_500, 9_110_000, 12_750_000],
              startMinutesUTC: [150, 465, 840, 1_040, 1_140]),
        .init(name: "New Orleans", call: "NMG", carriers: [4_317_900, 8_503_900, 12_789_900, 17_146_400],
              startMinutesUTC: [0, 360, 720, 1_080]),
        .init(name: "Point Reyes", call: "NMC", carriers: [4_346_000, 8_682_000, 12_786_000, 17_151_200, 22_527_000],
              startMinutesUTC: [100, 415, 680, 840, 1_120, 1_400]),
        .init(name: "Kodiak", call: "NOJ", carriers: [2_054_000, 4_298_000, 8_459_000, 12_410_600],
              startMinutesUTC: [220, 590, 950, 1_310]),
        .init(name: "Honolulu", call: "KVM70", carriers: [11_090_000, 9_982_500, 16_135_000],
              startMinutesUTC: [60, 780])
    ]

    func nextBroadcast(after now: Date) -> Date {
        let seconds = now.timeIntervalSince1970
        let day = floor(seconds / 86_400) * 86_400
        let upcoming = startMinutesUTC.map { day + Double($0 * 60) }.first { $0 > seconds }
        return Date(timeIntervalSince1970: upcoming ?? day + 86_400 + Double(startMinutesUTC[0] * 60))
    }
}

/// NOAA IOC-576 radiofax (120 lines/minute). The input is 48 kHz USB audio
/// with the fax centered at 1900 Hz. Black and white are 1500 and 2300 Hz.
final class WeatherFaxDecoder: @unchecked Sendable {
    enum Event: Sendable {
        case started
        case rows(Data)
        case completed
    }

    static let width = 1_810
    static let maximumRows = 2_800
    private static let rate = 12_000
    private static let period = 6_000
    private static let carrier = (0..<120).map { sample -> (Float, Float) in
        let phase = 2 * Double.pi * Double(sample) * 19 / 120
        return (Float(cos(phase)), Float(-sin(phase)))
    }
    private static let taps: [Float] = {
        let count = 41
        let cutoff = 1_100.0 / Double(rate)
        return (0..<count).map { index in
            let delta = Double(index - count / 2)
            let ideal = delta == 0 ? 2 * cutoff : sin(2 * .pi * cutoff * delta) / (.pi * delta)
            return Float(ideal * (0.54 - 0.46 * cos(2 * .pi * Double(index) / Double(count - 1))))
        }
    }()

    private let publish: @Sendable (Event) -> Void
    private let commands = NSLock()
    private var manual = false
    private var decimationPhase = 0
    private var oscillator = 0
    private var mixI = [Float](repeating: 0, count: 82)
    private var mixQ = [Float](repeating: 0, count: 82)
    private var mixIndex = 0
    private var previousI: Float = 0
    private var previousQ: Float = 0
    private var sampleCount = 0
    private var white = false
    private var lastPhasePulse: Int?
    private var firstPhasePulse: Int?
    private var phaseCycles = 0
    private var phaseSignal: Float = 0
    private var phaseWhite = false
    private var phaseRise: Int?
    private var darkSince = 0
    private var phasing = 0
    private var linePeriod = Double(period)
    private var boundary: Double?
    private var line: [Float] = []
    private var drawing = false
    private var whitePixels = 0
    private var rowCount = 0
    private var batch = Data()
    private var aptTransitions = 0
    private var stopWindows = 0

    init(publish: @escaping @Sendable (Event) -> Void) {
        self.publish = publish
        line.reserveCapacity(Self.period + 200)
    }

    func startImageManually() { commands.withLock { manual = true } }

    func append(_ stereo: [Float]) {
        let begin = commands.withLock {
            let value = manual
            manual = false
            return value
        }
        if begin {
            if drawing { finish() }
            boundary = Double(sampleCount) + linePeriod
            line.removeAll(keepingCapacity: true)
            whitePixels = 0
            beginDrawing()
        }
        let frames = stereo.count / 2
        for index in stride(from: decimationPhase, to: frames, by: 4) {
            let sample = stereo[index * 2]
            demodulate(sample.isFinite ? sample : 0)
        }
        decimationPhase = (decimationPhase + 4 - frames % 4) % 4
    }

    private func demodulate(_ audio: Float) {
        let (c, s) = Self.carrier[oscillator]
        oscillator = (oscillator + 1) % Self.carrier.count
        let count = Self.taps.count
        let mixedI = c * audio, mixedQ = s * audio
        mixI[mixIndex] = mixedI
        mixI[mixIndex + count] = mixedI
        mixQ[mixIndex] = mixedQ
        mixQ[mixIndex + count] = mixedQ
        mixIndex = (mixIndex + 1) % count
        var i: Float = 0, q: Float = 0
        for tap in Self.taps.indices {
            i += Self.taps[tap] * mixI[mixIndex + tap]
            q += Self.taps[tap] * mixQ[mixIndex + tap]
        }
        let deviation = atan2(q * previousI - i * previousQ, i * previousI + q * previousQ)
            * Float(Self.rate) / (2 * .pi)
        previousI = i
        previousQ = q
        sampleCount += 1
        processPixel(max(0, min(1, (deviation + 400) / 800)))
    }

    private func processPixel(_ value: Float) {
        if !white && value > 0.72 {
            white = true
            aptTransitions += 1
        } else if white && value < 0.28 {
            white = false
        }
        if !drawing { detectPhasing(value) }
        if sampleCount % Self.period == 0 {
            let frequency = aptTransitions * 2
            stopWindows = (425...475).contains(frequency) ? stopWindows + 1 : 0
            aptTransitions = 0
            if drawing && stopWindows >= 2 && rowCount >= 20 {
                finish()
                return
            }
        }
        guard let end = boundary else { return }
        line.append(value)
        if value > 0.5 { whitePixels += 1 }
        guard Double(sampleCount) >= end else { return }
        let brightness = Double(whitePixels) / Double(line.count)
        if !drawing, (0.014...0.115).contains(brightness) {
            // The 5% white sync stripe repeats until the image begins.
        } else {
            if !drawing { beginDrawing() }
            if line.count >= Self.period / 2 && stopWindows == 0 {
                appendRow()
            }
        }
        line.removeAll(keepingCapacity: true)
        whitePixels = 0
        if rowCount >= Self.maximumRows {
            finish()
        } else {
            boundary = end + linePeriod
        }
    }

    private func detectPhasing(_ value: Float) {
        phaseSignal += (value - phaseSignal) * 0.045
        if !phaseWhite && phaseSignal > 0.61 {
            phaseWhite = true
            phaseRise = sampleCount - darkSince >= 4_100 ? sampleCount : nil
        } else if phaseWhite && phaseSignal < 0.39 {
            phaseWhite = false
            darkSince = sampleCount
            guard let rise = phaseRise, (145...475).contains(sampleCount - rise) else { return }
            guard let previous = lastPhasePulse, let first = firstPhasePulse else {
                firstPhasePulse = rise
                lastPhasePulse = rise
                return
            }
            let gap = rise - previous
            let cycles = Int((Double(gap) / Double(Self.period)).rounded())
            guard (1...4).contains(cycles), abs(gap - cycles * Self.period) <= 95 else {
                if boundary == nil {
                    firstPhasePulse = rise
                    lastPhasePulse = rise
                    phaseCycles = 0
                    phasing = 0
                }
                return
            }
            lastPhasePulse = rise
            phaseCycles += cycles
            phasing += 1
            linePeriod = Double(rise - first) / Double(phaseCycles)
            if phasing >= 3 {
                boundary = Double(rise) + linePeriod * 1.025
                line.removeAll(keepingCapacity: true)
                whitePixels = 0
            }
        }
    }

    private func beginDrawing() {
        drawing = true
        rowCount = 0
        batch.removeAll(keepingCapacity: true)
        publish(.started)
    }

    private func appendRow() {
        for column in 0..<Self.width {
            let index = column * line.count / Self.width
            batch.append(UInt8((line[index] * 255).rounded()))
        }
        rowCount += 1
        if rowCount.isMultiple(of: 4) { flushRows() }
    }

    private func flushRows() {
        if !batch.isEmpty {
            publish(.rows(batch))
            batch.removeAll(keepingCapacity: true)
        }
    }

    private func finish() {
        flushRows()
        publish(.completed)
        drawing = false
        boundary = nil
        phasing = 0
        lastPhasePulse = nil
        firstPhasePulse = nil
        phaseCycles = 0
        stopWindows = 0
        rowCount = 0
        line.removeAll(keepingCapacity: true)
        whitePixels = 0
    }
}
