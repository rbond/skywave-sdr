import Foundation

enum SatellitePlannerError: LocalizedError {
    case invalid(String)
    var errorDescription: String? { if case .invalid(let message) = self { return message }; return nil }
}

struct SatelliteObserver: Codable, Equatable, Hashable, Sendable {
    var name = "Observing location"
    var latitude: Double
    var longitude: Double
    var altitudeMeters = 0.0
    var timeZoneIdentifier: String? = nil
    var timeZone: TimeZone { timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? TimeZone(secondsFromGMT: 0)! }
    var timeZoneLabel: String { timeZoneIdentifier ?? "UTC · site time zone not set" }
    func sameSite(as other: Self) -> Bool {
        latitude == other.latitude && longitude == other.longitude && altitudeMeters == other.altitudeMeters
    }
    func format(_ date: Date, date dateStyle: Date.FormatStyle.DateStyle = .abbreviated,
                time timeStyle: Date.FormatStyle.TimeStyle = .standard) -> String {
        date.formatted(Date.FormatStyle(date: dateStyle, time: timeStyle, timeZone: timeZone))
    }
    var valid: Bool {
        latitude.isFinite && longitude.isFinite && altitudeMeters.isFinite &&
        (-90...90).contains(latitude) && (-180...180).contains(longitude) &&
        (-500...9_000).contains(altitudeMeters) && name.utf8.count <= 160 &&
        (timeZoneIdentifier.map { $0.utf8.count <= 100 && TimeZone(identifier: $0) != nil } ?? true)
    }

    /// Four-character Maidenhead locator for this observing site's coordinates.
    var gridSquare: String? {
        guard latitude.isFinite, longitude.isFinite,
              (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        // Include the north/east endpoints in the last cell instead of producing a nineteenth field.
        let lon = Int(min(longitude + 180, 360.0.nextDown))
        let lat = Int(min(latitude + 90, 180.0.nextDown))
        let letters = Array("ABCDEFGHIJKLMNOPQR")
        return "\(letters[lon / 20])\(letters[lat / 10])\((lon % 20) / 2)\(lat % 10)"
    }

    static func maidenhead(_ text: String) -> Self? {
        let b = Array(text.uppercased().trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        guard [4, 6, 8].contains(b.count), (65...82).contains(b[0]), (65...82).contains(b[1]),
              (48...57).contains(b[2]), (48...57).contains(b[3]) else { return nil }
        var lon = Double(b[0] - 65) * 20 - 180 + Double(b[2] - 48) * 2
        var lat = Double(b[1] - 65) * 10 - 90 + Double(b[3] - 48)
        var width = 2.0, height = 1.0
        if b.count >= 6 {
            guard (65...88).contains(b[4]), (65...88).contains(b[5]) else { return nil }
            width /= 24; height /= 24
            lon += Double(b[4] - 65) * width; lat += Double(b[5] - 65) * height
        }
        if b.count == 8 {
            guard (48...57).contains(b[6]), (48...57).contains(b[7]) else { return nil }
            width /= 10; height /= 10
            lon += Double(b[6] - 48) * width; lat += Double(b[7] - 48) * height
        }
        return Self(name: text.uppercased(), latitude: lat + height / 2, longitude: lon + width / 2)
    }
}

struct SatelliteSavedLocation: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var observer: SatelliteObserver
    var modifiedAt = Date()
    var valid: Bool {
        observer.valid && !observer.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        modifiedAt.timeIntervalSince1970.isFinite
    }
}

/// Validate external elements before invoking the vendor's numerical initializer.
/// Its legacy string/JSON parsers contain force unwraps, so they are never used here.
struct SatelliteElements: Codable, Equatable, Sendable {
    var line1: String
    var line2: String

