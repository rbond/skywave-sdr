import Foundation

struct NAVTEXMessage: Codable, Identifiable, Sendable {
    enum Source: String, Codable, Sendable {
        case radio = "Received", imported = "Imported", sample = "Sample"
    }

    let id: UUID
    let header: String
    let body: String
    let receivedAt: Date
    let source: Source
    let damagedCharacters: Int

    init(header: String, body: String, receivedAt: Date, source: Source, damagedCharacters: Int) {
        id = UUID()
        self.header = header
        self.body = body
        self.receivedAt = receivedAt
        self.source = source
        self.damagedCharacters = damagedCharacters
    }

    var station: String { String(header.prefix(1)) }
    var category: String { NAVTEXCategory.label(for: header.dropFirst().first) }
    var sequence: String { String(header.suffix(2)) }
}

enum NAVTEXCategory {
    // Subject indicators in the IMO NAVTEX Manual, section 5.3.
    static func label(for code: Character?) -> String {
        switch code {
        case "A", "L": "Navigational Warning"
        case "B": "Weather Warning"
        case "C": "Ice Report"
        case "D": "Search and Rescue / Safety"
        case "E": "Marine Forecast"
        case "F": "Pilot / Vessel Traffic"
        case "G": "AIS Service"
        case "H": "LORAN"
        case "J": "GNSS Status"
        case "K": "Electronic Navigation"
        case "V", "W", "X", "Y": "Special Service"
        case "Z": "No Messages on Hand"
        default: "Other"
        }
    }
}

/// Extracts complete standard frames and caps the memory used by a damaged or unfinished transmission.
struct NAVTEXFramer {
    private static let startMarker = Array("ZCZC".utf8)
    private static let endMarker = Array("NNNN".utf8)
    private static let markerLimit = 8192
    private static let replacement: UInt8 = 127
    private enum Stage { case searching, header, message(String) }
    private var stage = Stage.searching
    private var markerIndex = 0
    private var frame: [UInt8] = []
    private var lineStart = 0
    private var hadCarriageReturn = false

    mutating func push(_ byte: UInt8, date: Date, source: NAVTEXMessage.Source) -> NAVTEXMessage? {
        let previousWasCarriageReturn = hadCarriageReturn
        hadCarriageReturn = byte == 13
        if byte == 10, previousWasCarriageReturn { return nil }
        let input = hadCarriageReturn ? 10 : byte

        // A fresh start marker can recover from a lost terminator.
        if input == Self.startMarker[markerIndex] { markerIndex += 1 }
        else { markerIndex = input == Self.startMarker[0] ? 1 : 0 }
        if markerIndex == Self.startMarker.count {
            markerIndex = 0
            stage = .header
            frame.removeAll(keepingCapacity: true)
            return nil
        }

        switch stage {
        case .searching: break
        case .header:
            if input == 10 {
                let candidate = frame.drop(while: Self.isSpace)
                let code = candidate.prefix(4)
                let letters = code.prefix(2).allSatisfy { (65...90).contains($0) }
                let digits = code.suffix(2).allSatisfy { (48...57).contains($0) }
                if code.count == 4, letters, digits, candidate.dropFirst(4).allSatisfy(Self.isSpace) {
                    stage = .message(String(decoding: code, as: UTF8.self))
                    frame.removeAll(keepingCapacity: true)
                    lineStart = 0
                } else {
                    reset()
                }
            } else if frame.count < 16 {
                frame.append(input)
            } else {
                reset()
            }
        case .message(let header):
            if input == 10 {
                let line = frame[lineStart...].drop(while: Self.isSpace)
                if line.starts(with: Self.endMarker), line.dropFirst(4).allSatisfy(Self.isSpace) {
                    let bytes = frame.prefix(lineStart)
                    let body = String(decoding: bytes, as: UTF8.self)
                        .replacingOccurrences(of: "\u{7F}", with: "�")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let damaged = bytes.count(where: { $0 == Self.replacement })
                    reset()
                    guard !body.isEmpty else { return nil }
                    return NAVTEXMessage(header: header, body: body, receivedAt: date,
                                         source: source, damagedCharacters: damaged)
                }
            }
            guard frame.count < Self.markerLimit else { reset(); return nil }
            frame.append(input)
            if input == 10 { lineStart = frame.count }
        }
        return nil
    }

