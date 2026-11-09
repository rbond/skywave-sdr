import Foundation

final class Results: @unchecked Sendable {
    var packets: [APRSPacket] = []
    var fax: [WeatherFaxDecoder.Event] = []
}

func packetAudio(corruptCRC: Bool = false) -> [Float] {
    func address(_ call: String, flags: UInt8) -> [UInt8] {
        let padded = call.padding(toLength: 6, withPad: " ", startingAt: 0)
        return padded.utf8.map { $0 << 1 } + [flags]
    }
    var frame = address("APRS", flags: 0xE0) + address("N0WX", flags: 0x62) + address("WIDE1", flags: 0xE3)
    frame += [0x03, 0xF0] + Array("!4903.50N/07201.75W_220/004g005t-08h00".utf8)
    var crc: UInt16 = 0xFFFF
    for byte in frame {
        crc ^= UInt16(byte)
        for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 0 ? 0 : 0x8408) }
    }
    crc ^= 0xFFFF
    if corruptCRC { crc ^= 1 }
    frame += [UInt8(truncatingIfNeeded: crc), UInt8(crc >> 8)]
    let flag = [false, true, true, true, true, true, true, false]
    var bits = Array(repeating: flag, count: 12).flatMap { $0 }
    var ones = 0
    for byte in frame {
        for bit in 0..<8 {
            let one = (byte >> bit) & 1 != 0
            bits.append(one)
            ones = one ? ones + 1 : 0
            if ones == 5 { bits.append(false); ones = 0 }
        }
    }
    bits += flag + flag
    var phase = 0.0
    var mark = false
    return bits.flatMap { bit -> [Float] in
        if !bit { mark.toggle() }
        let step = 2 * Double.pi * (mark ? 1200 : 2200) / 48_000
        return (0..<40).flatMap { _ -> [Float] in
            phase += step
            let sample = Float(sin(phase)) * (mark ? 0.52 : 0.42)
            return [sample, sample]
        }
    }
}

let packets = Results()
let modem = APRSDecoder { packets.packets.append($0) }
for audio in [packetAudio(), packetAudio(corruptCRC: true)] {
    for offset in stride(from: 0, to: audio.count, by: 1018) {
        modem.append(Array(audio[offset..<min(offset + 1018, audio.count)]), endingAt: .now)
    }
}
precondition(packets.packets.count == 1, "Wrong decoded APRS count")
let packet = packets.packets[0]
precondition(packet.source == "N0WX-1" && packet.path == ["WIDE1-1*"])
precondition(abs((packet.position?.latitude ?? 0) - 49.0583333) < 0.00001 && (packet.position?.longitude ?? 0) < -72)
precondition(packet.weather == APRSWeather(temperatureF: -8, humidity: 100, windMPH: 4))
print("PASS APRS Bell 202 framing, bad CRC rejection, weather, positions and relay path")

let faxResults = Results()
let fax = WeatherFaxDecoder { faxResults.fax.append($0) }
var faxPhase = 0.0
var block: [Float] = []
func sendFax(seconds: Double, pixels: (Int) -> Bool) {
    for index in 0..<Int(seconds * 48_000) {
        faxPhase += 2 * Double.pi * (pixels(index) ? 2300 : 1500) / 48_000
        let value = Float(sin(faxPhase)) * 0.5
        block += [value, value]
        if block.count == 2_042 {
            fax.append(block)
            block.removeAll(keepingCapacity: true)
        }
    }
}
sendFax(seconds: 2) { ($0 / 80).isMultiple(of: 2) }
sendFax(seconds: 6) { $0 % 24_000 < 1_200 }
sendFax(seconds: 16) { ($0 % 24_000) < 12_000 }
sendFax(seconds: 3) { Int(Double($0) * 900 / 48_000).isMultiple(of: 2) }
fax.append(block)
let charts = faxResults.fax.compactMap { event -> Data? in
    if case .rows(let pixels) = event { return pixels }
    return nil
}.reduce(into: Data()) { $0.append($1) }
let startCount = faxResults.fax.count { if case .started = $0 { return true }; return false }
let completionCount = faxResults.fax.count { if case .completed = $0 { return true }; return false }
precondition(startCount == 1 && completionCount == 1, "Fax start or stop was not recognized: \(startCount), \(completionCount)")
let lines = charts.count / WeatherFaxDecoder.width
precondition((29...35).contains(lines), "Unexpected fax height: \(lines)")
let row = 10 * WeatherFaxDecoder.width
precondition(charts[row + 300] > 190 && charts[row + 1400] < 65, "Fax gray levels or phasing incorrect")
let today = Date(timeIntervalSince1970: 85_500)
precondition(WeatherFaxStation.allCases[0].nextBroadcast(after: today).timeIntervalSince1970 == 95_400)
print("PASS weather fax phasing, progressive chart, grayscale, stop signal and UTC schedule")
