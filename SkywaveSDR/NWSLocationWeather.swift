import Foundation
import Combine

struct NWSWeatherHour: Codable, Equatable, Identifiable, Sendable {
    let start: Date
    let end: Date
    let temperature: Double?
    let temperatureUnit: String
    let rainChance: Double?
    let wind: String
    let direction: String
    let forecast: String
    var id: Date { start }
    var temperatureLabel: String {
        guard let temperature, ["F", "C"].contains(temperatureUnit) else { return "Temperature unavailable" }
        let unit: UnitTemperature = temperatureUnit == "F" ? .fahrenheit : .celsius
        return Measurement<UnitTemperature>(value: temperature, unit: unit)
            .formatted(.measurement(width: .abbreviated, usage: .weather, numberFormatStyle: .number.precision(.fractionLength(0))))
    }
}

struct NWSWeatherAlert: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let headline: String
    let event: String
    let severity: String
    let office: String
    let area: String
    let effective: Date?
    let expires: Date
    let description: String
    let instruction: String
    let url: URL
    var priority: Int { ["Extreme": 0, "Severe": 1, "Moderate": 2, "Minor": 3][severity] ?? 4 }
}

struct NWSWeatherObservation: Codable, Equatable, Sendable {
    let station: String
    let name: String
    let date: Date
    let condition: String
    let temperatureC: Double?
    let windMPS: Double?
    let gustMPS: Double?
}

struct NWSWeatherBriefing: Codable, Equatable, Sendable {
    var observer: SatelliteObserver
    let fetchedAt: Date
    let observation: NWSWeatherObservation?
    let hours: [NWSWeatherHour]
    /// nil means unavailable; an empty array means a successful no-alert response.
    let alerts: [NWSWeatherAlert]?
    var problems: [String]
    var hasData: Bool { observation != nil || !hours.isEmpty || alerts != nil }
    var forecastURL: URL {
        var components = URLComponents(string: "https://forecast.weather.gov/MapClick.php")!
        components.queryItems = [.init(name: "lat", value: String(observer.latitude)), .init(name: "lon", value: String(observer.longitude))]
        return components.url!
    }
}

struct NWSLocationWeatherClient: Sendable {
    typealias Fetch = @Sendable (URL) async throws -> Data
    let fetch: Fetch
    init(fetch: @escaping Fetch = { url in try await Self.download(url) }) { self.fetch = fetch }

