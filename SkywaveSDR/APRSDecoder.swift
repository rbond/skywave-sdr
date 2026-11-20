import Foundation

struct APRSPosition: Equatable, Sendable {
    let latitude: Double
    let longitude: Double
}

struct APRSWeather: Equatable, Sendable {
    var temperatureF: Int?
    var humidity: Int?
    var windMPH: Int?
}

struct APRSPacket: Identifiable, Sendable {
    let id = UUID()
    let time: Date
    let source: String
    let destination: String
    let path: [String]
    let body: String
    let object: String?
    let isObjectRemoval: Bool
    let position: APRSPosition?
    let weather: APRSWeather?

    var station: String { object.map { "\($0) · \(source)" } ?? source }

    init?(tnc2: String, time: Date = .now) {
        guard tnc2.utf8.count <= 512, let separator = tnc2.firstIndex(of: ":") else { return nil }
        let address = tnc2[..<separator].split(separator: ">", maxSplits: 1)
        guard address.count == 2 else { return nil }
        let route = address[1].split(separator: ",")
        guard let destination = route.first, !address[0].isEmpty else { return nil }
        self.init(source: String(address[0]), destination: String(destination),
                  path: route.dropFirst().map(String.init),
                  body: String(tnc2[tnc2.index(after: separator)...]), time: time)
    }

    init?(ax25: [UInt8], time: Date) {
        guard ax25.count >= 16 else { return nil }
        var addresses: [String] = []
        var offset = 0
        while offset + 7 <= ax25.count, addresses.count < 10 {
            let name = ax25[offset..<offset + 6].map { $0 >> 1 }
            let flags = ax25[offset + 6]
            guard name.allSatisfy({ $0 == 32 || (48...57).contains($0) || (65...90).contains($0) }) else { return nil }
            let call = String(decoding: name, as: UTF8.self).trimmingCharacters(in: .whitespaces)
            guard !call.isEmpty else { return nil }
            let ssid = (flags >> 1) & 15
            let repeated = addresses.count >= 2 && flags & 0x80 != 0
            addresses.append(call + (ssid > 0 ? "-\(ssid)" : "") + (repeated ? "*" : ""))
            offset += 7
            if flags & 1 != 0 { break }
        }
        guard addresses.count >= 2, offset + 2 <= ax25.count,
              ax25[offset - 1] & 1 != 0, ax25[offset] & 0xEF == 0x03, ax25[offset + 1] == 0xF0 else { return nil }
        self.init(source: addresses[1], destination: addresses[0], path: Array(addresses.dropFirst(2)),
                  body: String(decoding: ax25[(offset + 2)...], as: UTF8.self), time: time)
    }

    private init?(source: String, destination: String, path: [String], body: String, time: Date) {
        guard !source.isEmpty, !destination.isEmpty, !body.isEmpty else { return nil }
        self.source = source
        self.destination = destination
        self.path = path
        self.body = body
        self.time = time
        let bytes = Array(body.utf8)
        let offset: Int?
        switch bytes.first {
        case 33, 61: offset = 1                        // ! or =
        case 47, 64: offset = 8                        // / or @ with timestamp
        case 59 where bytes.count >= 18 && (bytes[10] == 42 || bytes[10] == 95): offset = 18 // live or killed object
        default: offset = nil
        }
        object = offset == 18 ? String(decoding: bytes[1..<10], as: UTF8.self)
            .trimmingCharacters(in: .whitespaces) : nil
        isObjectRemoval = offset == 18 && bytes[10] == 95
        let coordinate = offset.flatMap { Self.parsePosition(Array(bytes.dropFirst($0))) }
        position = coordinate?.position
        if let coordinate, coordinate.symbol == 95, let offset {
            weather = Self.parseWeather(String(decoding: bytes.dropFirst(offset + coordinate.length), as: UTF8.self))
        } else if bytes.first == 95 {
            weather = Self.parseWeather(String(decoding: bytes.dropFirst(9), as: UTF8.self))
        } else {
            weather = nil
        }
    }

    private static func parsePosition(_ bytes: [UInt8]) -> (position: APRSPosition, symbol: UInt8, length: Int)? {
        func degrees(_ code: ArraySlice<UInt8>, digits: Int, maximum: Double) -> Double? {
            let values = Array(code)
            guard values[digits + 2] == 46,
                  let deg = Double(String(decoding: values.prefix(digits), as: UTF8.self)) else { return nil }
            let minuteDigits = Array(values[digits..<(values.count - 1)])
            let firstSpace = minuteDigits.firstIndex(of: 32)
            var normalized = minuteDigits.map { $0 == 32 ? UInt8(48) : $0 }
            if let firstSpace { normalized[firstSpace] = 53 }
            guard let min = Double(String(decoding: normalized, as: UTF8.self)),
                  deg >= 0, (0..<60).contains(min), deg + min / 60 <= maximum else { return nil }
            let hemisphere = values.last!
            guard maximum == 90 ? (hemisphere == 78 || hemisphere == 83) : (hemisphere == 69 || hemisphere == 87) else { return nil }
            return (deg + min / 60) * (hemisphere == 83 || hemisphere == 87 ? -1 : 1)
        }
        if bytes.count >= 19, let lat = degrees(bytes[0..<8], digits: 2, maximum: 90),
           let lon = degrees(bytes[9..<18], digits: 3, maximum: 180) {
            return (APRSPosition(latitude: lat, longitude: lon), bytes[18], 19)
        }
        guard bytes.count >= 13, bytes[0] == 47 || bytes[0] == 92 || (65...90).contains(bytes[0]),
              bytes[1..<9].allSatisfy({ (33...123).contains($0) }) else { return nil }
        func base91(_ values: ArraySlice<UInt8>) -> Double {
            Double(values.reduce(0) { $0 * 91 + Int($1 - 33) })
        }
        let lat = 90 - base91(bytes[1..<5]) / 380_926
        let lon = -180 + base91(bytes[5..<9]) / 190_463
        guard (-90...90).contains(lat), (-180...180).contains(lon) else { return nil }
        return (APRSPosition(latitude: lat, longitude: lon), bytes[9], 13)
    }

