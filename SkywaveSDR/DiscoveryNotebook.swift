import Foundation

struct DiscoverySetup: Codable, Hashable, Sendable {
    var site = "Unspecified location"
    var antenna = "Default antenna"
    var label: String { "\(site) · \(antenna)" }
    var locationKey: String { site.lowercased() }
}

struct DiscoveryExclusion: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    let lower: UInt32
    let upper: UInt32
    var label: String {
        let first = SignalReference.hz(Double(lower))
        return lower == upper ? first : first + " – " + SignalReference.hz(Double(upper))
    }
    init?(_ low: String, _ high: String) {
        guard let a = SignalDial.parseMHz(low, within: 1_000...2e9),
              let b = SignalDial.parseMHz(high.isEmpty ? low : high, within: 1_000...2e9), b >= a else { return nil }
        lower = a
        upper = b
    }
    func includes(_ signal: WaterfallSignal) -> Bool {
        // A single requested frequency may fall between two FFT bins.
        let pad = lower == upper ? signal.step / 2 : 0
        return signal.observedHz >= Double(lower) - pad && signal.observedHz <= Double(upper) + pad
    }
}

struct DiscoveryRules: Codable {
    var exclusions = [DiscoveryExclusion]()
    var suppressLearned = false
    var allowed = Set<UInt32>()
    var alertNew = false

    func blocks(_ signal: WaterfallSignal) -> Bool { exclusions.contains { $0.includes(signal) } }
}

struct DiscoveryPreferences: Codable {
    static func storageKey(for device: RadioDevice?) -> String {
        "DiscoveryProfiles." + (device?.discoveryKey ?? "default")
    }

    static func load(from preferences: UserDefaults, key: String) -> Self {
        preferences.data(forKey: key).flatMap { try? JSONDecoder().decode(Self.self, from: $0) } ?? Self()
    }

    var setup = DiscoverySetup()
    var saved = [DiscoverySetup()]
    var coordinates = [String: SpectrumLocation]()
    var patrolBands: [PatrolBand]?
    var patrolShortwave: Bool?
    var usesShortwavePatrol: Bool {
        if let patrolShortwave { return patrolShortwave }
        // Recognize previously saved presets without changing arbitrary custom plans.
        guard let patrolBands else { return true }
        return [PatrolBand.shortwave, PatrolBand.test].contains { preset in
            preset.map(\.range) == patrolBands.map(\.range)
        }
    }
    var arrivalStations: Set<String>?
    var onlySelectedArrivals: Bool?
    var rulesBySite = [String: DiscoveryRules]()
    var rules: DiscoveryRules {
        get { rulesBySite[setup.locationKey] ?? DiscoveryRules() }
        set { rulesBySite[setup.locationKey] = newValue }
    }
    var location: SpectrumLocation? { coordinates[setup.locationKey] }
}

struct DiscoverySource: Codable, Hashable, Sendable {
    let key: String
    let receiver: String
    var setup: DiscoverySetup
    var label: String { setup.label + " · " + receiver }
}

struct DiscoveryBand: Codable, Equatable, Sendable {
    var source: DiscoverySource
    let mode: ReceiverMode
    let lower: UInt32
    let upper: UInt32
    let settings: String
    let session: UUID?
    var exclusions: [DiscoveryExclusion]? = nil
    var backgroundMonitoring: Bool? = nil

    var span: ClosedRange<UInt32> { lower...upper }
}

struct FrequencySample: Codable, Sendable {
    var count = 0
    var sum = 0.0
    var squares = 0.0
    var peak = 0.0
    var narrow = true
    var visible = 0
    var visibleSum = 0.0
    var visiblePeak: Double?
    var station: String?
    var first: Date
    // One bit per UTC minute within this half-hour window. Filtered peaks never set a bit.
    var visibleMinutes: UInt32?
    var lastVisible: Date?
    var mean: Double { sum / Double(max(1, count)) }
    var deviation: Double { sqrt(max(0, squares / Double(max(1, count)) - mean * mean)) }

