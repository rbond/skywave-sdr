import Combine
import Darwin
import Foundation

struct AmateurRepeater: Decodable, Identifiable, Sendable {
    let id: Int
    let callsign: String
    let frequency: UInt32
    let latitude: Double
    let longitude: Double
    let city: String
    let mode: String
    let offset: Int
    let encode: String
    let operational: Int

    var modeLabel: String { mode.trimmingCharacters(in: .whitespacesAndNewlines) }
    var supportsFM: Bool {
        modeLabel.uppercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .contains { $0 == "FM" || $0 == "NFM" }
    }
    var station: PinnedStation { PinnedStation(frequency: frequency, mode: .amateurFM, name: callsign) }
}

struct NearbyRepeater: Identifiable {
    let repeater: AmateurRepeater
    let miles: Double
    var id: Int { repeater.id }
}

struct AmateurRepeaterSnapshot: Sendable {
    static let source = URL(string: "https://hearham.com/repeaters")!
    private static let feed = URL(string: "https://hearham.com/api/repeaters/v1")!
    private static let cache = URL.applicationSupportDirectory
        .appendingPathComponent("Skywave SDR/Repeaters/HearHam.sqlite")
    private static let maximumSize = 32 * 1024 * 1024
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private struct FeedEntry: Decodable {
        let repeater: AmateurRepeater?

        init(from decoder: Decoder) {
            repeater = try? AmateurRepeater(from: decoder)
        }
    }

    let url: URL
    let count: Int
    let downloadedAt: Date

