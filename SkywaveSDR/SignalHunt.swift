import SwiftUI

extension WaterfallSignal {
    // Shortwave uses the unpooled 8192-point FFT. Its bin zero is at the
    // capture origin. A half-bin shift would move a centered station 125 Hz.
    var carrier: Double { origin + Double(peak) * step }
    var shortwave: Bool { source.mode == .shortwaveAM }
    var observedHz: Double { shortwave ? carrier : frequency }
    func centered(_ measurements: SignalMeasurements) -> SignalMeasurements {
        var m = measurements
        let offset = frequency - observedHz
        m.lower += offset
        m.upper += offset
        m.lowEdge = m.lowEdge.map { $0 + offset }
        m.highEdge = m.highEdge.map { $0 + offset }
        if shortwave { m.peakOffset = 0 }
        return m
    }
    var tolerance: Double {
        switch source.mode {
        case .broadcastFM, .hdRadio: return max(50_000, step)
        case .marineFM, .railroadFM, .amateurFM: return max(4500, step)
        default: return max(1_000, step)
        }
    }
    var onDial: Bool {
        let delta = observedHz - Double(source.tunedFrequency)
        if let side = source.mode.sideband {
            return side.passband(width: 2700).contains(Int(delta.rounded()))
        }
        return abs(delta) <= tolerance || (low...high).contains(Double(source.tunedFrequency))
    }
}

struct HuntHint {
    var stations = [ShortwaveBroadcast]()
    var scheduleID: UUID?
    var pathDetails = [String]()
    var channel: UInt32?
    var range: SpectrumRange?
    var wideFM = false
    var context: String?
    var reference: String?
    var similarity: Int?
    var watched = false
    var persistent = false
    var newHere = false
    var possibleNoise = false
    var title: String? {
        if let station = stations.first { return "HFCC · " + station.broadcaster }
        if let context { return context }
        if let reference { return "Possible " + reference }
        return persistent ? "Persistent peak" : nil
    }
}

/// Index the local reference channels once. Never run full-library fingerprint
/// comparisons on the receiver display timer.
struct HuntIndex {
    private var channels = [Int: [SignalReference]]()
    private(set) var broadcasts = [ShortwaveBroadcast]()
    private(set) var scheduleID = UUID()
    private var schedule = [Int: [ShortwaveBroadcast]]()
    var season: String?
    var references = 0
    var images = [String: SignalWaterfallPrint]()

    init(catalog: SignalCatalog? = nil, schedule: ShortwaveSchedule? = nil) {
        for entry in catalog?.signals ?? [] where !entry.unidentified && !entry.knownRange &&
            !entry.categories.contains("Inactive") {
            for hz in entry.listedFrequencies where hz <= 2e9 {
                channels[Int(hz / 1000), default: []].append(entry)
            }
        }
        references = catalog?.signals.count ?? 0
        install(schedule)
    }

    // A legacy report has no exact per-frequency timestamps. Only show
    // candidates whose active window actually overlaps this session.
    func alternatives(for frequency: UInt32, during run: OvernightSession, listener: SpectrumLocation?) -> [String] {
        let calendar = ShortwaveSchedule.utc
        let day = calendar.startOfDay(for: run.start)
        let candidates = schedule[Int(frequency / 1000)] ?? []
        var matches = [(label: String, score: Double)]()
        for station in candidates where station.frequency == frequency {
            for offset in -1...1 {
                let start = day.addingTimeInterval(Double(offset * 86400 + station.startMinute * 60))
                let moment = max(start, run.start)
                guard moment < run.through && station.isOnAir(at: moment) else { continue }
                let rank = station.pathRank(listener, at: moment)
                let label = [station.broadcaster, rank.detail, station.timeLabel].filter { !$0.isEmpty }.joined(separator: " · ")
                matches.append((label, rank.score))
                break
            }
        }
        return matches.sorted { $0.score > $1.score }.map(\.label)
    }

    mutating func install(_ guide: ShortwaveSchedule?) {
        season = guide?.season
        scheduleID = UUID()
        broadcasts = guide?.broadcasts ?? []
        schedule = Dictionary(grouping: broadcasts) { Int($0.frequency / 1000) }
    }

