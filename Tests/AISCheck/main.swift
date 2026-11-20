import Foundation

// Create independently framed GMSK bursts and place them on both RF channels.
@main struct AISChecks {
    static func main() throws {
        if let path = CommandLine.arguments.dropFirst().first {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let decoder = decode(Array(data))
            print("AIS packets A/B: \(decoder.channelCounts)")
            var result = decoder
            for vessel in result.tracks(now: Date(timeIntervalSince1970: 10)) {
                print(vessel.mmsi, vessel.title, vessel.position.map { "\($0.latitude), \($0.longitude)" } ?? "")
            }
            return
        }

        // Published position payload and reference values from the AIS-catcher project.
        let position = nmeaPayload("13`fL1PP140KCELMBO7SS?wH0@Jv")
        let classA = 244_030_470
        let classB = 367_000_321
        var staticA = packet(type: 5, id: classA, length: 53)
        set(&staticA, at: 40, width: 30, value: 9_123_456)
        setText(&staticA, at: 70, length: 7, text: "ABC1")
        setText(&staticA, at: 112, length: 20, text: "TEST FREIGHTER")
        setText(&staticA, at: 302, length: 20, text: "TEST HARBOR")

        var staticB = packet(type: 24, id: classB, length: 20)
        setText(&staticB, at: 40, length: 20, text: "TEST SAILBOAT")
        var positionB = packet(type: 18, id: classB, length: 21)
        set(&positionB, at: 46, width: 10, value: 33)
        set(&positionB, at: 57, width: 28, value: -122 * 600_000)
        set(&positionB, at: 85, width: 27, value: 37 * 600_000)
        set(&positionB, at: 112, width: 12, value: 1234)
        set(&positionB, at: 124, width: 9, value: 511)

        let a = waveform(position, offset: -25_810) + waveform(staticA, offset: -24_170)
        let b = waveform(staticB, offset: 25_280) + waveform(positionB, offset: 24_150)
        var decoder = decode(combine(a, b))
        precondition(decoder.channelCounts == [2, 2], "Both channels must decode each burst once: \(decoder.channelCounts)")
        let now = Date(timeIntervalSince1970: 10)
        let vessels = decoder.tracks(now: now)
        precondition(vessels.count == 2)
        let cargo = vessels[0]
        precondition(cargo.id == classA && cargo.channel == "A" && cargo.name == "TEST FREIGHTER")
        precondition(cargo.callsign == "ABC1" && cargo.destination == "TEST HARBOR" && cargo.imo == 9_123_456)
        precondition(cargo.speed == 6.8 && cargo.course == 90.8 && cargo.navigationStatus == 0)
        precondition(abs((cargo.position?.latitude ?? 0) - 51.185970) < 0.000002)
        precondition(abs((cargo.position?.longitude ?? 0) - 5.964237) < 0.000002)
        let sailboat = vessels[1]
        precondition(sailboat.id == classB && sailboat.channel == "B" && sailboat.name == "TEST SAILBOAT")
        precondition(sailboat.speed == 3.3 && sailboat.course == 123.4 && sailboat.heading == nil)
        precondition(sailboat.position?.latitude == 37 && sailboat.position?.longitude == -122)
        precondition(decoder.tracks(now: now.addingTimeInterval(901)).allSatisfy { $0.position == nil })
        precondition(decoder.tracks(now: now.addingTimeInterval(1_801)).isEmpty)

        let corrupt = waveform(position, offset: 25_000, corruptCRC: true)
        precondition(decode(combine([], corrupt)).messageCount == 0, "Corrupt CRC accepted")
        for channel in 0...1 {
            for phase in 0..<5 {
                let detected = AISDetectedAudioDecoder(channel: channel)
                let rf = waveform(position, offset: 0)
                var discriminator: [Float] = [], prior = SIMD2<Double>(1, 0)
                for value in rf {
                    discriminator.append(Float(atan2(value.y * prior.x - value.x * prior.y, value.x * prior.x + value.y * prior.y) * 4))
                    prior = value
                }
                var mono = [Float](repeating: 0.11, count: phase)
                for index in 0..<Int(Double(discriminator.count - 2) * 5 / 24) {
                    let at = Double(index) * 24 / 5, low = Int(at), fraction = Float(at - Double(low))
                    mono.append((discriminator[low] * (1 - fraction) + discriminator[low + 1] * fraction) * (phase.isMultiple(of: 2) ? 1 : -1) + 0.11)
                }
                for index in stride(from: 0, to: mono.count, by: 197) {
                    detected.append(Array(mono[index..<min(index + 197, mono.count)]), at: now)
                }
                let result = detected.snapshot(at: now)
                precondition(result.counts[channel] == 1 && result.counts[1 - channel] == 0, "Detect phase \(phase): \(result.counts)")
                precondition(result.vessels.count == 1 && result.vessels[0].id == classA && result.vessels[0].channel == (channel == 0 ? "A" : "B"))
            }
        }
        print("PASS AIS Detect: 48 kHz mono, both channel labels, five sample phases, DC offset, inverted polarity and callback boundaries")
        print("PASS AIS: simultaneous GMSK channels, burst continuity, CRC rejection, MMSI, static and motion fields, aging")
    }