    mutating func add(_ margin: Double, narrow: Bool, visible: Bool) {
        count += 1
        sum += margin
        squares += margin * margin
        peak = max(peak, margin)
        self.narrow = self.narrow && narrow
        if visible {
            self.visible += 1
            visibleSum += margin
            visiblePeak = max(visiblePeak ?? margin, margin)
        }
    }
}

struct DiscoveryWindow: Codable, Sendable, Identifiable {
    var id = UUID()
    let start: Date
    var band: DiscoveryBand
    var samples = 0
    var signals = [UInt32: FrequencySample]()
    // A center spike masks only the affected frequencies for that check.
    // Keep these counts out of seen signals and learned noise fingerprints.
    var dcSuppressed: [UInt32: Int]?
    var patrolVisit: Date?
    // Missing on pre-calendar windows, which remain readable on upgrade.
    var calendarDisabled: Bool?
    var lastSample: Date?
    var slot: Int { Int(start.timeIntervalSince1970 / 1800) }
    var day: Int { slot / 48 }

    func checksOutsideDC(at hz: UInt32) -> Int {
        max(0, samples - (dcSuppressed?[hz] ?? 0))
    }

    mutating func observe(_ readings: [UInt32: DiscoveryReading], at date: Date,
                          dcSuppressed: Set<UInt32> = []) {
        samples += 1
        lastSample = date
        for hz in dcSuppressed where readings[hz] == nil && band.span.contains(hz) {
            if self.dcSuppressed == nil { self.dcSuppressed = [:] }
            self.dcSuppressed?[hz, default: 0] += 1
        }
        for (hz, reading) in readings where reading.margin.isFinite {
            signals[hz, default: FrequencySample(first: date)].add(reading.margin, narrow: reading.narrow,
                                                                    visible: reading.visible)
            let minute = Int(date.timeIntervalSince1970 / 60) - slot * 30
            if reading.visible, (0..<30).contains(minute) {
                signals[hz]?.lastVisible = date
                let mask = signals[hz]?.visibleMinutes ?? 0
                signals[hz]?.visibleMinutes = mask | (1 << minute)
            }
            if let station = reading.station, reading.visible { signals[hz]?.station = station }
        }
    }
}

struct DiscoveryReading {
    let margin: Double
    let narrow: Bool
    let visible: Bool
    var station: String? = nil
}

struct DiscoveryPrediction: Identifiable, Sendable {
    let frequency: UInt32
    let days: Int
    let next: Date
    var id: UInt32 { frequency }
}

struct NoiseFingerprint: Sendable {
    var levels = [Int: Double]()
    var mean: Double { levels.values.reduce(0, +) / Double(max(1, levels.count)) }
    func matches(_ signal: WaterfallSignal) -> Bool {
        signal.high - signal.low <= 1_000 && abs(Double(signal.margin) - mean) <= 6
    }
}

enum DiscoveryPatterns {
    // Count distinct UTC dates. Simultaneous receivers cannot manufacture a repeat.
    static func predictions(_ windows: [DiscoveryWindow], site: String, now: Date) -> [DiscoveryPrediction] {
        var days = [UInt32: [Int: Set<Int>]]()
        for window in windows where window.band.source.setup.locationKey == site {
            for (hz, signal) in window.signals where signal.visible >= 3 {
                days[hz, default: [:]][window.slot % 48, default: []].insert(window.day)
            }
        }
        let today = ShortwaveSchedule.utc.startOfDay(for: now)
        return days.compactMap { hz, slots -> DiscoveryPrediction? in
            slots.compactMap { slot, dates -> DiscoveryPrediction? in
                guard dates.count >= 2 else { return nil }
                let time = today.addingTimeInterval(Double(slot * 1800))
                return DiscoveryPrediction(frequency: hz, days: dates.count,
                    next: time < now ? time.addingTimeInterval(86400) : time)
            }.sorted { $0.days == $1.days ? $0.next < $1.next : $0.days > $1.days }.first
        }.sorted { $0.next == $1.next ? $0.frequency < $1.frequency : $0.next < $1.next }
    }