    func parsed(name: String) throws -> Elements {
        let a = Array(line1.utf8), b = Array(line2.utf8)
        guard a.count == 69, b.count == 69, a.allSatisfy({ $0 < 128 }), b.allSatisfy({ $0 < 128 }),
              a[0] == 49, b[0] == 50 else { throw SatellitePlannerError.invalid("Invalid orbital element lines.") }
        func field(_ bytes: [UInt8], _ range: Range<Int>) -> String {
            String(decoding: bytes[range], as: UTF8.self).trimmingCharacters(in: .whitespaces)
        }
        func number(_ bytes: [UInt8], _ range: Range<Int>) throws -> Double {
            guard let value = Double(field(bytes, range)), value.isFinite else {
                throw SatellitePlannerError.invalid("Invalid orbital element number.")
            }
            return value
        }
        func checksum(_ bytes: [UInt8]) -> Bool {
            let sum = bytes.prefix(68).reduce(0) { $0 + ((48...57).contains($1) ? Int($1 - 48) : $1 == 45 ? 1 : 0) }
            return bytes[68] == UInt8(sum % 10 + 48)
        }
        func catalogID(_ value: String) -> UInt? {
            if let id = UInt(value) { return id }
            let letters = Array("ABCDEFGHJKLMNPQRSTUVWXYZ")
            guard let first = value.first, let prefix = letters.firstIndex(of: first), value.count == 5,
                  let suffix = UInt(value.dropFirst()) else { return nil }
            return UInt(prefix + 10) * 10000 + suffix
        }
        guard checksum(a), checksum(b), let id = catalogID(field(a, 2..<7)), id > 0,
              catalogID(field(b, 2..<7)) == id else { throw SatellitePlannerError.invalid("Orbital element identifier or checksum mismatch.") }
        let year = try number(a, 18..<20), day = try number(a, 20..<32)
        let inclination = try number(b, 8..<16), node = try number(b, 17..<25)
        let perigee = try number(b, 34..<42), anomaly = try number(b, 43..<51), motion = try number(b, 52..<63)
        guard let eccentricity = Double("0." + field(b, 26..<33)),
              (0..<1).contains(eccentricity), (0...180).contains(inclination),
              (0..<360).contains(node), (0..<360).contains(perigee), (0..<360).contains(anomaly),
              (0.01...18).contains(motion), (0...99).contains(year), (1..<367).contains(day),
              a[53] == 32 || a[53] == 43 || a[53] == 45,
              a[54..<59].allSatisfy({ (48...57).contains($0) }),
              a[59] == 43 || a[59] == 45, (48...57).contains(a[60]) else {
            throw SatellitePlannerError.invalid("Orbital elements are outside supported ranges.")
        }
        let exponent = Int(a[60] - 48) * (a[59] == 45 ? -1 : 1)
        let drag = (Double(field(a, 54..<59)) ?? 0) * 1e-5 * pow(10, Double(exponent)) * (a[53] == 45 ? -1 : 1)
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let fullYear = Int(year) + (year < 57 ? 2000 : 1900)
        guard let start = calendar.date(from: DateComponents(year: fullYear, month: 1, day: 1)) else {
            throw SatellitePlannerError.invalid("Invalid orbital epoch.")
        }
        return Elements(commonName: name, noradIndex: id, launchName: field(a, 9..<17),
                        t₀: start.addingTimeInterval((day - 1) * 86_400), e₀: eccentricity,
                        i₀: inclination, ω₀: perigee, Ω₀: node, M₀: anomaly, n₀: motion,
                        ephemType: 0, tleClass: "U", tleNumber: 0, revNumber: 0, dragCoeff: drag)
    }

