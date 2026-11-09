import Foundation

struct UATWeatherReport: Identifiable {
    let kind: String
    let station: String
    let text: String
    let received: Date

    var id: String { "\(kind)|\(station)" }
}

enum UATRadarProduct: Int, CaseIterable, Identifiable {
    case regional = 63
    case national = 64
    var id: Int { rawValue }
    var name: String { self == .regional ? "Regional" : "National" }
    var retention: TimeInterval { self == .regional ? 1_200 : 1_800 }
}

struct UATRadarTile: Identifiable {
    let product: UATRadarProduct
    let block: Int
    let south: Bool
    let scale: Int
    let north: Double
    let west: Double
    let height: Double
    let width: Double
    let pixels: [UInt8]
    let observation: Date

    var id: String { "\(product.rawValue)|\(block)|\(south)|\(scale)" }
}

struct UATFrame {
    var reports: [UATWeatherReport] = []
    var tiles: [UATRadarTile] = []
    var station: (latitude: Double, longitude: Double)?
}

enum UATDecoder {
    // dump978's '+' records contain the corrected 432-byte ground uplink.
    static func decode(_ line: String, received: Date) -> UATFrame? {
        guard line.first == "+", let hex = line.dropFirst().split(separator: ";", maxSplits: 1).first,
              hex.utf8.count == 864 else { return nil }
        let ascii = Array(hex.utf8)
        var frame: [UInt8] = []
        frame.reserveCapacity(432)
        for index in stride(from: 0, to: ascii.count, by: 2) {
            guard let high = nibble(ascii[index]), let low = nibble(ascii[index + 1]) else { return nil }
            frame.append((high << 4) | low)
        }

        var result = UATFrame()
        if frame[5] & 1 != 0 {
            let rawLatitude = Int(frame[0]) << 15 | Int(frame[1]) << 7 | Int(frame[2] >> 1)
            let rawLongitude = Int(frame[2] & 1) << 23 | Int(frame[3]) << 15 | Int(frame[4]) << 7 | Int(frame[5] >> 1)
            let latitude = Double(rawLatitude) * 360 / 16_777_216
            let longitude = Double(rawLongitude) * 360 / 16_777_216
            result.station = (latitude > 90 ? latitude - 180 : latitude, longitude > 180 ? longitude - 360 : longitude)
        }
        guard frame[6] & 0x20 != 0 else { return result }

        var start = 8
        while start + 2 <= frame.count {
            let length = Int(frame[start]) << 1 | Int(frame[start + 1] >> 7)
            let type = frame[start + 1] & 0x0F
            let end = start + 2 + length
            guard length > 0, end <= frame.count else { break }
            if type == 0 { decodeProduct(Array(frame[(start + 2)..<end]), received: received, into: &result) }
            start = end
        }
        return result
    }

    private static func nibble(_ value: UInt8) -> UInt8? {
        switch value {
        case 48...57: value - 48
        case 65...70: value - 55
        case 97...102: value - 87
        default: nil
        }
    }

    private static func decodeProduct(_ apdu: [UInt8], received: Date, into frame: inout UATFrame) {
        guard apdu.count >= 4, apdu[1] & 2 == 0 else { return } // Skip segmented products until reassembly is available.
        let productID = Int(apdu[0] & 31) << 6 | Int(apdu[1] >> 2)
        let timeOption = Int(apdu[1] & 1) << 1 | Int(apdu[2] >> 7)
        let offset = [4, 5, 5, 6][timeOption]
        guard offset < apdu.count else { return }
        let hour = timeOption < 2 ? Int(apdu[2] >> 2 & 31) : Int(apdu[3] >> 1 & 31)
        let minute = timeOption < 2 ? Int(apdu[2] & 3) << 4 | Int(apdu[3] >> 4) :
            Int(apdu[3] & 1) << 5 | Int(apdu[4] >> 3)

        let payload = Array(apdu.dropFirst(offset))
        if productID == 413 {
            frame.reports += decodeReports(payload, received: received)
        } else if let product = UATRadarProduct(rawValue: productID), (0..<24).contains(hour), (0..<60).contains(minute) {
            let day = floor(received.timeIntervalSince1970 / 86_400) * 86_400
            let stamp = Date(timeIntervalSince1970: day + Double(hour * 3_600 + minute * 60))
            let observation = stamp.timeIntervalSince(received) > 1_800 ? stamp.addingTimeInterval(-86_400) : stamp
            frame.tiles += decodeRadar(payload, product: product, observation: observation)
        }
    }

