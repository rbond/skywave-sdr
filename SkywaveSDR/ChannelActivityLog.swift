import Combine
import Foundation
import SQLite3

enum ActivityHistoryPolicy: String, CaseIterable, Sendable {
    case automatic = "Automatic"
    case monitoringOnly = "Monitoring Only"
    case off = "Off"

    static let preferenceKey = "ActivityHistoryPolicy"

    static func current(_ preferences: UserDefaults = .standard) -> Self {
        preferences.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .automatic
    }
}

enum ActivityHistoryRetention: Int, CaseIterable, Sendable {
    case week = 7, month = 30, quarter = 90, halfYear = 180

    static let preferenceKey = "ActivityHistoryDays"
    static func current(_ preferences: UserDefaults) -> Self {
        Self(rawValue: preferences.integer(forKey: preferenceKey)) ?? .quarter
    }
}

enum ActivityHistorySource: String, CaseIterable, Sendable {
    case pins = "Scan My Pins"
    case band = "Monitor Band"
    case desk = "Receiver Desk"
    case discovery = "Signal Discovery"
    case background = "Background Monitor"
    case backgroundBand = "Band Discovery"

    var countsChecks: Bool { self == .discovery || self == .backgroundBand }
}

struct ActivityHistoryChannel: Hashable, Sendable {
    let frequency: UInt32
    let mode: ReceiverMode
    let source: ActivityHistorySource
    let receiverID: String
    let receiverName: String

    /// Match the existing Discovery key. The byte length keeps any punctuation
    /// in either profile field unambiguous, including the separators themselves.
    static func profiledReceiverID(_ deviceKey: String, setup: DiscoverySetup) -> String {
        "\(deviceKey)|\(setup.site.utf8.count):\(setup.site)\(setup.antenna)"
    }

    var deviceKey: String { String(receiverID.prefix { $0 != "|" }) }

    /// A bare device key predates profiles. Never label it with today's setup.
    var setup: DiscoverySetup? {
        let bytes = receiverID.utf8
        guard let separator = bytes.firstIndex(of: UInt8(ascii: "|")) else { return nil }
        let profile = bytes[bytes.index(after: separator)...]
        guard let colon = profile.firstIndex(of: UInt8(ascii: ":")),
              let length = Int(String(decoding: profile[..<colon], as: UTF8.self)), length >= 0 else { return nil }
        let fields = profile[profile.index(after: colon)...]
        guard length <= fields.count,
              let site = String(bytes: fields.prefix(length), encoding: .utf8),
              let antenna = String(bytes: fields.dropFirst(length), encoding: .utf8) else { return nil }
        return DiscoverySetup(site: site, antenna: antenna)
    }

    fileprivate var profiledDeviceLabel: String? {
        guard source == .desk || source == .background, let setup else { return nil }
        let suffix = " · " + setup.label
        guard receiverName.hasSuffix(suffix) else { return nil }
        return String(receiverName.dropLast(suffix.count))
    }

    // A changed display label should not split a receiver's history.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.frequency == rhs.frequency && lhs.mode == rhs.mode &&
            lhs.source == rhs.source && lhs.receiverID == rhs.receiverID
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(frequency)
        hasher.combine(mode)
        hasher.combine(source)
        hasher.combine(receiverID)
    }
}

struct ActivityHistoryEntry: Sendable {
    let channel: ActivityHistoryChannel
    let lastChecked: Date
    let lastActive: Date?
    // The receiver filter groups setup-specific Desk and Discovery sources.
    var deviceLabel: String? = nil
}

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

struct ChannelActivitySeries: Sendable {
    var buckets: [ChannelActivityBucket] = []
    var activeBefore = false
}

/// Only two fresh receiver snapshots on the same visit bracket a measured interval.
struct ChannelActivityObservation {
    static let freshness: Duration = .milliseconds(350)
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
        let gap = last.instant.duration(to: instant)
        guard gap > .zero, gap <= Self.freshness else { return nil }
        let duration = gap.components
        let elapsed = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
        // A stale stream, a suspended app, or a wall-clock jump is a gap in coverage.
        guard abs(time.timeIntervalSince(last.time) - elapsed) < 1 else { return nil }
        return (DateInterval(start: last.time, duration: elapsed), last.active)
    }
}

