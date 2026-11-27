import Foundation
import Darwin

actor ForecastFixture: PlanningWeatherClient {
    var calls = 0
    var fail = false
    func setFail() { fail = true }
    func forecast(latitude: Double, longitude: Double, now: Date) async throws -> PlanningWeatherForecast {
        calls += 1
        try await Task.sleep(for: .milliseconds(20))
        if fail { throw URLError(.notConnectedToInternet) }
        return PlanningWeatherCheck.forecast(latitude: latitude, longitude: longitude, now: now)
    }
}

@main struct PlanningWeatherCheck {
    static func require(_ value: Bool, _ message: String) {
        if !value { FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8)); Darwin.exit(1) }
    }
    static func date(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
    static func json(_ value: Any) -> Data { try! JSONSerialization.data(withJSONObject: value) }
    static let mark = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a1ZkAAAAASUVORK5CYII=")!
    static func forecast(latitude: Double, longitude: Double, now: Date) -> PlanningWeatherForecast {
        let start = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 / 3600) * 3600)
        let hours: [PlanningWeatherHour] = (0..<3).map { index in
            .init(date: start.addingTimeInterval(Double(index) * 3600), temperatureC: 20 + Double(index),
                  cloudCover: 0.25, rainChance: 0.4, windMPS: 5, gustMPS: 8, condition: "Cloudy", symbol: "cloud")
        }
        return .init(latitude: latitude, longitude: longitude, fetchedAt: now, expiresAt: now.addingTimeInterval(900),
                     hours: hours, attribution: .init(legalURL: URL(string: "https://weatherkit.apple.com/legal-attribution.html")!, mark: mark))
    }
    @MainActor static func main() async {
        do { try await checks() }
        catch { FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8)); Darwin.exit(1) }
    }
    @MainActor static func checks() async throws {
        var now = date("2026-11-27T18:30:00Z")
        let value = forecast(latitude: 30.5, longitude: -90.9, now: now)
        require(value.valid && value.hour(at: now)?.temperatureC == 20, "Correct hourly forecast chosen for exact absolute pass time")
        require(value.hour(at: date("2026-11-27T19:00:00Z"))?.temperatureC == 21, "Hourly boundary selects next hour, not nearest observation")
        require(value.hour(at: date("2026-11-27T23:00:00Z")) == nil, "Out-of-window pass never receives an unrelated forecast")
        require(value.summary(at: now, now: now)?.hour.rainChance == 0.4, "Pass summary retains forecast rain probability")
        require(value.summary(at: now, now: value.expiresAt) == nil, "Expired forecast is unavailable, including exact expiry")
        require(!value.isFresh(at: now.addingTimeInterval(-120)), "Clock rollback cannot expose a future-fetched cache as current")
        let folder = URL.temporaryDirectory.appendingPathComponent("skywave-weather-check-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let client = ForecastFixture()
        let store = PlanningWeatherStore(client: client, directory: folder, now: { now })
        async let first: Void = store.refresh(latitude: 30.5, longitude: -90.9)
        async let second: Void = store.refresh(latitude: 30.5, longitude: -90.9)
        _ = await (first, second)
        let initialCalls = await client.calls
        require(initialCalls == 1 && store.value(latitude: 30.5, longitude: -90.9) != nil, "Concurrent views share one request and cache by observing coordinates")
        await store.refresh(latitude: 30.5, longitude: -90.9)
        let cachedCalls = await client.calls
        require(cachedCalls == 1, "Fresh forecast is reused without consuming API calls")
        let reopened = PlanningWeatherStore(client: client, directory: folder, now: { now })
        require(reopened.value(latitude: 30.5, longitude: -90.9) != nil, "Limited fresh performance cache survives reopen")
        require(reopened.value(latitude: 40, longitude: -90.9) == nil, "A different site cannot inherit another site's forecast")
        now = now.addingTimeInterval(901)
        require(store.value(latitude: 30.5, longitude: -90.9) == nil, "Expired weather stops displaying without a new network request")
        let expired = PlanningWeatherStore(client: client, directory: folder, now: { now })
        require(expired.value(latitude: 30.5, longitude: -90.9) == nil, "Cold startup discards expired WeatherKit cache")
        await client.setFail()
        await store.refresh(latitude: 30.5, longitude: -90.9)
        let key = PlanningWeatherForecast.key(latitude: 30.5, longitude: -90.9)
        require(store.problems[key] != nil && store.loading.isEmpty && store.value(latitude: 30.5, longitude: -90.9) == nil, "Offline failure is explicit and never resurrects expired weather")

        let moment = date("2026-11-27T18:30:00Z")
        let pointURL = "https://api.weather.gov/points/30.5000,-90.9000"
        let alertURL = "https://api.weather.gov/alerts/active?point=30.5000,-90.9000"
        func alert(_ id: String, severity: String, status: String = "Actual", expires: String = "2026-11-27T20:00:00Z") -> [String: Any] {
            ["id": "https://api.weather.gov/alerts/\(id)", "properties": ["id": "urn:\(id)", "headline": "Exact official headline \(id)",
             "event": "Wind Advisory", "severity": severity, "senderName": "NWS New Orleans LA", "areaDesc": "Louisiana",
             "effective": "2026-11-27T18:00:00Z", "expires": expires, "status": status, "messageType": "Alert",
             "description": "Exact official description.\nSecond line.", "instruction": "Exact official instruction."]]
        }
        let alertData = json(["features": [alert("moderate", severity: "Moderate"), alert("severe", severity: "Severe"),
             alert("test", severity: "Extreme", status: "Test"), alert("expired", severity: "Extreme", expires: "2026-11-27T17:00:00Z")]])
        let parsed = try NWSLocationWeatherClient.alerts(from: alertData, now: moment)
        require(parsed.count == 2 && parsed[0].severity == "Severe", "Only actual, unexpired NWS alerts are shown, severity first")
        require(parsed[0].description == "Exact official description.\nSecond line." && parsed[0].instruction == "Exact official instruction.", "Official alert text and instructions are preserved verbatim")
        require(parsed[0].url.absoluteString == "https://api.weather.gov/alerts/severe", "Alert link uses the official feature URL rather than a URN")
        let fixtures: [String: Data] = [
            pointURL: json(["properties": ["forecastHourly": "https://api.weather.gov/test/hourly", "observationStations": "https://api.weather.gov/test/stations", "timeZone": "America/Chicago"]]),
            alertURL: alertData,
            "https://api.weather.gov/test/hourly": json(["properties": ["periods": [["startTime": "2026-11-27T18:00:00Z", "endTime": "2026-11-27T19:00:00Z",
                "temperature": 70, "temperatureUnit": "F", "probabilityOfPrecipitation": ["value": 25], "windSpeed": "5 to 10 mph", "windDirection": "NW", "shortForecast": "Mostly Sunny"]]]]),
            "https://api.weather.gov/test/stations": json(["features": [["properties": ["stationIdentifier": "KXYZ", "name": "Nearby airport"]]]]),
            "https://api.weather.gov/stations/KXYZ/observations/latest": json(["properties": ["timestamp": "2026-11-27T18:15:00Z", "textDescription": "Clear",
                "temperature": ["value": 20, "unitCode": "wmoUnit:degC"], "windSpeed": ["value": 36, "unitCode": "wmoUnit:km_h-1"], "windGust": ["value": NSNull(), "unitCode": "wmoUnit:km_h-1"]]])
        ]
        let nws = NWSLocationWeatherClient { url in
            guard let value = fixtures[url.absoluteString] else { throw URLError(.notConnectedToInternet) }
            return value
        }
        var observer = SatelliteObserver(name: "Louisiana", latitude: 30.5, longitude: -90.9)
        let briefing = await nws.briefing(observer: observer, now: moment)
        require(briefing.hasData && briefing.problems.isEmpty && briefing.hours.count == 1 && briefing.alerts?.count == 2, "NWS assembles observations, hourly forecast and official alerts independently")
        require(briefing.observer.timeZoneIdentifier == "America/Chicago" && observer.timeZoneIdentifier == nil, "NWS zone enrichment does not relocate or mutate the user's planning site")
        require(briefing.observation?.windMPS == 10 && briefing.observation?.gustMPS == nil, "NWS units convert accurately and missing gust stays missing")
        observer.timeZoneIdentifier = "America/New_York"
        let manual = await nws.briefing(observer: observer, now: moment)
        require(manual.observer.timeZoneIdentifier == observer.timeZoneIdentifier, "Manual saved time zone takes precedence over NWS lookup")
        let unavailable = NWSLocationWeatherClient { _ in throw URLError(.notConnectedToInternet) }
        let failed = await unavailable.briefing(observer: observer, now: moment)
        require(!failed.hasData && failed.alerts == nil && failed.problems.contains { $0.contains("does not mean") }, "Offline/outside-coverage alerts are unavailable, never silently no-alerts")
        let empty = try NWSLocationWeatherClient.alerts(from: json(["features": []]), now: moment)
        require(empty.isEmpty, "Successful no-alert response remains distinct from failed fetch")
        print("PASS: pass-hour selection, temporary expiry/cache/dedup/offline behavior, NWS independent data sources, verbatim alerts, unit conversion, site zones and honest unavailable/no-alert states")
    }
}
