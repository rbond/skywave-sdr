import Foundation

/// The actual Skywave input, independent of digipeater/Internet path metadata.
/// Missing provenance in an older archive remains unknown.
struct APRSReceiveSource: Codable, Equatable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case kenwoodUSB, kenwoodBluetooth, bbLink, radtelUSB, radtelBluetooth, usbTNC, sdr, aprsIS
    }
    let kind: Kind
    var radioID: UUID? = nil
    var isRF: Bool { kind != .aprsIS }
    var label: String {
        switch kind {
        case .kenwoodUSB: "Kenwood · USB"
        case .kenwoodBluetooth: "Kenwood · Bluetooth"
        case .bbLink: "Kenwood · B.B. Link"
        case .radtelUSB: "Radtel · USB"
        case .radtelBluetooth: "Radtel · Bluetooth"
        case .usbTNC: "USB KISS TNC"
        case .sdr: "SDR receiver"
        case .aprsIS: "APRS-IS"
        }
    }
    var receptionLabel: String { "\(isRF ? "Heard on" : "Received via") \(label)" }
}

struct APRSPosition: Codable, Equatable, Sendable {
    let latitude: Double
    let longitude: Double
}

/// A successful local Internet submission, kept apart from received stations.
/// It records the encoded public position, never a live GPS fix or RF reception.
struct APRSSubmittedBeacon: Codable, Equatable, Identifiable, Sendable {
    let source: String
    let position: APRSPosition
    let symbol: String
    let submittedAt: Date
    var id: String { "submitted:" + source }
    var label: String { source + " · Submitted here" }
    var valid: Bool {
        let parts = source.split(separator: "-", omittingEmptySubsequences: false)
        let letters = source.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || $0 == 45 }
        return (3...9).contains(source.utf8.count) && letters && (1...2).contains(parts.count)
            && parts[0].utf8.count >= 3 && (parts.count == 1 || (1...2).contains(parts[1].utf8.count))
            && position.valid && APRSPacket.validSymbol(symbol) && submittedAt.timeIntervalSince1970.isFinite
    }
}

struct APRSWeather: Codable, Equatable, Sendable {
    var temperatureF: Int?
    var humidity: Int?
    var windMPH: Int?
}

struct APRSPacket: Identifiable, Codable, Sendable {
    let id: UUID
    let time: Date
    let source: String
    let destination: String
    let path: [String]
    let body: String
    let object: String?
    let isObjectRemoval: Bool
    let position: APRSPosition?
    let weather: APRSWeather?
    var receivedVia: APRSReceiveSource? = nil

    func received(on input: APRSReceiveSource) -> Self {
        var result = self; result.receivedVia = input; return result
    }

    var station: String { object.map { "\($0) · \(source)" } ?? source }
    /// The symbol is decoded from the original position report, never inferred
    /// from a station's callsign, SSID, weather cache or a later status packet.
    /// Numeric overlays in compressed positions are normalized to 0...9.
    var symbol: String? {
        let bytes = Array(body.utf8)
        if let payload = Self.positionPayload(bytes),
           let report = Self.parsePosition(Array(bytes.dropFirst(payload.offset))) {
            return Self.symbol(table: report.table, code: report.symbol, compressed: report.compressed)
        }
        if Self.parseMicE(destination: destination, bytes: bytes) != nil {
            return Self.symbol(table: bytes[8], code: bytes[7])
        }
        return nil
    }

    static func validSymbol(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard bytes.count == 2, (33...126).contains(bytes[1]) else { return false }
        return bytes[0] == 47 || bytes[0] == 92 || (48...57).contains(bytes[0]) || (65...90).contains(bytes[0])
    }

    private static func symbol(table: UInt8, code: UInt8, compressed: Bool = false) -> String? {
        let normalized = compressed && (97...106).contains(table) ? table - 97 + 48 : table
        let result = String(decoding: [normalized, code], as: UTF8.self)
        return validSymbol(result) ? result : nil
    }
    /// One reception-age window for Health and Diagnostics on Mac and iPhone.
    static let recentReceptionMinutes = 10
    static let recentReceptionInterval = TimeInterval(recentReceptionMinutes * 60)

