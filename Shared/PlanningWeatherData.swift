import Foundation

struct PlanningWeatherHour: Codable, Equatable, Sendable {
    let date: Date
    let temperatureC: Double
    let cloudCover: Double
    let rainChance: Double
    let windMPS: Double
    let gustMPS: Double?
    let condition: String
    let symbol: String
    var valid: Bool {
        date.timeIntervalSince1970.isFinite && temperatureC.isFinite && (-120...80).contains(temperatureC) &&
        cloudCover.isFinite && (0...1).contains(cloudCover) && rainChance.isFinite && (0...1).contains(rainChance) &&
        windMPS.isFinite && (0...200).contains(windMPS) &&
        (gustMPS.map { $0.isFinite && (0...200).contains($0) } ?? true) && condition.utf8.count <= 160 && symbol.utf8.count <= 100
    }
    var temperatureLabel: String {
        Measurement(value: temperatureC, unit: UnitTemperature.celsius).formatted(.measurement(width: .abbreviated, usage: .weather,
            numberFormatStyle: .number.precision(.fractionLength(0))))
    }
    var windLabel: String { Self.speed(windMPS) }
    static func speed(_ value: Double) -> String {
        Measurement(value: value, unit: UnitSpeed.metersPerSecond).formatted(.measurement(width: .abbreviated, usage: .wind,
            numberFormatStyle: .number.precision(.fractionLength(0...1))))
    }
    var compactLabel: String { "\(temperatureLabel) · Rain \(Int((rainChance * 100).rounded()))% · \(windLabel) wind" }
}

struct PlanningWeatherAttribution: Codable, Equatable, Sendable {
    let legalURL: URL
    /// Apple's unmodified dark-appearance combined mark, shown against a dark background.
    let mark: Data
    var valid: Bool {
        legalURL.scheme == "https" && legalURL.user == nil && legalURL.password == nil &&
        (legalURL.host == "apple.com" || legalURL.host?.hasSuffix(".apple.com") == true) &&
        (8...100_000).contains(mark.count) && mark.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
    }
}

struct PlanningPassWeather: Codable, Equatable, Sendable {
    let hour: PlanningWeatherHour
    let fetchedAt: Date
    let expiresAt: Date
    var valid: Bool {
        hour.valid && fetchedAt.timeIntervalSince1970.isFinite && expiresAt > fetchedAt && expiresAt.timeIntervalSince(fetchedAt) <= 1800
    }
    func isFresh(at now: Date) -> Bool { fetchedAt <= now.addingTimeInterval(60) && now < expiresAt }
}

struct PlanningWeatherForecast: Codable, Equatable, Sendable {
    let latitude: Double
    let longitude: Double
    let fetchedAt: Date
    let expiresAt: Date
    let hours: [PlanningWeatherHour]
    let attribution: PlanningWeatherAttribution
    var valid: Bool {
        latitude.isFinite && longitude.isFinite && (-90...90).contains(latitude) && (-180...180).contains(longitude) &&
        fetchedAt.timeIntervalSince1970.isFinite && expiresAt > fetchedAt && expiresAt.timeIntervalSince(fetchedAt) <= 1800 &&
        (1...260).contains(hours.count) && hours.allSatisfy(\.valid) &&
        zip(hours, hours.dropFirst()).allSatisfy { $0.date < $1.date } && attribution.valid
    }
    func isFresh(at now: Date) -> Bool { fetchedAt <= now.addingTimeInterval(60) && now < expiresAt }
    func hour(at date: Date) -> PlanningWeatherHour? {
        hours.first { $0.date <= date && date < $0.date.addingTimeInterval(3600) }
    }
    func summary(at date: Date, now: Date) -> PlanningPassWeather? {
        guard isFresh(at: now), let hour = hour(at: date) else { return nil }
        return .init(hour: hour, fetchedAt: fetchedAt, expiresAt: expiresAt)
    }
    static func key(latitude: Double, longitude: Double) -> String {
        String(format: "%.5f,%.5f", locale: Locale(identifier: "en_US_POSIX"), latitude, longitude)
    }
}

protocol PlanningWeatherClient: Sendable {
    func forecast(latitude: Double, longitude: Double, now: Date) async throws -> PlanningWeatherForecast
}
