import Foundation
import SQLite3

// Keep the storage test independent of any SDR or the app's settings and database.
enum RadioError: Error { case message(String) }
struct DiscoverySetup: Equatable, Sendable {
    let site: String
    let antenna: String
    var label: String { "\(site) · \(antenna)" }
}
enum PinnedStation {
    struct ID {
        let frequency: UInt32
        let mode: ReceiverMode
    }
}

@main struct ActivityHistoryCheck {
    @MainActor static func main() async throws {
        let key = "ActivityHistoryCheck-\(UUID())"
        let prefs = UserDefaults(suiteName: key)!
        defer { prefs.removePersistentDomain(forName: key) }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(key + ".sqlite")
        defer { try? FileManager.default.removeItem(at: url) }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let spring = calendar.date(from: DateComponents(year: 2026, month: 4, day: 15, hour: 16))!
        let expected = calendar.date(from: DateComponents(year: 2026, month: 1, day: 16))!
        precondition(ChannelActivityLog.retentionStart(at: spring, calendar: calendar) == expected)
        let first = ChannelActivityLog.retentionStart()
        let expired = first.addingTimeInterval(-3600)
        let pin = PinnedStation.ID(frequency: 146_520_000, mode: .amateurFM)
        let other = PinnedStation.ID(frequency: 146_520_000, mode: .amateurAM)
        let recent = Calendar.current.startOfDay(for: Date.now).addingTimeInterval(-24 * 3600)
        let period = DateInterval(start: expired, end: .now)

        var db: OpaquePointer?
        precondition(sqlite3_open(url.path, &db) == SQLITE_OK)
        defer { sqlite3_close(db) }
        precondition(sqlite3_exec(db, """
            CREATE TABLE channel_activity (
                frequency_hz INTEGER NOT NULL, mode TEXT NOT NULL, hour_start INTEGER NOT NULL,
                monitored_seconds REAL NOT NULL, active_seconds REAL NOT NULL,
                PRIMARY KEY (frequency_hz, mode, hour_start)
            ) WITHOUT ROWID;
            INSERT INTO channel_activity VALUES
                (146520000, 'Amateur FM', \(Int64(expired.timeIntervalSince1970)), 12, 2),
                (146520000, 'Amateur FM', \(Int64(first.timeIntervalSince1970)), 13, 3);
            """, nil, nil, nil) == SQLITE_OK)
        let log = ChannelActivityLog(url: url, preferences: prefs)
        precondition(log.policy == .automatic)
        let old = try await log.read(pin, during: period)
        precondition(old.count == 1 && old[0].start == first && old[0].totals == .init(monitored: 13, active: 3))
        var archive: OpaquePointer?
        precondition(sqlite3_prepare_v2(db, "SELECT hour_start FROM channel_activity_legacy", -1, &archive, nil) == SQLITE_OK)
        precondition(sqlite3_step(archive) == SQLITE_ROW && sqlite3_column_int64(archive, 0) == Int64(expired.timeIntervalSince1970))
        precondition(sqlite3_step(archive) == SQLITE_DONE)
        sqlite3_finalize(archive)
        print("PASS  90 local days, daylight saving boundary and legacy migration backup")

        func note(_ source: ActivityHistorySource, _ id: String, _ name: String, _ date: Date,
                  active: Bool = true, station: PinnedStation.ID = pin) {
            log.note(station, period: DateInterval(start: date, duration: 1), active: active,
                     source: source, receiverID: id, receiverName: name)
        }
        note(.desk, "A", "First", expired)
        note(.desk, "A", "First", recent)
        note(.desk, "A", "First", recent, station: other)
        note(.desk, "B", "Second", recent, active: false)
        note(.discovery, "ignored", "", recent)
        precondition(log.needsFlush)
        await log.drain()
        precondition(!log.needsFlush && log.error == nil)
        note(.desk, "A", "Renamed", recent.addingTimeInterval(3600), active: false)
        prefs.set(ActivityHistoryPolicy.monitoringOnly.rawValue, forKey: ActivityHistoryPolicy.preferenceKey)
        note(.desk, "ignored", "", recent)
        note(.pins, "A", "Renamed", recent)
        note(.band, "A", "Renamed", recent)
        prefs.set(ActivityHistoryPolicy.off.rawValue, forKey: ActivityHistoryPolicy.preferenceKey)
        for source in ActivityHistorySource.allCases { note(source, "ignored", "", recent) }
        await log.drain()
        let reopened = ChannelActivityLog(url: url, preferences: prefs)
        let entries = try await reopened.entries()
        precondition(entries.count == 6 && !entries.contains { $0.channel.receiverID == "ignored" })
        let channel = ActivityHistoryChannel(frequency: pin.frequency, mode: pin.mode, source: .desk,
                                             receiverID: "A", receiverName: "First")
        let entry = entries.first { $0.channel == channel }!
        precondition(entry.channel.receiverName == "Renamed" && entry.lastChecked == recent.addingTimeInterval(3600)
            && entry.lastActive == recent)
        precondition(entries.first { $0.channel.receiverID == "B" }?.lastActive == nil)
        let desk = try await reopened.read(channel, during: period)
        precondition(desk.count == 2 && desk[0].totals == .init(monitored: 1, active: 1) &&
                     desk[1].totals == .init(monitored: 1, active: 0))
        let pins = try await reopened.read(pin, during: period)
        precondition(pins.count == 2 && pins.last?.totals == .init(monitored: 1, active: 1))
        print("PASS  Collection policies, source, mode and receiver isolation, quiet time and rename")

        // The installed pin-only build uses positional inserts and upserts.
        // Exercise both against the upgraded database from another connection.
        precondition(sqlite3_exec(db, """
            INSERT INTO channel_activity VALUES
                (146520000, 'Amateur FM', \(Int64(first.timeIntervalSince1970)), 2, 1),
                (146520000, 'Amateur FM', \(Int64(recent.timeIntervalSince1970)), 5, 2)
            ON CONFLICT (frequency_hz, mode, hour_start) DO UPDATE SET
                monitored_seconds = monitored_seconds + excluded.monitored_seconds,
                active_seconds = active_seconds + excluded.active_seconds;
            """, nil, nil, nil) == SQLITE_OK)
        let combined = try await reopened.entries()
        let legacy = combined.filter { $0.channel.source == .pins && $0.channel.receiverID.isEmpty }
        precondition(legacy.count == 1 && legacy[0].lastActive == recent && legacy[0].lastChecked == recent)
        let after = try await reopened.read(legacy[0].channel, during: period)
        precondition(after.count == 2 && after[0].totals == .init(monitored: 15, active: 4)
                     && after[1].totals == .init(monitored: 5, active: 2))
        let allPins = try await reopened.read(pin, during: period)
        precondition(allPins.count == 2 && allPins[1].totals == .init(monitored: 6, active: 3))
        print("PASS  Legacy five-column inserts and updates remain visible once after upgrade")

        // Keep a transaction in flight while another observation arrives.
        prefs.set(ActivityHistoryPolicy.automatic.rawValue, forKey: ActivityHistoryPolicy.preferenceKey)
        let changing = ActivityHistoryChannel(frequency: pin.frequency, mode: pin.mode, source: .desk,
                                              receiverID: "C", receiverName: "Third")
        precondition(sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK)
        note(.desk, "C", "Third", recent)
        let saving = Task { await log.flush() }
        try await Task.sleep(for: .milliseconds(50))
        note(.desk, "C", "Third", recent.addingTimeInterval(1), active: false)
        precondition(sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK)
        await log.drain()
        await saving.value
        let observed = try await log.read(changing, during: period)
        precondition(!log.needsFlush && log.error == nil)
        precondition(observed.count == 1 && observed[0].totals == .init(monitored: 2, active: 1))

        precondition(sqlite3_exec(db, """
            CREATE TRIGGER simulate_write_failure BEFORE INSERT ON receiver_activity
            BEGIN SELECT RAISE(ABORT, 'test write failure'); END;
            """, nil, nil, nil) == SQLITE_OK)
        note(.desk, "C", "Third", recent.addingTimeInterval(2))
        await log.drain()
        precondition(log.needsFlush && log.error != nil)
        precondition(sqlite3_exec(db, "DROP TRIGGER simulate_write_failure", nil, nil, nil) == SQLITE_OK)
        await log.drain()
        let recovered = try await log.read(changing, during: period)
        precondition(!log.needsFlush && log.error == nil)
        precondition(recovered.count == 1 && recovered[0].totals == .init(monitored: 3, active: 2))
        print("PASS  In-flight drain and failed-write recovery without double counting")

        // The same receiver and dial can use two antennas within one hour.
        // Neither should inherit the receiver's pre-profile observations.
        let device = "SDRplay · ABCDEF"
        let firstSetup = DiscoverySetup(site: "Café | 1:2", antenna: "Loop · North")
        let secondSetup = DiscoverySetup(site: firstSetup.site, antenna: "Vertical | 2:3")
        let firstID = ActivityHistoryChannel.profiledReceiverID("A", setup: firstSetup)
        let secondID = ActivityHistoryChannel.profiledReceiverID("A", setup: secondSetup)
        precondition(firstID == "A|11:Café | 1:2Loop · North")
        note(.desk, firstID, device + " · " + firstSetup.label, recent.addingTimeInterval(10))
        note(.desk, secondID, device + " · " + secondSetup.label, recent.addingTimeInterval(20), active: false)
        await log.drain()
        let profiles = ChannelActivityLog(url: url, preferences: prefs)
        let sameDevice = try await profiles.entries().filter {
            $0.channel.source == .desk && $0.channel.frequency == pin.frequency &&
            $0.channel.mode == pin.mode && $0.channel.deviceKey == "A"
        }
        precondition(sameDevice.count == 3)
        let plain = sameDevice.first { $0.channel.receiverID == "A" }!
        let loop = sameDevice.first { $0.channel.setup == firstSetup }!
        let vertical = sameDevice.first { $0.channel.setup == secondSetup }!
        precondition(plain.channel.setup == nil && plain.deviceLabel == nil && plain.channel.receiverName == "Renamed")
        precondition(loop.deviceLabel == device && vertical.deviceLabel == device)
        precondition(loop.lastActive == recent && vertical.lastActive == nil)
        let original = try await profiles.read(plain.channel, during: period)
        let loopHours = try await profiles.read(loop.channel, during: period)
        let verticalHours = try await profiles.read(vertical.channel, during: period)
        precondition(original.map(\.totals) == desk.map(\.totals))
        precondition(loopHours.map(\.totals) == [.init(monitored: 1, active: 1)])
        precondition(verticalHours.map(\.totals) == [.init(monitored: 1, active: 0)])
        print("PASS  Two antenna profiles and earlier unprofiled Desk history stay separate on one receiver")

        let dst = calendar.date(from: DateComponents(year: 2026, month: 3, day: 8, hour: 16))!
        let today = ActivityCalendarPeriod(preset: .today)
        precondition(today.interval(at: dst, retention: .quarter, calendar: calendar).duration == 23 * 3600)
        let fall = calendar.date(from: DateComponents(year: 2026, month: 11, day: 1, hour: 5))!
        precondition(today.interval(at: fall, retention: .quarter, calendar: calendar).duration == 25 * 3600)
        let custom = ActivityCalendarPeriod(preset: .custom, custom: dst...spring)
        precondition(custom.days(at: spring, retention: .quarter, calendar: calendar).count == 39)
        precondition(custom.days(at: spring, retention: .week, calendar: calendar).count == 7)
        var page = ActivityCalendarPeriod()
        page.showWeek(containing: expected, at: spring, retention: .quarter, calendar: calendar)
        precondition(page.days(at: spring, retention: .quarter, calendar: calendar).last == expected && page.page == 12)
        print("PASS  Local dates, both DST transitions, custom bounds and partial oldest week")

        prefs.set(ActivityHistoryRetention.halfYear.rawValue, forKey: ActivityHistoryRetention.preferenceKey)
        prefs.set(ActivityHistoryPolicy.monitoringOnly.rawValue, forKey: ActivityHistoryPolicy.preferenceKey)
        note(.background, firstID, device + " · " + firstSetup.label, expired)
        note(.background, firstID, device + " · " + firstSetup.label, recent)
        await log.drain()
        let monitor = try await log.entries().first { $0.channel.source == .background }!
        precondition(monitor.deviceLabel == device && monitor.channel.setup == firstSetup)
        let extended = try await log.read(monitor.channel, during: period)
        precondition(extended.count == 2)
        prefs.set(ActivityHistoryRetention.week.rawValue, forKey: ActivityHistoryRetention.preferenceKey)
        let shortened = try await log.read(monitor.channel, during: period)
        precondition(shortened.count == 1 && shortened[0].start == recent)
        print("PASS  Profiled background monitoring and configurable storage retention")
    }
}
