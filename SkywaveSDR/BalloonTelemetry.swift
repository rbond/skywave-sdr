import Foundation

enum BalloonSource: String, Hashable, Sendable {
    case live = "Live", imported = "Imported", sample = "Sample"
}

struct BalloonTelemetry: Identifiable, Sendable {
    struct TrackID: Hashable, Sendable {
        let serial: String
        let source: BalloonSource
    }

    struct ID: Hashable {
        let track: TrackID
        let time: Date
        let frame: Int?
    }

    let track: TrackID
    let time: Date
    let frame: Int?
    let latitude: Double
    let longitude: Double
    let altitude: Double
    let temperature: Double?
    let humidity: Double?
    let pressure: Double?
    let horizontalSpeed: Double?
    let verticalSpeed: Double?
    let heading: Double?
    let satellites: Int?

    var id: ID { ID(track: track, time: time, frame: frame) }

    static func read(_ data: Data, source: BalloonSource) -> Self? {
        guard data.count <= 16_384,
              let value = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              (value["type"] as? String)?.uppercased().hasPrefix("RS41") == true,
              let serial = (value["id"] as? String)?.uppercased(),
              serial.utf8.count <= 24, !serial.isEmpty,
              serial.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) || $0 == 45 }),
              let timestamp = value["datetime"] as? String,
              let date = (try? Date(timestamp, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true)))
                    ?? (try? Date(timestamp, strategy: .iso8601)) else { return nil }

        func number(_ key: String, in range: ClosedRange<Double>) -> Double? {
            let number = (value[key] as? NSNumber)?.doubleValue ?? (value[key] as? String).flatMap(Double.init)
            guard let number, range.contains(number) else { return nil }
            return number
        }

        func integer(_ key: String, in range: ClosedRange<Double>) -> Int? {
            guard let number = number(key, in: range), number.rounded() == number else { return nil }
            return Int(number)
        }

        guard let latitude = number("lat", in: -90...90), let longitude = number("lon", in: -180...180),
              latitude != 0 || longitude != 0,
              let altitude = number("alt", in: -500...60_000) else { return nil }
        let satellites = integer("sats", in: 1...64)
        let reference = (value["ref_datetime"] as? String)?.uppercased()
        let time = reference == "GPS" ? utcTime(fromGPS: date) : date

        return Self(track: TrackID(serial: serial, source: source), time: time,
                    frame: integer("frame", in: 0...65_535),
                    latitude: latitude, longitude: longitude, altitude: altitude,
                    temperature: number("temp", in: -120...75), humidity: number("humidity", in: 0...100),
                    pressure: number("pressure", in: 0.1...1_200),
                    horizontalSpeed: number("vel_h", in: 0...180), verticalSpeed: number("vel_v", in: -200...200),
                    heading: number("heading", in: 0...360), satellites: satellites)
    }

    private static func utcTime(fromGPS date: Date) -> Date {
        // GPS-clock cutovers during the RS41's lifetime, from NIST's leap-second table.
        let seconds = date.timeIntervalSince1970
        if seconds >= 1_483_228_818 { return date.addingTimeInterval(-18) } // 2017-01-01
        if seconds >= 1_435_708_817 { return date.addingTimeInterval(-17) } // 2015-07-01
        return date.addingTimeInterval(-16)
    }
}

struct BalloonTrack: Identifiable {
    let id: BalloonTelemetry.TrackID
    private(set) var points: [BalloonTelemetry]

    init(_ point: BalloonTelemetry) {
        id = point.track
        points = [point]
    }

    var latest: BalloonTelemetry { points[points.count - 1] }

    mutating func append(_ point: BalloonTelemetry) {
        if point.time > latest.time {
            points.append(point)
        } else {
            guard !points.contains(where: { $0.id == point.id }) else { return }
            let index = points.firstIndex(where: { $0.time > point.time }) ?? points.endIndex
            points.insert(point, at: index)
        }
        if points.count > 4_800 { points.removeFirst(points.count - 4_800) }
    }

    struct Projection {
        let latitude: Double
        let longitude: Double
        let seconds: Double
    }

    /// A straight-line continuation of the last 30–90 seconds of descent.
    func projectedPosition(at targetAltitude: Double) -> Projection? {
        guard latest.altitude > targetAltitude,
              let older = points.first(where: { (30...90).contains(latest.time.timeIntervalSince($0.time)) }),
              let middle = points.first(where: { (10...30).contains(latest.time.timeIntervalSince($0.time)) }),
              older.altitude > middle.altitude, middle.altitude > latest.altitude else { return nil }
        let elapsed = latest.time.timeIntervalSince(older.time)
        let speed = (older.altitude - latest.altitude) / elapsed
        guard speed >= 1, speed <= 35 else { return nil }
        let seconds = (latest.altitude - targetAltitude) / speed
        guard seconds <= 1_200 else { return nil }

        // A local approximation is sufficient for this limited horizon.
        let latitude = latest.latitude + (latest.latitude - older.latitude) * seconds / elapsed
        var longitudeDifference = latest.longitude - older.longitude
        if longitudeDifference > 180 { longitudeDifference -= 360 }
        if longitudeDifference < -180 { longitudeDifference += 360 }
        let shifted = latest.longitude + longitudeDifference * seconds / elapsed
        let longitude = (shifted + 540).truncatingRemainder(dividingBy: 360) - 180
        guard (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        return Projection(latitude: latitude, longitude: longitude, seconds: seconds)
    }

    static func sample(now: Date = .now) -> [BalloonTelemetry] {
        let track = BalloonTelemetry.TrackID(serial: "DEMO-RS41", source: .sample)
        return (0..<73).map { step in
            let phase = Double(step) / 72
            let height = step < 47 ? 240 + Double(step) * 390 : 18_180 - Double(step - 46) * 650
            return BalloonTelemetry(track: track, time: now.addingTimeInterval(Double(step - 72) * 30), frame: step,
                                    latitude: 35.25 + phase * 0.37, longitude: -79.64 + phase * 0.63,
                                    altitude: height, temperature: max(-55, 19 - height * 0.0062),
                                    humidity: max(7, 76 - height / 300 + sin(phase * 27) * 4),
                                    pressure: 1012 * exp(-height / 8_500), horizontalSpeed: 26,
                                    verticalSpeed: step < 47 ? 13 : -21.7, heading: 52, satellites: 9)
        }
    }
}
