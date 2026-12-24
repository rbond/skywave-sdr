import Foundation

enum RTTYBaud: String, CaseIterable, Identifiable {
    case baud45 = "45.45"
    case baud50 = "50"
    case baud75 = "75"

    var id: Self { self }
    var rate: Double {
        switch self {
        case .baud45: 500.0 / 11
        case .baud50: 50
        case .baud75: 75
        }
    }
}

/// Receives 48 kHz interleaved stereo from Skywave's USB demodulator.
final class RTTYDecoder: @unchecked Sendable {
    static let markTone: UInt32 = 2_125
    private static let sampleRate = 12_000.0
    private static let hop = 24
    private static let windowSize = 120
    private static let historyLimit = 20_000
    private static let letters = Array("\0E\nA SIU\rDRJNFCKTZLWHYPQOBG\0MXV\0")
    private static let figures = Array("\u{0}3\n- '87\r$4\u{7},!:(5\")2#6019?&\u{0}./;\u{0}")

    private let markCoefficient: Double
    private let spaceCoefficient: Double
    private let ticksPerBit: Double
    private let reversed: Bool

    // Only the receiver audio callback touches the demodulator.
    private var samples = [Double](repeating: 0, count: windowSize)
    private var position = 0
    private var sampleCount = 0
    private var decimationCount = 0
    private var decimationSum = 0.0
    private var markRun = 0
    private var tick = 0
    private var nextSample: Double?
    private(set) var attemptedFrames = 0
    private(set) var validFrames = 0
    private var bitIndex = -1
    private var word = 0
    private var figuresMode = false
    private var previousWasCR = false

    private let lock = NSLock()
    private var pending = ""

    init(baud: RTTYBaud, shift: Int, reversed: Bool) {
        markCoefficient = 2 * cos(2 * .pi * Double(Self.markTone) / Self.sampleRate)
        spaceCoefficient = 2 * cos(2 * .pi * Double(Int(Self.markTone) - shift) / Self.sampleRate)
        ticksPerBit = Self.sampleRate / Double(Self.hop) / baud.rate
        self.reversed = reversed
    }

    func ingest(_ stereo: [Float]) {
        var text = ""
        for index in stride(from: 0, to: stereo.count, by: 2) {
            decimationSum += Double(stereo[index])
            decimationCount += 1
            guard decimationCount == 4 else { continue }
            if let character = push(decimationSum / 4) { text.append(character) }
            decimationCount = 0
            decimationSum = 0
        }
        append(text)
    }

    func ingestMono12k(_ input: [Int16]) {
        var text = ""
        for value in input {
            if let character = push(Double(value) / 32_767) { text.append(character) }
        }
        append(text)
    }

    private func push(_ value: Double) -> Character? {
        samples[position] = value
        position = (position + 1) % Self.windowSize
        sampleCount += 1
        guard sampleCount >= Self.windowSize, sampleCount % Self.hop == 0 else { return nil }
        return receive(tone())
    }

    private func append(_ text: String) {
        guard !text.isEmpty else { return }
        lock.withLock {
            pending.append(text)
            if pending.count > Self.historyLimit { pending = String(pending.suffix(Self.historyLimit)) }
        }
    }

    func drain() -> String {
        lock.withLock {
            let text = pending
            pending.removeAll(keepingCapacity: true)
            return text
        }
    }

    private func tone() -> Bool? {
        var mark = 0.0, markPrevious = 0.0
        var space = 0.0, spacePrevious = 0.0
        var energy = 0.0
        var index = position
        for _ in 0..<Self.windowSize {
            let sample = samples[index]
            (mark, markPrevious) = (sample + markCoefficient * mark - markPrevious, mark)
            (space, spacePrevious) = (sample + spaceCoefficient * space - spacePrevious, space)
            energy += sample * sample
            index += 1
            if index == Self.windowSize { index = 0 }
        }
        let markPower = mark * mark + markPrevious * markPrevious - markCoefficient * mark * markPrevious
        let spacePower = space * space + spacePrevious * spacePrevious - spaceCoefficient * space * spacePrevious
        let strongest = max(markPower, spacePower)
        guard energy > 1e-10, strongest > 0.16 * Double(Self.windowSize) * energy,
              strongest > 1.25 * min(markPower, spacePower) else { return nil }
        return (markPower > spacePower) != reversed
    }

    private func receive(_ mark: Bool?) -> Character? {
        tick += 1
        defer {
            if mark == true { markRun = min(markRun + 1, 32) }
            else if mark == false { markRun = 0 }
            else { markRun = max(markRun - 1, 0) }
        }

        guard let nextSample else {
            if mark == false, Double(markRun) >= 0.3 * ticksPerBit {
                attemptedFrames += 1
                self.nextSample = Double(tick) + 0.5 * ticksPerBit
                bitIndex = -1
                word = 0
            }
            return nil
        }
        guard Double(tick) >= nextSample.rounded() else { return nil }
        guard let mark else { self.nextSample = nil; return nil }
        if bitIndex == -1, mark { self.nextSample = nil; return nil }
        if bitIndex == 5 {
            self.nextSample = nil
            guard mark else { return nil }
            validFrames += 1
            return character(for: word)
        }
        if bitIndex >= 0, mark { word |= 1 << bitIndex }
        bitIndex += 1
        self.nextSample = nextSample + ticksPerBit
        return nil
    }

    private func character(for word: Int) -> Character? {
        switch word {
        case 27: figuresMode = true; return nil
        case 31: figuresMode = false; return nil
        default: break
        }
        let character = (figuresMode ? Self.figures : Self.letters)[word]
        if character == "\r" { previousWasCR = true; return "\n" }
        defer { previousWasCR = false }
        if character == "\n", previousWasCR { return nil }
        return character == "\0" || character == "\u{7}" ? nil : character
    }
}