    func hint(_ signal: WaterfallSignal, hunting: Bool, at now: Date, print: SignalWaterfallPrint? = nil, listener: SpectrumLocation? = nil) -> HuntHint {
        let hz = signal.observedHz
        let khz = Int(hz / 1000)
        var hint = HuntHint()
        if hunting && signal.shortwave {
            hint.persistent = signal.duration >= 2 && signal.margin < 14
            let candidates = ((khz - 1)...(khz + 1)).flatMap { schedule[$0] ?? [] }
                .filter { abs(Double($0.frequency) - hz) <= 1_000 && $0.isOnAir(at: now) }
            let ranked = candidates.map { ($0, $0.pathRank(listener, at: now)) }.sorted { a, b in
                let x = abs(Double(a.0.frequency) - hz), y = abs(Double(b.0.frequency) - hz)
                if x != y { return x < y }
                if a.1.score != b.1.score { return a.1.score > b.1.score }
                return a.0.id < b.0.id
            }
            hint.scheduleID = scheduleID
            hint.stations = ranked.map { $0.0 }
            hint.pathDetails = ranked.map { $0.1.detail }
        }
        let mode = SignalObservation(snapshot: signal.source, rows: [], frequency: hz, frozen: true, device: 0, generation: nil).mode
        let span = mode == "USB" || mode == "LSB" ? 3 : 1
        let width = signal.bins.count > 2 ? signal.high - signal.low : nil
        var best = 0
        for key in (khz - span)...(khz + span) {
            for ref in channels[key] ?? [] {
                let (score, _) = ref.rank(at: hz, mode: mode, width: width, period: nil, spacing: nil)
                guard score >= 36 else { continue }
                let similarity = ref.picture.flatMap { images[$0] }.flatMap { print?.similarity($0) } ?? 0
                let adjusted = score + (similarity >= 0.84 ? Int(similarity * 20) : 0)
                if adjusted > best {
                    best = adjusted
                    hint.reference = ref.name
                    hint.similarity = similarity >= 0.84 ? Int((similarity * 100).rounded()) : nil
                }
            }
        }
        return hint
    }
}

struct HuntWatch: Codable, Identifiable {
    let id: UUID
    let frequency: UInt32
    let name: String
    init(frequency: UInt32, name: String) {
        id = UUID()
        self.frequency = frequency
        self.name = name
    }
}

struct HuntActivity: Codable, Identifiable {
    let frequency: UInt32
    var id: UInt32 { frequency }
    var hours = [Int: Int]()
    var last: Date
    var peaks = [Int: Float]()
    var peak: Float { peaks.values.max() ?? 0 }
    var title: String
    var total: Int { hours.values.reduce(0, +) }
}

struct HuntEvent: Codable, Identifiable {
    let id: UUID
    let date: Date
    let message: String
    var discovery: UUID?
}

struct HuntReport: Codable {
    var activity = [UInt32: HuntActivity]()
    var events = [HuntEvent]()
    static func hour(_ time: Date) -> Int { Int(time.timeIntervalSince1970 / 3600) }

    mutating func prune(_ now: Date) {
        let first = Self.hour(now) - 23
        events = Array(events.filter { Self.hour($0.date) >= first }.prefix(250))
        activity = activity.filter { Self.hour($0.value.last) >= first }
        for (key, item) in activity {
            if item.hours.keys.contains(where: { $0 < first }) {
                activity[key]?.hours = item.hours.filter { $0.key >= first }
                activity[key]?.peaks = item.peaks.filter { $0.key >= first }
            }
        }
        if activity.count > 512 {
            let recent = activity.values.sorted { $0.last > $1.last }.prefix(512)
            activity = Dictionary(uniqueKeysWithValues: recent.map { ($0.frequency, $0) })
        }
    }

    func summary(at time: Date) -> String {
        var current = self
        current.prune(time)
        let sorted = current.activity.values.sorted { $0.total > $1.total }
        var lines = ["Skywave SDR · Last 24 UTC hours · " + SignalDiscovery.utc(time),
                     "Observed frequencies · \(sorted.count)     Alerts and saves · \(current.events.count)",
                     "Detection samples are approximate. Names and schedule matches are unconfirmed.",
                     "", "Frequency\tSamples\tPeak above noise\tBusiest hour (UTC)\tLast seen\tSuggestion"]
        for row in sorted {
            let hour = (row.hours.max { $0.value < $1.value }?.key ?? 0) % 24
            lines.append([SignalReference.hz(Double(row.frequency)), String(row.total), String(format: "%.0f dB", row.peak),
                String(format: "%02d", hour), SignalDiscovery.utc(row.last), row.title].joined(separator: "\t"))
        }
        lines += ["", "Alerts and saves"]
        lines += current.events.map { SignalDiscovery.utc($0.date) + " · " + $0.message }
        return lines.joined(separator: "\n")
    }

