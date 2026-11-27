import Foundation
import CoreLocation
import WeatherKit
import ImageIO

struct ApplePlanningWeatherClient: PlanningWeatherClient {
    func forecast(latitude: Double, longitude: Double, now: Date) async throws -> PlanningWeatherForecast {
        let service = WeatherService.shared
        let location = CLLocation(latitude: latitude, longitude: longitude)
        async let forecast = service.weather(for: location, including: .hourly(startDate: now.addingTimeInterval(-3600), endDate: now.addingTimeInterval(10 * 86400)))
        async let attribution = service.attribution
        let (hourly, credits) = try await (forecast, attribution)
        let mark = try await Self.mark(at: credits.combinedMarkDarkURL)
        let result = PlanningWeatherForecast(latitude: latitude, longitude: longitude, fetchedAt: now,
            expiresAt: min(hourly.metadata.expirationDate, now.addingTimeInterval(900)),
            hours: hourly.map { hour in
                .init(date: hour.date, temperatureC: hour.temperature.converted(to: .celsius).value,
                      cloudCover: hour.cloudCover, rainChance: hour.precipitationChance,
                      windMPS: hour.wind.speed.converted(to: .metersPerSecond).value,
                      gustMPS: hour.wind.gust?.converted(to: .metersPerSecond).value,
                      condition: hour.condition.description, symbol: hour.symbolName)
            }, attribution: .init(legalURL: credits.legalPageURL, mark: mark))
        guard result.valid, result.isFresh(at: now) else { throw PlanningWeatherFailure.invalid }
        return result
    }
    private static func mark(at url: URL) async throws -> Data {
        guard url.scheme == "https", url.host?.hasSuffix(".apple.com") == true else { throw PlanningWeatherFailure.invalid }
        var request = URLRequest(url: url); request.timeoutInterval = 20
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else { throw PlanningWeatherFailure.invalid }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 100_000 else { throw PlanningWeatherFailure.invalid }
            data.append(byte)
        }
        guard let image = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(image) > 0,
              CGImageSourceCreateImageAtIndex(image, 0, nil) != nil else { throw PlanningWeatherFailure.invalid }
        return data
    }
}

enum PlanningWeatherFailure: LocalizedError {
    case invalid
    var errorDescription: String? { "Weather data or its required attribution is unavailable. Try refreshing when connected to the internet." }
}
