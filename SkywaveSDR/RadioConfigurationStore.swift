import CryptoKit
import Foundation
import SQLite3

struct RadioConfiguration: Codable, Identifiable, Equatable, Sendable {
    let version: Int
    let id: UUID
    var name: String
    let radioID: String
    let capturedAt: Date
    let recovery: Bool
    let settings: KenwoodSettings

    init(name: String, radioID: String, settings: KenwoodSettings, recovery: Bool = false) {
        version = 1; id = UUID(); self.name = name; self.radioID = radioID
        capturedAt = settings.readAt; self.recovery = recovery
        var value = settings; value.battery = nil; self.settings = value
    }

    var coverage: String {
        "Both bands: frequency, mode, VFO/memory/call selection, reported underlying VFO, power and squelch. TNC/data band, packet speed, control band, single/dual display and USB audio routing. Excludes channel contents, tones/offsets, GPS, menus, calibration and firmware. " + (settings.configurationProblem ?? "Supported operating settings captured; restoration requires matching model, firmware and device identity.")
    }

    func validate() throws {
        guard version == 1, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.utf8.count <= 160,
              !radioID.isEmpty, radioID.utf8.count <= 512, capturedAt.timeIntervalSince1970.isFinite,
              settings.readAt.timeIntervalSince1970.isFinite,
              ["TH-D74", "TH-D74A", "TH-D74E"].contains(settings.model),
              (settings.firmware?.utf8.count ?? 0) <= 80, settings.bands.count <= 2 else {
            throw KenwoodControlError.message("Invalid or unsupported radio configuration file.")
        }
        for value in settings.bands.values {
            guard [value.frequency, value.vfoFrequency].allSatisfy({ $0.map { (100_000...524_000_000).contains($0) } ?? true }),
                  [value.modulation, value.vfoModulation].allSatisfy({ $0.map { (0...9).contains($0) } ?? true }),
                  value.memoryMode.map({ (0...3).contains($0) }) ?? true,
                  value.memoryChannel.map({ (0...999).contains($0) }) ?? true,
                  value.squelch.map({ (0...5).contains($0) }) ?? true else {
                throw KenwoodControlError.message("The configuration contains invalid band settings.")
            }
        }
        guard settings.controlBand.map({ (0...1).contains($0) }) ?? true,
              settings.dualBand.map({ (0...1).contains($0) }) ?? true,
              settings.audioOutput.map({ (0...2).contains($0) }) ?? true,
              settings.beaconControl.map({ (0...3).contains($0) }) ?? true else {
            throw KenwoodControlError.message("The configuration contains invalid radio settings.")
        }
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= 65_536 else { throw KenwoodControlError.message("The configuration file is too large.") }
        let value = try JSONDecoder().decode(Self.self, from: data)
        try value.validate(); return value
    }
    func encoded() throws -> Data {
        try validate()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

/// Native SQLite storage, serialized across the UI and USB workers. No radio I/O.
final class RadioConfigurationStore: @unchecked Sendable {
    private let lock = NSRecursiveLock()
    private var db: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    static func defaultURL() throws -> URL {
        let root = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Skywave SDR", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root.appendingPathComponent("RadioConfigurations.sqlite")
    }
    init(url: URL) throws {
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            if let db { sqlite3_close(db) }; db = nil
            throw KenwoodControlError.message("Could not open Radio Configurations storage.")
        }
        do {
            sqlite3_busy_timeout(db, 1500)
            let version = try statement("PRAGMA user_version") { q -> Int32 in
                guard sqlite3_step(q) == SQLITE_ROW else { throw failure() }
                return sqlite3_column_int(q, 0)
            }
            guard version <= 1 else { throw KenwoodControlError.message("This configuration database requires a newer Skywave version.") }
            try execute("CREATE TABLE IF NOT EXISTS configurations (id TEXT PRIMARY KEY, name TEXT NOT NULL, radio_id TEXT NOT NULL, captured REAL NOT NULL, recovery INTEGER NOT NULL, payload BLOB NOT NULL, checksum TEXT NOT NULL)")
            try execute("CREATE TABLE IF NOT EXISTS restore_results (id INTEGER PRIMARY KEY, configuration_id TEXT NOT NULL, recorded REAL NOT NULL, message TEXT NOT NULL)")
            try execute("PRAGMA user_version = 1")
        } catch { sqlite3_close(db); db = nil; throw error }
    }
    deinit { sqlite3_close(db) }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }
    private func failure() -> Error { KenwoodControlError.message("Radio Configurations database operation failed.") }
    private func statement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var handle: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &handle, nil) == SQLITE_OK, let handle else { throw failure() }
        defer { sqlite3_finalize(handle) }; return try body(handle)
    }
    private func bind(_ value: String, to index: Int32, in query: OpaquePointer) {
        _ = value.withCString { sqlite3_bind_text(query, index, $0, -1, Self.transient) }
    }
    func save(_ value: RadioConfiguration) throws {
        try lock.withLock {
            let data = try value.encoded()
            let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            try execute("BEGIN IMMEDIATE")
            do {
                try statement("INSERT OR REPLACE INTO configurations VALUES (?,?,?,?,?,?,?)") { q in
                    bind(value.id.uuidString, to: 1, in: q); bind(value.name, to: 2, in: q); bind(value.radioID, to: 3, in: q)
                    sqlite3_bind_double(q, 4, value.capturedAt.timeIntervalSince1970); sqlite3_bind_int(q, 5, value.recovery ? 1 : 0)
                    _ = data.withUnsafeBytes { sqlite3_bind_blob(q, 6, $0.baseAddress, Int32(data.count), Self.transient) }
                    bind(digest, to: 7, in: q)
                    guard sqlite3_step(q) == SQLITE_DONE else { throw failure() }
                }
                try execute("COMMIT")
            } catch { try? execute("ROLLBACK"); throw error }
        }
    }
    func list() throws -> [RadioConfiguration] {
        try lock.withLock {
            try statement("SELECT payload,checksum FROM configurations ORDER BY captured DESC") { q in
                var values: [RadioConfiguration] = []
                while true {
                    let step = sqlite3_step(q)
                    if step == SQLITE_DONE { break }
                    guard step == SQLITE_ROW, sqlite3_column_bytes(q, 0) <= 65_536,
                          let bytes = sqlite3_column_blob(q, 0), let checksum = sqlite3_column_text(q, 1) else { throw failure() }
                    let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(q, 0)))
                    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    guard digest == String(cString: checksum) else { throw KenwoodControlError.message("A saved configuration failed its integrity check.") }
                    values.append(try RadioConfiguration.decode(data))
                }
                return values
            }
        }
    }
    func delete(_ id: UUID) throws {
        try lock.withLock { try statement("DELETE FROM configurations WHERE id=?") { q in
            bind(id.uuidString, to: 1, in: q); guard sqlite3_step(q) == SQLITE_DONE else { throw failure() }
        } }
    }
    func recordResult(_ id: UUID, message: String) throws {
        try lock.withLock { try statement("INSERT INTO restore_results(configuration_id,recorded,message) VALUES (?,?,?)") { q in
            bind(id.uuidString, to: 1, in: q); sqlite3_bind_double(q, 2, Date().timeIntervalSince1970); bind(String(message.prefix(2000)), to: 3, in: q)
            guard sqlite3_step(q) == SQLITE_DONE else { throw failure() }
        } }
    }
    func lastResult(_ id: UUID) throws -> String? {
        try lock.withLock { try statement("SELECT message FROM restore_results WHERE configuration_id=? ORDER BY id DESC LIMIT 1") { q in
            bind(id.uuidString, to: 1, in: q)
            let step = sqlite3_step(q)
            if step == SQLITE_DONE { return nil }
            guard step == SQLITE_ROW, let text = sqlite3_column_text(q, 0) else { throw failure() }
            return String(cString: text)
        } }
    }
    static func saveRecovery(_ settings: KenwoodSettings, radioID: String) throws {
        let store = try Self(url: defaultURL())
        try store.save(RadioConfiguration(name: "Recovery before changes · \(Date().formatted(date: .abbreviated, time: .shortened))", radioID: radioID, settings: settings, recovery: true))
    }
}
