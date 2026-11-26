import Foundation
import Combine

struct SatelliteLibrary: Codable, Sendable {
    var version = 1
    var catalog: [SatelliteRecord] = []
    var profiles: [SatelliteRadioProfile] = SatelliteRadioProfile.starters
    var saved: [SatelliteSavedPass] = []
    var favorites: Set<Int> = []
    var observer: SatelliteObserver? = nil
    // Optional fields keep existing build-15 libraries readable without migration.
    var locations: [SatelliteSavedLocation]? = nil
    var selectedLocationID: UUID? = nil
    var savedLocations: [SatelliteSavedLocation] { locations ?? [] }
}

@MainActor
final class SatellitePlannerStore: ObservableObject {
    static let shared = SatellitePlannerStore()
    @Published private(set) var library = SatelliteLibrary()
    @Published private(set) var busy = false
    @Published var message = "Choose a location, then select a satellite."
    let fileURL: URL

    init(directory: URL? = nil) {
        let folder = directory ?? URL.applicationSupportDirectory.appendingPathComponent("Skywave SDR/Satellite Planner", isDirectory: true)
        fileURL = folder.appendingPathComponent("library-v1.json")
        if FileManager.default.fileExists(atPath: fileURL.path) {
            do {
                let value = try JSONDecoder().decode(SatelliteLibrary.self, from: Data(contentsOf: fileURL))
                guard Self.valid(value) else { throw SatellitePlannerError.invalid("The saved satellite library is invalid.") }
                library = value
            } catch { message = "Could not load saved passes: \(error.localizedDescription) The existing file has been retained." }
        }
    }

    static func valid(_ value: SatelliteLibrary) -> Bool {
        value.version == 1 && value.catalog.count <= 1200 && value.catalog.allSatisfy(\.valid) &&
        Set(value.catalog.map(\.id)).count == value.catalog.count && value.profiles.count <= 100 &&
        value.profiles.allSatisfy(\.valid) && Set(value.profiles.map(\.id)).count == value.profiles.count &&
        value.saved.count <= 200 && value.saved.allSatisfy(\.valid) &&
        Set(value.saved.map(\.id)).count == value.saved.count && (value.observer?.valid ?? true) &&
        value.savedLocations.count <= 200 && value.savedLocations.allSatisfy(\.valid) &&
        Set(value.savedLocations.map(\.id)).count == value.savedLocations.count &&
        (value.selectedLocationID.map { id in value.savedLocations.contains { $0.id == id && $0.observer == value.observer } } ?? true)
    }

