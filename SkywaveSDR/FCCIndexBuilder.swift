import Foundation

struct FCCIndexPublication: Sendable {
    let label: String
    let date: Date

    init?(_ label: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "'File Creation Date: 'EEE MMM d HH:mm:ss z yyyy"
        guard let date = formatter.date(from: label) else { return nil }
        self.label = label
        self.date = date
    }
}

final class FCCArchive {
    private let handle: OpaquePointer

    init(url: URL) throws {
        guard let handle = sk_fcc_zip_open(url.path) else {
            throw RadioError.message("The FCC download is not a readable ZIP archive.")
        }
        self.handle = handle
    }

    deinit { sk_fcc_zip_close(handle) }

    func publication() throws -> FCCIndexPublication {
        var firstLine: String?
        try rows("counts", columns: 1) { row in
            if firstLine == nil { firstLine = row.text(0) }
        }
        guard let firstLine, let publication = FCCIndexPublication(firstLine) else {
            throw RadioError.message("The FCC archive is missing a valid publication date.")
        }
        return publication
    }

    func lines(_ member: String, receive: @escaping (UnsafeBufferPointer<UInt8>) throws -> Void) throws {
        try rows(member, columns: 1) { try receive($0.bytes(0)) }
    }

    fileprivate func rows(_ member: String, columns: Int32, receive: @escaping (FCCRow) throws -> Void) throws {
        let context = FCCRowContext(receive)
        let result = sk_fcc_zip_rows(handle, member, columns, { pointer, fields, count in
            guard let pointer, let fields else { return 0 }
            let context = Unmanaged<FCCRowContext>.fromOpaque(pointer).takeUnretainedValue()
            do {
                context.lines += 1
                if context.lines.isMultiple(of: 16_384) { try Task.checkCancellation() }
                try context.receive(FCCRow(fields: fields, count: Int(count)))
                return 1
            } catch {
                context.error = error
                return 0
            }
        }, Unmanaged.passUnretained(context).toOpaque())
        if let error = context.error { throw error }
        if result == 1 { throw RadioError.message("The FCC archive is missing \(member).") }
        guard result == 0 else { throw RadioError.message("The FCC archive could not be read completely (\(member)).") }
        try Task.checkCancellation()
    }
}

private final class FCCRowContext {
    let receive: (FCCRow) throws -> Void
    var lines = 0
    var error: Error?

    init(_ receive: @escaping (FCCRow) throws -> Void) { self.receive = receive }
}

private struct FCCRow {
    let fields: UnsafePointer<SKFCCField>
    let count: Int

    func bytes(_ index: Int) -> UnsafeBufferPointer<UInt8> {
        let field = fields[index]
        return UnsafeBufferPointer(start: field.bytes, count: Int(field.length))
    }

    func text(_ index: Int) -> String {
        String(bytes: bytes(index), encoding: .isoLatin1) ?? ""
    }

    func isByte(_ index: Int, _ value: UInt8) -> Bool {
        fields[index].length == 1 && fields[index].bytes?.pointee == value
    }

    func number(_ index: Int) -> Int64? {
        let digits = bytes(index)
        guard !digits.isEmpty, digits.count <= 18 else { return nil }
        var result: Int64 = 0
        for digit in digits {
            guard (48...57).contains(digit) else { return nil }
            result = result * 10 + Int64(digit - 48)
        }
        return result
    }

    func frequency(_ index: Int) -> UInt32? {
        guard let mhz = Double(text(index)), (25...1_766).contains(mhz) else { return nil }
        return UInt32((mhz * 1_000_000).rounded(.toNearestOrEven))
    }

    func coordinate(_ index: Int) -> Double? {
        guard let degrees = Double(text(index)), let minutes = Double(text(index + 1)),
              let seconds = Double(text(index + 2)) else { return nil }
        let value = degrees + minutes / 60 + seconds / 3_600
        return isByte(index + 3, 83) || isByte(index + 3, 87) ? -value : value
    }

    func expiry(_ index: Int) -> Int? {
        let date = bytes(index)
        guard date.count == 10, date[2] == 47, date[5] == 47 else { return nil }
        var digits = 0
        for index in [6, 7, 8, 9, 0, 1, 3, 4] {
            let digit = date[index]
            guard (48...57).contains(digit) else { return nil }
            digits = digits * 10 + Int(digit - 48)
        }
        let month = digits / 100 % 100
        let day = digits % 100
        let year = digits / 10_000
        let leap = year.isMultiple(of: 4) && (!year.isMultiple(of: 100) || year.isMultiple(of: 400))
        let monthLengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard (1...12).contains(month), (1...monthLengths[month - 1]).contains(day) else { return nil }
        return digits
    }
}

