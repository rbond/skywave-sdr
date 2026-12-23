import Foundation

/// Discovery samples a band. A check is neither a transmission nor a second
/// listened to on a particular dial, so keep these counts out of the pin log.
struct DiscoveryCalendarBucket: Sendable {
    let start: Date
    var checked: Int
    var detected: Int
}

/// A compact projection of a notebook window. Preserve empty observations
/// and the actual capture limits so a later lookup can find quiet channels.
struct DiscoveryCalendarWindow: Codable, Sendable {
    struct Signal: Codable, Sendable {
        let detections: Int
        let suppressed: Int
        let lastActive: Date?
    }

    let id: UUID
    let start: Date
    let lastCheck: Date
    var band: DiscoveryBand
    let checks: Int
    let signals: [UInt32: Signal]

    init?(_ window: DiscoveryWindow) {
        guard window.calendarDisabled != true, window.samples > 0 else { return nil }
        id = window.id
        start = window.start
        lastCheck = window.lastSample ?? window.start
        band = window.band
        checks = window.samples
        var projected = window.signals.mapValues {
            // Older windows only know which minutes had visible detections.
            var last = $0.lastVisible
            if last == nil, let mask = $0.visibleMinutes, mask != 0 {
                let minute = 31 - mask.leadingZeroBitCount
                last = max(window.start, Date(timeIntervalSince1970: Double(window.slot * 1800 + minute * 60)))
            }
            return Signal(detections: $0.visible, suppressed: max(0, $0.count - $0.visible),
                          lastActive: $0.visible > 0 ? (last ?? $0.first) : nil)
        }
        // Include masked frequencies even with no detections. The calendar
        // otherwise gives a quiet check to every frequency inside the band.
        for (hz, count) in window.dcSuppressed ?? [:] {
            let prior = projected[hz]
            projected[hz] = Signal(detections: prior?.detections ?? 0,
                                   suppressed: (prior?.suppressed ?? 0) + count,
                                   lastActive: prior?.lastActive)
        }
        signals = projected
    }

    /// A timed Discovery session and a Background Monitoring plan may
    /// check the same frequency on one setup. Keep their counts distinct.
    struct Group: Hashable {
        let receiver: String
        let mode: ReceiverMode
        let source: ActivityHistorySource
    }

    var group: Group {
        Group(receiver: receiverID, mode: band.mode,
              source: band.backgroundMonitoring == true ? .backgroundBand : .discovery)
    }

    var receiverID: String {
        ActivityHistoryChannel.profiledReceiverID(band.source.key, setup: band.source.setup)
    }

    func checked(_ hz: UInt32) -> Int {
        guard band.lower <= hz, hz <= band.upper,
              band.exclusions?.contains(where: { $0.lower <= hz && hz <= $0.upper }) != true else { return 0 }
        return max(0, checks - (signals[hz]?.suppressed ?? 0))
    }

    static func merge(_ recent: [DiscoveryWindow], archived: [Self], since cutoff: Date) async -> [Self] {
        // A crash between archiving and deleting the original can leave a
        // window in both places. Its UUID identifies the same observations.
        var seen = Set<UUID>()
        var result = [Self]()
        for window in recent where window.start >= cutoff && seen.insert(window.id).inserted {
            if let record = Self(window) { result.append(record) }
        }
        for window in archived where window.start >= cutoff && seen.insert(window.id).inserted {
            result.append(window)
        }
        return result
    }

    static func includingLive(_ recent: [DiscoveryWindow], with saved: [Self], since cutoff: Date) async -> [Self] {
        guard !recent.isEmpty else { return saved }
        return saved + recent.compactMap { $0.start >= cutoff ? Self($0) : nil }
    }