    /// Write first; publish only after an atomic file replacement succeeds.
    func commit(_ next: SatelliteLibrary) throws {
        guard Self.valid(next) else { throw SatellitePlannerError.invalid("Invalid satellite library. Check the coordinates, time zones, and library limits.") }
        let data = try JSONEncoder().encode(next)
        guard data.count <= 64_000_000 else { throw SatellitePlannerError.invalid("The offline pass library is full. Remove old passes first.") }
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: fileURL, options: .atomic)
        library = next
    }

    func setObserver(_ observer: SatelliteObserver) throws {
        var next = library; next.observer = observer; next.selectedLocationID = nil
        if let identifier = observer.timeZoneIdentifier {
            for index in next.saved.indices where next.saved[index].observer.sameSite(as: observer) {
                next.saved[index].observer.timeZoneIdentifier = identifier
            }
        }
        try commit(next)
    }
    func saveLocation(_ location: SatelliteSavedLocation, useForPlanning: Bool) throws {
        guard location.valid else { throw SatellitePlannerError.invalid("Enter a location name, valid coordinates and altitude, and a valid time zone or Automatic.") }
        var next = library, locations = library.savedLocations
        if let index = locations.firstIndex(where: { $0.id == location.id }) { locations[index] = location }
        else { locations.append(location) }
        next.locations = locations
        if useForPlanning { next.observer = location.observer; next.selectedLocationID = location.id }
        else if next.selectedLocationID == location.id { next.selectedLocationID = nil }
        try commit(next)
        message = useForPlanning ? "Saved \(location.observer.name) and selected it for pass planning." : "Saved \(location.observer.name). Your current observing location is unchanged."
    }
    func selectLocation(_ id: UUID) throws {
        guard let location = library.savedLocations.first(where: { $0.id == id }) else { throw SatellitePlannerError.invalid("This saved location is no longer available.") }
        var next = library; next.observer = location.observer; next.selectedLocationID = id; try commit(next)
    }
    func removeLocation(_ id: UUID) throws {
        var next = library; next.locations = library.savedLocations.filter { $0.id != id }
        if next.selectedLocationID == id { next.selectedLocationID = nil }
        // Saved passes and the current observer remain snapshots at their original site.
        try commit(next)
    }
    func setTimeZone(_ identifier: String, for observer: SatelliteObserver) throws {
        guard TimeZone(identifier: identifier) != nil else { throw SatellitePlannerError.invalid("Choose a valid time zone.") }
        var next = library, changed = false
        if let current = next.observer, current.sameSite(as: observer),
           let explicit = current.timeZoneIdentifier, explicit != identifier { return }
        if let current = next.observer, current.sameSite(as: observer), current.timeZoneIdentifier == nil {
            next.observer?.timeZoneIdentifier = identifier; changed = true
        }
        for index in next.saved.indices where next.saved[index].observer.sameSite(as: observer) && next.saved[index].observer.timeZoneIdentifier == nil {
            next.saved[index].observer.timeZoneIdentifier = identifier; changed = true
        }
        if var locations = next.locations {
            for index in locations.indices where locations[index].observer.sameSite(as: observer) && locations[index].observer.timeZoneIdentifier == nil {
                locations[index].observer.timeZoneIdentifier = identifier; changed = true
            }
            next.locations = locations
        }
        if changed { try commit(next) }
    }
    func favorite(_ id: Int) {
        var next = library
        if next.favorites.contains(id) { next.favorites.remove(id) } else { next.favorites.insert(id) }
        do { try commit(next) } catch { message = error.localizedDescription }
    }
    func save(_ pass: SatelliteSavedPass) {
        var next = library
        if let index = next.saved.firstIndex(where: { $0.pass.id == pass.pass.id && $0.observer.sameSite(as: pass.observer) }) {
            var updated = pass
            updated.id = next.saved[index].id
            if updated.observer.timeZoneIdentifier == nil { updated.observer.timeZoneIdentifier = next.saved[index].observer.timeZoneIdentifier }
            next.saved[index] = updated
        } else { next.saved.append(pass) }
        do { try commit(next); message = "Saved for offline use, including the map, orbital data and Doppler predictions." }
        catch { message = error.localizedDescription }
    }
    func removeSaved(_ id: UUID) {
        var next = library; next.saved.removeAll { $0.id == id }
        do { try commit(next) } catch { message = error.localizedDescription }
    }
    func saveProfile(_ profile: SatelliteRadioProfile) throws {
        var next = library
        if let index = next.profiles.firstIndex(where: { $0.id == profile.id }) { next.profiles[index] = profile }
        else { next.profiles.append(profile) }
        try commit(next)
    }
    func removeProfile(_ id: UUID) throws {
        var next = library; next.profiles.removeAll { $0.id == id }; try commit(next)
    }

    func refresh() async {
        guard !busy else { return }
        busy = true; message = "Downloading orbital elements and transmitter information…"
        defer { busy = false }
        do {
            let records = try await SatelliteCatalog.download()
            var next = library; next.catalog = records; try commit(next)
            message = "Updated \(records.count) satellites. Operating reports describe observations elsewhere; reception is not guaranteed."
        } catch { message = "Refresh failed; existing offline data is retained. \(error.localizedDescription)" }
    }

    func merge(records: [SatelliteRecord], profiles: [SatelliteRadioProfile], saved: [SatelliteSavedPass], locations: [SatelliteSavedLocation] = []) throws {
        guard !records.isEmpty else { throw SatellitePlannerError.invalid("The Mac has no satellite catalog yet. Open Satellite Pass Planner on the Mac and choose Refresh Satellite Catalog, then download again.") }
        var next = library
        next.catalog = records
        // IDs identify profiles; locally edited profiles are preserved on subsequent downloads.
        let existing = Set(next.profiles.map(\.id))
        next.profiles += profiles.filter { !existing.contains($0.id) }
        for bookmark in saved where !next.saved.contains(where: { $0.id == bookmark.id }) {
            let engine = try SatellitePrediction(record: bookmark.satellite, observer: bookmark.observer)
            var rebuilt = bookmark
            rebuilt.pass = try engine.makePass(satelliteID: bookmark.satellite.id, start: bookmark.pass.start, end: bookmark.pass.end,
                                               startsBefore: bookmark.pass.startsBeforeWindow, endsAfter: bookmark.pass.endsAfterWindow)
            next.saved.append(rebuilt)
        }
        var combined = next.savedLocations
        for location in locations {
            guard location.valid else { throw SatellitePlannerError.invalid("Invalid saved location in the download.") }
            if let index = combined.firstIndex(where: { $0.id == location.id }) {
                let local = combined[index]
                if location.modifiedAt > local.modifiedAt {
                    combined[index] = location
                    // Downloading a revised site must not silently move the active plan.
                    if next.selectedLocationID == location.id && next.observer != location.observer { next.selectedLocationID = nil }
                } else if location.modifiedAt == local.modifiedAt && location.observer.sameSite(as: local.observer) && location.observer.name == local.observer.name && local.observer.timeZoneIdentifier == nil && location.observer.timeZoneIdentifier != nil {
                    combined[index].observer.timeZoneIdentifier = location.observer.timeZoneIdentifier
                    if next.selectedLocationID == location.id { next.observer = combined[index].observer }
                }
            } else { combined.append(location) }
        }
        next.locations = combined
        try commit(next)
        message = "Downloaded \(records.count) satellites, \(saved.count) Mac-saved passes and \(locations.count) saved locations. Select additional passes and save them for offline use."
    }
}

