// Run from the project folder:
// swiftc -O -module-cache-path .build/module-cache SkywaveSDR/NAVTEXDecoder.swift Tools/NAVTEX/main.swift -o .build/navtex-check/check
// .build/navtex-check/check
// Optional off-air verification with a mono WebSDR WAV centered at 1000 Hz:
// .build/navtex-check/check /path/to/navtex_518khz_5min.wav

import AVFoundation
import Foundation

private final class Results: @unchecked Sendable {
    // This check drives the decoder synchronously on the current thread.
    var messages: [NAVTEXMessage] = []
}

private let expected = "NAVIGATION WARNING 23\nBUOY MOVED 1.2 NM WEST."
private let expectedHeader = "CA23"

private func encode(_ text: String) -> [UInt8] {
    // Vectors from ITU-R M.476-5 Annex 1 Table 1, independent of the app’s table.
    let symbols: [Character: UInt8] = [
        "A": 0x47, "B": 0x72, "C": 0x1D, "D": 0x53, "E": 0x56, "G": 0x35, "I": 0x4D,
        "M": 0x39, "N": 0x59, "O": 0x71, "R": 0x55, "S": 0x4B, "T": 0x74, "U": 0x4E,
        "V": 0x3C, "W": 0x27, "Y": 0x2B, "Z": 0x63, " ": 0x5C, "\r": 0x78, "\n": 0x6C,
        "1": 0x2E, "2": 0x27, "3": 0x56, ".": 0x39
    ]
    var result: [UInt8] = []
    var figures = false
    for scalar in text.unicodeScalars {
        let char = Character(scalar)
        if char.isNumber || char == "." {
            if !figures { result.append(0x36) }
            figures = true
        } else if char.isLetter {
            if figures { result.append(0x5A) }
            figures = false
        }
        result.append(symbols[char]!)
    }
    return result
}

private func testSignal(inverted: Bool, offset: Double, damageSecondCopy: Bool) -> [NAVTEXMessage] {
    let text = "ZCZC \(expectedHeader)\r\n" + expected.replacingOccurrences(of: "\n", with: "\r\n") + "\r\nNNNN\r\n"
    let codes = encode(text)
    var air = (0..<26).map { $0.isMultiple(of: 2) ? UInt8(0x66) : UInt8(0x0F) }
    let start = air.count
    air += (0..<(codes.count * 2 + 8)).map { $0.isMultiple(of: 2) ? UInt8(0x66) : UInt8(0x0F) }
    for (index, code) in codes.enumerated() {
        air[start + index * 2] = code
        air[start + index * 2 + 5] = damageSecondCopy ? code ^ 0x01 : code
    }
    let results = Results()
    let decoder = NAVTEXDecoder { results.messages.append($0) }
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    var block = [Float](repeating: 0.19, count: 294)
    var phase = 1.4
    var rng = UInt64(23)
    for word in air {
        for bit in 0..<7 {
            let mark = (word & (1 << bit)) != 0
            let frequency = (mark == inverted ? 1615.0 : 1785.0) + offset
            let step = 2 * Double.pi * frequency / 48_000
            for _ in 0..<480 {
                rng = rng &* 2_862_933_555_777_941_757 &+ 3_037_000_493
                let noise = Float(UInt16(truncatingIfNeeded: rng >> 32)) / 65_536 - 0.5
                let sample = Float(sin(phase)) * 0.3 + noise * 0.18 + 0.19
                phase += step
                block += [sample, sample]
                if block.count >= 3070 {
                    decoder.append(block, endingAt: date)
                    block.removeAll(keepingCapacity: true)
                }
            }
        }
    }
    decoder.append(block, endingAt: date)
    return results.messages
}

private func decodeWebSDR(_ path: String) throws -> [NAVTEXMessage] {
    let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
    let format = file.processingFormat
    let rate = Int(format.sampleRate)
    guard rate == 8_000, format.channelCount == 1,
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000) else {
        throw CocoaError(.fileReadCorruptFile)
    }
    let results = Results()
    let decoder = NAVTEXDecoder { results.messages.append($0) }
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    let translation = (0..<80).map { Float(cos(2 * Double.pi * 700 * Double($0) / 8_000)) }
    var phase = 0
    while file.framePosition < file.length {
        let frames = min(Int64(buffer.frameCapacity), file.length - file.framePosition)
        try file.read(into: buffer, frameCount: AVAudioFrameCount(frames))
        guard let samples = buffer.floatChannelData?[0] else { break }
        var stereo: [Float] = []
        stereo.reserveCapacity(Int(buffer.frameLength) * 12)
        for index in 0..<Int(buffer.frameLength) {
            let sample = samples[index] * translation[phase]
            phase = (phase + 1) % translation.count
            stereo.append(contentsOf: repeatElement(sample, count: 12))
        }
        decoder.append(stereo, endingAt: date)
    }
    return results.messages
}

for (polarity, offset, damaged) in [(false, 0.0, false), (true, 21.0, false), (false, -22.0, true)] {
    let messages = testSignal(inverted: polarity, offset: offset, damageSecondCopy: damaged)
    precondition(messages.contains { $0.header == expectedHeader && $0.body == expected && $0.damagedCharacters == 0 },
                 "NAVTEX audio lost a message at polarity \(polarity), offset \(offset), FEC test \(damaged): \(messages)")
}
let parsed = NAVTEXFramer.parse("ZCZC LE41\r\nA FORECAST\r\nNNNN\r\nZCZC CA23\nINCOMPLETE")
precondition(parsed.count == 1 && parsed[0].station == "L" && parsed[0].sequence == "41" &&
             parsed[0].category == "Marine Forecast" && parsed[0].source == .imported)
private let quiet = Results()
NAVTEXDecoder { quiet.messages.append($0) }.append([Float](repeating: 0.5, count: 48_000 * 20), endingAt: .now)
precondition(quiet.messages.isEmpty)
print("PASS: both polarities, frequency offset, DC/noise, FEC-B delayed copies, figures, framing, and silence")
if CommandLine.arguments.count > 1 {
    let decoded = try decodeWebSDR(CommandLine.arguments[1])
    for code in Set(decoded.map(\.header)).sorted() {
        let best = decoded.filter { $0.header == code }.min { $0.damagedCharacters < $1.damagedCharacters }!
        print("\(code) · \(best.damagedCharacters) unreadable · \(best.body.prefix(80))")
    }
    precondition(decoded.contains { $0.header == "SA97" &&
        $0.body.contains("FIRING EXERCISES") && $0.body.contains("GERMAN") }, "Known off-air Hamburg warning was not recovered")
    print("PASS: 518 kHz off-air WebSDR warning")
}