    private enum CodingKeys: String, CodingKey {
        case id, time, source, destination, path, body, object, isObjectRemoval, position, weather, receivedVia
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        time = try values.decode(Date.self, forKey: .time)
        source = try values.decode(String.self, forKey: .source)
        destination = try values.decode(String.self, forKey: .destination)
        path = try values.decode([String].self, forKey: .path)
        body = try values.decode(String.self, forKey: .body)
        object = try values.decodeIfPresent(String.self, forKey: .object)
        isObjectRemoval = try values.decode(Bool.self, forKey: .isObjectRemoval)
        // Older archives retained Mic-E payloads without their decoded position.
        position = try values.decodeIfPresent(APRSPosition.self, forKey: .position)
            ?? Self.parseMicE(destination: destination, bytes: Array(body.utf8))
        weather = try values.decodeIfPresent(APRSWeather.self, forKey: .weather)
        receivedVia = try values.decodeIfPresent(APRSReceiveSource.self, forKey: .receivedVia)
    }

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

    init?(source: String, destination: String, path: [String], body: String, time: Date, id: UUID = UUID()) {
        guard !source.isEmpty, !destination.isEmpty, !body.isEmpty else { return nil }
        self.id = id
        self.source = source
        self.destination = destination
        self.path = path
        self.body = body
        self.time = time
        let bytes = Array(body.utf8)
        let payload = Self.positionPayload(bytes)
        let offset = payload?.offset
        object = payload?.name
        isObjectRemoval = payload?.removed ?? false
        let coordinate = offset.flatMap { Self.parsePosition(Array(bytes.dropFirst($0))) }
        position = coordinate?.position ?? Self.parseMicE(destination: destination, bytes: bytes)
        if let coordinate, coordinate.symbol == 95, let offset {
            weather = Self.parseWeather(String(decoding: bytes.dropFirst(offset + coordinate.length), as: UTF8.self))
        } else if bytes.first == 95 {
            weather = Self.parseWeather(String(decoding: bytes.dropFirst(9), as: UTF8.self))
        } else {
            weather = nil
        }
    }

    private static func positionPayload(_ bytes: [UInt8]) -> (offset: Int, name: String?, removed: Bool)? {
        switch bytes.first {
        case 33, 61: return (1, nil, false) // ! or =
        case 47, 64:
            return bytes.count >= 8 ? (8, nil, false) : nil // / or @ with timestamp
        case 59 where bytes.count >= 18 && (bytes[10] == 42 || bytes[10] == 95):
            return (18, String(decoding: bytes[1..<10], as: UTF8.self).trimmingCharacters(in: .whitespaces), bytes[10] == 95)
        case 41: // Item: a 3...9 character printable name followed by ! or _.
            guard let delimiter = bytes.dropFirst().firstIndex(where: { $0 == 33 || $0 == 95 }),
                  (4...10).contains(delimiter), bytes[1..<delimiter].allSatisfy({ (32...126).contains($0) }) else { return nil }
            return (delimiter + 1, String(decoding: bytes[1..<delimiter], as: UTF8.self), bytes[delimiter] == 95)
        default: return nil
        }
    }