enum SatelliteCatalog {
    struct TLEEntry: Decodable {
        var tle0: String; var tle1: String; var tle2: String
        var norad_cat_id: Int; var tle_source: String
    }
    struct Transmitter: Decodable {
        var uuid: String; var description: String; var alive: Bool
        var downlink_low: Double?; var downlink_high: Double?; var mode: String?
        var norad_cat_id: Int?; var status: String?; var updated: String?
        var citation: String?; var service: String?; var unconfirmed: Bool?
    }
    struct Report: Decodable {
        var norad_cat_id: Int?; var report: String; var observation_time: String; var satellite_display_name: String
    }
    struct Reports: Decodable { var data: [Report] }
    struct AmateurEntry: Decodable {
        var norad_cat_id: Int?
        var display_name: String
        var alias: String {
            String(display_name.split(separator: "[").first ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
    struct AmateurCatalog: Decodable { var data: [AmateurEntry] }

    static func data(_ path: String, limit: Int) async throws -> Data {
        var request = URLRequest(url: URL(string: path)!)
        request.timeoutInterval = 30; request.setValue("SkywaveSDR SatellitePlanner/1", forHTTPHeaderField: "User-Agent")
        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              response.expectedContentLength <= limit else { throw SatellitePlannerError.invalid("The satellite data service is unavailable.") }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw SatellitePlannerError.invalid("Satellite data exceeded the download limit.") }
            data.append(byte)
        }
        return data
    }

    static func download() async throws -> [SatelliteRecord] {
        async let orbitalData = data("https://db.satnogs.org/api/tle/?format=json", limit: 4_000_000)
        async let transmitterData = data("https://db.satnogs.org/api/transmitters/?format=json", limit: 12_000_000)
        // Service metadata can be "Unknown" even for established OSCAR satellites.
        // Use AMSAT's catalog identity, independently of recent reception reports.
        async let amateurData = data("https://status.amsat.org/api/v1/catalog.php", limit: 2_000_000)
        async let reportData = try? data("https://status.amsat.org/api/v1/reports.php?hours=72&limit=500", limit: 1_500_000)
        let decoder = JSONDecoder(), now = Date()
        let elements = try decoder.decode([TLEEntry].self, from: await orbitalData)
        let transmitters = try decoder.decode([Transmitter].self, from: await transmitterData)
        let amateurs = try decoder.decode(AmateurCatalog.self, from: await amateurData).data
        guard !amateurs.isEmpty else { throw SatellitePlannerError.invalid("The AMSAT amateur classification catalog is unavailable. Existing satellite data has been retained.") }
        let reports = await reportData.flatMap { try? decoder.decode(Reports.self, from: $0).data } ?? []
        return try assemble(elements: elements, transmitters: transmitters, reports: reports, fetchedAt: now, amateurCatalog: amateurs)
    }