    var epoch: Date? { (try? parsed(name: "" )).map { Date(ds1950: $0.t₀) } }
}

struct SatelliteDownlink: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var name: String
    var frequencyHz: Double
    var upperHz: Double?
    var mode: String
    var source: String
    var reportedStatus: String
    var updated: Date?
    var isPassband: Bool { (upperHz ?? frequencyHz) > frequencyHz }
    var valid: Bool {
        !id.isEmpty && id.utf8.count <= 100 && name.utf8.count <= 240 && mode.utf8.count <= 80 &&
        frequencyHz.isFinite && (100_000...10_000_000_000).contains(frequencyHz) &&
        (upperHz.map { $0.isFinite && $0 >= frequencyHz && $0 <= 10_000_000_000 } ?? true) &&
        source.utf8.count <= 1200 && reportedStatus.utf8.count <= 160
    }
}

struct SatelliteRecord: Codable, Identifiable, Equatable, Sendable {
    var id: Int
    var name: String
    var category: String
    var elements: SatelliteElements
    var downlinks: [SatelliteDownlink]
    var source: String
    var fetchedAt: Date
    var operatingReport: String? = nil
    var operatingReportAt: Date? = nil
    var operatingCheckedAt: Date? = nil
    var aliases: [String]? = nil
    var alternateNames: [String] { aliases ?? [] }
    func matchesSearch(_ query: String) -> Bool {
        func normalized(_ text: String) -> String {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .filter { $0.isLetter || $0.isNumber }
        }
        let needle = normalized(query)
        return needle.isEmpty || ([name, String(id)] + alternateNames).contains { normalized($0).contains(needle) }
    }
    var valid: Bool {
        id > 0 && name.utf8.count <= 160 && !name.isEmpty && source.utf8.count <= 200 &&
        ["Amateur", "Weather"].contains(category) && downlinks.count <= 24 &&
        downlinks.allSatisfy(\.valid) && Set(downlinks.map(\.id)).count == downlinks.count &&
        (try? elements.parsed(name: name).noradIndex) == UInt(id) && fetchedAt.timeIntervalSince1970.isFinite &&
        (operatingReport?.utf8.count ?? 0) <= 240 && alternateNames.count <= 24 && alternateNames.allSatisfy { $0.utf8.count <= 160 }
    }
}

struct SatelliteRadioBand: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var minimumMHz = 144.0
    var maximumMHz = 148.0
    var modes = "FM,NFM"
    var stepHz = 5_000.0
    var gridOriginHz = 0.0
    var valid: Bool {
        [minimumMHz, maximumMHz, stepHz, gridOriginHz].allSatisfy(\.isFinite) &&
        minimumMHz >= 0.1 && maximumMHz > minimumMHz && maximumMHz <= 10_000 &&
        (1...100_000).contains(stepHz) && (0...10_000_000_000).contains(gridOriginHz) && modes.utf8.count <= 160
    }
    func supports(_ frequency: Double, mode: String) -> Bool {
        frequency >= minimumMHz * 1e6 && frequency <= maximumMHz * 1e6 &&
        modes.uppercased().split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.contains(Self.normalize(mode))
    }
    static func normalize(_ mode: String) -> String {
        switch mode.uppercased() { case "FMN": return "NFM"; case "F3E": return "FM"; default: return mode.uppercased() }
    }
    func rounded(_ frequency: Double) -> Double { gridOriginHz + ((frequency - gridOriginHz) / stepHz).rounded() * stepHz }
}

