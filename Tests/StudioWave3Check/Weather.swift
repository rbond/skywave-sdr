import AppKit
import SwiftUI
@testable import SkywaveSDR

// The forecast client is given only local test responses. No system
// location provider, NOAA services or notification permissions are used.
private func sampleBriefing(_ url: URL) throws -> Data {
    let now = Date()
    let object: [String: Any]
    switch url.path {
    case "/alerts/active":
        object = ["features": []]
    case "/test/stations":
        object = ["features": [["properties": ["stationIdentifier": "KXYZ", "name": "Example airport"]]]]
    case "/stations/KXYZ/observations/latest":
        object = ["properties": ["timestamp": now.ISO8601Format(), "textDescription": "Partly cloudy",
                                  "temperature": ["value": 18, "unitCode": "wmoUnit:degC"],
                                  "windSpeed": ["value": 12, "unitCode": "wmoUnit:km_h-1"]]]
    case "/test/hourly":
        let periods: [[String: Any]] = (0..<24).map { i in
            let start = now.addingTimeInterval(Double(i) * 3600)
            return ["startTime": start.ISO8601Format(), "endTime": start.addingTimeInterval(3600).ISO8601Format(),
                    "temperature": 68 - i % 6, "temperatureUnit": "F", "probabilityOfPrecipitation": ["value": 10],
                    "windSpeed": "5 to 10 mph", "windDirection": "NW", "shortForecast": "Partly cloudy"]
        }
        object = ["properties": ["periods": periods]]
    default:
        guard url.path.hasPrefix("/points/") else { throw URLError(.unsupportedURL) }
        object = ["properties": ["forecastHourly": "https://api.weather.gov/test/hourly",
                                  "observationStations": "https://api.weather.gov/test/stations"]]
    }
    return try JSONSerialization.data(withJSONObject: object)
}

private func sampleSolar() throws -> NOAASpaceWeather {
    var weather = NOAASpaceWeather()
    try weather.update(.solar, with: Data("2026 12 18 148 82".utf8))
    try weather.update(.scales, with: Data(#"{"0":{"DateStamp":"2026-12-18","TimeStamp":"18:00:00","R":{"Scale":"0"},"S":{"Scale":"0"},"G":{"Scale":"1"}}}"#.utf8))
    let now = Date()
    let observations: [[String: Any]] = (0..<30).map { index in
        ["time_tag": now.addingTimeInterval(Double(index - 30) * 720).ISO8601Format(),
         "energy": "0.1-0.8nm", "flux": 0.000002 + 0.0000006 * sin(Double(index)),
         "proton_speed": 417.0, "bz_gsm": -1.2]
    }
    for feed in [NOAASpaceWeather.Feed.wind, .field, .xrays] {
        try weather.update(feed, with: JSONSerialization.data(withJSONObject: observations))
    }
    let predictions: [[String: Any]] = (0..<24).map { index in
        ["time_tag": now.addingTimeInterval(Double(index) * 10800).ISO8601Format(),
         "observed": "predicted", "kp": 3 + sin(Double(index))]
    }
    try weather.update(.forecast, with: JSONSerialization.data(withJSONObject: predictions))
    return weather
}

@MainActor func checkWeather(_ session: RadioSession, root: URL, prefs: UserDefaults, rsp: RadioDevice) async throws {
    let recordings = root.appendingPathComponent("WX1")
    try FileManager.default.createDirectory(at: recordings, withIntermediateDirectories: true)
    let channel = WeatherChannel.all[0]
    try await render(WeatherRadioView(session: session, channel: .constant(channel), recordingsFolder: { _ in recordings }),
                     "noaa", width: 790, height: 610, compare: true, rootWindow: true)
    try await render(WeatherRadioView(session: session, channel: .constant(channel), recordingsFolder: { _ in recordings }),
                     "noaa-small", width: 610, height: 490, rootWindow: true)
    let test = SAMEHeader("ZCZC-WXR-RWT-013121+0015-3521800-SAMPLE-")!
    let event = WeatherRadioAlert(header: test, channelID: channel.id, receivedAt: .now)
    try await render(WeatherRadioAlertsView(alerts: [event], listening: false, areaFilter: .constant("013121"),
        notifications: .constant(false), alertSound: .constant(false), recordAlerts: .constant(false)).padding(),
        "noaa-alerts", width: 700, height: 370, compare: true)
    try await render(ReceiverSquelchPanel(session: session, device: rsp, mode: .weather),
                     "weather-squelch", width: 325, height: 190, compare: true)
    let archive = root.appendingPathComponent("marine.json")
    let inbox = NAVTEXInbox(archive: archive)
    inbox.loadSample()
    try await render(NAVTEXInboxView(session: session, inbox: inbox), "navtex",
                     width: 960, height: 700, compare: true, rootWindow: true)
    guard inbox.messages.count == 2, !FileManager.default.fileExists(atPath: archive.path) else {
        throw RadioError.message("NAVTEX examples changed or were saved")
    }
    let sites = SatellitePlannerStore(directory: root.appendingPathComponent("Forecast"))
    let site = SatelliteObserver(name: "Atlanta · Example", latitude: 33.75, longitude: -84.39,
                                 altitudeMeters: 320, timeZoneIdentifier: "America/New_York")
    try sites.setObserver(site)
    let nws = NWSLocationWeatherStore(client: .init { try sampleBriefing($0) })
    try await render(NWSLocationWeatherView(locations: sites, weather: nws),
                     "nws", width: 940, height: 850, compare: true, rootWindow: true)
    guard nws.briefing?.hours.count == 24, nws.briefing?.problems.isEmpty == true, sites.library.observer == site else {
        throw RadioError.message("Test briefing missing, incomplete or changed planning location")
    }
    try await render(SpaceWeatherDashboard(weather: try sampleSolar(), alerts: SpaceWeatherAlerts(),
                                          lastChecked: .now, refresh: {}),
                     "solar", width: 1020, height: 1000, compare: true)
    let gps = GPSSignalReceiver()
    gps.loadExample()
    try await render(GPSSignalLabView(session: session, receiver: gps, discoverPorts: { [] }),
                     "gnss", width: 1050, height: 1010, compare: true, rootWindow: true)
    guard gps.fix != nil, gps.satellites.count == 7 else { throw RadioError.message("GNSS example was reset") }
    let bundled = Bundle.main.url(forResource: "AviationAirports", withExtension: "json")!
    let airports = try AviationAirportSnapshot.load(from: bundled)
    prefs.set(33.75, forKey: "AviationWeatherLatitude")
    prefs.set(-84.39, forKey: "AviationWeatherLongitude")
    prefs.set("Atlanta · Example", forKey: "AviationWeatherLocationLabel")
    try await render(AviationWeatherView(session: session, directory: AviationAirportDirectory(snapshot: airports)),
                     "aviation", width: 1100, height: 780, compare: true, rootWindow: true)
    let cockpit = UATWeatherStore()
    cockpit.loadSample()
    try await render(UATWeatherView(session: session, weather: cockpit),
                     "cockpit", width: 1080, height: 760, compare: true, rootWindow: true)
    guard cockpit.source == "Sample", cockpit.reports.count == 1, cockpit.tiles.count == 1 else {
        throw RadioError.message("Cockpit Weather lost sample reports or radar tiles")
    }
}