    /// APRS101 chapter 10: latitude/hemispheres are in the destination, longitude
    /// is in the information field. These bytes are ASCII, including controls;
    /// do not trim or sanitize the raw body before decoding.
    private static func parseMicE(destination: String, bytes: [UInt8]) -> APRSPosition? {
        guard bytes.count >= 9, [28, 29, 39, 96].contains(bytes[0]),
              (38...127).contains(bytes[1]), (38...97).contains(bytes[2]),
              bytes[3...6].allSatisfy({ (28...127).contains($0) }),
              (33...126).contains(bytes[7]),
              bytes[8] == 47 || bytes[8] == 92 || (48...57).contains(bytes[8]) || (65...90).contains(bytes[8]) else { return nil }
        let address = destination.split(separator: "-", omittingEmptySubsequences: false)
        guard (1...2).contains(address.count), address[0].utf8.count == 6 else { return nil }
        if address.count == 2 {
            guard !address[1].isEmpty, address[1].utf8.allSatisfy({ (48...57).contains($0) }),
                  let ssid = Int(address[1]), (0...15).contains(ssid) else { return nil }
        }
        let code = Array(address[0].utf8)
        var digits: [Int] = []
        var ambiguity = 0
        for (index, byte) in code.enumerated() {
            switch byte {
            case 48...57 where ambiguity == 0: digits.append(Int(byte - 48))
            case 65...74 where index < 3 && ambiguity == 0: digits.append(Int(byte - 65))
            case 80...89 where ambiguity == 0: digits.append(Int(byte - 80))
            case 75 where index == 2, 76 where index >= 2, 90 where index >= 2:
                ambiguity += 1; digits.append(0)
            default: return nil // Ambiguous digits must be a contiguous suffix.
            }
        }
        let latitudeDegrees = digits[0] * 10 + digits[1]
        let latitudeMinutes = digits[2] * 1000 + digits[3] * 100 + digits[4] * 10 + digits[5]
        var longitudeDegrees = Int(bytes[1]) - 28 + (code[4] >= 80 ? 100 : 0)
        if (180...189).contains(longitudeDegrees) { longitudeDegrees -= 80 }
        else if (190...199).contains(longitudeDegrees) { longitudeDegrees -= 190 }
        var longitudeMinutes = Int(bytes[2]) - 28
        if longitudeMinutes >= 60 { longitudeMinutes -= 60 }
        guard latitudeMinutes < 6000, longitudeDegrees < 180 else { return nil }
        // Match ordinary APRS ambiguity: display the centre of the reported cell,
        // applying the latitude's precision to longitude as required by Mic-E.
        let cell = [1, 10, 100, 1000, 6000][ambiguity]
        func minutes(_ hundredths: Int) -> Double {
            ambiguity == 0 ? Double(hundredths) / 100
                : (Double(hundredths / cell * cell) + Double(cell) / 2) / 100
        }
        let latitude = Double(latitudeDegrees) + minutes(latitudeMinutes) / 60
        let longitude = Double(longitudeDegrees) + minutes(longitudeMinutes * 100 + Int(bytes[3]) - 28) / 60
        let position = APRSPosition(latitude: latitude * (code[3] >= 80 ? 1 : -1),
                                    longitude: longitude * (code[5] >= 80 ? -1 : 1))
        return position.valid ? position : nil
    }

    private static func parsePosition(_ bytes: [UInt8]) -> (position: APRSPosition, symbol: UInt8, table: UInt8, length: Int, compressed: Bool)? {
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
            return (APRSPosition(latitude: lat, longitude: lon), bytes[18], bytes[8], 19, false)
        }
        guard bytes.count >= 13, bytes[0] == 47 || bytes[0] == 92 || (65...90).contains(bytes[0]) || (97...106).contains(bytes[0]),
              bytes[1..<9].allSatisfy({ (33...123).contains($0) }) else { return nil }
        func base91(_ values: ArraySlice<UInt8>) -> Double {
            Double(values.reduce(0) { $0 * 91 + Int($1 - 33) })
        }
        let lat = 90 - base91(bytes[1..<5]) / 380_926
        let lon = -180 + base91(bytes[5..<9]) / 190_463
        guard (-90...90).contains(lat), (-180...180).contains(lon) else { return nil }
        return (APRSPosition(latitude: lat, longitude: lon), bytes[9], bytes[0], 13, true)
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
struct APRSStationHistory: Codable {
    struct PositionSample: Codable, Equatable, Sendable {
        let position: APRSPosition
        let time: Date
        /// The input that delivered this position report, not its digipeater path.
        /// Older samples keep an unknown input until an original packet supplies it.
        var receivedVia: APRSReceiveSource? = nil
        var symbol: String? = nil
        var valid: Bool { position.valid && time.timeIntervalSince1970.isFinite && (symbol.map(APRSPacket.validSymbol) ?? true) }
        fileprivate var inputBucket: Int { receivedVia.map { $0.isRF ? 1 : 2 } ?? 0 }