    mutating func note(_ signal: WaterfallSignal, hint: HuntHint, at time: Date) {
        let hz = hint.group(for: signal)
        var item = activity[hz] ?? HuntActivity(frequency: hz, last: time, title: "")
        item.last = time
        let hour = Self.hour(time)
        item.peaks[hour] = max(item.peaks[hour] ?? signal.margin, signal.margin)
        item.title = hint.title ?? signal.kind
        item.hours[hour, default: 0] += 1
        activity[hz] = item
    }
}

actor HuntReportStore {
    let url: URL
    init(url: URL = URL.applicationSupportDirectory.appending(path: "Skywave SDR/Signal ID/Activity.json")) { self.url = url }
    func load() throws -> HuntReport {
        guard FileManager.default.fileExists(atPath: url.path) else { return HuntReport() }
        return try JSONDecoder().decode(HuntReport.self, from: Data(contentsOf: url))
    }
    func save(_ report: HuntReport) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(report).write(to: url, options: .atomic)
    }
}

@MainActor final class SignalHunt: ObservableObject {
    var device: RadioDevice?
    let stream = DiscoveryStream()
    private let watchKey: String
    let notebook: DiscoveryNotebook
    private let optionsKey: String
    private(set) var setupRevision = 0
    @Published var options: DiscoveryPreferences {
        didSet {
            if options.setup != oldValue.setup { setupRevision &+= 1 }
            preferences.set(try? JSONEncoder().encode(options), forKey: optionsKey)
        }
    }
    var discoverySource: DiscoverySource {
        DiscoverySource(key: device?.discoveryKey ?? "default", receiver: device?.discoveryLabel ?? "SDR", setup: options.setup)
    }
    var setupLocked: Bool { overnight.running || recording != nil }
    func use(_ setup: DiscoverySetup) {
        guard !setupLocked else { return }
        pause()
        stream.reset()
        options.setup = setup
        lastSeen.removeAll()
        lastSaved.removeAll()
        lastSample = .distantPast
        directory = SpectrumDirectory(location: options.location)
        Task { await loadDirectory(options.location) }
    }

    func applyRules(_ rules: DiscoveryRules) {
        options.rules = rules
        let learned = notebook.learned(for: discoverySource)
        let hidden = liveHistory.rows.filter {
            rules.blocks($0.signal) || suppress($0.hint, signal: $0.signal, learned: learned, rules: rules)
        }
        let ids = Set(hidden.map { $0.signal.id })
        if !ids.isEmpty {
            liveHistory.exclude(ids)
            signals.removeAll { ids.contains($0.id) }
            hints = hints.filter { !ids.contains($0.key) }
        }
    }

    private func suppress(_ hint: HuntHint, signal: WaterfallSignal, learned: [UInt32: NoiseFingerprint], rules: DiscoveryRules) -> Bool {
        let hz = hint.group(for: signal)
        return rules.suppressLearned && learned[hz]?.matches(signal) == true && !rules.allowed.contains(hz)
            && watch(for: signal) == nil && hint.stations.isEmpty && hint.reference == nil && hint.context == nil
    }

    private let persistenceKey: String
    private(set) var liveHistory = LiveSignalHistory()
    @Published var persistence: SignalPersistence {
        didSet {
            liveHistory.trim(to: persistence)
            preferences.set(persistence.rawValue, forKey: persistenceKey)
        }
    }
    let training = TrainingCollector()
    let overnight: OvernightMonitor
    @Published var enabled = false {
        didSet {
            if enabled && !oldValue && device != nil && !ready {
                Task { await prepare() }
            }
            if !enabled {
                training.enabled = false
                hunting = false
                if profile == .shortwave { profile = .automatic }
                if overnight.running { endOvernight(reason: "Detection turned off") }
                stream.reset()
                pause()
            }
        }
    }
    @Published var hunting = false {
        didSet { if hunting { enabled = true } }
    }
    @Published var profile = SpectrumProfile.automatic
    @Published var range: SpectrumRange?
    @Published var sensitivity = WaterfallDetector.Sensitivity.normal
    @Published var minimumSeconds = 1.0
    @Published var suppressNoise = true
    @Published var groupRelated = true
    @Published var sampleInteresting = false
    @Published private(set) var directory = SpectrumDirectory()
    private var directoryRequest = UUID()
    var journalStore: SignalJournalStore { journal }

    func loadDirectory(_ location: SpectrumLocation?) async {
        let id = UUID()
        directoryRequest = id
        let result = await SpectrumDirectory.load(near: location)
        if id == directoryRequest { directory = result }
    }

    func shortwaveEnabled(_ mode: ReceiverMode) -> Bool {
        mode == .shortwaveAM && profile.resolved(mode, hunting: hunting) == .shortwave
    }

