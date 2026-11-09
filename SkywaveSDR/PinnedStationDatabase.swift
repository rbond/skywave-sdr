import Foundation

struct LocationProfile: Identifiable, Equatable {
    static let defaultID: Int64 = 1

    let id: Int64
    let name: String
}

/// Personal presets are mutable user data. The FCC index is opened separately, read-only.
final class PinnedStationDatabase {
    private let connection: OpaquePointer
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    static func defaultURL() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        let folder = support.appendingPathComponent("Skywave SDR", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("PinnedStations.sqlite")
    }

    init(url: URL, legacyData: Data?) throws {
        var handle: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard result == SQLITE_OK, let handle else {
            if let handle { sqlite3_close(handle) }
            throw RadioError.message("Couldn’t open the pinned stations database.")
        }
        connection = handle
        sqlite3_busy_timeout(connection, 1_000)
        try execute("PRAGMA foreign_keys = ON")
        try migrate(legacyData)
    }

    deinit { sqlite3_close(connection) }

    private func migrate(_ legacyData: Data?) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            let version = try statement("PRAGMA user_version") { query in
                guard sqlite3_step(query) == SQLITE_ROW else { throw databaseError() }
                return sqlite3_column_int(query, 0)
            }
            guard version <= 3 else {
                throw RadioError.message("The pinned stations database was created by a newer Skywave version.")
            }
            if version == 0 {
                try execute("""
                    CREATE TABLE IF NOT EXISTS pinned_stations (
                        position INTEGER PRIMARY KEY,
                        frequency_hz INTEGER NOT NULL CHECK (frequency_hz BETWEEN 500000 AND 1766000000),
                        mode TEXT NOT NULL,
                        name TEXT NOT NULL CHECK (length(trim(name)) > 0),
                        UNIQUE (frequency_hz, mode)
                    )
                    """)
            }
            if version < 2 {
                try execute("""
                    CREATE TABLE location_profiles (
                        id INTEGER PRIMARY KEY,
                        name TEXT NOT NULL COLLATE NOCASE UNIQUE CHECK (length(trim(name)) > 0)
                    );
                    INSERT INTO location_profiles (id, name) VALUES (\(LocationProfile.defaultID), 'Default');
                    """)
            }
            if version < 3 {
                let profile = version < 2 ? String(LocationProfile.defaultID) : "profile_id"
                try execute("""
                    ALTER TABLE pinned_stations RENAME TO previous_pinned_stations;
                    CREATE TABLE pinned_stations (
                        position INTEGER PRIMARY KEY,
                        profile_id INTEGER NOT NULL REFERENCES location_profiles(id),
                        frequency_hz INTEGER NOT NULL CHECK (frequency_hz BETWEEN 1000 AND 2000000000),
                        mode TEXT NOT NULL,
                        name TEXT NOT NULL CHECK (length(trim(name)) > 0),
                        UNIQUE (profile_id, frequency_hz, mode)
                    );
                    INSERT INTO pinned_stations (position, profile_id, frequency_hz, mode, name)
                        SELECT position, \(profile), frequency_hz, mode, name FROM previous_pinned_stations;
                    DROP TABLE previous_pinned_stations;
                    PRAGMA user_version = 3;
                    """)
            }
            if version == 0, let legacyData {
                let legacy = try JSONDecoder().decode([PinnedStation].self, from: legacyData)
                for pin in legacy where PinnedStation.frequencyRange.contains(pin.frequency) {
                    let name = pin.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let station = PinnedStation(frequency: pin.frequency, mode: pin.mode,
                                                name: name.isEmpty ? pin.mode.rawValue : name)
                    try insert(station, profileID: LocationProfile.defaultID, ignoreDuplicates: true)
                }
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func loadProfiles() throws -> [LocationProfile] {
        try statement("SELECT id, name FROM location_profiles ORDER BY id") { query in
            var profiles: [LocationProfile] = []
            var result = sqlite3_step(query)
            while result == SQLITE_ROW {
                guard let name = sqlite3_column_text(query, 1) else { throw databaseError() }
                profiles.append(LocationProfile(id: sqlite3_column_int64(query, 0), name: String(cString: name)))
                result = sqlite3_step(query)
            }
            guard result == SQLITE_DONE else { throw databaseError() }
            return profiles
        }
    }

    func createProfile(name: String) throws -> LocationProfile {
        try statement("INSERT INTO location_profiles (name) VALUES (?) ON CONFLICT(name) DO NOTHING") { query in
            try bindProfileName(name, to: query)
            try step(query)
            guard sqlite3_changes(connection) == 1 else { throw RadioError.message("A profile with that name already exists.") }
            return LocationProfile(id: sqlite3_last_insert_rowid(connection), name: name)
        }
    }

    func renameProfile(_ id: Int64, to name: String) throws {
        try statement("UPDATE OR IGNORE location_profiles SET name = ? WHERE id = ?") { query in
            try bindProfileName(name, to: query)
            try bindProfileID(id, to: query, at: 2)
            try step(query)
            guard sqlite3_changes(connection) == 1 else { throw RadioError.message("Couldn’t rename this profile. Choose a unique name.") }
        }
    }

    func load(profileID: Int64) throws -> [PinnedStation] {
        try statement("SELECT frequency_hz, mode, name FROM pinned_stations WHERE profile_id = ? ORDER BY position") { query in
            try bindProfileID(profileID, to: query, at: 1)
            var pins: [PinnedStation] = []
            var result = sqlite3_step(query)
            while result == SQLITE_ROW {
                guard let frequency = UInt32(exactly: sqlite3_column_int64(query, 0)),
                      let modeText = sqlite3_column_text(query, 1),
                      let mode = ReceiverMode(rawValue: String(cString: modeText)),
                      let name = sqlite3_column_text(query, 2) else {
                    throw RadioError.message("A saved station could not be read.")
                }
                pins.append(PinnedStation(frequency: frequency, mode: mode, name: String(cString: name)))
                result = sqlite3_step(query)
            }
            guard result == SQLITE_DONE else { throw databaseError() }
            return pins
        }
    }

    func insert(_ station: PinnedStation, profileID: Int64, ignoreDuplicates: Bool = false) throws {
        let conflict = ignoreDuplicates ? " OR IGNORE" : ""
        try statement("INSERT\(conflict) INTO pinned_stations (frequency_hz, mode, name, profile_id) VALUES (?, ?, ?, ?)") { query in
            try bind(station, to: query)
            try bindProfileID(profileID, to: query, at: 4)
            try step(query)
        }
    }

    func update(_ id: PinnedStation.ID, to station: PinnedStation, profileID: Int64) throws {
        try statement("""
            UPDATE pinned_stations SET frequency_hz = ?, mode = ?, name = ?
            WHERE frequency_hz = ? AND mode = ? AND profile_id = ?
            """) { query in
            try bind(station, to: query)
            try bind(id, to: query, startingAt: 4)
            try bindProfileID(profileID, to: query, at: 6)
            try step(query)
            guard sqlite3_changes(connection) == 1 else { throw RadioError.message("This station is no longer pinned.") }
        }
    }

    func remove(_ id: PinnedStation.ID, profileID: Int64) throws {
        try statement("DELETE FROM pinned_stations WHERE frequency_hz = ? AND mode = ? AND profile_id = ?") { query in
            try bind(id, to: query, startingAt: 1)
            try bindProfileID(profileID, to: query, at: 3)
            try step(query)
        }
    }

    private func bindProfileID(_ id: Int64, to query: OpaquePointer, at column: Int32) throws {
        guard sqlite3_bind_int64(query, column, id) == SQLITE_OK else { throw databaseError() }
    }

    private func bindProfileName(_ name: String, to query: OpaquePointer) throws {
        guard sqlite3_bind_text(query, 1, name, -1, Self.transient) == SQLITE_OK else { throw databaseError() }
    }

    private func bind(_ station: PinnedStation, to query: OpaquePointer) throws {
        try bind(station.id, to: query, startingAt: 1)
        guard sqlite3_bind_text(query, 3, station.name, -1, Self.transient) == SQLITE_OK else { throw databaseError() }
    }

    private func bind(_ id: PinnedStation.ID, to query: OpaquePointer, startingAt column: Int32) throws {
        guard sqlite3_bind_int64(query, column, Int64(id.frequency)) == SQLITE_OK,
              sqlite3_bind_text(query, column + 1, id.mode.rawValue, -1, Self.transient) == SQLITE_OK else {
            throw databaseError()
        }
    }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK else { throw databaseError() }
    }

    private func statement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var query: OpaquePointer?
        guard sqlite3_prepare_v2(connection, sql, -1, &query, nil) == SQLITE_OK, let query else { throw databaseError() }
        defer { sqlite3_finalize(query) }
        return try body(query)
    }

    private func step(_ query: OpaquePointer) throws {
        guard sqlite3_step(query) == SQLITE_DONE else { throw databaseError() }
    }

    private func databaseError() -> RadioError {
        .message(String(cString: sqlite3_errmsg(connection)))
    }
}
