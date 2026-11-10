import Foundation

struct GPSSignalFix: Equatable {
    let latitude: Double
    let longitude: Double
    let altitude: Double?
    let hdop: Double?
    let satellitesUsed: Int
    let utc: String
}

struct GPSSignalSatellite: Identifiable, Equatable {
    let id: Int
    var strength: Double?
    var doppler: Double?
    var azimuth: Double?
    var elevation: Double?
    var used = false
}

struct GPSSignalData {
    private struct Tracking {
        let strength: Double
        let doppler: Double
        let receivedAt: Date
    }

    private struct SkyReport {
        let total: Int
        var next: Int
        var satellites: [Int: GPSSignalSatellite]
    }

    private(set) var fix: GPSSignalFix?
    private(set) var navigation = GPSNavigationData()
    private var fixReceivedAt = Date.distantPast
    private var skyReceivedAt = Date.distantPast
    private var tracked: [Int: Tracking] = [:]
    private var sky: [Int: GPSSignalSatellite] = [:]
    private var pendingSky: SkyReport?
    private var used: Set<Int> = []
    private var usedReceivedAt = Date.distantPast

    mutating func ingestTracking(_ line: String, now: Date = .now) {
        guard line.hasPrefix("$CH,") else { navigation.ingest(line); return }
        let fields = line.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count > 10, fields[5] == "L1CA",
              let id = Int(fields[6]), (1...32).contains(id),
              let locked = Self.number(fields[7]), locked >= 0.5,
              let strength = Self.number(fields[8]), (0...80).contains(strength),
              let doppler = Self.number(fields[10]), abs(doppler) < 30_000 else { return }
        tracked[id] = Tracking(strength: strength, doppler: doppler, receivedAt: now)
    }

    mutating func ingestNMEA(_ line: String, now: Date = .now) {
        let bytes = Array(line.utf8)
        guard bytes.count <= 256, bytes.first == 36,
              let end = bytes.firstIndex(of: 42), end + 3 == bytes.count,
              let checksum = UInt8(String(decoding: bytes[(end + 1)...], as: UTF8.self), radix: 16),
              bytes[1..<end].reduce(UInt8(0), ^) == checksum else { return }
        let body = String(decoding: bytes[1..<end], as: UTF8.self)
        let fields = body.split(separator: ",", omittingEmptySubsequences: false)
        guard let sentence = fields.first, sentence.hasPrefix("GP") || sentence.hasPrefix("GN") else { return }
        switch sentence.suffix(3) {
        case "GGA": updateFix(fields, now: now)
        case "GSA":
            // GN talkers can report several constellations. System ID 1 is GPS.
            if fields.count > 18, !fields[18].isEmpty, fields[18] != "1" { return }
            guard fields.count > 14 else { return }
            used = fields[2] == "2" || fields[2] == "3"
                ? Set(fields[3...14].compactMap { Int($0) }.filter { (1...32).contains($0) }) : []
            usedReceivedAt = now
        case "GSV": updateSky(fields, now: now)
        default: break
        }
    }

    func satellites(now: Date = .now, live: Bool) -> [GPSSignalSatellite] {
        var satellites = !live || now.timeIntervalSince(skyReceivedAt) <= 8 ? sky : [:]
        let showUsed = !live || (currentFix(now: now, live: true) != nil && now.timeIntervalSince(usedReceivedAt) <= 8)
        for (id, signal) in tracked where !live || now.timeIntervalSince(signal.receivedAt) <= 8 {
            var satellite = satellites[id] ?? GPSSignalSatellite(id: id)
            satellite.strength = signal.strength
            satellite.doppler = signal.doppler
            satellites[id] = satellite
        }
        return satellites.values.map {
            var satellite = $0
            satellite.used = showUsed && used.contains(satellite.id)
            return satellite
        }.sorted { $0.id < $1.id }
    }

    func currentFix(now: Date = .now, live: Bool) -> GPSSignalFix? {
        !live || now.timeIntervalSince(fixReceivedAt) <= 8 ? fix : nil
    }

    private mutating func updateFix(_ fields: [Substring], now: Date) {
        guard fields.count > 10, let quality = Int(fields[6]),
              let count = Int(fields[7]), (0...32).contains(count) else { return }
        guard quality > 0 else {
            fix = nil
            used.removeAll()
            return
        }
        guard count >= 4, let latitude = Self.coordinate(fields[2], hemisphere: fields[3], latitude: true),
              let longitude = Self.coordinate(fields[4], hemisphere: fields[5], latitude: false) else { return }
        let time = Array(fields[1].prefix(6))
        let utc = time.count == 6 && time.allSatisfy(\.isNumber)
            ? "\(String(time[0..<2])):\(String(time[2..<4])):\(String(time[4..<6])) UTC" : ""
        fix = GPSSignalFix(latitude: latitude, longitude: longitude,
                           altitude: fields[10] == "M" ? Self.number(fields[9]) : nil,
                           hdop: Self.number(fields[8]), satellitesUsed: count, utc: utc)
        fixReceivedAt = now
    }

    private mutating func updateSky(_ fields: [Substring], now: Date) {
        guard fields.count > 3, let total = Int(fields[1]), let sequence = Int(fields[2]),
              (1...9).contains(total), (1...total).contains(sequence) else { return }
        if sequence == 1 { pendingSky = SkyReport(total: total, next: 1, satellites: [:]) }
        guard var report = pendingSky, report.total == total, report.next == sequence else { return }
        for offset in stride(from: 4, to: fields.count - 3, by: 4) {
            guard let id = Int(fields[offset]), (1...32).contains(id),
                  let elevation = Self.number(fields[offset + 1]), (0...90).contains(elevation),
                  let azimuth = Self.number(fields[offset + 2]), (0...360).contains(azimuth) else { continue }
            let strength = Self.number(fields[offset + 3]).flatMap { (1...80).contains($0) ? $0 : nil }
            report.satellites[id] = GPSSignalSatellite(id: id, strength: strength,
                                                       azimuth: azimuth, elevation: elevation)
        }
        if sequence == total {
            sky = report.satellites
            skyReceivedAt = now
            pendingSky = nil
        } else {
            report.next += 1
            pendingSky = report
        }
    }

    private static func number(_ field: Substring) -> Double? {
        guard let number = Double(field), number.isFinite else { return nil }
        return number
    }

    private static func coordinate(_ value: Substring, hemisphere: Substring, latitude: Bool) -> Double? {
        let positive: Substring = latitude ? "N" : "E"
        let negative: Substring = latitude ? "S" : "W"
        guard hemisphere == positive || hemisphere == negative, let raw = number(value), raw >= 0 else { return nil }
        let degrees = floor(raw / 100)
        let minutes = raw - 100 * degrees
        let decimal = degrees + minutes / 60
        guard minutes < 60, decimal <= (latitude ? 90 : 180) else { return nil }
        return decimal * (hemisphere == negative ? -1 : 1)
    }
}