    private static let dlac = Array("\u{3}ABCDEFGHIJKLMNOPQRSTUVWXYZ\u{1A}\t\u{1E}\n| !\"#$%&'()*+,-./0123456789:;<=>?".utf8)

    private static func decodeReports(_ bytes: [UInt8], received: Date) -> [UATWeatherReport] {
        var text: [UInt8] = []
        var bits = 0
        var value = 0
        var tab = false
        for byte in bytes {
            value = value << 8 | Int(byte)
            bits += 8
            while bits >= 6 {
                bits -= 6
                let symbol = value >> bits & 63
                if tab {
                    text.append(contentsOf: repeatElement(32, count: symbol))
                    tab = false
                } else if symbol == 28 {
                    tab = true
                } else {
                    text.append(dlac[symbol])
                }
            }
            value &= (1 << bits) - 1
        }
        let delimited = String(decoding: text, as: UTF8.self)
            .replacingOccurrences(of: "\u{1E}", with: "\u{3}")
            .replacingOccurrences(of: "\u{1A}", with: "")
        return delimited.split(separator: "\u{3}").compactMap { message in
            let clean = message.trimmingCharacters(in: .whitespacesAndNewlines)
            let words = clean.split(whereSeparator: \.isWhitespace)
            guard words.count >= 2, ["METAR", "SPECI", "TAF"].contains(String(words[0])) else { return nil }
            let stationIndex = words[1] == "AMD" || words[1] == "COR" ? 2 : 1
            guard stationIndex < words.count, (3...5).contains(words[stationIndex].count),
                  words[stationIndex].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
            return UATWeatherReport(kind: String(words[0]), station: String(words[stationIndex]),
                                    text: clean, received: received)
        }
    }

    private static func decodeRadar(_ bytes: [UInt8], product: UATRadarProduct, observation: Date) -> [UATRadarTile] {
        guard bytes.count >= 4 else { return [] }
        let south = bytes[0] & 0x40 != 0
        let block = Int(bytes[0] & 0x0F) << 16 | Int(bytes[1]) << 8 | Int(bytes[2])
        let scale = Int(bytes[0] >> 4 & 3)
        guard scale < 3, block < 607_500 else { return [] }
        if bytes[0] & 0x80 != 0 {
            var pixels: [UInt8] = []
            pixels.reserveCapacity(128)
            for run in bytes.dropFirst(3) {
                let count = Int(run >> 3) + 1
                guard pixels.count + count <= 128 else { return [] }
                pixels.append(contentsOf: repeatElement(run & 7, count: count))
            }
            guard pixels.count == 128 else { return [] }
            return [tile(product, block, south, scale, pixels, observation)]
        }

        let bitmaskLength = Int(bytes[3] & 15)
        guard bitmaskLength <= bytes.count - 3 else { return [] }
        let empty = [UInt8](repeating: 0, count: 128)
        var result = [tile(product, block, south, scale, empty, observation)]
        let rowStart = block / 450 * 450
        let step = block >= 405_000 ? 2 : 1
        var following = 1
        for index in 0..<bitmaskLength {
            let firstBit = index == 0 ? 4 : 0
            for bit in firstBit..<8 {
                if bytes[index + 3] & (1 << bit) != 0 {
                    let cleared = rowStart + (block - rowStart + step * following) % 450
                    result.append(tile(product, cleared, south, scale, empty, observation))
                }
                following += 1
            }
        }
        return result
    }

    private static func tile(_ product: UATRadarProduct, _ block: Int, _ south: Bool, _ scale: Int,
                             _ pixels: [UInt8], _ observation: Date) -> UATRadarTile {
        let multiplier = Double([1, 5, 9][scale])
        let block = block >= 405_000 ? block & ~1 : block
        let blockLatitude = Double(block / 450) / 15
        let blockLongitude = Double(block % 450) * 0.8
        let north = south ? -blockLatitude : blockLatitude + 1.0 / 15
        let west = blockLongitude >= 180 ? blockLongitude - 360 : blockLongitude
        return UATRadarTile(product: product, block: block, south: south, scale: scale, north: north, west: west,
                            height: multiplier / 15, width: (block >= 405_000 ? 1.6 : 0.8) * multiplier,
                            pixels: pixels, observation: observation)
    }
}
