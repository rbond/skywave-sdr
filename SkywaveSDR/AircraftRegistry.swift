import Foundation

struct AircraftRegistration: Equatable, Sendable {
    let tailNumber: String
    let manufacturer: String?
    let model: String?
    let year: Int?
}

enum AircraftRegistry {
    static func lookup(address: UInt32, path: String? = nil) throws -> AircraftRegistration? {
        guard (1..<0xFF_FFFF).contains(address) else { return nil }
        guard let filename = path ?? Bundle.main.path(forResource: "AircraftRegistry", ofType: "sqlite") else {
            throw RadioError.message("The bundled FAA aircraft registry is unavailable.")
        }

        var database: OpaquePointer?
        let opened = sqlite3_open_v2(filename, &database, SQLITE_OPEN_READONLY, nil)
        guard opened == SQLITE_OK, let database else {
            if let database { sqlite3_close(database) }
            throw RadioError.message("Could not open the bundled FAA aircraft registry.")
        }
        defer { sqlite3_close(database) }

        let sql = """
            SELECT aircraft.tail_number, models.manufacturer, models.model, aircraft.year
            FROM aircraft
            LEFT JOIN models ON models.id = aircraft.model_id
            WHERE aircraft.address = ?
            """
        var statement: OpaquePointer?
        let prepared = sqlite3_prepare_v2(database, sql, -1, &statement, nil)
        guard prepared == SQLITE_OK, let statement else {
            throw RadioError.message("The bundled FAA aircraft registry has an incompatible format.")
        }
        defer { sqlite3_finalize(statement) }

        guard sqlite3_bind_int64(statement, 1, Int64(address)) == SQLITE_OK else {
            throw RadioError.message("Could not query the bundled FAA aircraft registry.")
        }
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW, let tailNumber = text(statement, column: 0) else {
            throw RadioError.message("Could not read the bundled FAA aircraft registry.")
        }

        let year = sqlite3_column_type(statement, 3) == SQLITE_NULL ? nil : Int(sqlite3_column_int(statement, 3))
        return AircraftRegistration(tailNumber: tailNumber, manufacturer: text(statement, column: 1),
                                    model: text(statement, column: 2), year: year)
    }

    private static func text(_ statement: OpaquePointer, column: Int32) -> String? {
        sqlite3_column_text(statement, column).map { String(cString: $0) }
    }
}