    // A steady carrier may be a legitimate transmission. Never infer identity
    // from stability alone. Require repeated evidence and explicit opt-in.
    static func interference(_ windows: [DiscoveryWindow], source: DiscoverySource) -> [UInt32: NoiseFingerprint] {
        var slots = [UInt32: NoiseFingerprint]()
        for window in windows where window.band.source == source && window.samples >= 120 {
            for (hz, s) in window.signals where s.narrow && s.count * 10 >= window.samples * 9 && s.deviation <= 1.5 {
                slots[hz, default: NoiseFingerprint()].levels[window.slot] = s.mean
            }
        }
        return slots.filter { $0.value.levels.count >= 2 }
    }
}

/// One bounded, atomic file per monitored half hour or change of setup.
/// A serial writer keeps older checkpoints from replacing newer ones.
private final class DiscoveryWindowStore: Sendable {
    let folder: URL
    let archive: DiscoveryCalendarArchive
    let queue = DispatchQueue(label: "skywave.discovery.history", qos: .utility)
    init(root: URL) {
        folder = root.appendingPathComponent("ReceptionHistory")
        archive = DiscoveryCalendarArchive(root: root)
    }
    func file(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".plist") }

    func read() async throws -> [DiscoveryWindow] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                continuation.resume(with: Result {
                    let fm = FileManager.default
                    guard fm.fileExists(atPath: folder.path) else { return [] }
                    let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                            options: .skipsHiddenFiles)
                    let decoder = PropertyListDecoder()
                    var result = [DiscoveryWindow]()
                    for file in files where file.pathExtension == "plist" {
                        guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent),
                              let data = try? Data(contentsOf: file),
                              let value = try? decoder.decode(DiscoveryWindow.self, from: data), value.id == id else { continue }
                        result.append(value)
                    }
                    return result.sorted { $0.start < $1.start }
                })
            }
        }
    }

    func write(_ block: DiscoveryWindow, failure: @escaping @MainActor @Sendable (String) -> Void) {
        queue.async { [self] in
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let encoder = PropertyListEncoder()
                encoder.outputFormat = .binary
                try encoder.encode(block).write(to: file(block.id), options: .atomic)
            } catch {
                let detail = error.localizedDescription
                Task { @MainActor in failure(detail) }
            }
        }
    }

    func calendarHistory(since cutoff: Date) async throws -> [DiscoveryCalendarWindow] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [archive] in
                continuation.resume(with: Result {
                    try HistoricalProfiles.writes.withLock { try archive.load(since: cutoff) }
                })
            }
        }
    }

    func discard(_ blocks: [DiscoveryWindow], since cutoff: Date, trim: Bool,
                 failure: @escaping @MainActor @Sendable (String) -> Void) {
        queue.async { [self] in
            HistoricalProfiles.writes.lock()
            defer { HistoricalProfiles.writes.unlock() }
            do {
                if trim { _ = try archive.retainedDays(since: cutoff) }
                try archive.archive(blocks, since: cutoff)
                for block in blocks { try? FileManager.default.removeItem(at: file(block.id)) }
            } catch {
                // Keep the originals for recovery if writing the summary failed.
                let detail = error.localizedDescription
                Task { @MainActor in failure(detail) }
            }
        }
    }
}