enum FCCIndexBuilder {
    private static let services: Set<String> = ["PW", "GE", "GF", "GP", "SG", "SL", "SY", "YE", "YF", "YP", "YW", "QM", "SP"]
    private static let trunked: Set<String> = ["SY", "YE", "YF", "YP", "YW"]
    private static let analog: Set<String> = ["F3E", "G3E"]
    private static let digital: Set<String> = ["F1E", "F7E", "F1W", "F7W", "G1E", "D1E", "F2D", "F1D", "FXE", "FXD"]
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private struct License {
        let callsign: String
        let service: String
        let expiry: String
        let updated: String
        var name = ""
    }

    private struct SiteKey: Hashable {
        let license: Int64
        let number: Int64
    }

    private struct Site {
        let latitude: Double
        let longitude: Double
        let city: String
        let county: String
        let state: String
    }

    private struct ChannelKey: Hashable {
        let site: SiteKey
        let hz: UInt32
    }

    private struct Channel {
        var classes: Set<String> = []
        var emissions: Set<String> = []
    }

    static func build(archive: FCCArchive, publication: FCCIndexPublication, destination: URL,
                      asOf: Date, validators: [String: String] = [:],
                      progress: (String, Double) -> Void) throws -> Int {
        let day = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: asOf)
        guard let year = day.year, let month = day.month, let date = day.day else {
            throw RadioError.message("Could not determine the current date.")
        }
        let current = year * 10_000 + month * 100 + date
        let asOfLabel = String(format: "%04d-%02d-%02d", year, month, date)

        progress("Reading active public safety licenses…", 0.05)
        var licenses: [Int64: License] = [:]
        try archive.rows("HD.dat", columns: 44) { row in
            guard row.count >= 44, row.isByte(5, 65) else { return }
            let service = row.text(6)
            guard services.contains(service), let license = row.number(1),
                  let expiry = row.expiry(8), expiry >= current else { return }
            licenses[license] = License(callsign: row.text(4), service: service,
                                        expiry: row.text(8), updated: row.text(43))
        }