    /// An exact search also admits covered frequencies never detected.
    /// In the normal list, find the last eligible check even when it fell in
    /// a later quiet visit to the same band.
    static func entries(_ windows: [Self], frequency: UInt32?) async throws -> [ActivityHistoryEntry] {
        var result = [ActivityHistoryEntry]()
        for (group, visits) in Dictionary(grouping: windows, by: \.group) {
            try Task.checkCancellation()
            let latest = visits.sorted { $0.lastCheck > $1.lastCheck }
            var active = [UInt32: Date]()
            for visit in visits {
                if let hz = frequency {
                    guard let date = visit.signals[hz]?.lastActive, visit.checked(hz) > 0 else { continue }
                    active[hz] = max(active[hz] ?? .distantPast, date)
                } else {
                    for (hz, signal) in visit.signals {
                        guard let date = signal.lastActive, visit.checked(hz) > 0 else { continue }
                        active[hz] = max(active[hz] ?? .distantPast, date)
                    }
                }
            }
            for hz in frequency.map({ [$0] }) ?? Array(active.keys) {
                guard let last = latest.first(where: { $0.checked(hz) > 0 }) else { continue }
                let source = last.band.source
                let channel = ActivityHistoryChannel(frequency: hz, mode: group.mode, source: group.source,
                    receiverID: group.receiver, receiverName: source.receiver + " · " + source.setup.label)
                result.append(ActivityHistoryEntry(channel: channel, lastChecked: max(last.lastCheck, active[hz] ?? .distantPast),
                                                   lastActive: active[hz], deviceLabel: source.receiver))
            }
        }
        return result
    }

    static func buckets(_ windows: [Self], channel: ActivityHistoryChannel, during period: DateInterval,
                        calendar: Calendar = .current) async throws -> [DiscoveryCalendarBucket] {
        guard channel.source.countsChecks else { return [] }
        var hours = [Date: DiscoveryCalendarBucket]()
        let group = Group(receiver: channel.receiverID, mode: channel.mode, source: channel.source)
        for window in windows where window.start >= period.start && window.start < period.end && window.group == group {
            try Task.checkCancellation()
            let checked = window.checked(channel.frequency)
            guard checked > 0, let hour = calendar.dateInterval(of: .hour, for: window.start)?.start else { continue }
            let detected = min(checked, window.signals[channel.frequency]?.detections ?? 0)
            var bucket = hours[hour] ?? DiscoveryCalendarBucket(start: hour, checked: 0, detected: 0)
            bucket.checked += checked
            bucket.detected += detected
            hours[hour] = bucket
        }
        return hours.values.sorted { $0.start < $1.start }
    }
}

/// Only windows that leave Discovery's own 35-day / 4,096-window history
/// need a second copy. All operations run on the notebook's serial I/O queue.
struct DiscoveryCalendarArchive: Sendable {
    let folder: URL

    init(root: URL) { folder = root.appendingPathComponent("CalendarHistory") }

    private func file(for day: Int) -> URL { folder.appendingPathComponent("\(day).plist") }

    private func read(_ day: Int) throws -> [String: DiscoveryCalendarWindow] {
        let url = file(for: day)
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        return try PropertyListDecoder().decode([String: DiscoveryCalendarWindow].self, from: Data(contentsOf: url))
    }

    private func write(_ windows: [String: DiscoveryCalendarWindow], day: Int) throws {
        let url = file(for: day)
        if windows.isEmpty { try FileManager.default.removeItem(at: url); return }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(windows).write(to: url, options: .atomic)
    }

    func archive(_ blocks: [DiscoveryWindow], since cutoff: Date) throws {
        let retained = blocks.filter { $0.start >= cutoff && $0.calendarDisabled != true }
        if !retained.isEmpty {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (day, group) in Dictionary(grouping: retained, by: \.day) {
                var data = try read(day)
                for block in group { data[block.id.uuidString] = DiscoveryCalendarWindow(block) }
                try write(data, day: day)
            }
        }
    }

    /// Remove whole expired days and trim the local-day boundary in UTC.
    func retainedDays(since cutoff: Date) throws -> [Int] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return [] }
        let first = Int(cutoff.timeIntervalSince1970 / 86400)
        var days = [Int]()
        for file in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
            guard let day = Int(file.deletingPathExtension().lastPathComponent), file.lastPathComponent == "\(day).plist" else { continue }
            if day < first {
                try fm.removeItem(at: file)
                continue
            }
            if day == first {
                let records = try read(day)
                let kept = records.filter { $0.value.start >= cutoff }
                if records.count != kept.count { try write(kept, day: day) }
                if kept.isEmpty { continue }
            }
            days.append(day)
        }
        return days
    }

    func load(since cutoff: Date) throws -> [DiscoveryCalendarWindow] {
        try retainedDays(since: cutoff).flatMap { try read($0).values }
    }
}