@MainActor final class DiscoveryNotebook {
    let reports: DiscoveryReports
    private let store: DiscoveryWindowStore
    private let preferences: UserDefaults
    private var calendarCutoff: Date?
    private var archived: Task<[DiscoveryCalendarWindow], Error>? { didSet { sealedCalendar = nil } }
    private var sealedCalendar: Task<[DiscoveryCalendarWindow], Error>?
    private var loading: Task<[DiscoveryWindow], Error>?
    private var editsWhileLoading = [(UUID, HistoricalProfileEdit)]()
    private(set) var ready = false
    private var completed = [DiscoveryWindow]() { didSet { sealedCalendar = nil } }
    private var current = [String: DiscoveryWindow]()
    private var seen = [String: Set<UInt32>]()
    private var recent = [String: [UInt32: Date]]()
    private var alerted = [String: Set<UInt32>]()
    private var candidates = [DiscoverySource: [UInt32: NoiseFingerprint]]()
    private(set) var issue = ""
    init(root: URL, preferences: UserDefaults = .standard) {
        self.preferences = preferences
        reports = DiscoveryReports(root: root)
        store = DiscoveryWindowStore(root: root)
    }

    func load() async {
        guard !ready else { return }
        if loading == nil { loading = Task { [store] in try await store.read() } }
        do {
            guard let values = try await loading?.value, !ready else { return }
            completed = values
            for (id, edit) in editsWhileLoading { updateWindows(for: id, edit: edit) }
            prune(at: .now)
            rebuildIndexes()
            issue = ""
            ready = true
        } catch { issue = error.localizedDescription }
        editsWhileLoading.removeAll()
        loading = nil
    }

    var windows: [DiscoveryWindow] { completed + Array(current.values) }

    func calendarSnapshot() async throws -> [DiscoveryCalendarWindow] {
        await load()
        try Task.checkCancellation()
        guard ready else { throw RadioError.message(issue) }
        let cutoff = ChannelActivityLog.retentionStart(retention: .current(preferences))
        if calendarCutoff != cutoff {
            archived = nil
            calendarCutoff = cutoff
        }
        // Reuse the archive until another window migrates or expires, and
        // only re-project completed windows when the notebook changes.
        let history = archived ?? Task { [store] in try await store.calendarHistory(since: cutoff) }
        if archived == nil { archived = history }
        let snapshot = sealedCalendar ?? Task { [completed] in
            try await DiscoveryCalendarWindow.merge(completed, archived: history.value, since: cutoff)
        }
        sealedCalendar = snapshot
        let live = Array(current.values)
        let saved: [DiscoveryCalendarWindow]
        do { saved = try await snapshot.value }
        catch { archived = nil; throw error }
        try Task.checkCancellation()
        return await DiscoveryCalendarWindow.includingLive(live, with: saved, since: cutoff)
    }

    func calendarEntries(frequency: UInt32? = nil) async throws -> [ActivityHistoryEntry] {
        try await DiscoveryCalendarWindow.entries(calendarSnapshot(), frequency: frequency)
    }

    func calendarRead(_ channel: ActivityHistoryChannel, during period: DateInterval) async throws -> [DiscoveryCalendarBucket] {
        try await DiscoveryCalendarWindow.buckets(calendarSnapshot(), channel: channel, during: period)
    }

    func updateHistoricalProfile(_ result: HistoricalProfileResult) {
        guard result.run.completion != nil else { return }
        archived = nil
        let id = result.run.id, edit = result.preview.edit
        if ready {
            updateWindows(for: id, edit: edit)
            candidates.removeAll()
            if edit.site != nil { rebuildIndexes() }
        } else if loading != nil {
            // The initial disk read may already have captured the old labels.
            editsWhileLoading.append((id, edit))
        }
        NotificationCenter.default.post(name: .huntSaved, object: nil)
    }

    private func updateWindows(for id: UUID, edit: HistoricalProfileEdit) {
        // Finished sessions have already sealed their last window. Do not
        // relabel unrelated windows from the same receiver or live profile.
        for i in completed.indices where completed[i].band.session == id {
            let setup = completed[i].band.source.setup
            completed[i].band.source.setup = edit.applying(to: setup)
        }
    }