private struct ChannelActivityKey: Hashable, Sendable {
    let channel: ActivityHistoryChannel
    let hour: Int64
}

private actor ChannelActivityStore {
    private final class Connection {
        let handle: OpaquePointer
        init(_ handle: OpaquePointer) { self.handle = handle }
        deinit { sqlite3_close(handle) }
    }

    private let url: URL?
    private let inMemory: Bool
    private var connection: Connection?
    private var retainedFrom: Int64?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL?, inMemory: Bool) {
        self.url = url
        self.inMemory = inMemory
    }

    private func database(cutoff: Int64) throws -> OpaquePointer {
        let handle = try open(cutoff: cutoff)
        if retainedFrom != cutoff {
            try execute("""
                DELETE FROM channel_activity WHERE hour_start < \(cutoff);
                DELETE FROM receiver_activity WHERE hour_start < \(cutoff);
                """, on: handle)
            retainedFrom = cutoff
        }
        return handle
    }

    private func open(cutoff: Int64) throws -> OpaquePointer {
        if let connection { return connection.handle }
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
        let opened = Connection(handle)
        sqlite3_busy_timeout(handle, 1_000)
        try migrate(handle, cutoff: cutoff)
        connection = opened
        return handle
    }

    private func migrate(_ handle: OpaquePointer, cutoff: Int64) throws {
        try execute("BEGIN IMMEDIATE", on: handle)
        do {
            let check = try prepare("PRAGMA user_version", on: handle)
            defer { sqlite3_finalize(check) }
            guard sqlite3_step(check) == SQLITE_ROW else { throw databaseError(handle) }
            let version = sqlite3_column_int(check, 0)
            guard version <= 1 else {
                throw RadioError.message("The channel activity database was created by a newer Skywave version.")
            }
            if version == 0 {
                // Earlier releases insert five values without naming columns.
                // Leave their table writable and archive only data that already
                // predates the new retention limit at the time of this upgrade.
                try execute("""
                    CREATE TABLE IF NOT EXISTS channel_activity (
                        frequency_hz INTEGER NOT NULL, mode TEXT NOT NULL, hour_start INTEGER NOT NULL,
                        monitored_seconds REAL NOT NULL, active_seconds REAL NOT NULL,
                        PRIMARY KEY (frequency_hz, mode, hour_start)
                    ) WITHOUT ROWID;
                    CREATE TABLE channel_activity_legacy AS
                        SELECT * FROM channel_activity WHERE hour_start < \(cutoff);
                    DELETE FROM channel_activity WHERE hour_start < \(cutoff);
                    CREATE INDEX pin_expiry ON channel_activity(hour_start);
                    CREATE TABLE receiver_activity (
                        frequency_hz INTEGER NOT NULL, mode TEXT NOT NULL, source TEXT NOT NULL,
                        receiver_id TEXT NOT NULL, receiver_name TEXT NOT NULL, hour_start INTEGER NOT NULL,
                        monitored_seconds REAL NOT NULL, active_seconds REAL NOT NULL,
                        PRIMARY KEY (frequency_hz, mode, source, receiver_id, hour_start)
                    ) WITHOUT ROWID;
                    CREATE INDEX activity_expiry ON receiver_activity(hour_start);
                    CREATE VIEW measured_activity AS
                        SELECT * FROM receiver_activity
                        UNION ALL
                        SELECT frequency_hz, mode, '\(ActivityHistorySource.pins.rawValue)', '', '', hour_start,
                               monitored_seconds, active_seconds FROM channel_activity;
                    PRAGMA user_version = 1;
                    """, on: handle)
            }
            try execute("COMMIT", on: handle)
        } catch {
            try? execute("ROLLBACK", on: handle)
            throw error
        }
    }

    func add(_ observations: [ChannelActivityKey: ChannelActivityTotals], cutoff: Int64) throws {
        let handle = try database(cutoff: cutoff)
        try execute("BEGIN IMMEDIATE", on: handle)
        do {
            let sql = """
                INSERT INTO receiver_activity VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
                ON CONFLICT (frequency_hz, mode, source, receiver_id, hour_start) DO UPDATE SET
                  receiver_name = excluded.receiver_name,
                  monitored_seconds = monitored_seconds + excluded.monitored_seconds,
                  active_seconds = active_seconds + excluded.active_seconds
                """
            let statement = try prepare(sql, on: handle)
            defer { sqlite3_finalize(statement) }
            for (key, totals) in observations where key.hour >= cutoff {
                let channel = key.channel
                try bind(frequency: channel.frequency, mode: channel.mode.rawValue, statement: statement, on: handle)
                guard sqlite3_bind_text(statement, 3, channel.source.rawValue, -1, Self.transient) == SQLITE_OK,
                      sqlite3_bind_text(statement, 4, channel.receiverID, -1, Self.transient) == SQLITE_OK,
                      sqlite3_bind_text(statement, 5, channel.receiverName, -1, Self.transient) == SQLITE_OK,
                      sqlite3_bind_int64(statement, 6, key.hour) == SQLITE_OK,
                      sqlite3_bind_double(statement, 7, totals.monitored) == SQLITE_OK,
                      sqlite3_bind_double(statement, 8, totals.active) == SQLITE_OK,
                      sqlite3_step(statement) == SQLITE_DONE,
                      sqlite3_reset(statement) == SQLITE_OK else { throw databaseError(handle) }
            }
            try execute("COMMIT", on: handle)
        } catch {
            try? execute("ROLLBACK", on: handle)
            throw error
        }
    }

    func entries(cutoff: Int64) throws -> [ActivityHistoryEntry] {
        let handle = try database(cutoff: cutoff)
        let statement = try prepare("""
            WITH latest AS (
                SELECT frequency_hz, mode, source, receiver_id, MAX(hour_start) AS hour_start,
                       MAX(CASE WHEN active_seconds > 0 THEN hour_start END) AS last_active
                FROM measured_activity
                GROUP BY frequency_hz, mode, source, receiver_id
            )
            SELECT frequency_hz, mode, source, receiver_id, COALESCE(receiver_name, ''), hour_start, last_active
            FROM latest LEFT JOIN receiver_activity USING (frequency_hz, mode, source, receiver_id, hour_start)
            ORDER BY frequency_hz, mode, source, receiver_id
            """, on: handle)
        defer { sqlite3_finalize(statement) }
        var entries: [ActivityHistoryEntry] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            guard let hz = UInt32(exactly: sqlite3_column_int64(statement, 0)),
                  let mode = ReceiverMode(rawValue: String(cString: sqlite3_column_text(statement, 1))),
                  let source = ActivityHistorySource(rawValue: String(cString: sqlite3_column_text(statement, 2))) else {
                throw RadioError.message("An activity record uses an unrecognized channel or source.")
            }
            let channel = ActivityHistoryChannel(frequency: hz, mode: mode, source: source,
                receiverID: String(cString: sqlite3_column_text(statement, 3)),
                receiverName: String(cString: sqlite3_column_text(statement, 4)))
            let checked = Date(timeIntervalSince1970: sqlite3_column_double(statement, 5))
            let active = sqlite3_column_type(statement, 6) == SQLITE_NULL ? nil
                : Date(timeIntervalSince1970: sqlite3_column_double(statement, 6))
            entries.append(ActivityHistoryEntry(channel: channel, lastChecked: checked, lastActive: active,
                                                deviceLabel: channel.profiledDeviceLabel))
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { throw databaseError(handle) }
        return entries
    }

    func read(frequency: UInt32, mode: String, source: ActivityHistorySource, receiverID: String?,
              during period: DateInterval, cutoff: Int64) throws -> [ChannelActivityBucket] {
        let handle = try database(cutoff: cutoff)
        let sql = """
            SELECT hour_start, SUM(monitored_seconds), SUM(active_seconds) FROM measured_activity
            WHERE frequency_hz = ?1 AND mode = ?2 AND source = ?3 AND (?4 IS NULL OR receiver_id = ?4)
                AND hour_start >= ?5 AND hour_start < ?6
            GROUP BY hour_start ORDER BY hour_start
            """
        let statement = try prepare(sql, on: handle)
        defer { sqlite3_finalize(statement) }
        try bind(frequency: frequency, mode: mode, statement: statement, on: handle)
        guard sqlite3_bind_text(statement, 3, source.rawValue, -1, Self.transient) == SQLITE_OK,
              sqlite3_bind_text(statement, 4, receiverID, -1, Self.transient) == SQLITE_OK,
              sqlite3_bind_double(statement, 5, period.start.timeIntervalSince1970) == SQLITE_OK,
              sqlite3_bind_double(statement, 6, period.end.timeIntervalSince1970) == SQLITE_OK else {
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

    /// Reuse a single indexed statement for the filtered channels. Reading backwards
    /// lets us stop at the first earlier detection instead of fetching all 90 days
    /// to find out whether a signal is new. The legacy table can contribute a second
    /// bucket for the same hour, which the calendar sums with the other observations.
    func readSeries(_ channels: Set<ActivityHistoryChannel>, during period: DateInterval,
                    cutoff: Int64) throws -> [ActivityHistoryChannel: ChannelActivitySeries] {
        guard !channels.isEmpty else { return [:] }
        let handle = try database(cutoff: cutoff)
        let statement = try prepare("""
            SELECT hour_start, monitored_seconds, active_seconds FROM measured_activity
            WHERE frequency_hz = ?1 AND mode = ?2 AND source = ?3 AND receiver_id = ?4
                AND (hour_start >= ?5 OR active_seconds > 0) AND hour_start < ?6
            ORDER BY hour_start DESC
            """, on: handle)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_bind_double(statement, 5, period.start.timeIntervalSince1970) == SQLITE_OK,
              sqlite3_bind_double(statement, 6, period.end.timeIntervalSince1970) == SQLITE_OK else {
            throw databaseError(handle)
        }
        var result = [ActivityHistoryChannel: ChannelActivitySeries]()
        for channel in channels {
            try Task.checkCancellation()
            try bind(frequency: channel.frequency, mode: channel.mode.rawValue, statement: statement, on: handle)
            guard sqlite3_bind_text(statement, 3, channel.source.rawValue, -1, Self.transient) == SQLITE_OK,
                  sqlite3_bind_text(statement, 4, channel.receiverID, -1, Self.transient) == SQLITE_OK else {
                throw databaseError(handle)
            }
            var series = ChannelActivitySeries()
            while true {
                let status = sqlite3_step(statement)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw databaseError(handle) }
                let start = Date(timeIntervalSince1970: sqlite3_column_double(statement, 0))
                if start < period.start {
                    series.activeBefore = true
                    break
                }
                let totals = ChannelActivityTotals(monitored: sqlite3_column_double(statement, 1),
                                                   active: sqlite3_column_double(statement, 2))
                series.buckets.append(ChannelActivityBucket(start: start, totals: totals))
            }
            guard sqlite3_reset(statement) == SQLITE_OK else { throw databaseError(handle) }
            result[channel] = series
        }
        return result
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
    nonisolated static func retentionStart(at now: Date = .now, calendar: Calendar = .current,
                                           retention: ActivityHistoryRetention = .quarter) -> Date {
        let today = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: 1 - retention.rawValue, to: today) ?? .distantPast
    }

    @Published private(set) var revision = 0
    @Published private(set) var error: String?
    @Published private(set) var liveDeskChannels = Set<ActivityHistoryChannel>()
    private let store: ChannelActivityStore
    private let preferences: UserDefaults
    private var pending: [ChannelActivityKey: ChannelActivityTotals] = [:]
    private var timer: Task<Void, Never>?
    private var writer: Task<Void, Never>?
    var needsFlush: Bool { writer != nil || !pending.isEmpty }
    var policy: ActivityHistoryPolicy { .current(preferences) }
    private var cutoff: Int64 {
        Int64(Self.retentionStart(retention: .current(preferences)).timeIntervalSince1970)
    }

    init(url: URL? = nil, inMemory: Bool = false, preferences: UserDefaults = .standard) {
        self.preferences = preferences
        store = ChannelActivityStore(url: url, inMemory: inMemory)
    }

    /// Live status is transient. Notify the calendar on a channel change,
    /// never for every receiver frame.
    func updateLiveDesk(_ channels: Set<ActivityHistoryChannel>) {
        if channels != liveDeskChannels { liveDeskChannels = channels }
    }

    func note(_ station: PinnedStation.ID, period: DateInterval, active: Bool,
              source: ActivityHistorySource = .pins, receiverID: String = "", receiverName: String = "",
              calendar: Calendar = .current) {
        let setting = policy
        // Discovery has sampled coverage and is never part of the seconds table.
        guard setting != .off, !source.countsChecks, source != .desk || setting == .automatic else { return }
        let channel = ActivityHistoryChannel(frequency: station.frequency, mode: station.mode, source: source,
                                             receiverID: receiverID, receiverName: receiverName)
        var cursor = period.start
        while cursor < period.end, let hour = calendar.dateInterval(of: .hour, for: cursor) {
            let end = min(period.end, hour.end)
            let seconds = end.timeIntervalSince(cursor)
            guard seconds > 0 else { break }
            let key = ChannelActivityKey(channel: channel, hour: Int64(hour.start.timeIntervalSince1970))
            pending[key, default: ChannelActivityTotals()].add(
                ChannelActivityTotals(monitored: seconds, active: active ? seconds : 0)
            )
            cursor = end
        }
        scheduleFlush()
    }

    func flushAfterScan() {
        Task { await drain() }
    }

    /// Await a write already under way, then save any remaining observations
    /// once. A persistent disk error must not prevent sleep or app termination.
    func drain() async {
        timer?.cancel()
        timer = nil
        await writer?.value
        await flush()
    }

    func flush() async {
        if let writer {
            await writer.value
            return
        }
        guard !pending.isEmpty else { return }
        let observations = pending
        pending.removeAll()
        let task = Task { [self] in
            do {
                try await store.add(observations, cutoff: cutoff)
                error = nil
                revision += 1
            } catch {
                for (key, totals) in observations { pending[key, default: ChannelActivityTotals()].add(totals) }
                self.error = "Couldn’t save channel activity. \(error.localizedDescription)"
            }
            writer = nil
            scheduleFlush()
        }
        writer = task
        await task.value
    }

    func entries() async throws -> [ActivityHistoryEntry] {
        try await store.entries(cutoff: cutoff)
    }

    func readSeries(_ channels: Set<ActivityHistoryChannel>, during period: DateInterval) async throws
        -> [ActivityHistoryChannel: ChannelActivitySeries] {
        try await store.readSeries(channels, during: period, cutoff: cutoff)
    }

    func read(_ channel: ActivityHistoryChannel, during period: DateInterval) async throws -> [ChannelActivityBucket] {
        try await store.read(frequency: channel.frequency, mode: channel.mode.rawValue,
                             source: channel.source, receiverID: channel.receiverID, during: period, cutoff: cutoff)
    }

    /// Preserve the previous pin-only API. Scan My Pins takes exclusive ownership of the scanner.
    func read(_ station: PinnedStation.ID, during period: DateInterval) async throws -> [ChannelActivityBucket] {
        try await store.read(frequency: station.frequency, mode: station.mode.rawValue,
                             source: .pins, receiverID: nil, during: period, cutoff: cutoff)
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
