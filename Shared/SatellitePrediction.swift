import Foundation

struct SatellitePrediction: Sendable {
    private let satellite: Satellite
    let observer: SatelliteObserver
    private let site: Vector
    private let sinLat: Double, cosLat: Double, sinLon: Double, cosLon: Double

    init(record: SatelliteRecord, observer: SatelliteObserver) throws {
        guard observer.valid else { throw SatellitePlannerError.invalid("Enter a valid observing location.") }
        satellite = Satellite(elements: try record.elements.parsed(name: record.name))
        self.observer = observer
        let lat = observer.latitude * .pi / 180, lon = observer.longitude * .pi / 180
        sinLat = sin(lat); cosLat = cos(lat); sinLon = sin(lon); cosLon = cos(lon)
        // WGS-84 geodetic site, kilometers. Keep this independent of vendor geography helpers.
        let n = 6378.137 / sqrt(1 - 0.00669437999014 * sinLat * sinLat)
        let h = observer.altitudeMeters / 1000
        site = Vector((n + h) * cosLat * cosLon, (n + h) * cosLat * sinLon,
                      (n * (1 - 0.00669437999014) + h) * sinLat)
    }

    func point(at date: Date) throws -> SatelliteTrackPoint {
        let jd = date.timeIntervalSince1970 / 86400 + 2440587.5
        guard abs(satellite.minsAfterEpoch(jd)) < 30 * 1440 else {
            throw SatellitePlannerError.invalid("Orbital elements are over 30 days from this pass. Refresh the catalog before predicting it.")
        }
        let r = try satellite.position(julianDays: jd), v = try satellite.velocity(julianDays: jd)
        let angle = SatelliteSolarGeometry.siderealAngle(julianDay: jd)
        let c = cos(angle), s = sin(angle)
        let earth = Vector(c * r.x + s * r.y, -s * r.x + c * r.y, r.z)
        let rotatedVelocity = Vector(c * v.x + s * v.y, -s * v.x + c * v.y, v.z)
        let velocity = Vector(rotatedVelocity.x + 7.29211514670698e-5 * earth.y,
                              rotatedVelocity.y - 7.29211514670698e-5 * earth.x, rotatedVelocity.z)
        let d = earth - site, range = d.magnitude()
        guard range.isFinite, range > 0 else { throw SatellitePlannerError.invalid("Invalid predicted position.") }
        let east = -sinLon * d.x + cosLon * d.y
        let north = -sinLat * cosLon * d.x - sinLat * sinLon * d.y + cosLat * d.z
        let up = cosLat * cosLon * d.x + cosLat * sinLon * d.y + sinLat * d.z
        var latitude = atan2(earth.z, hypot(earth.x, earth.y))
        for _ in 0..<8 {
            let n = 6378.137 / sqrt(1 - 0.00669437999014 * pow(sin(latitude), 2))
            latitude = atan2(earth.z + 0.00669437999014 * n * sin(latitude), hypot(earth.x, earth.y))
        }
        let point = SatelliteTrackPoint(date: date, latitude: latitude * 180 / .pi,
            longitude: atan2(earth.y, earth.x) * 180 / .pi,
            azimuth: (atan2(east, north) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360),
            elevation: asin(max(-1, min(1, up / range))) * 180 / .pi,
            rangeKm: range, rangeRateKmS: dotProduct(d, velocity) / range)
        guard [point.latitude, point.longitude, point.elevation, point.azimuth, point.rangeRateKmS].allSatisfy(\.isFinite) else {
            throw SatellitePlannerError.invalid("Orbit propagation failed for this satellite.")
        }
        return point
    }

    /// Derived locally, including for existing saved passes. No archive or wire
    /// schema change and no ephemeris/network download is needed.
    func visibility(at date: Date) throws -> SatelliteVisibility {
        let point = try point(at: date)
        let jd = date.timeIntervalSince1970 / 86400 + 2440587.5
        let position = try satellite.position(julianDays: jd)
        let sun = SatelliteSolarGeometry.sunPosition(julianDay: jd)
        let angle = SatelliteSolarGeometry.siderealAngle(julianDay: jd)
        let earthSun = Vector(cos(angle) * sun.x + sin(angle) * sun.y,
                              -sin(angle) * sun.x + cos(angle) * sun.y, sun.z)
        let observerToSun = earthSun - site
        let up = cosLat * cosLon * observerToSun.x + cosLat * sinLon * observerToSun.y + sinLat * observerToSun.z
        let sunElevation = asin(max(-1, min(1, up / observerToSun.magnitude()))) * 180 / .pi
        return SatelliteVisibility(illumination: try SatelliteSolarGeometry.illumination(satellite: position, sun: sun),
                                   elevation: point.elevation, sunElevation: sunElevation)
    }

    func passes(satelliteID: Int, from start: Date, days: Int = 2, minimumElevation: Double = 10) throws -> [SatellitePass] {
        guard (1...7).contains(days) else {
            throw SatellitePlannerError.invalid("Choose 1–7 days and a minimum elevation from 0–80°.")
        }
        return try passes(satelliteID: satelliteID, from: start, until: start.addingTimeInterval(Double(days) * 86400), minimumElevation: minimumElevation)
    }

