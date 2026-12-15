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
    var tolerance: Double { max(1_000, step) }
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
    var reference: String?
    var similarity: Int?
    var watched = false
    var persistent = false
    var title: String? {
        if let station = stations.first { return "HFCC · " + station.broadcaster }
        if let reference { return "Possible " + reference }
        return persistent ? "Persistent peak" : nil
    }
}

/// Index the local reference channels once. Never run full-library fingerprint
/// comparisons on the receiver display timer.
struct HuntIndex {
    private var channels = [Int: [SignalReference]]()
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

    mutating func install(_ guide: ShortwaveSchedule?) {
        season = guide?.season
        schedule = Dictionary(grouping: guide?.broadcasts ?? []) { Int($0.frequency / 1000) }
    }

    func hint(_ signal: WaterfallSignal, hunting: Bool, at now: Date, print: SignalWaterfallPrint? = nil) -> HuntHint {
        let hz = signal.observedHz
        let khz = Int(hz / 1000)
        var hint = HuntHint()
        if hunting && signal.shortwave {
            hint.persistent = signal.duration >= 2 && signal.margin < 14
            hint.stations = ((khz - 1)...(khz + 1)).flatMap { schedule[$0] ?? [] }
                .filter { abs(Double($0.frequency) - hz) <= 1_000 && $0.isOnAir(at: now) }
                .sorted { a, b in
                    let x = abs(Double(a.frequency) - hz), y = abs(Double(b.frequency) - hz)
                    return x == y ? a.id < b.id : x < y
                }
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
        let hz = hint.stations.first?.frequency ?? UInt32((signal.observedHz / 1000).rounded()) * 1000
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
    static let shared = SignalHunt()
    let overnight: OvernightMonitor
    @Published var enabled = false {
        didSet {
            if !enabled {
                hunting = false
                if overnight.running { endOvernight(reason: "Detection turned off") }
            }
        }
    }
    @Published var hunting = false {
        didSet { if hunting { enabled = true } }
    }
    @Published var autoRecord = false
    @Published var journalUnknown = false
    @Published var scheduleAlerts = true
    @Published var sound = false
    @Published var watches: [HuntWatch] {
        didSet { preferences.set(try? JSONEncoder().encode(watches), forKey: "SignalHuntWatches") }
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

    init(preferences: UserDefaults = .standard, store: HuntReportStore = HuntReportStore(), journal: SignalJournalStore = .shared) {
        overnight = OvernightMonitor(folder: store.url.deletingLastPathComponent().appendingPathComponent("Overnight"))
        self.preferences = preferences
        self.store = store
        self.journal = journal
        watches = preferences.data(forKey: "SignalHuntWatches").flatMap { try? JSONDecoder().decode([HuntWatch].self, from: $0) } ?? []
    }

    func prepare(using local: HuntIndex? = nil) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        if !ready {
            do { report = try await store.load(); ready = true }
            catch { issue = "Couldn’t load activity. " + error.localizedDescription }
        }
        report.prune(.now)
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
        overnight.end(at: now, reason: reason)
        autoRecord = false
        journalUnknown = false
        if enabled { enabled = false }
        pause()
    }

    func pause() {
        finishRecording()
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
            if !overnight.matches(session.radio.snapshot(), device: session.selectedDevice) {
                if detector.floor != nil || capture != nil { pause() }
                return
            }
        }
        guard enabled, current.floor != nil else { if detector.floor != nil || capture != nil { pause() }; return }
        if capture != nil, radio == nil || radio !== (session.radio as? ReceiverRadio) || radio?.songAudioState()?.generation != generation ||
            now.timeIntervalSince(started) >= 10 { finishRecording() }
        guard now.timeIntervalSince(lastTick) >= 0.5 else { return }
        lastTick = now
        if let banner, now.timeIntervalSince(banner.date) >= 8 { self.banner = nil }
        detector = current
        let active = current.active.filter { current.row == $0.endRow }
        let ids = Set(current.active.map(\.id))
        if !index.images.isEmpty, printTask == nil, now.timeIntervalSince(lastPrint) >= 5 {
            lastPrint = now
            let targets = active.filter { $0.duration >= 1 }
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
        for signal in active {
            var hint = index.hint(signal, hunting: hunting, at: now, print: prints[signal.id])
            let watch = watch(for: signal)
            hint.watched = watch != nil
            next[signal.id] = hint
            if sample {
                var values = strengths[signal.id] ?? []
                values.append(signal.margin)
                strengths[signal.id] = Array(values.suffix(60))
            }
            guard signal.duration >= 1 else { continue }
            var key: String?
            var label = ""
            if let watch {
                key = watch.id.uuidString
                label = "Watch · " + watch.name
            } else if scheduleAlerts, let station = hint.stations.first {
                key = "HFCC-\(station.frequency)-\(station.id)"
                label = "Scheduled · " + station.broadcaster
            }
            if let key, seen.insert(key).inserted {
                if now.timeIntervalSince(lastSeen[key] ?? .distantPast) >= 60 {
                    notify(label + " · " + SignalReference.hz(signal.observedHz.rounded()), now: now)
                }
                lastSeen[key] = now
            }
        }
        if sample && !active.isEmpty {
            var batch = report
            for signal in active {
                if let hint = next[signal.id] { batch.note(signal, hint: hint, at: now) }
            }
            report = batch
        }
        hints = next
        signals = active.sorted { $0.observedHz < $1.observedHz }
        guard ready else { return }
        if now.timeIntervalSince(lastWrite) >= 30 && (!report.activity.isEmpty || !report.events.isEmpty) { flush(now) }
        recentTracks.formIntersection(ids)
        if autoRecord && capture == nil && (overnight.running ? overnight.clipAllowed : autoClips < 30),
           let signal = active.first(where: { $0.onDial && next[$0.id]?.watched == true && $0.duration >= 1 &&
                !recentTracks.contains($0.id) && !recentlySaved($0, now) }) {
            if overnight.allowCapture(clip: true, at: now), record(signal, session: session, now: now) {
                if overnight.running { overnight.reserve(clip: true) } else { autoClips += 1 }
                recentTracks.insert(signal.id)
                lastSaved[key(signal)] = now
            }
        }
        if journalUnknown && (overnight.running ? overnight.traceAllowed : autoTraces < 100),
           let signal = active.first(where: { $0.duration >= 5 && next[$0.id]?.reference == nil &&
               next[$0.id]?.stations.isEmpty == true && !recentTracks.contains($0.id) && !recentlySaved($0, now) }),
           overnight.allowCapture(clip: false, at: now) {
            let pair = discovery(signal, session: session, description: "Unidentified trace")
            if overnight.running { overnight.reserve(clip: false) } else { autoTraces += 1 }
            recentTracks.insert(signal.id)
            lastSaved[key(signal)] = now
            save(pair.0, media: pair.1)
        }
    }

    private func key(_ signal: WaterfallSignal) -> UInt32 { UInt32((signal.observedHz / 1_000).rounded()) }
    private func recentlySaved(_ signal: WaterfallSignal, _ now: Date) -> Bool {
        now.timeIntervalSince(lastSaved[key(signal)] ?? .distantPast) < 1800
    }

    private func discovery(_ signal: WaterfallSignal, session: RadioSession, description: String) -> (SignalDiscovery, SignalDiscoveryMedia) {
        let target = SignalObservation(snapshot: signal.source, rows: [], frequency: signal.observedHz,
            frozen: true, device: session.selectedDevice, generation: nil, capturedAt: signal.last,
            receiverName: session.listeningReceiver?.name ?? "SDR", antenna: signal.source.receiverAntenna?.label ?? "")
        let m = signal.centered(detector.measurement(for: signal))
        var record = SignalDiscovery(target: target, measurements: m, filter: session.deskBandwidth(for: signal.source.mode),
                                     suggestions: [hints[signal.id]?.title].compactMap { $0 })
        record.title = description + " · " + target.frequencyLabel
        return (record, SignalDiscoveryMedia(target: target, measurements: m, clip: nil))
    }

    func canRecord(_ signal: WaterfallSignal, session: RadioSession) -> Bool {
        guard signal.onDial, signal.source.mode != .hdRadio, capture == nil,
              !session.listeningBusy, let receiver = session.listeningReceiver, !session.phoneOwns(receiver),
              let source = session.radio as? ReceiverRadio else { return false }
        let state = source.snapshot()
        return state.receiving && !state.replaying && state.tunedFrequency == signal.source.tunedFrequency
            && state.tuneEpoch == signal.source.tuneEpoch && state.mode == signal.source.mode
    }

    @discardableResult func record(_ signal: WaterfallSignal, session: RadioSession, now: Date = .now) -> Bool {
        guard canRecord(signal, session: session), let source = session.radio as? ReceiverRadio,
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
        let runID = overnight.runID
        Task {
            do {
                try await journal.save(record, media: media)
                overnight.saved(runID, clip: media.clip != nil)
                NotificationCenter.default.post(name: .huntSaved, object: nil)
                notify("Saved · " + record.title, now: .now, discovery: record.id)
            } catch { issue = "Couldn’t save discovery. " + error.localizedDescription }
        }
    }
}

extension Notification.Name {
    static let huntSaved = Notification.Name("SkywaveHuntSaved")
}