    static func cached(at url: URL = cache) throws -> Self? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try withDatabase(at: url, flags: SQLITE_OPEN_READONLY) { database in
            let query = try prepare("SELECT count(*) FROM repeaters", on: database)
            defer { sqlite3_finalize(query) }
            guard sqlite3_step(query) == SQLITE_ROW, sqlite3_column_int64(query, 0) > 0 else {
                throw RadioError.message("The saved repeater database is empty or unreadable.")
            }
            let date = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return Self(url: url, count: Int(sqlite3_column_int64(query, 0)), downloadedAt: date ?? .distantPast)
        }
    }

    static func download() async throws -> Self {
        let request = URLRequest(url: feed, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        let (file, response) = try await URLSession.shared.download(for: request)
        defer { try? FileManager.default.removeItem(at: file) }
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
            throw RadioError.message("HearHam did not return the repeater list. Try again later.")
        }
        return try install(from: file)
    }

    static func install(from file: URL, at destination: URL = cache) throws -> Self {
        let repeaters = try decode(readData(file))
        let folder = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = folder.appendingPathComponent(".HearHam-\(UUID()).sqlite")
        defer { try? FileManager.default.removeItem(at: staging) }
        try write(repeaters, to: staging)
        guard rename(staging.path, destination.path) == 0 else {
            throw RadioError.message("Couldn’t install the refreshed repeater database.")
        }
        return Self(url: destination, count: repeaters.count, downloadedAt: .now)
    }

    private static func readData(_ file: URL) throws -> Data {
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard (1...maximumSize).contains(size) else {
            throw RadioError.message("The repeater download is empty or exceeds 32 MiB.")
        }
        return try Data(contentsOf: file)
    }

    private static func decode(_ data: Data) throws -> [AmateurRepeater] {
        let entries = try JSONDecoder().decode([FeedEntry].self, from: data).compactMap(\.repeater)
        var ids = Set<Int>()
        let repeaters = entries.filter {
            $0.operational == 1 && !$0.callsign.isEmpty && PinnedStation.frequencyRange.contains($0.frequency) &&
            (-90...90).contains($0.latitude) && (-180...180).contains($0.longitude) &&
            ($0.latitude != 0 || $0.longitude != 0) && ids.insert($0.id).inserted
        }
        guard !repeaters.isEmpty else {
            throw RadioError.message("The repeater download contains no usable listings.")
        }
        return repeaters
    }

    private static func write(_ repeaters: [AmateurRepeater], to url: URL) throws {
        try withDatabase(at: url, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE) { database in
            try execute("""
                BEGIN;
                CREATE TABLE repeaters (
                    id INTEGER PRIMARY KEY, callsign TEXT NOT NULL, output_hz INTEGER NOT NULL,
                    latitude REAL NOT NULL, longitude REAL NOT NULL, city TEXT NOT NULL,
                    mode TEXT NOT NULL, offset_hz INTEGER NOT NULL, encode TEXT NOT NULL
                );
                """, on: database)
            let insert = try prepare("INSERT INTO repeaters VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)", on: database)
            defer { sqlite3_finalize(insert) }
            for repeater in repeaters {
                guard sqlite3_bind_int64(insert, 1, Int64(repeater.id)) == SQLITE_OK,
                      sqlite3_bind_text(insert, 2, repeater.callsign, -1, transient) == SQLITE_OK,
                      sqlite3_bind_int64(insert, 3, Int64(repeater.frequency)) == SQLITE_OK,
                      sqlite3_bind_double(insert, 4, repeater.latitude) == SQLITE_OK,
                      sqlite3_bind_double(insert, 5, repeater.longitude) == SQLITE_OK,
                      sqlite3_bind_text(insert, 6, repeater.city, -1, transient) == SQLITE_OK,
                      sqlite3_bind_text(insert, 7, repeater.modeLabel, -1, transient) == SQLITE_OK,
                      sqlite3_bind_int64(insert, 8, Int64(repeater.offset)) == SQLITE_OK,
                      sqlite3_bind_text(insert, 9, repeater.encode, -1, transient) == SQLITE_OK,
                      sqlite3_step(insert) == SQLITE_DONE else { throw databaseError(database) }
                sqlite3_reset(insert)
            }
            try execute("CREATE INDEX repeater_latitude ON repeaters(latitude); COMMIT;", on: database)
            let check = try prepare("PRAGMA quick_check(1)", on: database)
            defer { sqlite3_finalize(check) }
            guard sqlite3_step(check) == SQLITE_ROW, text(check, 0) == "ok" else {
                throw RadioError.message("The refreshed repeater database failed validation.")
            }
        }
    }

    func nearby(_ location: RadioLocation, radius: Double, fmOnly: Bool) throws -> [NearbyRepeater] {
        try Self.withDatabase(at: url, flags: SQLITE_OPEN_READONLY) { database in
            let query = try Self.prepare("""
                SELECT id, callsign, output_hz, latitude, longitude, city, mode, offset_hz, encode
                FROM repeaters WHERE latitude BETWEEN ? AND ?
                """, on: database)
            defer { sqlite3_finalize(query) }
            let latitudeRange = radius / 68
            guard sqlite3_bind_double(query, 1, location.latitude - latitudeRange) == SQLITE_OK,
                  sqlite3_bind_double(query, 2, location.latitude + latitudeRange) == SQLITE_OK else {
                throw Self.databaseError(database)
            }
            var results: [NearbyRepeater] = []
            var code = sqlite3_step(query)
            while code == SQLITE_ROW {
                defer { code = sqlite3_step(query) }
                let latitude = sqlite3_column_double(query, 3)
                let longitude = sqlite3_column_double(query, 4)
                let miles = NearbyDatabase.distance(lat1: location.latitude, lon1: location.longitude,
                                                    lat2: latitude, lon2: longitude)
                guard miles <= radius, let frequency = UInt32(exactly: sqlite3_column_int64(query, 2)) else { continue }
                let repeater = AmateurRepeater(id: Int(sqlite3_column_int64(query, 0)), callsign: Self.text(query, 1),
                                               frequency: frequency, latitude: latitude, longitude: longitude,
                                               city: Self.text(query, 5), mode: Self.text(query, 6),
                                               offset: Int(sqlite3_column_int64(query, 7)), encode: Self.text(query, 8),
                                               operational: 1)
                if !fmOnly || repeater.supportsFM { results.append(NearbyRepeater(repeater: repeater, miles: miles)) }
            }
            guard code == SQLITE_DONE else { throw Self.databaseError(database) }
            return results.sorted { $0.miles == $1.miles ? $0.id < $1.id : $0.miles < $1.miles }
        }
    }

    private static func withDatabase<Result>(at url: URL, flags: Int32,
                                             _ operation: (OpaquePointer) throws -> Result) throws -> Result {
        var connection: OpaquePointer?
        guard sqlite3_open_v2(url.path, &connection, flags, nil) == SQLITE_OK, let connection else {
            if let connection { sqlite3_close(connection) }
            throw RadioError.message("Couldn’t open the repeater database.")
        }
        defer { sqlite3_close(connection) }
        return try operation(connection)
    }

    private static func execute(_ sql: String, on database: OpaquePointer) throws {
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else { throw databaseError(database) }
    }

    private static func prepare(_ sql: String, on database: OpaquePointer) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw databaseError(database)
        }
        return statement
    }

    private static func text(_ statement: OpaquePointer, _ column: Int32) -> String {
        sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
    }

    private static func databaseError(_ database: OpaquePointer) -> RadioError {
        RadioError.message("Repeater database error. \(String(cString: sqlite3_errmsg(database)))")
    }
}

@MainActor
final class AmateurRepeaterDirectory: ObservableObject {
    @Published private(set) var snapshot: AmateurRepeaterSnapshot?
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    private var loaded: Bool

    init(snapshot: AmateurRepeaterSnapshot? = nil) {
        self.snapshot = snapshot
        loaded = snapshot != nil
    }

    func load() async {
        guard !loaded, !busy else { return }
        loaded = true
        busy = true
        defer { busy = false }
        do {
            snapshot = try await Task.detached(priority: .utility) { try AmateurRepeaterSnapshot.cached() }.value
        } catch {
            SkywaveLog.failure(.database, "Could not read the saved amateur repeater database.", error)
            self.error = "Couldn’t read the saved repeater list. Download a fresh copy."
        }
    }

    func refresh() {
        guard !busy else { return }
        SkywaveLog.event(.database, "Amateur repeater database refresh started.")
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do {
                snapshot = try await AmateurRepeaterSnapshot.download()
                SkywaveLog.event(.database, "Amateur repeater database updated (\(snapshot?.count ?? 0) repeaters).")
            } catch {
                SkywaveLog.failure(.database, "Amateur repeater database refresh failed.", error)
                self.error = "Couldn’t download the repeater list. \(error.localizedDescription)"
            }
        }
    }
}