    private static func parseWeather(_ text: String) -> APRSWeather {
        func value(_ key: String, length: Int) -> Int? {
            guard let range = text.range(of: "\(key)[0-9]{\(length)}", options: .regularExpression) else { return nil }
            return Int(text[range].dropFirst())
        }
        let humidity = value("h", length: 2).map { $0 == 0 ? 100 : $0 }
        let wind = text.count >= 7 && text.dropFirst(3).first == "/" ? Int(text.dropFirst(4).prefix(3)) : value("s", length: 3)
        return APRSWeather(temperatureF: value("t", length: 3) ?? value("t-", length: 2),
                           humidity: humidity, windMPH: wind)
    }
}

/// Retains station positions across status/weather packets and honors object withdrawals.
struct APRSStationHistory {
    struct Station {
        var packet: APRSPacket
        var position: APRSPosition?
        var weather: APRSWeather?
    }
    private(set) var stations: [String: Station] = [:]
    private(set) var recent: [APRSPacket] = []

    mutating func receive(_ packet: APRSPacket) {
        if packet.isObjectRemoval {
            stations.removeValue(forKey: packet.station)
        } else {
            let prior = stations[packet.station]
            if prior == nil, stations.count >= 500,
               let oldest = stations.min(by: { $0.value.packet.time < $1.value.packet.time }) {
                stations.removeValue(forKey: oldest.key)
            }
            stations[packet.station] = Station(packet: packet, position: packet.position ?? prior?.position,
                                              weather: packet.weather ?? prior?.weather)
        }
        recent.insert(packet, at: 0)
        if recent.count > 400 { recent.removeLast() }
    }
}

/// Bell 202 AFSK demodulator for the native 48 kHz FM audio stream.
final class APRSDecoder: @unchecked Sendable {
    static let frequency: UInt32 = 144_390_000
    private static let tones = (0..<60).map { index -> (Float, Float, Float, Float) in
        let phase = Double(index) * 2 * .pi / 12_000
        return (Float(cos(phase * 1200)), Float(sin(phase * 1200)),
                Float(cos(phase * 2200)), Float(sin(phase * 2200)))
    }

    private struct Correlation {
        var markI: Float = 0, markQ: Float = 0, spaceI: Float = 0, spaceQ: Float = 0
    }
    private var decimationPhase = 0
    private var clock = 0
    private var position = 0
    private var history = Array(repeating: Correlation(), count: 10)
    private var sum = Correlation()
    private var paths = Array(repeating: HDLCFrameDecoder(requireTraining: false), count: 10)
    private var lastFrame: [UInt8] = []
    private var lastTime = Date.distantPast
    private let onPacket: @Sendable (APRSPacket) -> Void

    init(onPacket: @escaping @Sendable (APRSPacket) -> Void) { self.onPacket = onPacket }

    func append(_ stereo: [Float], endingAt time: Date) {
        let frames = stereo.count / 2
        for frame in stride(from: decimationPhase, to: frames, by: 4) {
            let input = stereo[frame * 2]
            let sample = input.isFinite ? input : 0
            let (mi, mq, si, sq) = Self.tones[clock]
            let next = Correlation(markI: sample * mi, markQ: sample * mq, spaceI: sample * si, spaceQ: sample * sq)
            let previous = history[position]
            history[position] = next
            position = (position + 1) % 10
            sum.markI += next.markI - previous.markI
            sum.markQ += next.markQ - previous.markQ
            sum.spaceI += next.spaceI - previous.spaceI
            sum.spaceQ += next.spaceQ - previous.spaceQ
            let markPower = sum.markI * sum.markI + sum.markQ * sum.markQ
            let spacePower = sum.spaceI * sum.spaceI + sum.spaceQ * sum.spaceQ
            if let decoded = paths[clock % 10].push(mark: markPower > spacePower),
               decoded != lastFrame || abs(time.timeIntervalSince(lastTime)) > 0.12,
               let packet = APRSPacket(ax25: decoded, time: time) {
                lastFrame = decoded
                lastTime = time
                onPacket(packet)
            }
            clock = (clock + 1) % 60
        }
        decimationPhase = (decimationPhase + 4 - frames % 4) % 4
    }
}