    @Published var autoRecord = false
    @Published var journalUnknown = false
    @Published var scheduleAlerts = true
    @Published var sound = false
    @Published var watches: [HuntWatch] {
        didSet { preferences.set(try? JSONEncoder().encode(watches), forKey: watchKey) }
    }
    @Published private(set) var signals = [WaterfallSignal]()
    @Published private(set) var hints = [UUID: HuntHint]()
    @Published private(set) var report = HuntReport()
    @Published private(set) var banner: HuntEvent?
    @Published private(set) var recording: String?
    @Published var issue = ""
    @Published var updating = false
    @Published private(set) var index = HuntIndex()
    private(set) var strengths = [UUID: [Float]]()
    private(set) var detector = WaterfallDetector()
    private let preferences: UserDefaults
    private let store: HuntReportStore
    private let journal: SignalJournalStore
    private var ready = false
    private var loading = false
    private var lastTick = Date.distantPast
    private var lastSample = Date.distantPast
    private var lastPrint = Date.distantPast
    private var prints = [UUID: SignalWaterfallPrint]()
    private var printTask: Task<Void, Never>?
    private var lastWrite = Date.distantPast
    private var lastSeen = [String: Date]()
    private var lastSaved = [UInt32: Date]()
    private var autoClips = 0, autoTraces = 0
    private var recentTracks = Set<UUID>()
    private var lastChime = Date.distantPast
    private var recordingID: UUID?
    private var capture: TransmissionCapture?
    private var pending: (SignalDiscovery, SignalDiscoveryMedia)?
    private weak var radio: ReceiverRadio?
    private var generation = 0
    private var started = Date.distantPast

    init(preferences: UserDefaults = .standard, store: HuntReportStore = HuntReportStore(), journal: SignalJournalStore = .shared,
         device: RadioDevice? = nil, legacy: Bool = false, notebook: DiscoveryNotebook? = nil) {
        self.device = device
        self.notebook = notebook ?? DiscoveryNotebook(root: store.url.deletingLastPathComponent(), preferences: preferences)
        let optionKey = DiscoveryPreferences.storageKey(for: device)
        optionsKey = optionKey
        let saved = DiscoveryPreferences.load(from: preferences, key: optionKey)
        options = saved
        directory = SpectrumDirectory(location: saved.location)
        watchKey = legacy ? "SignalHuntWatches" : device.map { "SignalHuntWatches." + $0.discoveryKey } ?? "SignalHuntWatches"
        let key = "SignalHuntPersistence." + (device?.discoveryKey ?? "default")
        persistenceKey = key
        persistence = (preferences.object(forKey: key) as? Int).flatMap(SignalPersistence.init(rawValue:)) ?? .thirty
        overnight = OvernightMonitor(folder: store.url.deletingLastPathComponent().appendingPathComponent("Overnight"))
        self.preferences = preferences
        self.store = store
        self.journal = journal
        let savedWatchKey = watchKey
        watches = preferences.data(forKey: savedWatchKey).flatMap { try? JSONDecoder().decode([HuntWatch].self, from: $0) } ?? []
    }