    private mutating func reset() {
        frame.removeAll(keepingCapacity: true)
        stage = .searching
    }

    private static func isSpace(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 }

    static func parse(_ text: String, date: Date = .now,
                      source: NAVTEXMessage.Source = .imported, limit: Int = 500) -> [NAVTEXMessage] {
        var framer = Self()
        var messages: [NAVTEXMessage] = []
        for scalar in (text.uppercased() + "\n").unicodeScalars {
            let byte: UInt8 = switch scalar.value {
                case 9, 10, 13, 32...126: UInt8(scalar.value)
                default: replacement
            }
            if let message = framer.push(byte, date: date, source: source) {
                messages.append(message)
                if messages.count == limit { break }
            }
        }
        return messages
    }
}

/// CCIR 476, ITU-R M.476-5 Annex 1 §2. Bit zero is transmitted first.
enum NAVTEXAlphabet {
    static let lettersShift: UInt8 = 0x5A
    static let figuresShift: UInt8 = 0x36
    static let phase1: UInt8 = 0x0F
    static let phase2: UInt8 = 0x66
    static let letterCodes: [UInt8] = [
        0x47, 0x72, 0x1D, 0x53, 0x56, 0x1B, 0x35, 0x69, 0x4D, 0x17, 0x1E, 0x65, 0x39,
        0x59, 0x71, 0x2D, 0x2E, 0x55, 0x4B, 0x74, 0x4E, 0x3C, 0x27, 0x3A, 0x2B, 0x63
    ]
    private static let figureCodes = Array("-?: 3   8 ().,9014'57=2/6+".utf8)
    private static let controls: [UInt8: UInt8] = [0x78: 13, 0x6C: 10, 0x5C: 32]

    static func valid(_ code: UInt8) -> Bool { code.nonzeroBitCount == 4 }

    static func character(_ code: UInt8?, figures: inout Bool) -> UInt8? {
        guard let code else { return 127 }
        switch code {
        case lettersShift: figures = false; return nil
        case figuresShift: figures = true; return nil
        case phase1, phase2, 0x33, 0x6A: return nil
        default: break
        }
        if let control = controls[code] { return control }
        guard let index = letterCodes.firstIndex(of: code) else { return 127 }
        if !figures { return 65 + UInt8(index) }
        if code == 0x17 { return nil } // Audible signal in figures mode.
        let figure = figureCodes[index]
        return figure == 32 ? 127 : figure
    }
}

/// In SITOR-B the second copy follows the first by five seven-bit words, with
/// opposite word parity. Try both parities so the receiver can join mid-stream.
private struct NAVTEXWordStream {
    private var words = [UInt8](repeating: 0, count: 5)
    private var index = 0
    private var parity = 0
    private var streams = [NAVTEXCharacterStream(), NAVTEXCharacterStream()]

    mutating func push(_ code: UInt8, at date: Date) -> NAVTEXMessage? {
        let previous = words[index]
        words[index] = code
        index = (index + 1) % words.count
        parity ^= 1

        let currentValid = NAVTEXAlphabet.valid(code)
        let previousValid = NAVTEXAlphabet.valid(previous)
        let recovered: UInt8?
        if currentValid && previousValid {
            // The interleaved phasing and idle words never form message text.
            if code == NAVTEXAlphabet.phase1 || code == NAVTEXAlphabet.phase2 {
                recovered = code
            } else {
                recovered = code == previous ? code : nil
            }
        } else {
            recovered = currentValid ? code : previousValid ? previous : nil
        }
        return streams[parity].push(recovered, at: date)
    }
}