    static func decode(_ iq: [UInt8]) -> AISSignalDecoder {
        var decoder = AISSignalDecoder()
        let time = Date(timeIntervalSince1970: 10)
        // Unequal packet and USB block sizes ensure bursts cross callback boundaries.
        for index in stride(from: 0, to: iq.count, by: 1_078) {
            decoder.ingest(Array(iq[index..<min(index + 1_078, iq.count)]), now: time)
        }
        return decoder
    }

    static func packet(type: Int, id: Int, length: Int) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: length)
        set(&bytes, at: 0, width: 6, value: type)
        set(&bytes, at: 8, width: 30, value: id)
        return bytes
    }

    static func set(_ bytes: inout [UInt8], at start: Int, width: Int, value: Int) {
        for index in 0..<width {
            let bit = start + index
            bytes[bit / 8] |= UInt8((value >> (width - index - 1)) & 1) << (7 - bit % 8)
        }
    }

    static func setText(_ bytes: inout [UInt8], at start: Int, length: Int, text: String) {
        for (index, character) in text.utf8.prefix(length).enumerated() {
            set(&bytes, at: start + index * 6, width: 6, value: Int(character % 64))
        }
    }

    static func nmeaPayload(_ text: String) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: text.utf8.count * 6 / 8)
        for (index, value) in text.utf8.enumerated() {
            set(&bytes, at: index * 6, width: 6, value: Int(value) - (value < 88 ? 48 : 56))
        }
        return bytes
    }

    static func waveform(_ data: [UInt8], offset: Double, corruptCRC: Bool = false) -> [SIMD2<Double>] {
        var crc: UInt16 = 0xFFFF
        for byte in data {
            crc ^= UInt16(byte)
            for _ in 0..<8 {
                if crc & 1 == 1 { crc = (crc >> 1) ^ 0x8408 } else { crc >>= 1 }
            }
        }
        crc = ~crc
        if corruptCRC { crc ^= 0x0100 }
        let flag = [0, 1, 1, 1, 1, 1, 1, 0]
        var bits = (0..<24).map { $0 % 2 } + flag
        var ones = 0
        for byte in data + [UInt8(truncatingIfNeeded: crc), UInt8(crc >> 8)] {
            for index in 0..<8 {
                let bit = Int((byte >> index) & 1)
                bits.append(bit)
                ones = bit == 1 ? ones + 1 : 0
                if ones == 5 { bits.append(0); ones = 0 }
            }
        }
        bits += flag + Array(repeating: 0, count: 6)
        var mark = false
        var stream: [Double] = []
        for bit in bits {
            if bit == 0 { mark.toggle() }
            stream += Array(repeating: mark ? 1 : -1, count: 24)
        }
        let kernel = (-36...36).map { index in exp(-0.5 * pow(Double(index) / 8, 2)) }
        let scale = kernel.reduce(0, +)
        var phase = 0.0
        let rate = Double(AISSignalDecoder.sampleRate)
        var result = Array(repeating: SIMD2<Double>(repeating: 0), count: 231)
        for index in stream.indices {
            let pulse = kernel.indices.reduce(0.0) { sum, tap in
                sum + kernel[tap] * stream[min(stream.count - 1, max(0, index + tap - 36))]
            } / scale
            phase += 2 * .pi * (offset + 2_400 * pulse) / rate
            result.append(SIMD2(cos(phase) * 37, sin(phase) * 37))
        }
        return result + Array(repeating: SIMD2<Double>(repeating: 0), count: 219)
    }

    static func combine(_ a: [SIMD2<Double>], _ b: [SIMD2<Double>]) -> [UInt8] {
        let quiet = SIMD2<Double>(repeating: 0)
        var seed: UInt64 = 37
        func quantize(_ sample: Double) -> UInt8 {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
            let noise = Double(seed >> 56) / 255 * 16 - 8
            return UInt8(max(0, min(255, sample + noise + 127.5)).rounded())
        }
        return (0..<max(a.count, b.count)).flatMap { index in
            let iq = (a.indices.contains(index) ? a[index] : quiet) + (b.indices.contains(index) ? b[index] : quiet)
            return [quantize(iq.x + 8), quantize(iq.y - 7)]
        }
    }
}