    private func rebuildIndexes() {
        candidates.removeAll()
        seen.removeAll()
        for w in windows { seen[w.band.source.setup.locationKey, default: []].formUnion(w.signals.keys) }
        for site in recent.keys {
            let known = seen[site] ?? []
            recent[site] = recent[site]?.filter { known.contains($0.key) }
            alerted[site]?.formIntersection(known)
        }
    }

    private func prune(at date: Date) {
        let cutoff = date.addingTimeInterval(-35 * 86400)
        let expired = completed.prefix { $0.start < cutoff }.count
        let count = max(expired, completed.count - 4096)
        let historyStart = ChannelActivityLog.retentionStart(at: date, retention: .current(preferences))
        let trim = calendarCutoff != historyStart
        guard count > 0 || trim else { return }
        calendarCutoff = historyStart
        archived = nil
        store.discard(Array(completed.prefix(count)), since: historyStart, trim: trim) { [weak self] message in
            self?.issue = "Couldn’t archive Discovery checks. " + message
        }
        guard count > 0 else { return }
        completed.removeFirst(count)
        rebuildIndexes()
    }

    func learned(for source: DiscoverySource) -> [UInt32: NoiseFingerprint] {
        if let list = candidates[source] { return list }
        let list = DiscoveryPatterns.interference(completed, source: source)
        candidates[source] = list
        return list
    }

    func isNew(_ hz: UInt32, at site: String, now: Date) -> Bool {
        guard let date = recent[site]?[hz] else { return false }
        return now.timeIntervalSince(date) < 300
    }

    func claimAlert(_ hz: UInt32, site: String, now: Date) -> Bool {
        isNew(hz, at: site, now: now) && alerted[site, default: []].insert(hz).inserted
    }

    /// Keep one open half-hour window per slice across successive sweeps.
    /// A Desk hunt on the same SDR can neither flush nor relabel these windows.
    func finishMonitoring(_ id: UUID) {
        let keys = current.keys.filter { $0.hasPrefix(id.uuidString + "/") }
        for key in keys { finish(key) }
    }

    func sample(_ readings: [UInt32: DiscoveryReading], band: DiscoveryBand, at now: Date,
                patrolVisit: Date? = nil, monitoring: UUID? = nil, dcSuppressed: Set<UInt32> = []) {
        guard ready else { return }
        let key = monitoring.map { $0.uuidString + "/" + String(band.lower) } ?? band.source.key
        let site = band.source.setup.locationKey
        let disabled = ActivityHistoryPolicy.current(preferences) == .off
        if let block = current[key], block.band != band || block.patrolVisit != patrolVisit ||
            block.slot != Int(now.timeIntervalSince1970 / 1800) || (block.calendarDisabled == true) != disabled {
            finish(key)
        }
        if current[key] == nil {
            current[key] = DiscoveryWindow(start: now, band: band, patrolVisit: patrolVisit,
                                           calendarDisabled: disabled ? true : nil)
            prune(at: now)
            recent[site] = recent[site]?.filter { now.timeIntervalSince($0.value) < 300 }
            alerted[site] = alerted[site]?.intersection(Set(recent[site]?.keys.map { $0 } ?? []))
        }
        for (hz, reading) in readings where reading.visible {
            if seen[site, default: []].insert(hz).inserted {
                recent[site, default: [:]][hz] = now
            }
        }
        current[key]?.observe(readings, at: now, dcSuppressed: dcSuppressed)
        if let block = current[key], block.samples == 1 || block.samples.isMultiple(of: 60) { checkpoint(block) }
    }

    private func checkpoint(_ block: DiscoveryWindow) {
        store.write(block) { [weak self] message in self?.issue = message }
    }

    func finish(_ key: String) {
        guard let value = current.removeValue(forKey: key) else { return }
        checkpoint(value)
        completed.append(value)
        if completed.count > 1 && completed[completed.count - 2].start > value.start { completed.sort { $0.start < $1.start } }
        candidates[value.band.source] = nil
    }

    func waitForWrites() { store.queue.sync {} }
}