        static func ordered(_ samples: [Self]) -> [Self] {
            var unique: [Self] = []
            for sample in samples {
                if let index = unique.firstIndex(where: { $0.position == sample.position && $0.time == sample.time && $0.receivedVia == sample.receivedVia }) {
                    // Enrich the same historical observation rather than adding
                    // duplicate trail points during legacy archive migration.
                    let current = unique[index].symbol
                    if let symbol = sample.symbol, APRSPacket.validSymbol(symbol),
                       current.map({ symbol < $0 }) ?? true { unique[index] = sample }
                } else { unique.append(sample) }
            }
            return unique.sorted {
                if $0.time != $1.time { return $0.time < $1.time }
                // Stable ties preserve distinct inputs and never depend on dictionary order.
                let left = $0.receivedVia.map { $0.kind.rawValue + ($0.radioID?.uuidString ?? "") } ?? ""
                let right = $1.receivedVia.map { $0.kind.rawValue + ($0.radioID?.uuidString ?? "") } ?? ""
                if left != right { return left < right }
                if $0.position.latitude != $1.position.latitude { return $0.position.latitude < $1.position.latitude }
                return $0.position.longitude < $1.position.longitude
            }
        }
    }
    struct Station: Codable, Identifiable {
        var id: String { packet.station }
        var packet: APRSPacket
        var position: APRSPosition?
        var weather: APRSWeather?
        var trail: [PositionSample] = []
        var lastRFHeardAt: Date? = nil
        var lastInternetHeardAt: Date? = nil
        /// Latest RF, Internet and unknown-input positions survive trail truncation.
        /// This optional, bounded enrichment is readable by older archives/peers.
        var latestPositions: [PositionSample]? = nil
        var positionAt: Date? { trail.last?.time }
        var positionReceivedVia: APRSReceiveSource? { trail.last?.receivedVia }
        var positionSymbol: String? { trail.last.flatMap { $0.position == position ? $0.symbol : nil } }
        var positionObservations: [PositionSample] { PositionSample.ordered(trail + (latestPositions ?? [])) }
        var validPositions: Bool {
            trail.count <= 32 && trail.allSatisfy(\.valid)
                && (latestPositions.map { $0.count <= 3 && $0.allSatisfy(\.valid)
                    && Set($0.map(\.inputBucket)).count == $0.count } ?? true)
        }
        func moving(at date: Date) -> Bool {
            guard trail.count > 1, let last = trail.last, date.timeIntervalSince(last.time) < 900 else { return false }
            return last.position.distance(to: trail[trail.count - 2].position) > 25
        }
        var weatherSummary: String {
            [weather?.temperatureF.map { "\($0)°F" }, weather?.humidity.map { "\($0)% humidity" },
             weather?.windMPH.map { "Wind \($0) mph" }].compactMap { $0 }.joined(separator: " · ")
        }
    }
    private(set) var stations: [String: Station] = [:]
    private(set) var recent: [APRSPacket] = []

    init() {}

    private enum CodingKeys: String, CodingKey { case stations, recent }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        stations = try values.decode([String: Station].self, forKey: .stations)
        recent = try values.decode([APRSPacket].self, forKey: .recent)
        // Restore newly decoded positions and their original input evidence.
        // Never replay receive(): loading history must not change counts, packet
        // order, latest-heard times or resurrect removed/evicted stations.
        guard stations.count <= 500, recent.count <= 400 else { return }
        let candidates = Dictionary(grouping: recent, by: \.station)
        for (key, var station) in stations {
            guard station.validPositions,
                  station.position?.valid ?? true,
                  station.trail.allSatisfy({ $0.time.timeIntervalSince1970.isFinite && $0.position.valid }) else { continue }
            let packets = (candidates[key] ?? []) + [station.packet]
            // A cache cannot claim an observation newer than that station's
            // latest packet. Apply the same bound used for raw-packet repair.
            var observations = station.positionObservations.filter { $0.time <= station.packet.time }
            for packet in packets {
                guard let position = packet.position, position.valid, packet.time.timeIntervalSince1970.isFinite,
                      packet.time <= station.packet.time else { continue }
                let sample = PositionSample(position: position, time: packet.time, receivedVia: packet.receivedVia, symbol: packet.symbol)
                if !observations.contains(sample) { observations.append(sample) }
            }
            let ordered = PositionSample.ordered(observations)
            if !ordered.isEmpty {
                station.trail = Array(ordered.suffix(32))
                station.position = station.trail.last?.position
                station.latestPositions = Self.latestPositions(in: ordered)
            }
            stations[key] = station
        }
    }

    private static func latestPositions(in samples: [PositionSample]) -> [PositionSample] {
        var latest: [Int: PositionSample] = [:]
        for sample in PositionSample.ordered(samples) { latest[sample.inputBucket] = sample }
        return PositionSample.ordered(Array(latest.values))
    }