    /// Exact planning windows avoid calculating an extra day for an evening outing.
    func passes(satelliteID: Int, from start: Date, until end: Date, minimumElevation: Double = 10) throws -> [SatellitePass] {
        guard start < end, end.timeIntervalSince(start) <= 7 * 86400,
              (0...80).contains(minimumElevation), minimumElevation.isFinite else {
            throw SatellitePlannerError.invalid("Choose a planning window of up to seven days and an elevation from 0–80°.")
        }
        var cursor = start, previous = try point(at: start), began: Date? = previous.elevation >= minimumElevation ? start : nil
        var result: [SatellitePass] = []
        while cursor < end {
            try Task.checkCancellation()
            let next = min(end, cursor.addingTimeInterval(15))
            let current = try point(at: next)
            if previous.elevation < minimumElevation && current.elevation >= minimumElevation {
                began = try crossing(cursor, next, minimum: minimumElevation, rising: true)
            } else if previous.elevation >= minimumElevation && current.elevation < minimumElevation, let first = began {
                let last = try crossing(cursor, next, minimum: minimumElevation, rising: false)
                result.append(try makePass(satelliteID: satelliteID, start: first, end: last,
                                           startsBefore: first == start, endsAfter: false))
                began = nil
            }
            previous = current; cursor = next
        }
        if let first = began {
            result.append(try makePass(satelliteID: satelliteID, start: first, end: end,
                                       startsBefore: first == start, endsAfter: true))
        }
        return result
    }

    private func crossing(_ first: Date, _ last: Date, minimum: Double, rising: Bool) throws -> Date {
        var low = first, high = last
        while high.timeIntervalSince(low) > 0.1 {
            let middle = low.addingTimeInterval(high.timeIntervalSince(low) / 2)
            if (try point(at: middle).elevation >= minimum) == rising { high = middle } else { low = middle }
        }
        return low.addingTimeInterval(high.timeIntervalSince(low) / 2)
    }

    func makePass(satelliteID: Int, start: Date, end: Date, startsBefore: Bool = false, endsAfter: Bool = false) throws -> SatellitePass {
        guard start < end, end.timeIntervalSince(start) <= 7 * 86400 else { throw SatellitePlannerError.invalid("Invalid pass interval.") }
        // Include endpoints, sample at <=5 seconds for ordinary LEO passes, and bound continuous passes.
        let interval = max(5, end.timeIntervalSince(start) / 2000)
        var track: [SatelliteTrackPoint] = [], date = start
        while date < end {
            try Task.checkCancellation()
            track.append(try point(at: date)); date = date.addingTimeInterval(interval)
        }
        track.append(try point(at: end))
        let highest = track.max { $0.elevation < $1.elevation }!
        var low = max(start, highest.date.addingTimeInterval(-interval)), high = min(end, highest.date.addingTimeInterval(interval))
        for _ in 0..<25 {
            let third = high.timeIntervalSince(low) / 3
            let a = low.addingTimeInterval(third), b = high.addingTimeInterval(-third)
            if try point(at: a).elevation < point(at: b).elevation { low = a } else { high = b }
        }
        let peak = low.addingTimeInterval(high.timeIntervalSince(low) / 2)
        return SatellitePass(id: "\(satelliteID):\(Int(start.timeIntervalSince1970))", satelliteID: satelliteID,
                             start: start, peak: peak, end: end, maximumElevation: try point(at: peak).elevation,
                             startsBeforeWindow: startsBefore, endsAfterWindow: endsAfter, track: track)
    }
}

struct SatelliteTuningRow: Identifiable, Sendable {
    var date: Date
    var shift: Double
    var exactHz: Double
    var radioHz: Double
    var channel: String
    var id: Date { date }
}

enum SatelliteTuning {
    static func rows(pass: SatellitePass, nominal: Double, mode: String, profile: SatelliteRadioProfile) -> [SatelliteTuningRow] {
        guard let band = profile.band(frequency: nominal, mode: mode) else { return [] }
        var previous: Double?, channels: [Double: String] = [:]
        return pass.track.compactMap { p in
            let exact = p.receiveHz(nominal), rounded = band.rounded(exact)
            guard band.supports(rounded, mode: mode) else { return nil }
            guard rounded != previous else { return nil }
            previous = rounded
            let label: String
            if let existing = channels[rounded] { label = existing }
            else {
                let suffix = String(format: "%02d", profile.memoryStart + channels.count)
                if channels.count >= profile.memoryCapacity || suffix.count > profile.memoryNameLength { label = "" }
                else { label = String(profile.memoryPrefix.prefix(profile.memoryNameLength - suffix.count)) + suffix }
                channels[rounded] = label
            }
            return .init(date: p.date, shift: p.shiftHz(nominal), exactHz: exact, radioHz: rounded, channel: label)
        }
    }

    static func csv(pass: SatellitePass, satellite: SatelliteRecord, observer: SatelliteObserver,
                    nominal: Double, mode: String, profile: SatelliteRadioProfile) -> String {
        func quote(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let formatter = ISO8601DateFormatter()
        var lines = ["Satellite,Radio,Location,TimeUTC,Channel,Mode,NominalHz,DopplerHz,ExactReceiveHz,RadioReceiveHz"]
        lines += rows(pass: pass, nominal: nominal, mode: mode, profile: profile).map { r in
            [quote(satellite.name), quote(profile.name), quote(observer.name), formatter.string(from: r.date), quote(r.channel), quote(mode),
             String(format: "%.0f", nominal), String(format: "%.2f", r.shift), String(format: "%.2f", r.exactHz), String(format: "%.0f", r.radioHz)].joined(separator: ",")
        }
        return lines.joined(separator: "\r\n") + "\r\n"
    }
}
