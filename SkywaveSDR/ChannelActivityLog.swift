import Combine
import Foundation

struct ChannelActivityTotals: Sendable, Equatable {
    var monitored: TimeInterval = 0
    var active: TimeInterval = 0

    mutating func add(_ other: Self) {
        monitored += other.monitored
        active += other.active
    }
}

struct ChannelActivityBucket: Sendable {
    let start: Date
    let totals: ChannelActivityTotals
}

/// Only two fresh receiver snapshots on the same visit bracket a measured interval.
struct ChannelActivityObservation {
    private var previous: (frame: Int, time: Date, instant: ContinuousClock.Instant, active: Bool)?

    mutating func measure(frame: Int, active: Bool?, time: Date = .now,
                          instant: ContinuousClock.Instant = .now) -> (DateInterval, Bool)? {
        guard let active else {
            previous = nil
            return nil
        }
        let last = previous
        guard last?.frame != frame else { return nil }
        previous = (frame, time, instant, active)
        guard let last else { return nil }
        let duration = last.instant.duration(to: instant).components
        let elapsed = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
        // A stale stream, a suspended app, or a wall-clock jump is a gap in coverage.
        guard elapsed > 0, elapsed <= 0.35,
              abs(time.timeIntervalSince(last.time) - elapsed) < 1 else { return nil }
        return (DateInterval(start: last.time, duration: elapsed), last.active)
    }
}

private struct ChannelActivityKey: Hashable, Sendable {
    let frequency: UInt32
    let mode: String
    let hour: Int64
}

private actor ChannelActivityStore {
    private let url: URL?
    private let inMemory: Bool
    private var connection: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL?, inMemory: Bool) {
        self.url = url
        self.inMemory = inMemory
    }

    deinit { if let connection { sqlite3_close(connection) } }

    private func database() throws -> OpaquePointer {
        if let connection { return connection }
        let path: String
        if inMemory {
            path = ":memory:"
        } else {
            let destination: URL
            if let url { destination = url }
            else {
                let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                          appropriateFor: nil, create: true)
                destination = support.appendingPathComponent("Skywave SDR", isDirectory: true)
                    .appendingPathComponent("ChannelActivity.sqlite")
            }
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            path = destination.path
        }
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let handle else {
            if let handle { sqlite3_close(handle) }
            throw RadioError.message("Couldn’t open the channel activity database.")
        }
        sqlite3_busy_timeout(handle, 1_000)
        do {
            try execute("""
                CREATE TABLE IF NOT EXISTS channel_activity (
                    frequency_hz INTEGER NOT NULL,
                    mode TEXT NOT NULL,
                    hour_start INTEGER NOT NULL,
                    monitored_seconds REAL NOT NULL,
                    active_seconds REAL NOT NULL,
                    PRIMARY KEY (frequency_hz, mode, hour_start)
                ) WITHOUT ROWID
                """, on: handle)
        } catch {
            sqlite3_close(handle)
            throw error
        }
        connection = handle
        return handle
    }

    func add(_ observations: [ChannelActivityKey: ChannelActivityTotals]) throws {
        let handle = try database()
        try execute("BEGIN IMMEDIATE", on: handle)
        do {
            let sql = """
                INSERT INTO channel_activity VALUES (?1, ?2, ?3, ?4, ?5)
                ON CONFLICT (frequency_hz, mode, hour_start) DO UPDATE SET
                  monitored_seconds = monitored_seconds + excluded.monitored_seconds,
                  active_seconds = active_seconds + excluded.active_seconds
                """
            let statement = try prepare(sql, on: handle)
            defer { sqlite3_finalize(statement) }
            for (key, totals) in observations {
                try bind(frequency: key.frequency, mode: key.mode, statement: statement, on: handle)
                guard sqlite3_bind_int64(statement, 3, key.hour) == SQLITE_OK,
                      sqlite3_bind_double(statement, 4, totals.monitored) == SQLITE_OK,
                      sqlite3_bind_double(statement, 5, totals.active) == SQLITE_OK,
                      sqlite3_step(statement) == SQLITE_DONE,
                      sqlite3_reset(statement) == SQLITE_OK else { throw databaseError(handle) }
            }
            try execute("COMMIT", on: handle)
        } catch {
            try? execute("ROLLBACK", on: handle)
            throw error
        }
    }

    func read(frequency: UInt32, mode: String, during period: DateInterval) throws -> [ChannelActivityBucket] {
        let handle = try database()
        let sql = """
            SELECT hour_start, monitored_seconds, active_seconds FROM channel_activity
            WHERE frequency_hz = ?1 AND mode = ?2 AND hour_start >= ?3 AND hour_start < ?4
            ORDER BY hour_start
            """
        let statement = try prepare(sql, on: handle)
        defer { sqlite3_finalize(statement) }
        try bind(frequency: frequency, mode: mode, statement: statement, on: handle)
        guard sqlite3_bind_double(statement, 3, period.start.timeIntervalSince1970) == SQLITE_OK,
              sqlite3_bind_double(statement, 4, period.end.timeIntervalSince1970) == SQLITE_OK else {
            throw databaseError(handle)
        }
        var buckets: [ChannelActivityBucket] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            let start = Date(timeIntervalSince1970: Double(sqlite3_column_int64(statement, 0)))
            let totals = ChannelActivityTotals(monitored: sqlite3_column_double(statement, 1),
                                                active: sqlite3_column_double(statement, 2))
            buckets.append(ChannelActivityBucket(start: start, totals: totals))
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { throw databaseError(handle) }
        return buckets
    }

    private func bind(frequency: UInt32, mode: String, statement: OpaquePointer, on handle: OpaquePointer) throws {
        guard sqlite3_bind_int64(statement, 1, Int64(frequency)) == SQLITE_OK,
              sqlite3_bind_text(statement, 2, mode, -1, Self.transient) == SQLITE_OK else {
            throw databaseError(handle)
        }
    }

    private func execute(_ sql: String, on handle: OpaquePointer) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw databaseError(handle) }
    }

    private func prepare(_ sql: String, on handle: OpaquePointer) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw databaseError(handle)
        }
        return statement
    }

    private func databaseError(_ handle: OpaquePointer) -> RadioError {
        .message(String(cString: sqlite3_errmsg(handle)))
    }
}