    static func download(_ url: URL) async throws -> Data {
        guard url.scheme == "https", url.host == "api.weather.gov", url.user == nil, url.password == nil else { throw URLError(.badURL) }
        var request = URLRequest(url: url); request.timeoutInterval = 25
        request.setValue("SkywaveSDR/0.6 (+https://github.com/rbond/skywave-sdr)", forHTTPHeaderField: "User-Agent")
        request.setValue("application/geo+json", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 3_000_000 else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }
    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let value = formatter.date(from: text) { return value }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
    private static func linkedURL(_ text: String?) -> URL? {
        guard let text, let url = URL(string: text), url.scheme == "https", url.host == "api.weather.gov",
              url.user == nil, url.password == nil else { return nil }
        return url
    }
    func briefing(observer: SatelliteObserver, now: Date) async -> NWSWeatherBriefing {
        guard observer.valid else { return .init(observer: observer, fetchedAt: now, observation: nil, hours: [], alerts: nil, problems: ["Choose a valid saved location."]) }
        let point = String(format: "%.4f,%.4f", locale: Locale(identifier: "en_US_POSIX"), observer.latitude, observer.longitude)
        async let pointsBytes = try? fetch(URL(string: "https://api.weather.gov/points/\(point)")!)
        async let alertBytes = try? fetch(URL(string: "https://api.weather.gov/alerts/active?point=\(point)")!)
        let decoder = JSONDecoder()
        let points = await pointsBytes.flatMap { try? decoder.decode(PointResponse.self, from: $0) }
        var site = observer, problems: [String] = []
        if site.timeZoneIdentifier == nil, let identifier = points?.properties.timeZone, TimeZone(identifier: identifier) != nil { site.timeZoneIdentifier = identifier }
        let hourlyURL = Self.linkedURL(points?.properties.forecastHourly)
        let stationURL = Self.linkedURL(points?.properties.observationStations)
        async let hours = hourly(url: hourlyURL, now: now)
        async let observation = observation(url: stationURL, now: now)
        let alertData = await alertBytes
        let alerts = alertData.flatMap { try? Self.alerts(from: $0, now: now) }
        let (forecast, station) = await (hours, observation)
        if points == nil { problems.append("NWS point data is unavailable. Forecasts and observations cover supported U.S. locations; check the location and internet connection.") }
        if forecast.isEmpty { problems.append("Hourly forecast unavailable.") }
        if station == nil { problems.append("Nearby station observation unavailable; no observation is inferred from the forecast.") }
        if alerts == nil { problems.append("Alerts could not be checked. This does not mean there are no alerts.") }
        return .init(observer: site, fetchedAt: now, observation: station, hours: forecast, alerts: alerts, problems: problems)
    }
    private func hourly(url: URL?, now: Date) async -> [NWSWeatherHour] {
        guard let url, let data = try? await fetch(url), let result = try? JSONDecoder().decode(HourResponse.self, from: data) else { return [] }
        return result.properties.periods.prefix(200).compactMap { period in
            guard let start = Self.date(period.startTime), let end = Self.date(period.endTime), start < end, end > now,
                  end.timeIntervalSince(start) <= 3 * 3600 else { return nil }
            let chance = period.probabilityOfPrecipitation?.value.flatMap { $0.isFinite && (0...100).contains($0) ? $0 : nil }
            return .init(start: start, end: end, temperature: period.temperature.flatMap { $0.isFinite ? $0 : nil },
                         temperatureUnit: period.temperatureUnit ?? "", rainChance: chance,
                         wind: period.windSpeed ?? "Unavailable", direction: period.windDirection ?? "",
                         forecast: period.shortForecast ?? "Forecast unavailable")
        }.sorted { $0.start < $1.start }
    }
    private func observation(url: URL?, now: Date) async -> NWSWeatherObservation? {
        guard let url, let data = try? await fetch(url), let list = try? JSONDecoder().decode(StationsResponse.self, from: data) else { return nil }
        for station in list.features.prefix(3) {
            let id = station.properties.stationIdentifier
            guard !id.isEmpty, id.count <= 12, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
                  let bytes = try? await fetch(URL(string: "https://api.weather.gov/stations/\(id)/observations/latest")!),
                  let result = try? JSONDecoder().decode(ObservationResponse.self, from: bytes),
                  let date = Self.date(result.properties.timestamp), date <= now.addingTimeInterval(300), now.timeIntervalSince(date) < 3 * 3600 else { continue }
            let p = result.properties
            let temperature = p.temperature?.celsius, wind = p.windSpeed?.metersPerSecond, gust = p.windGust?.metersPerSecond
            guard temperature != nil || wind != nil else { continue }
            return .init(station: id, name: station.properties.name ?? id, date: date, condition: p.textDescription ?? "",
                         temperatureC: temperature, windMPS: wind, gustMPS: gust)
        }
        return nil
    }
    static func alerts(from data: Data, now: Date) throws -> [NWSWeatherAlert] {
        let response = try JSONDecoder().decode(AlertsResponse.self, from: data)
        return response.features.prefix(200).compactMap { feature in
            let p = feature.properties
            guard p.status == "Actual", p.messageType != "Cancel", let expires = date(p.expires), expires > now,
                  let identifier = feature.id ?? p.id, identifier.utf8.count <= 1000,
                  let event = p.event, event.utf8.count <= 500,
                  (p.description?.utf8.count ?? 0) <= 100_000, (p.instruction?.utf8.count ?? 0) <= 100_000 else { return nil }
            let url = linkedURL(feature.id) ?? linkedURL(p.id) ?? URL(string: "https://api.weather.gov/alerts/active")!
            return .init(id: identifier, headline: p.headline ?? event, event: event, severity: p.severity ?? "Unknown",
                         office: p.senderName ?? "National Weather Service", area: p.areaDesc ?? "",
                         effective: date(p.onset ?? p.effective), expires: expires,
                         description: p.description ?? "", instruction: p.instruction ?? "", url: url)
        }.sorted { $0.priority == $1.priority ? $0.expires < $1.expires : $0.priority < $1.priority }
    }
    private struct PointResponse: Decodable {
        let properties: Properties
        struct Properties: Decodable { let forecastHourly: String?; let observationStations: String?; let timeZone: String? }
    }
    private struct Quantity: Decodable {
        let value: Double?
        let unitCode: String?
        var celsius: Double? {
            guard let value, value.isFinite else { return nil }
            if unitCode == "wmoUnit:degC" { return value }
            if unitCode == "wmoUnit:degF" { return (value - 32) * 5 / 9 }
            return nil
        }
        var metersPerSecond: Double? {
            guard let value, value.isFinite, value >= 0 else { return nil }
            switch unitCode {
            case "wmoUnit:m_s-1": return value
            case "wmoUnit:km_h-1": return value / 3.6
            case "wmoUnit:kn": return value * 0.514444
            default: return nil
            }
        }
    }
    private struct HourResponse: Decodable {
        let properties: Properties
        struct Properties: Decodable { let periods: [Period] }
        struct Period: Decodable {
            let startTime: String; let endTime: String
            let temperature: Double?; let temperatureUnit: String?; let probabilityOfPrecipitation: Quantity?
            let windSpeed: String?; let windDirection: String?; let shortForecast: String?
        }
    }
    private struct StationsResponse: Decodable {
        let features: [Feature]
        struct Feature: Decodable { let properties: Properties }
        struct Properties: Decodable { let stationIdentifier: String; let name: String? }
    }
    private struct ObservationResponse: Decodable {
        let properties: Properties
        struct Properties: Decodable {
            let timestamp: String; let textDescription: String?
            let temperature: Quantity?; let windSpeed: Quantity?; let windGust: Quantity?
        }
    }
    private struct AlertsResponse: Decodable {
        let features: [Feature]
        struct Feature: Decodable { let id: String?; let properties: Properties }
        struct Properties: Decodable {
            let id: String?; let headline: String?; let event: String?; let severity: String?; let senderName: String?
            let areaDesc: String?; let effective: String?; let onset: String?; let expires: String?
            let description: String?; let instruction: String?; let status: String?; let messageType: String?
        }
    }
}

@MainActor final class NWSLocationWeatherStore: ObservableObject {
    @Published private(set) var briefing: NWSWeatherBriefing?
    @Published private(set) var loading = false
    private let client: NWSLocationWeatherClient
    private var generation = UUID()
    init(client: NWSLocationWeatherClient = .init()) { self.client = client }
    func load(observer: SatelliteObserver) async {
        let token = UUID(); generation = token; loading = true
        if let previous = briefing, !previous.observer.sameSite(as: observer) { briefing = nil }
        let value = await client.briefing(observer: observer, now: Date())
        guard generation == token else { return }
        guard !Task.isCancelled else { loading = false; return }
        if !value.hasData, var previous = briefing, previous.observer.sameSite(as: observer) {
            previous.problems = value.problems + ["Refresh failed. The previous briefing is retained with its original update time."]
            briefing = previous
        } else { briefing = value }
        loading = false
    }
    func clear() { generation = UUID(); briefing = nil; loading = false }
}
