import Foundation

struct NOAASpaceWeather: Codable, Sendable {
    enum Feed: String, CaseIterable, Codable, Sendable {
        case solar = "Daily solar data"
        case forecast = "Kp forecast"
        case xrays = "GOES X-rays"
        case wind = "Solar wind"
        case field = "Magnetic field"
        case scales = "NOAA scales"

        var url: URL {
            let path: String
            switch self {
            case .solar: path = "text/daily-solar-indices.txt"
            case .forecast: path = "products/noaa-planetary-k-index-forecast.json"
            case .xrays: path = "json/goes/primary/xrays-6-hour.json"
            case .wind: path = "products/summary/solar-wind-speed.json"
            case .field: path = "products/summary/solar-wind-mag-field.json"
            case .scales: path = "products/noaa-scales.json"
            }
            return URL(string: "https://services.swpc.noaa.gov/\(path)")!
        }
    }

    static let bulletinURL = URL(string: "https://services.swpc.noaa.gov/products/alerts.json")!

    enum Index: String, CaseIterable, Codable, Sendable {
        case ap, kp

        var name: String { self == .ap ? "Planetary A (Ap)" : "Planetary Kp" }
        var thresholdRange: ClosedRange<Int> { self == .ap ? 1...400 : 1...27 }
        var defaultThreshold: Int { self == .ap ? 20 : 15 }
        var maximumAge: TimeInterval { self == .ap ? 48 * 3_600 : 6 * 3_600 }

        var url: URL {
            let path = self == .ap ? "text/daily-geomagnetic-indices.txt" : "products/noaa-planetary-k-index.json"
            return URL(string: "https://services.swpc.noaa.gov/\(path)")!
        }

        func value(forThreshold threshold: Int) -> Double {
            self == .ap ? Double(threshold) : Double((threshold * 100 + 1) / 3) / 100
        }

        func label(_ value: Double) -> String {
            value.formatted(.number.precision(.fractionLength(0...2)))
        }

        func pendingAlerts(in readings: [Reading], threshold: Int, after legacyCutoff: Date?,
                           excluding notified: Set<Date>, now: Date) -> [Reading] {
            let limit = value(forThreshold: threshold)
            var seen = notified
            return readings.filter { reading in
                (0..<maximumAge).contains(now.timeIntervalSince(reading.time))
                    && (legacyCutoff.map { reading.time > $0 } ?? true)
                    && reading.value >= limit
                    && seen.insert(reading.time).inserted
            }
        }
    }

    struct Reading: Identifiable, Codable, Sendable {
        let time: Date
        let value: Double
        var id: Date { time }
    }

    struct Solar: Codable, Sendable {
        let day: Date
        let flux: Double?
        let sunspots: Int?
    }

    struct Scales: Codable, Sendable {
        struct Severity: Codable, Sendable {
            let Scale: String?
            var number: Int? { Scale.flatMap(Int.init).flatMap { (0...5).contains($0) ? $0 : nil } }
        }

        let DateStamp: String
        let TimeStamp: String
        let R: Severity
        let S: Severity
        let G: Severity

        var time: Date? { NOAASpaceWeather.date(DateStamp + "T" + TimeStamp) }
    }

    struct Bulletin: Codable, Identifiable, Sendable {
        let product_id: String
        let issue_datetime: String
        let message: String

        var id: String { product_id + ":" + issue_datetime }
        var time: Date? { NOAASpaceWeather.date(issue_datetime) }
        var geomagneticLevel: Int? {
            let header = "Space Weather Message Code:"
            guard let line = message.split(whereSeparator: \.isNewline).first,
                  line.hasPrefix(header) else { return nil }
            let code = line.dropFirst(header.count).trimmingCharacters(in: .whitespaces)
            switch code {
            case "ALTK05": return 1
            case "ALTK06": return 2
            case "ALTK07": return 3
            case "ALTK08": return 4
            case "ALTK09": return 5
            default: return nil
            }
        }
        var title: String {
            let lines = message.split(whereSeparator: \.isNewline)
            let heading = lines.first { line in
                ["ALERT:", "WARNING:", "WATCH:", "SUMMARY:", "EXTENDED WARNING:", "CONTINUED ALERT:", "CANCEL WARNING:"]
                    .contains { line.hasPrefix($0) }
            }
            return heading.map(String.init) ?? "NOAA bulletin \(product_id)"
        }
    }

    static func decodeBulletins(_ data: Data) throws -> [Bulletin] {
        let reports = try JSONDecoder().decode([Bulletin].self, from: data)
        var ids = Set<String>()
        let dated = reports.compactMap { report in report.time.map { ($0, report) } }
        guard reports.isEmpty || !dated.isEmpty else { throw URLError(.cannotParseResponse) }
        return dated.sorted { $0.0 > $1.0 }.map(\.1).filter { ids.insert($0.id).inserted }
    }