struct SatelliteRadioProfile: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name = "My radio"
    var bands = [SatelliteRadioBand()]
    var memoryPrefix = "SAT"
    var memoryNameLength = 8
    var memoryStart = 1
    var memoryCapacity = 100
    var notes = ""
    var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.utf8.count <= 100 &&
        (1...24).contains(bands.count) && bands.allSatisfy(\.valid) &&
        memoryPrefix.utf8.count <= 16 && (1...32).contains(memoryNameLength) &&
        (0...100_000).contains(memoryStart) && (1...9999).contains(memoryCapacity) && notes.utf8.count <= 2000
    }
    func band(frequency: Double, mode: String) -> SatelliteRadioBand? {
        bands.first { $0.supports(frequency, mode: mode) }
    }
    static var starters: [Self] {
        [Self(id: UUID(uuidString: "34853E3D-7C2A-4DF9-AE31-000000000070")!, name: "Yaesu FT-70D", bands: [
            .init(minimumMHz: 137, maximumMHz: 174, modes: "FM,NFM,AM", stepHz: 5_000),
            .init(minimumMHz: 400, maximumMHz: 470, modes: "FM,NFM", stepHz: 5_000)], memoryNameLength: 6,
              notes: "Editable satellite receive bands, not a complete radio specification. Verify your regional model and selected VFO step. https://www.yaesu.com/product-detail.aspx?Model=FT-70DR"),
         Self(id: UUID(uuidString: "34853E3D-7C2A-4DF9-AE31-000000000074")!, name: "Kenwood TH-D74", bands: [
            .init(minimumMHz: 137, maximumMHz: 174, modes: "FM,NFM,AM", stepHz: 5_000),
            .init(minimumMHz: 400, maximumMHz: 470, modes: "FM,NFM", stepHz: 5_000),
            .init(minimumMHz: 137, maximumMHz: 174, modes: "USB,LSB,CW", stepHz: 20),
            .init(minimumMHz: 400, maximumMHz: 470, modes: "USB,LSB,CW", stepHz: 20)], memoryNameLength: 16,
              notes: "Editable satellite receive bands. SSB/CW use Band B fine tuning; confirm fine-tuning mode and step on the radio. https://www.kenwood.com/usa/Support/pdf/TH-D74A_D74E.pdf")]
    }
}

struct SatelliteTrackPoint: Codable, Equatable, Identifiable, Sendable {
    var date: Date
    var latitude: Double
    var longitude: Double
    var azimuth: Double
    var elevation: Double
    var rangeKm: Double
    /// Positive means receding; negative means approaching. Includes Earth's rotation.
    var rangeRateKmS: Double
    var id: Date { date }
    func shiftHz(_ nominal: Double) -> Double { -nominal * rangeRateKmS / 299_792.458 }
    func receiveHz(_ nominal: Double) -> Double { nominal + shiftHz(nominal) }
}

struct SatellitePass: Codable, Identifiable, Equatable, Sendable {
    var id: String
    var satelliteID: Int
    var start: Date
    var peak: Date
    var end: Date
    var maximumElevation: Double
    var startsBeforeWindow = false
    var endsAfterWindow = false
    var track: [SatelliteTrackPoint]
    var duration: TimeInterval { end.timeIntervalSince(start) }
}

struct SatelliteSavedPass: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var satellite: SatelliteRecord
    var observer: SatelliteObserver
    var minimumElevation: Double
    var pass: SatellitePass
    var savedAt = Date()
    var valid: Bool {
        satellite.valid && observer.valid && minimumElevation.isFinite && (0...80).contains(minimumElevation) &&
        pass.satelliteID == satellite.id && pass.start < pass.end && pass.peak >= pass.start && pass.peak <= pass.end &&
        pass.duration <= 7 * 86_400 && (2...5000).contains(pass.track.count) &&
        pass.track.allSatisfy { p in
            [p.latitude, p.longitude, p.azimuth, p.elevation, p.rangeKm, p.rangeRateKmS].allSatisfy(\.isFinite) &&
            (-90...90).contains(p.latitude) && (-180...180).contains(p.longitude) &&
            (0...360).contains(p.azimuth) && (-90...90).contains(p.elevation) &&
            (0...100_000).contains(p.rangeKm) && abs(p.rangeRateKmS) <= 20
        }
    }
}

/// Small, capability-negotiated chunks stay below the existing remote frame limit.
struct SatelliteCatalogChunk: Codable, Sendable {
    var requestID: UUID
    var index: Int
    var count: Int
    var records: [SatelliteRecord]
    var profiles: [SatelliteRadioProfile]
    var saved: [SatelliteSavedPass]
    var locations: [SatelliteSavedLocation]? = nil
}