    func prepare(using local: HuntIndex? = nil) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        if !ready {
            if let fix = options.location { Task { await loadDirectory(fix) } }
            do { report = try await store.load(); ready = true }
            catch { issue = "Couldn’t load activity. " + error.localizedDescription }
        }
        report.prune(.now)
        await notebook.load()
        if let local { index = local; return }
        let catalog = await SignalLibrary.shared.load()
        let guide = await ShortwaveSchedule.cached()
        index = HuntIndex(catalog: catalog, schedule: guide)
        let names = Set(catalog?.signals.compactMap(\.picture) ?? [])
        let files = await SignalLibrary.shared.inventory(names).files
        if let cached = try? await SignalPrintIndex.build(files: files, pictures: names,
            cache: SignalPrintIndex.cacheFolder, cachedOnly: true, progress: { _ in }) {
            index.images = cached.images
        }
    }

    func refreshGuide() async {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        do {
            let guide = try await ShortwaveSchedule.refresh()
            index.install(guide)
            issue = ""
        } catch { issue = error.localizedDescription }
    }

    func watch(for signal: WaterfallSignal) -> HuntWatch? {
        watches.filter { abs(Double($0.frequency) - signal.observedHz) <= signal.tolerance }
            .min { abs(Double($0.frequency) - signal.observedHz) < abs(Double($1.frequency) - signal.observedHz) }
    }

    func watch(_ hz: UInt32, name: String) {
        guard !watches.contains(where: { $0.frequency == hz }) else { return }
        watches.append(HuntWatch(frequency: hz, name: name.isEmpty ? SignalReference.hz(Double(hz)) : name))
        enabled = true
    }

    private func flush(_ now: Date) {
        guard ready else { return }
        lastWrite = now
        report.prune(now)
        let snapshot = report
        Task {
            do { try await store.save(snapshot) }
            catch { issue = "Couldn’t save activity. " + error.localizedDescription }
        }
    }

    private func notify(_ text: String, now: Date, discovery: UUID? = nil) {
        let event = HuntEvent(id: UUID(), date: now, message: text, discovery: discovery)
        banner = event
        report.events.insert(event, at: 0)
        if sound && now.timeIntervalSince(lastChime) >= 5 {
            NSSound.beep()
            lastChime = now
        }
        flush(now)
    }

    func endOvernight(reason: String, at now: Date = .now) {
        guard overnight.running else { return }
        finishRecording()
        training.enabled = false
        overnight.end(at: now, reason: reason)
        autoRecord = false
        sampleInteresting = false
        journalUnknown = false
        if enabled { enabled = false }
        pause()
    }

    func pause() {
        training.stopTap()
        notebook.finish(discoverySource.key)
        finishRecording()
        liveHistory = LiveSignalHistory()
        if detector.floor != nil || !signals.isEmpty {
            signals = []
            hints = [:]
            strengths.removeAll()
            detector = WaterfallDetector()
            flush(.now)
        }
        printTask?.cancel()
        printTask = nil
        prints = [:]
        banner = nil
        lastTick = .distantPast
    }

    func update(_ current: WaterfallDetector, session: RadioSession, now: Date = .now) {
        if overnight.running {
            if let deadline = overnight.report?.deadline, now >= deadline {
                // The independent clock collects the last interval and closes the report.
                return
            }
            if !overnight.matches(snapshot(session), device: device?.id ?? session.selectedDevice) {
                if detector.floor != nil || capture != nil { pause() }
                return
            }
        }
        guard enabled, current.floor != nil else { if detector.floor != nil || capture != nil { pause() }; return }
        if capture != nil, radio == nil || radio !== (source(in: session) as? ReceiverRadio) || radio?.songAudioState()?.generation != generation ||
            now.timeIntervalSince(started) >= 10 { finishRecording() }
        guard now.timeIntervalSince(lastTick) >= 0.5 else { return }
        lastTick = now
        if let banner, now.timeIntervalSince(banner.date) >= 8 { self.banner = nil }
        let previous = detector
        detector = current
        let rules = options.rules
        let eligible = current.active.filter { current.row == $0.endRow && $0.duration >= minimumSeconds && !rules.blocks($0) }
        let detected = groupRelated ? Self.grouped(eligible, watches: watches, profile: profile) : eligible
        let source = discoverySource
        let site = source.setup.locationKey
        let learned = notebook.learned(for: source)
        var active = [WaterfallSignal]()
        var readings = [UInt32: DiscoveryReading]()
        var hidden = Set<UUID>()
        let snapshot = self.snapshot(session)
        let ids = Set(current.active.map(\.id))
        if !index.images.isEmpty, printTask == nil, now.timeIntervalSince(lastPrint) >= 5 {
            lastPrint = now
            let targets = detected.filter { $0.duration >= 1 }
            let task = Task.detached(priority: .utility) {
                var results = [UUID: SignalWaterfallPrint]()
                for signal in targets {
                    results[signal.id] = SignalWaterfallPrint(rows: current.measurement(for: signal).rows)
                }
                return results
            }
            printTask = Task { [weak self] in
                let results = await task.value
                guard !Task.isCancelled else { return }
                self?.prints = results
                self?.printTask = nil
            }
        }
        let sample = now.timeIntervalSince(lastSample) >= 1
        if sample {
            lastSample = now
            strengths = strengths.filter { ids.contains($0.key) }
            lastSaved = lastSaved.filter { now.timeIntervalSince($0.value) < 1800 }
            lastSeen = lastSeen.filter { now.timeIntervalSince($0.value) < 3600 }
        }
        var next = [UUID: HuntHint]()
        var seen = Set<String>()
        for signal in detected {
            let profile = self.profile.resolved(signal.source.mode, hunting: hunting)
            var hint = index.hint(signal, hunting: shortwaveEnabled(signal.source.mode), at: now,
                                  print: prints[signal.id], listener: directory.location)
            hint.range = range
            hint.wideFM = profile == .broadcast
            if let (channel, label) = directory.match(profile, hz: signal.observedHz) {
                hint.channel = channel
                hint.context = label
            }
            if profile == .broadcast {
                let freq = signal.observedHz
                func near(_ f: UInt32) -> Bool { abs(Double(f) - freq) <= 70_000 }
                if snapshot.mode == .broadcastFM, near(snapshot.tunedFrequency),
                   snapshot.rds.receiving, !snapshot.rds.station.isEmpty {
                    hint.channel = snapshot.tunedFrequency
                    hint.context = "RDS · " + snapshot.rds.station
                } else if let fm = session.results.first(where: { near($0.id) && !$0.rds.station.isEmpty }) {
                    hint.channel = fm.id
                    hint.context = "FM scan · " + fm.rds.station
                } else if let pin = session.pinnedStations.first(where: { $0.mode == .broadcastFM && near($0.frequency) }) {
                    hint.channel = pin.frequency
                    hint.context = "Pinned · " + pin.name
                }
            }
            if let range {
                if let ch = hint.channel, !range.hz.contains(Double(ch)) { hint.channel = nil; hint.context = nil }
                let kept = hint.stations.indices.filter { range.hz.contains(Double(hint.stations[$0].frequency)) }
                hint.pathDetails = kept.map { hint.pathDetails[$0] }
                hint.stations = kept.map { hint.stations[$0] }
            }
            let watch = watch(for: signal)
            hint.watched = watch != nil
            let channel = hint.group(for: signal)
            hint.possibleNoise = learned[channel]?.matches(signal) == true && !rules.allowed.contains(channel)
            let excluded = suppress(hint, signal: signal, learned: learned, rules: rules)
            if sample {
                let reading = DiscoveryReading(margin: Double(signal.margin),
                    narrow: signal.high - signal.low <= 1000, visible: !excluded, station: hint.stations.first?.broadcaster)
                if readings[channel].map({ ($0.visible == reading.visible && $0.margin < reading.margin) || (!$0.visible && reading.visible) }) ?? true {
                    readings[channel] = reading
                }
            }
            if excluded { hidden.insert(signal.id); continue }
            active.append(signal)
            hint.newHere = notebook.isNew(channel, at: site, now: now)
            next[signal.id] = hint
            if sample {
                var values = strengths[signal.id] ?? []
                values.append(signal.margin)
                strengths[signal.id] = Array(values.suffix(60))
            }
            guard signal.duration >= 1 else { continue }
            var labels = [String]()
            func arrived(_ key: String) -> Bool {
                guard seen.insert(key).inserted else { return false }
                defer { lastSeen[key] = now }
                return now.timeIntervalSince(lastSeen[key] ?? .distantPast) >= 60
            }
            if let watch, arrived(watch.id.uuidString) { labels.append("Watch · " + watch.name) }
            if scheduleAlerts, let station = hint.stations.first(where: options.acceptsArrival),
               arrived("HFCC-\(station.frequency)") {
                let alternative = hint.stations.count > 1 ? " + \(hint.stations.count - 1) alternatives" : ""
                labels.append("Carrier · Possible " + station.broadcaster + alternative)
            }
            if !labels.isEmpty {
                notify(labels.joined(separator: " · ") + " · " + SignalReference.hz(signal.observedHz.rounded()), now: now)
            }
        }
        if !hidden.isEmpty { liveHistory.exclude(hidden) }
        if sample, let state = current.observationSource,
           let band = observationBand(state, gain: snapshot.receiverGain, source: source) {
            notebook.sample(readings, band: band, at: now, patrolVisit: overnight.patrol?.visitStart)
            var discoveries = [String]()
            for signal in active {
                guard let hint = next[signal.id] else { continue }
                let channel = hint.group(for: signal)
                next[signal.id]?.newHere = notebook.isNew(channel, at: site, now: now)
                if signal.duration >= 3, rules.alertNew, !hint.watched, !(scheduleAlerts && hint.stations.contains(where: options.acceptsArrival)),
                   notebook.claimAlert(channel, site: site, now: now) {
                    discoveries.append(SignalReference.hz(Double(channel)))
                }
            }
            if !discoveries.isEmpty {
                notify("New at " + source.setup.site + " · " + discoveries.joined(separator: ", "), now: now)
            }
        }
        if sample && !active.isEmpty {
            var batch = report
            var noted = Set<UInt32>()
            for signal in active.sorted(by: { $0.margin > $1.margin }) {
                if let hint = next[signal.id], noted.insert(hint.group(for: signal)).inserted {
                    batch.note(signal, hint: hint, at: now)
                }
            }
            report = batch
        }
        hints = next
        signals = active.sorted { $0.observedHz < $1.observedHz }
        liveHistory.update(signals, hints: next, strengths: strengths, previous: previous, current: current, persistence: persistence, now: now)
        guard ready else { return }
        if sample && training.enabled { training.collect(hunt: self, session: session, now: now) }
        if now.timeIntervalSince(lastWrite) >= 30 && (!report.activity.isEmpty || !report.events.isEmpty) { flush(now) }
        recentTracks.formIntersection(ids)
        if (autoRecord || sampleInteresting) && capture == nil && (overnight.running ? overnight.clipAllowed : autoClips < 30),
           let signal = active.first(where: { $0.onDial && ((autoRecord && next[$0.id]?.watched == true && $0.duration >= 1) ||
                (sampleInteresting && $0.duration >= 5 && $0.margin >= 12)) &&
                !recentTracks.contains($0.id) && !recentlySaved($0, now) }) {
            if overnight.allowCapture(clip: true, at: now), record(signal, session: session, now: now) {
                if overnight.running { overnight.reserve(clip: true) } else { autoClips += 1 }
                recentTracks.insert(signal.id)
                lastSaved[key(signal)] = now
            }
        }
        if journalUnknown && (overnight.running ? overnight.traceAllowed : autoTraces < 100),
           let signal = active.first(where: { $0.duration >= 5 && next[$0.id]?.reference == nil &&
               next[$0.id]?.stations.isEmpty == true && next[$0.id]?.context == nil && !recentTracks.contains($0.id) && !recentlySaved($0, now) }),
           overnight.allowCapture(clip: false, at: now) {
            let pair = discovery(signal, session: session, description: "Unidentified trace")
            if overnight.running { overnight.reserve(clip: false) } else { autoTraces += 1 }
            recentTracks.insert(signal.id)
            lastSaved[key(signal)] = now
            save(pair.0, media: pair.1)
        }
    }

    private func key(_ signal: WaterfallSignal) -> UInt32 {
        (hints[signal.id] ?? HuntHint()).group(for: signal)
    }
    private func recentlySaved(_ signal: WaterfallSignal, _ now: Date) -> Bool {
        now.timeIntervalSince(lastSaved[key(signal)] ?? .distantPast) < 1800
    }

    private func observationBand(_ state: RadioSnapshot, gain: ReceiverGainSettings?, source: DiscoverySource) -> DiscoveryBand? {
        guard let view = WaterfallViewport(frequency: state.tunedFrequency, offset: state.tunerOffset, rate: state.inputRate,
            mode: state.mode, bins: 8192, zoom: 1, customRange: range) else { return nil }
        let gainLabel: String
        if let gain, device?.family == .sdrplay {
            let lna = gain.rspLNA.map(String.init) ?? "auto"
            gainLabel = "LNA " + lna + (gain.rspAutomaticIF ? " · IF auto" : " · IF −\(gain.rspIFReduction) dB")
        } else {
            gainLabel = gain?.rtlManualGain.map { String(format: "Gain %.1f dB", Double($0) / 10) } ?? "Auto or unknown gain"
        }
        let settings = [profile.resolved(state.mode, hunting: hunting).rawValue, sensitivity.rawValue,
                        "\(minimumSeconds) s", gainLabel, suppressNoise ? "Noise filter" : "Unfiltered",
                        groupRelated ? "Grouped" : "Separate",
                        options.rules.suppressLearned ? "Learned filter" : "No learned filter",
                        "\(options.rules.exclusions.count) exclusions"].joined(separator: " · ")
        return DiscoveryBand(source: source, mode: state.mode, lower: UInt32(view.available.lowerBound),
            upper: UInt32(view.available.upperBound), settings: settings, session: overnight.runID, exclusions: options.rules.exclusions)
    }

    func bookmark(_ row: LiveSignalRow, session: RadioSession) -> SignalJournalDraft {
        let title = row.hint.title ?? SignalReference.hz(row.signal.observedHz)
        let (original, media) = discovery(row.signal, session: session, description: title)
        var entry = original
        entry.bookmark = DiscoveryBookmark(trail: row.trail, strengths: row.strengths, group: row.hint.group(for: row.signal))
        entry.title = title
        return SignalJournalDraft(entry: entry, media: media)
    }

    private func discovery(_ signal: WaterfallSignal, session: RadioSession, description: String) -> (SignalDiscovery, SignalDiscoveryMedia) {
        let target = SignalObservation(snapshot: signal.source, rows: [], frequency: signal.observedHz,
            frozen: true, device: device?.id ?? session.selectedDevice, generation: nil, capturedAt: signal.last,
            receiverName: device?.discoveryLabel ?? session.listeningReceiver?.name ?? "SDR", antenna: signal.source.receiverAntenna?.label ?? "")
        let m = signal.centered(detector.measurement(for: signal))
        var record = SignalDiscovery(target: target, measurements: m, filter: session.deskBandwidth(for: signal.source.mode),
                                     suggestions: [hints[signal.id]?.title].compactMap { $0 })
        record.setup = options.setup
        record.title = description + " · " + target.frequencyLabel
        return (record, SignalDiscoveryMedia(target: target, measurements: m, clip: nil))
    }

    func canRecord(_ signal: WaterfallSignal, session: RadioSession) -> Bool {
        guard !signal.ended, signal.onDial, signal.source.mode != .hdRadio, capture == nil,
              let receiver = device ?? session.listeningReceiver, !session.phoneOwns(receiver),
              let source = source(in: session) as? ReceiverRadio else { return false }
        let state = source.snapshot()
        return (device == nil || state.deskGainDevice == nil || device?.id == state.deskGainDevice)
            && state.receiving && !state.replaying && state.tunedFrequency == signal.source.tunedFrequency
            && state.tuneEpoch == signal.source.tuneEpoch && state.mode == signal.source.mode
    }

    @discardableResult func record(_ signal: WaterfallSignal, session: RadioSession, now: Date = .now) -> Bool {
        guard canRecord(signal, session: session), let source = source(in: session) as? ReceiverRadio,
              let info = source.songAudioState(), !info.replaying, info.frequency == signal.source.tunedFrequency,
              info.mode == signal.source.mode else { return false }
        let buffer = TransmissionCapture(sampleRate: Int(info.mode.audioRate))
        buffer.begin()
        let id = UUID()
        recordingID = id
        capture = buffer
        radio = source
        started = now
        generation = info.generation
        pending = discovery(signal, session: session, description: "Dial recording")
        recording = SignalReference.hz(Double(info.frequency))
        source.observeHunt(id, generation: info.generation, buffer: buffer)
        return true
    }

    func finishRecording() {
        guard let capture, let recordingID, let (record, original) = pending else { return }
        radio?.stopHunt(recordingID)
        self.capture = nil
        self.recordingID = nil
        pending = nil
        recording = nil
        radio = nil
        guard let audio = capture.takeCompletedSegments().first ?? capture.finish() else {
            issue = "Recording ended before any audio arrived."
            return
        }
        var media = original
        let limit = audio.sampleRate * 2 * 10
        let clip = audio.samples.count > limit ? TransmissionAudio(samples: Array(audio.samples.prefix(limit)), sampleRate: audio.sampleRate) : audio
        media.clip = TransmissionArchive.wav(clip)
        save(record, media: media)
    }

    private func save(_ record: SignalDiscovery, media: SignalDiscoveryMedia) {
        let runID = overnight.beginCaptureSave()
        Task {
            defer { overnight.finishCaptureSave(runID) }
            do {
                try await journal.save(record, media: media)
                overnight.saved(runID, clip: media.clip != nil, discovery: record.id)
                NotificationCenter.default.post(name: .huntSaved, object: nil)
                notify("Saved · " + record.title, now: .now, discovery: record.id)
            } catch { issue = "Couldn’t save discovery. " + error.localizedDescription }
        }
    }
}