    static func freshStormAlerts(_ reports: [Bulletin], enabledAt: Date, seen: Set<String>, now: Date) -> [Bulletin] {
        let cutoff = max(enabledAt, now.addingTimeInterval(-3 * 3_600))
        return reports.filter {
            guard $0.geomagneticLevel != nil, !seen.contains($0.id), let time = $0.time else { return false }
            return time >= cutoff && time <= now
        }.sorted { ($0.geomagneticLevel ?? 0) > ($1.geomagneticLevel ?? 0) }
    }

    private struct Sample: Decodable {
        let time_tag: String
        let Kp: Double?
        let kp: Double?
        let observed: String?
        let flux: Double?
        let energy: String?
        let proton_speed: Double?
        let bz_gsm: Double?

        func reading(_ value: Double?, in range: ClosedRange<Double>) -> Reading? {
            guard let value, range.contains(value), let time = NOAASpaceWeather.date(time_tag) else { return nil }
            return Reading(time: time, value: value)
        }
    }

    static func decodeIndex(_ index: Index, data: Data, now: Date = .now) throws -> [Reading] {
        let readings: [Reading]
        switch index {
        case .ap:
            let midnight = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 / 86_400) * 86_400)
            readings = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
                .compactMap { row -> Reading? in
                    let fields = row.split(whereSeparator: \.isWhitespace)
                    // The two station columns concatenate missing K values. The final nine fields are planetary A and eight Kp slots.
                    guard fields.count >= 16, fields[0].count == 4,
                          let time = date(fields[0...2].joined(separator: "-") + "T00:00:00"), time < midnight,
                          fields.suffix(8).allSatisfy({ Double($0).map { (0...9).contains($0) } ?? false }),
                          let ap = Int(fields[fields.count - 9]), (0...400).contains(ap) else { return nil }
                    return Reading(time: time, value: Double(ap))
                }
        case .kp:
            readings = try JSONDecoder().decode([Sample].self, from: data)
                .compactMap { $0.reading($0.Kp, in: 0...9) }
                .filter { $0.time <= now }
        }
        guard !readings.isEmpty else { throw URLError(.cannotParseResponse) }
        return readings.sorted { $0.time < $1.time }
    }

    private(set) var solar: Solar?
    private(set) var forecast: [Reading] = []
    private(set) var xrays: [Reading] = []
    private(set) var wind: Reading?
    private(set) var field: Reading?
    private(set) var scales: Scales?

    mutating func update(_ feed: Feed, with data: Data) throws {
        let decoder = JSONDecoder()
        switch feed {
        case .solar:
            guard let value = Self.solarDaily(data) else { throw URLError(.cannotParseResponse) }
            solar = value
        case .scales:
            let reports = try decoder.decode([String: Scales].self, from: data)
            guard let latest = reports["0"], latest.time != nil,
                  latest.R.number != nil || latest.S.number != nil || latest.G.number != nil
            else { throw URLError(.cannotParseResponse) }
            scales = latest
        default:
            let samples = try decoder.decode([Sample].self, from: data)
            let readings = samples.compactMap { sample -> Reading? in
                switch feed {
                case .forecast: sample.observed == "predicted" ? sample.reading(sample.kp, in: 0...9) : nil
                case .xrays: sample.energy == "0.1-0.8nm" ? sample.reading(sample.flux, in: 1e-12...1) : nil
                case .wind: sample.reading(sample.proton_speed, in: 1...5_000)
                case .field: sample.reading(sample.bz_gsm, in: -1_000...1_000)
                default: nil
                }
            }.sorted { $0.time < $1.time }
            guard let latest = readings.last else { throw URLError(.cannotParseResponse) }
            switch feed {
            case .forecast: forecast = readings
            case .xrays: xrays = readings
            case .wind: wind = latest
            case .field: field = latest
            default: break
            }
        }
    }

    static func xrayClass(_ flux: Double) -> String {
        let scales: [(String, Double)] = [("X", 1e-4), ("M", 1e-5), ("C", 1e-6), ("B", 1e-7), ("A", 1e-8)]
        guard let (letter, threshold) = scales.first(where: { flux >= $0.1 }) else { return "Below A1" }
        let magnitude = (flux / threshold * 10).rounded(.down) / 10
        return letter + magnitude.formatted(.number.precision(.fractionLength(1)))
    }

    private static func solarDaily(_ data: Data) -> Solar? {
        String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { row -> Solar? in
            let fields = row.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 5, fields[0].count == 4,
                  let day = date(fields[0...2].joined(separator: "-") + "T00:00:00") else { return nil }
            let flux = Double(fields[3]).flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
            let sunspots = Int(fields[4]).flatMap { $0 >= 0 ? $0 : nil }
            guard flux != nil || sunspots != nil else { return nil }
            return Solar(day: day, flux: flux, sunspots: sunspots)
        }.max { $0.day < $1.day }
    }

    private static func date(_ text: String) -> Date? {
        let value = text.replacingOccurrences(of: " ", with: "T")
        let utc = value.hasSuffix("Z") ? value : value + "Z"
        if utc.contains(".") {
            return try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(utc)
        }
        return try? Date.ISO8601FormatStyle().parse(utc)
    }
}
