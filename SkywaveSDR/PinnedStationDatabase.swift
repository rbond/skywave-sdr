import Foundation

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
            guard version <= 1 else {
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
                if let legacyData {
                    let legacy = try JSONDecoder().decode([PinnedStation].self, from: legacyData)
                    for pin in legacy where PinnedStation.frequencyRange.contains(pin.frequency) {
                        let name = pin.name.trimmingCharacters(in: .whitespacesAndNewlines)
                        let station = PinnedStation(frequency: pin.frequency, mode: pin.mode,
                                                    name: name.isEmpty ? pin.mode.rawValue : name)
                        try insert(station, ignoreDuplicates: true)
                    }
                }
                try execute("PRAGMA user_version = 1")
            }
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func load() throws -> [PinnedStation] {
        try statement("SELECT frequency_hz, mode, name FROM pinned_stations ORDER BY position") { query in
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

    func insert(_ station: PinnedStation, ignoreDuplicates: Bool = false) throws {
        let conflict = ignoreDuplicates ? " OR IGNORE" : ""
        try statement("INSERT\(conflict) INTO pinned_stations (frequency_hz, mode, name) VALUES (?, ?, ?)") { query in
            try bind(station, to: query)
            try step(query)
        }
    }

    func update(_ id: PinnedStation.ID, to station: PinnedStation) throws {
        try statement("""
            UPDATE pinned_stations SET frequency_hz = ?, mode = ?, name = ?
            WHERE frequency_hz = ? AND mode = ?
            """) { query in
            try bind(station, to: query)
            try bind(id, to: query, startingAt: 4)
            try step(query)
            guard sqlite3_changes(connection) == 1 else { throw RadioError.message("This station is no longer pinned.") }
        }
    }

    func remove(_ id: PinnedStation.ID) throws {
        try statement("DELETE FROM pinned_stations WHERE frequency_hz = ? AND mode = ?") { query in
            try bind(id, to: query, startingAt: 1)
            try step(query)
        }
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