@MainActor
final class ChannelActivityLog: ObservableObject {
    @Published private(set) var revision = 0
    @Published private(set) var error: String?
    private let store: ChannelActivityStore
    private var pending: [ChannelActivityKey: ChannelActivityTotals] = [:]
    private var timer: Task<Void, Never>?
    private var saving = false

    init(url: URL? = nil, inMemory: Bool = false) {
        store = ChannelActivityStore(url: url, inMemory: inMemory)
    }

    func note(_ station: PinnedStation.ID, period: DateInterval, active: Bool,
              calendar: Calendar = .current) {
        var cursor = period.start
        while cursor < period.end, let hour = calendar.dateInterval(of: .hour, for: cursor) {
            let end = min(period.end, hour.end)
            let seconds = end.timeIntervalSince(cursor)
            guard seconds > 0 else { break }
            let key = ChannelActivityKey(frequency: station.frequency, mode: station.mode.rawValue,
                                         hour: Int64(hour.start.timeIntervalSince1970))
            pending[key, default: ChannelActivityTotals()].add(
                ChannelActivityTotals(monitored: seconds, active: active ? seconds : 0)
            )
            cursor = end
        }
        scheduleFlush()
    }

    func flushAfterScan() {
        timer?.cancel()
        timer = nil
        Task { await flush() }
    }

    func flush() async {
        guard !saving, !pending.isEmpty else { return }
        saving = true
        let observations = pending
        pending.removeAll()
        defer {
            saving = false
            scheduleFlush()
        }
        do {
            try await store.add(observations)
            error = nil
            revision += 1
        } catch {
            for (key, totals) in observations { pending[key, default: ChannelActivityTotals()].add(totals) }
            self.error = "Couldn’t save channel activity. \(error.localizedDescription)"
        }
    }

    func read(_ station: PinnedStation.ID, during period: DateInterval) async throws -> [ChannelActivityBucket] {
        try await store.read(frequency: station.frequency, mode: station.mode.rawValue, during: period)
    }

    private func scheduleFlush() {
        guard timer == nil, !pending.isEmpty else { return }
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(4)) }
            catch { return }
            self?.timer = nil
            await self?.flush()
        }
    }
}
