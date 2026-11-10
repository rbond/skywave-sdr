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

struct GPSUTCClock: Equatable {
    let secondsOfDay: Double
    let receivedAt: ContinuousClock.Instant
    let satellite: String?

    func isFresh(at now: ContinuousClock.Instant) -> Bool {
        receivedAt.duration(to: now) <= .seconds(satellite == nil ? 8 : 18)
    }

    func text(at now: ContinuousClock.Instant) -> String {
        let duration = receivedAt.duration(to: now).components
        let elapsed = max(0, Double(duration.seconds) + Double(duration.attoseconds) / 1e18)
        if secondsOfDay >= 86_400 {
            let afterLeap = secondsOfDay - 86_400 + elapsed
            return afterLeap < 1 ? "23:59:60 UTC" : Self.text(seconds: Int(afterLeap - 1) % 86_400)
        }
        return Self.text(seconds: Int(secondsOfDay + elapsed) % 86_400)
    }

    static func text(seconds: Int) -> String {
        String(format: "%02d:%02d:%02d UTC", seconds / 3_600, seconds / 60 % 60, seconds % 60)
    }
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
    private var broadcastReceivedAt = Date.distantPast
    private var broadcastClockInstant: ContinuousClock.Instant?
    private var fixClock: GPSUTCClock?
    private var tracked: [Int: Tracking] = [:]
    private var sky: [Int: GPSSignalSatellite] = [:]
    private var pendingSky: SkyReport?
    private var used: Set<Int> = []
    private var usedReceivedAt = Date.distantPast

    mutating func ingestTracking(_ line: String, now: Date = .now, clockNow: ContinuousClock.Instant = .now) {
        guard line.hasPrefix("$CH,") else {
            let previous = navigation.broadcastTime
            navigation.ingest(line)
            if navigation.broadcastTime != previous {
                broadcastReceivedAt = now
                broadcastClockInstant = clockNow
            }
            return
        }
        let fields = line.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count > 10, fields[5] == "L1CA",
              let id = Int(fields[6]), (1...32).contains(id),
              let locked = Self.number(fields[7]), locked >= 0.5,
              let strength = Self.number(fields[8]), (0...80).contains(strength),
              let doppler = Self.number(fields[10]), abs(doppler) < 30_000 else { return }
        tracked[id] = Tracking(strength: strength, doppler: doppler, receivedAt: now)
    }

    mutating func ingestNMEA(_ line: String, now: Date = .now, clockNow: ContinuousClock.Instant = .now) {
        let bytes = Array(line.utf8)
        guard bytes.count <= 256, bytes.first == 36,
              let end = bytes.firstIndex(of: 42), end + 3 == bytes.count,
              let checksum = UInt8(String(decoding: bytes[(end + 1)...], as: UTF8.self), radix: 16),
              bytes[1..<end].reduce(UInt8(0), ^) == checksum else { return }
        let body = String(decoding: bytes[1..<end], as: UTF8.self)
        let fields = body.split(separator: ",", omittingEmptySubsequences: false)
        guard let sentence = fields.first, sentence.hasPrefix("GP") || sentence.hasPrefix("GN") else { return }
        switch sentence.suffix(3) {
        case "GGA": updateFix(fields, now: now, clockNow: clockNow)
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

    func currentBroadcastTime(now: Date = .now, live: Bool) -> GPSNavigationData.BroadcastTime? {
        !live || now.timeIntervalSince(broadcastReceivedAt) <= 18 ? navigation.broadcastTime : nil
    }

    func liveClock(at now: ContinuousClock.Instant = .now) -> GPSUTCClock? {
        if let fixClock, fixClock.isFresh(at: now) { return fixClock }
        guard let broadcastClockInstant, let sample = navigation.broadcastTime,
              !navigation.utcOffsetChanging else { return nil }
        // Live RF can use the current GPS–UTC offset until the broadcast
        // correction arrives. The HOW identifies the end of this subframe.
        let offset = navigation.utcOffset ?? 18
        let seconds = (sample.secondsOfWeek + 6 - offset + 86_400) % 86_400
        let clock = GPSUTCClock(secondsOfDay: Double(seconds), receivedAt: broadcastClockInstant, satellite: sample.satellite)
        return clock.isFresh(at: now) ? clock : nil
    }

    private mutating func updateFix(_ fields: [Substring], now: Date, clockNow: ContinuousClock.Instant) {
        guard fields.count > 10, let quality = Int(fields[6]),
              let count = Int(fields[7]), (0...32).contains(count) else { return }
        guard quality > 0 else {
            fix = nil
            fixClock = nil
            used.removeAll()
            return
        }
        guard count >= 4, let latitude = Self.coordinate(fields[2], hemisphere: fields[3], latitude: true),
              let longitude = Self.coordinate(fields[4], hemisphere: fields[5], latitude: false) else { return }
        fixClock = Self.nmeaSeconds(fields[1]).map {
            GPSUTCClock(secondsOfDay: $0, receivedAt: clockNow, satellite: nil)
        }
        fix = GPSSignalFix(latitude: latitude, longitude: longitude,
                           altitude: fields[10] == "M" ? Self.number(fields[9]) : nil,
                           hdop: Self.number(fields[8]), satellitesUsed: count, utc: fixClock?.text(at: clockNow) ?? "")
        fixReceivedAt = now
    }

    private static func nmeaSeconds(_ field: Substring) -> Double? {
        guard field.count >= 6, field.prefix(6).utf8.allSatisfy({ (48...57).contains($0) }),
              let hours = Int(field.prefix(2)), (0...23).contains(hours),
              let minutes = Int(field.dropFirst(2).prefix(2)), (0...59).contains(minutes),
              let seconds = Double(field.dropFirst(4)), seconds >= 0,
              seconds < (hours == 23 && minutes == 59 ? 61 : 60) else { return nil }
        return Double(hours * 3_600 + minutes * 60) + seconds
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
