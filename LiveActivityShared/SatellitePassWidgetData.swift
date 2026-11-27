import Foundation

/// A bounded display snapshot shared with the widget, separate from the full
/// offline library. Optional map geometry is sampled and contains no orbital
/// elements, radio settings or pairing data.
struct SatelliteWidgetPass: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let satellite: String
    let site: String
    let timeZoneIdentifier: String?
    let start: Date
    let end: Date
    let maximumElevation: Double
    var map: SatelliteWidgetMap? = nil
    var weather: PlanningPassWeather? = nil

    var timeZone: TimeZone { timeZoneIdentifier.flatMap(TimeZone.init(identifier:)) ?? TimeZone(secondsFromGMT: 0)! }
    var valid: Bool {
        !satellite.isEmpty && satellite.utf8.count <= 160 && site.utf8.count <= 160 &&
        start.timeIntervalSince1970.isFinite && end.timeIntervalSince1970.isFinite &&
        start < end && end.timeIntervalSince(start) <= 7 * 86400 &&
        maximumElevation.isFinite && (0...90).contains(maximumElevation) &&
        (timeZoneIdentifier.map { $0.utf8.count <= 100 && TimeZone(identifier: $0) != nil } ?? true) &&
        (map?.valid ?? true) && (weather?.valid ?? true)
    }
    var url: URL { URL(string: "skywave-remote://satellites/pass/\(id.uuidString)")! }
    func timestamp(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: timeZone))
    }
    func zoneLabel(at date: Date) -> String {
        timeZoneIdentifier == nil ? "UTC · zone not set" : timeZone.abbreviation(for: date) ?? timeZone.identifier
    }
}

struct SatelliteWidgetMapPoint: Codable, Equatable, Sendable {
    let latitude: Double
    let longitude: Double
    var valid: Bool {
        latitude.isFinite && longitude.isFinite && (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }
}

struct SatelliteWidgetMap: Codable, Equatable, Sendable {
    static let maximumPoints = 64
    let observer: SatelliteWidgetMapPoint
    let track: [SatelliteWidgetMapPoint]
    var valid: Bool { observer.valid && (2...Self.maximumPoints).contains(track.count) && track.allSatisfy(\.valid) }

    static func sampleIndices(count: Int) -> [Int] {
        guard count >= 2 else { return [] }
        let kept = min(count, maximumPoints)
        return (0..<kept).map { $0 * (count - 1) / (kept - 1) }
    }
    /// A fitted equirectangular overview centered around the saved site/track,
    /// keeping antimeridian-crossing passes together and avoiding polar singularities.
    var viewport: SatelliteWidgetMapViewport {
        let points = track + [observer]
        let latitudes = points.map(\.latitude)
        let longitudes = points.map { SatelliteWidgetMapViewport.delta($0.longitude, from: observer.longitude) }
        let south = latitudes.min() ?? -90, north = latitudes.max() ?? 90
        let west = longitudes.min() ?? -180, east = longitudes.max() ?? 180
        let longitude = (observer.longitude + (east + west) / 2 + 540).truncatingRemainder(dividingBy: 360) - 180
        return .init(latitude: (south + north) / 2, longitude: longitude,
                     latitudeSpan: max(20, north - south) * 1.35, longitudeSpan: max(30, east - west) * 1.35)
    }
}

struct SatelliteWidgetMapViewport {
    let latitude: Double
    let longitude: Double
    let latitudeSpan: Double
    let longitudeSpan: Double
    static func delta(_ longitude: Double, from center: Double) -> Double {
        (longitude - center + 540).truncatingRemainder(dividingBy: 360) - 180
    }
    func position(_ point: SatelliteWidgetMapPoint) -> (x: Double, y: Double) {
        (0.5 + Self.delta(point.longitude, from: longitude) / longitudeSpan,
         0.5 - (point.latitude - latitude) / latitudeSpan)
    }
    func crossesSeam(_ a: SatelliteWidgetMapPoint, _ b: SatelliteWidgetMapPoint) -> Bool {
        abs(Self.delta(a.longitude, from: longitude) - Self.delta(b.longitude, from: longitude)) > 180
    }
}

struct SatelliteWidgetSnapshot: Codable, Equatable, Sendable {
    var version = 1
    var passes: [SatelliteWidgetPass]
    var weatherAttribution: PlanningWeatherAttribution? = nil
    var valid: Bool {
        version == 1 && passes.count <= 200 && passes.allSatisfy(\.valid) && Set(passes.map(\.id)).count == passes.count &&
        (weatherAttribution?.valid ?? true)
    }
    /// An ongoing pass remains useful until its end. Everything else is ordered
    /// by absolute start time, regardless of the saved site's display time zone.
    func upcoming(at date: Date) -> [SatelliteWidgetPass] {
        passes.filter { $0.end > date }.sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            return $0.id.uuidString < $1.id.uuidString
        }
    }
    /// Precompute every known start/end transition. No running app, network,
    /// background timer or per-minute reload is needed to advance this list.
    func transitionDates(from now: Date) -> [Date] {
        [now] + Set(passes.flatMap { [$0.start, $0.end] + ($0.weather.map { [$0.expiresAt] } ?? []) }.filter { $0 > now }).sorted()
    }
}

enum SatelliteWidgetLink: Equatable {
    case savedPass(UUID)
    case savedPasses
    static let listURL = URL(string: "skywave-remote://satellites")!
    static func parse(_ url: URL) -> Self? {
        guard url.scheme == "skywave-remote", url.host == "satellites",
              url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil else { return nil }
        let path = url.pathComponents.filter { $0 != "/" }
        if path.isEmpty { return .savedPasses }
        guard path.count == 2, path[0] == "pass", let id = UUID(uuidString: path[1]) else { return nil }
        return .savedPass(id)
    }
}

enum SatelliteWidgetFile {
    static let group = "group.com.skywave.sdr.remote"
    static let kind = "SkywaveSavedSatellitePasses"
    static let filename = "saved-satellite-passes-v1.json"
    static let maximumBytes = 2_000_000
    enum Failure: LocalizedError {
        case unavailable, invalid
        var errorDescription: String? {
            switch self {
            case .unavailable: "Shared widget storage is unavailable. Reopen Skywave after installing the latest update."
            case .invalid: "The widget’s saved-pass snapshot could not be read. Open Skywave to refresh it."
            }
        }
    }
    static func sharedDirectory() -> URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
    }
    static func read(directory: URL?) throws -> SatelliteWidgetSnapshot? {
        guard let directory else { throw Failure.unavailable }
        let url = directory.appendingPathComponent(filename)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? maximumBytes + 1
        guard size <= maximumBytes else { throw Failure.invalid }
        let data = try Data(contentsOf: url)
        guard data.count <= maximumBytes else { throw Failure.invalid }
        let value = try JSONDecoder().decode(SatelliteWidgetSnapshot.self, from: data)
        guard value.valid else { throw Failure.invalid }
        return value
    }
    static func write(_ snapshot: SatelliteWidgetSnapshot, directory: URL?) throws {
        guard let directory else { throw Failure.unavailable }
        guard snapshot.valid else { throw Failure.invalid }
        let data = try JSONEncoder().encode(snapshot)
        guard data.count <= maximumBytes else { throw Failure.invalid }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(filename)
        try data.write(to: url, options: .atomic)
        #if os(iOS)
        // Permit timeline reads while locked after the device's first unlock.
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
        #endif
    }
}