    static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let value = formatter.date(from: text) { return value }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    static func assemble(elements: [TLEEntry], transmitters: [Transmitter], reports: [Report], fetchedAt: Date,
                         amateurCatalog: [AmateurEntry] = []) throws -> [SatelliteRecord] {
        var amateurAliases: [Int: Set<String>] = [:]
        for entry in amateurCatalog {
            guard let id = entry.norad_cat_id, id > 0, !entry.alias.isEmpty else { continue }
            amateurAliases[id, default: []].insert(String(entry.alias.prefix(160)))
        }
        var bySatellite: [Int: [Transmitter]] = [:]
        for tx in transmitters where tx.alive && tx.status != "inactive" && tx.unconfirmed != true {
            guard let id = tx.norad_cat_id, let frequency = tx.downlink_low,
                  frequency.isFinite, frequency >= 100_000, frequency <= 10_000_000_000,
                  tx.service == "Amateur" || tx.service == "Meteorological" || amateurAliases[id] != nil else { continue }
            bySatellite[id, default: []].append(tx)
        }
        var latest: [Int: Report] = [:]
        for report in reports {
            guard let id = report.norad_cat_id, let observed = date(report.observation_time) else { continue }
            if latest[id].flatMap({ date($0.observation_time) }).map({ $0 >= observed }) != true { latest[id] = report }
        }
        var records: [Int: SatelliteRecord] = [:]
        for tle in elements {
            guard let txs = bySatellite[tle.norad_cat_id], !txs.isEmpty else { continue }
            // AMSAT membership admits Unknown-service entries, including legacy
            // crew and engineering channels. Prefer explicitly classified amateur
            // services before enforcing the bounded remote-record size: the ISS
            // voice repeater otherwise falls beyond the first 24 upstream rows.
            func priority(_ tx: Transmitter) -> Int {
                switch tx.service {
                case "Amateur": return 0
                case "Meteorological": return 1
                case nil, "Unknown": return 2
                default: return 3
                }
            }
            let ordered = txs.sorted { lhs, rhs in
                let left = priority(lhs), right = priority(rhs)
                if left != right { return left < right }
                let leftDate = date(lhs.updated) ?? .distantPast, rightDate = date(rhs.updated) ?? .distantPast
                if leftDate != rightDate { return leftDate > rightDate }
                return lhs.uuid < rhs.uuid
            }
            let candidates = ordered.compactMap { tx -> SatelliteDownlink? in
                let link = SatelliteDownlink(id: tx.uuid, name: String(tx.description.prefix(200)), frequencyHz: tx.downlink_low!,
                    upperHz: tx.downlink_high, mode: tx.mode ?? "Unknown", source: String((tx.citation ?? "SatNOGS DB").prefix(1000)),
                    reportedStatus: "Catalog: \(tx.status ?? "unknown")", updated: date(tx.updated))
                return link.valid ? link : nil
            }
            // Invalid passbands must not consume slots ahead of valid downlinks.
            let downlinks = Array(candidates.prefix(24))
            guard !downlinks.isEmpty else { continue }
            let report = latest[tle.norad_cat_id]
            let record = SatelliteRecord(id: tle.norad_cat_id, name: String((tle.tle0.hasPrefix("0 ") ? String(tle.tle0.dropFirst(2)) : tle.tle0).prefix(160)),
                category: txs.contains { $0.service == "Amateur" } || amateurAliases[tle.norad_cat_id] != nil ? "Amateur" : "Weather",
                elements: .init(line1: tle.tle1, line2: tle.tle2), downlinks: downlinks,
                source: "SatNOGS DB · \(tle.tle_source)", fetchedAt: fetchedAt,
                operatingReport: report.map { "\($0.satellite_display_name): \($0.report)" },
                operatingReportAt: report.flatMap { date($0.observation_time) }, operatingCheckedAt: reports.isEmpty ? nil : fetchedAt,
                aliases: amateurAliases[tle.norad_cat_id].map { Array($0).sorted().prefix(24).map { $0 } })
            if record.valid { records[record.id] = record }
        }
        guard !records.isEmpty, records.count <= 1200 else { throw SatellitePlannerError.invalid("No valid satellite records were received.") }
        return records.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