    /// Merge saved observations without replaying reception, alerts or messages.
    mutating func merge(_ other: Self) {
        var seen = Set<UUID>()
        recent = (recent + other.recent).sorted {
            $0.time == $1.time ? $0.id.uuidString < $1.id.uuidString : $0.time > $1.time
        }.filter { seen.insert($0.id).inserted }
        for (key, incoming) in other.stations {
            guard let existing = stations[key] else { stations[key] = incoming; continue }
            var newest = incoming.packet.time > existing.packet.time ? incoming : existing
            let older = incoming.packet.time > existing.packet.time ? existing : incoming
            let trail = PositionSample.ordered(existing.trail + incoming.trail)
            newest.trail = Array(trail.suffix(32))
            let observations = existing.positionObservations + incoming.positionObservations
            newest.latestPositions = Self.latestPositions(in: observations)
            newest.position = newest.trail.last?.position ?? newest.position ?? older.position
            newest.weather = newest.weather ?? older.weather
            newest.lastRFHeardAt = [existing.lastRFHeardAt, incoming.lastRFHeardAt].compactMap { $0 }.max()
            newest.lastInternetHeardAt = [existing.lastInternetHeardAt, incoming.lastInternetHeardAt].compactMap { $0 }.max()
            stations[key] = newest
        }
        // A removal observed by either input takes precedence over an older cache.
        for packet in recent where packet.isObjectRemoval {
            if let station = stations[packet.station], station.packet.time <= packet.time {
                stations.removeValue(forKey: packet.station)
            }
        }
        stations = Dictionary(uniqueKeysWithValues: stations.values.sorted {
            $0.packet.time == $1.packet.time ? $0.id < $1.id : $0.packet.time > $1.packet.time
        }.prefix(500).map { ($0.id, $0) })
        recent = Array(recent.prefix(400))
    }

    mutating func receive(_ packet: APRSPacket) {
        if packet.isObjectRemoval {
            if stations[packet.station].map({ $0.packet.time <= packet.time }) ?? true { stations.removeValue(forKey: packet.station) }
        } else {
            let prior = stations[packet.station]
            if prior == nil, stations.count >= 500,
               let oldest = stations.min(by: { $0.value.packet.time < $1.value.packet.time }) {
                stations.removeValue(forKey: oldest.key)
            }
            var trail = prior?.trail ?? []
            var observations = prior?.positionObservations ?? []
            if let position = packet.position {
                let sample = PositionSample(position: position, time: packet.time, receivedVia: packet.receivedVia, symbol: packet.symbol)
                trail = Array(PositionSample.ordered(trail + [sample]).suffix(32))
                observations.append(sample)
            }
            let newest = prior.map { $0.packet.time > packet.time } == true ? prior!.packet : packet
            let rf = packet.receivedVia?.isRF == true ? packet.time : nil
            let internet = packet.receivedVia?.isRF == false ? packet.time : nil
            stations[packet.station] = Station(packet: newest, position: trail.last?.position ?? prior?.position,
                weather: newest.weather ?? prior?.weather ?? packet.weather, trail: trail,
                lastRFHeardAt: [prior?.lastRFHeardAt, rf].compactMap { $0 }.max(),
                lastInternetHeardAt: [prior?.lastInternetHeardAt, internet].compactMap { $0 }.max(),
                latestPositions: Self.latestPositions(in: observations))
        }
        recent.insert(packet, at: 0)
        recent.sort { $0.time > $1.time }
        if recent.count > 400 { recent.removeLast() }
    }
}

extension APRSPosition {
    var valid: Bool { latitude.isFinite && longitude.isFinite && (-90...90).contains(latitude) && (-180...180).contains(longitude) }
    /// Great-circle distance in metres and initial bearing in degrees clockwise from north.
    func distance(to other: Self) -> Double {
        let a = latitude * .pi / 180, b = other.latitude * .pi / 180
        let dlat = b - a, dlon = (other.longitude - longitude) * .pi / 180
        let h = pow(sin(dlat / 2), 2) + cos(a) * cos(b) * pow(sin(dlon / 2), 2)
        return 6_371_000 * 2 * asin(sqrt(min(1, max(0, h))))
    }
    func bearing(to other: Self) -> Double {
        let a = latitude * .pi / 180, b = other.latitude * .pi / 180, dlon = (other.longitude - longitude) * .pi / 180
        return (atan2(sin(dlon) * cos(b), cos(a) * sin(b) - sin(a) * cos(b) * cos(dlon)) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }
}