        progress("Matching licensee names…", 0.19)
        try archive.rows("EN.dat", columns: 8) { row in
            guard row.count >= 8, row.isByte(5, 76), let license = row.number(1),
                  licenses[license] != nil else { return }
            licenses[license]?.name = row.text(7).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        progress("Locating fixed transmitter sites…", 0.33)
        var sites: [SiteKey: Site] = [:]
        try archive.rows("LO.dat", columns: 27) { row in
            guard row.count >= 27, row.isByte(6, 70), let license = row.number(1),
                  licenses[license] != nil, let number = row.number(8),
                  let lat = row.coordinate(19), let lon = row.coordinate(23),
                  (-90...90).contains(lat), (-180...180).contains(lon), lat != 0 || lon != 0 else { return }
            sites[SiteKey(license: license, number: number)] = Site(latitude: lat, longitude: lon,
                                                                    city: row.text(12), county: row.text(13), state: row.text(14))
        }

        progress("Collecting frequencies…", 0.47)
        var channels: [ChannelKey: Channel] = [:]
        try archive.rows("FR.dat", columns: 11) { row in
            guard row.count >= 11, let license = row.number(1), let number = row.number(6) else { return }
            let site = SiteKey(license: license, number: number)
            guard sites[site] != nil else { return }
            let stationClass = row.text(8)
            guard stationClass.hasPrefix("FB") || stationClass.hasPrefix("FX"),
                  let hz = row.frequency(10) else { return }
            channels[ChannelKey(site: site, hz: hz), default: Channel()].classes.insert(stationClass)
        }

        progress("Matching licensed emission types…", 0.62)
        try archive.rows("EM.dat", columns: 10) { row in
            guard row.count >= 10, let license = row.number(1), licenses[license] != nil,
                  let number = row.number(5), let hz = row.frequency(7) else { return }
            let key = ChannelKey(site: SiteKey(license: license, number: number), hz: hz)
            if channels[key] != nil { channels[key]?.emissions.insert(row.text(9)) }
        }
        guard !channels.isEmpty else { throw RadioError.message("The FCC archive contained no usable frequencies.") }

        progress("Writing the searchable database…", 0.78)
        let database = try FCCIndexWriter(url: destination)
        try database.exec("""
            PRAGMA journal_mode=OFF;
            PRAGMA synchronous=OFF;
            BEGIN;
            CREATE TABLE candidates (id INTEGER PRIMARY KEY, callsign TEXT, licensee TEXT, service TEXT,
            city TEXT, county TEXT, state TEXT, latitude REAL, longitude REAL, frequency INTEGER,
            emissions TEXT, station_class TEXT, support TEXT, expires TEXT, updated TEXT, license_id TEXT);
            CREATE TABLE metadata (key TEXT PRIMARY KEY, value TEXT);
            """)
        let insert = try database.prepare("INSERT INTO candidates VALUES (NULL,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)")
        defer { sqlite3_finalize(insert) }
        var count = 0
        for (key, channel) in channels {
            guard let site = sites[key.site], let license = licenses[key.site.license] else { continue }
            let emissions = channel.emissions.map { String($0.suffix(3)) }
            let support: String
            if trunked.contains(license.service) { support = "Trunked — decoder needed" }
            else if emissions.contains(where: digital.contains) { support = "Digital/mixed — decoder needed" }
            else if emissions.contains(where: analog.contains) { support = "Analog FM licensed — unverified" }
            else { support = "Mode unknown — verify license" }

            let header = [license.callsign, license.name.isEmpty ? license.callsign : license.name,
                          license.service, site.city, site.county, site.state]
            let details = [channel.emissions.sorted().joined(separator: ","), channel.classes.sorted().joined(separator: ","),
                           support, license.expiry, license.updated, String(key.site.license)]
            for (index, field) in header.enumerated() { sqlite3_bind_text(insert, Int32(index + 1), field, -1, transient) }
            sqlite3_bind_double(insert, 7, site.latitude)
            sqlite3_bind_double(insert, 8, site.longitude)
            sqlite3_bind_int64(insert, 9, Int64(key.hz))
            for (index, field) in details.enumerated() { sqlite3_bind_text(insert, Int32(index + 10), field, -1, transient) }
            try database.insert(insert)
            count += 1
            if count.isMultiple(of: 10_000) {
                try Task.checkCancellation()
                progress("Writing the searchable database…", 0.78 + 0.12 * Double(count) / Double(channels.count))
            }
        }

        let metadata = try database.prepare("INSERT INTO metadata VALUES (?,?)")
        defer { sqlite3_finalize(metadata) }
        let fields = [
            "source": "FCC ULS l_LMpriv.zip", "published": publication.label,
            "asof": asOfLabel, "count": String(count), "schema": "1"
        ].merging(validators) { existing, _ in existing }
        for (key, value) in fields {
            sqlite3_bind_text(metadata, 1, key, -1, transient)
            sqlite3_bind_text(metadata, 2, value, -1, transient)
            try database.insert(metadata)
        }

        progress("Indexing and checking the database…", 0.93)
        try database.exec("""
            CREATE INDEX locations ON candidates(latitude,longitude);
            CREATE INDEX callsigns ON candidates(callsign);
            COMMIT;
            """)
        let check = try database.prepare("PRAGMA quick_check(1)")
        defer { sqlite3_finalize(check) }
        guard sqlite3_step(check) == SQLITE_ROW, let message = sqlite3_column_text(check, 0),
              String(cString: message) == "ok" else { throw RadioError.message("The refreshed FCC database failed validation.") }
        try Task.checkCancellation()
        return count
    }
}

private final class FCCIndexWriter {
    let db: OpaquePointer

    init(url: URL) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let db else {
            if let db { sqlite3_close(db) }
            throw RadioError.message("Could not create the refreshed FCC database.")
        }
        self.db = db
    }

    deinit { sqlite3_close(db) }

    private var error: RadioError {
        RadioError.message("Could not build the FCC database. \(String(cString: sqlite3_errmsg(db)))")
    }

    func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw error }
    }

    func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw error }
        return statement
    }

    func insert(_ statement: OpaquePointer) throws {
        guard sqlite3_step(statement) == SQLITE_DONE else { throw error }
        sqlite3_reset(statement)
    }
}