private struct NAVTEXCharacterStream {
    private var figures = false
    private var framer = NAVTEXFramer()

    mutating func push(_ code: UInt8?, at date: Date) -> NAVTEXMessage? {
        if code == NAVTEXAlphabet.phase1 || code == NAVTEXAlphabet.phase2 { figures = false }
        guard let character = NAVTEXAlphabet.character(code, figures: &figures) else { return nil }
        return framer.push(character, date: date, source: .radio)
    }
}

private struct NAVTEXBitStream {
    private var word: UInt8 = 0
    private var alignment = 0
    private var wordStreams = Array(repeating: NAVTEXWordStream(), count: 7)

    mutating func push(_ mark: Bool, at date: Date) -> NAVTEXMessage? {
        word = (word >> 1) | (mark ? 0x40 : 0)
        alignment = (alignment + 1) % 7
        return wordStreams[alignment].push(word, at: date)
    }
}

/// Streaming 100-baud, 170 Hz shift receiver for the 48 kHz USB audio tap.
/// Each instance is confined to its receiver callback thread.
final class NAVTEXDecoder: @unchecked Sendable {
    static let dialFrequency: UInt32 = 516_300
    private static let rate = 8_000
    private static let window = 72
    private static let clockPhases = 8
    private static let oscillator = (0..<1600).map { sample -> (Float, Float, Float, Float) in
        let a = Double(sample) * 2 * .pi / Double(rate)
        return (Float(cos(1785 * a)), Float(sin(1785 * a)),
                Float(cos(1615 * a)), Float(sin(1615 * a)))
    }
    private struct Correlation {
        var upperI: Float = 0, upperQ: Float = 0
        var lowerI: Float = 0, lowerQ: Float = 0
    }

    private var samplePhase = 0
    private var tonePhase = 0
    private var windowPosition = 0
    private var history = Array(repeating: Correlation(), count: window)
    private var upperI: Float = 0, upperQ: Float = 0, lowerI: Float = 0, lowerQ: Float = 0
    private var paths = Array(repeating: NAVTEXBitStream(), count: clockPhases * 2)
    private let onMessage: @Sendable (NAVTEXMessage) -> Void

    init(onMessage: @escaping @Sendable (NAVTEXMessage) -> Void) {
        self.onMessage = onMessage
    }

    func append(_ stereo: [Float], endingAt date: Date) {
        // 48 kHz dual mono. The USB audio channel filter precedes this 6:1 decimation.
        for index in stride(from: samplePhase * 2, to: stereo.count - 1, by: 12) {
            push(stereo[index], at: date)
        }
        samplePhase = (samplePhase + 6 - (stereo.count / 2) % 6) % 6
    }

    private func push(_ sample: Float, at date: Date) {
        let sample = sample.isFinite ? sample : 0
        let (cosUpper, sinUpper, cosLower, sinLower) = Self.oscillator[tonePhase]
        let before = history[windowPosition]
        let current = Correlation(upperI: sample * cosUpper, upperQ: sample * sinUpper,
                                  lowerI: sample * cosLower, lowerQ: sample * sinLower)
        history[windowPosition] = current
        windowPosition = (windowPosition + 1) % Self.window
        upperI += current.upperI - before.upperI
        upperQ += current.upperQ - before.upperQ
        lowerI += current.lowerI - before.lowerI
        lowerQ += current.lowerQ - before.lowerQ

        // 8 candidate sampling phases per 80-sample bit. Parallel polarities
        // accommodate spectral inversion without exposing a manual switch.
        if tonePhase.isMultiple(of: 10) {
            let phase = (tonePhase / 10) % Self.clockPhases
            let high = upperI * upperI + upperQ * upperQ > lowerI * lowerI + lowerQ * lowerQ
            if let message = paths[phase * 2].push(high, at: date) { onMessage(message) }
            if let message = paths[phase * 2 + 1].push(!high, at: date) { onMessage(message) }
        }
        tonePhase = (tonePhase + 1) % Self.oscillator.count
    }
}