extension Notification.Name {
    static let huntSaved = Notification.Name("SkywaveHuntSaved")
}

extension HuntHint {
    func group(for signal: WaterfallSignal) -> UInt32 {
        if let hz = stations.first?.frequency ?? channel { return hz }
        let step = wideFM ? 100_000.0 : 1_000
        let rounded = (signal.observedHz / step).rounded() * step
        return UInt32(range?.hz.contains(rounded) == false ? signal.observedHz.rounded() : rounded)
    }
}

extension SignalHunt {
    /// Only suppress a weaker simultaneous shoulder close to a dominant carrier.
    /// Preserve watches, peer-strength stations and closely spaced digital tones.
    nonisolated static func grouped(_ signals: [WaterfallSignal], watches: [HuntWatch], profile: SpectrumProfile = .automatic) -> [WaterfallSignal] {
        var result = [WaterfallSignal]()
        for signal in signals.sorted(by: { $0.margin > $1.margin }) {
            let width: Double
            let resolved = profile.resolved(signal.source.mode, hunting: false)
            if resolved == .broadcast { width = 80_000 }
            else if signal.source.mode.sideband != nil || resolved == .amateur { width = 0 }
            else if signal.shortwave || signal.source.mode == .broadcastAM { width = 4500 }
            else { width = 2500 }
            let watched = watches.contains { abs(Double($0.frequency) - signal.observedHz) <= signal.tolerance }
            if width > 0 && !watched && result.contains(where: {
                abs($0.observedHz - signal.observedHz) <= width && $0.margin - signal.margin >= 9
            }) { continue }
            result.append(signal)
        }
        return result
    }
}
