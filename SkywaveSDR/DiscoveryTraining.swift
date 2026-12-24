import Foundation

/// Attached to a single generation of the existing live Desk stream.
/// Only bounded copies happen here. Encoding and storage run off the radio queue.
final class TrainingTap: @unchecked Sendable {
    private let lock = NSLock()
    private let sampleRate: Int
    private let includeIQ: Bool
    private let preview: TrainingAudio?
    private var fineDetail: Bool
    private var audio = [Float]()
    private var iq = Data()
    private var closed = false
    private var cancelled = false
    static let iqLimit = 131_072
    fileprivate var usesDialAudio: Bool { sampleRate > 0 }
    fileprivate var usesOffDialAudio: Bool { preview != nil }

    // A single temporary buffer serves all three uses. Only the separately
    // authorized prefix can become Capture.cu8.
    private var captureLimit: Int {
        if preview != nil { return TrainingAudio.byteLimit }
        return fineDetail ? TrainingDetail.byteCount : (includeIQ ? Self.iqLimit : 0)
    }

    init(audioRate: Int, includeIQ: Bool, fineDetail: Bool = false, preview: TrainingAudio? = nil) {
        // Never use the Desk's audio as a fallback for an off-dial signal.
        self.sampleRate = preview == nil ? audioRate : 0
        self.includeIQ = includeIQ
        self.fineDetail = fineDetail
        self.preview = preview
        audio.reserveCapacity(sampleRate * 2 * 3)
        iq.reserveCapacity(captureLimit)
    }

    func cancel() {
        lock.withLock {
            closed = true
            cancelled = true
            audio = []
            iq = Data()
        }
    }

    func cancelDetail() {
        lock.withLock {
            fineDetail = false
            if iq.count > captureLimit { iq = iq.prefix(captureLimit) }
        }
    }

    // A receiver can be stopped while the completed media waits for the
    // shared store. Serialize the final rename with permission revocation.
    fileprivate func publish(withDetail: Bool, _ move: () throws -> Void) throws {
        try lock.withLock {
            guard !cancelled, !withDetail || fineDetail else { throw CancellationError() }
            try move()
        }
    }

    func append(_ bytes: [UInt8], _ samples: [Float]) {
        lock.withLock {
            guard !closed else { return }
            if iq.count < captureLimit {
                iq.append(contentsOf: bytes.prefix(captureLimit - iq.count))
            }
            let remaining = sampleRate * 2 * 3 - audio.count
            if remaining > 0 { audio.append(contentsOf: samples.prefix(remaining)) }
        }
    }

    /// Work off both the radio queue and the shared training store actor.
    fileprivate func finish(center: UInt32, rate: UInt32, entry: SignalDiscovery) async
        -> (wav: Data?, iq: Data?, detail: TrainingDetail?, previewHz: UInt32?) {
        let (dial, bytes, detail) = lock.withLock {
            closed = true
            defer { audio = []; iq = Data() }
            return (audio, iq, fineDetail)
        }
        let samples: [Float]
        if let preview {
            guard preview.center == center, rate == TrainingAudio.inputRate,
                  preview.observedHz == entry.frequency, preview.mode == entry.mode else { return (nil, nil, nil, nil) }
            samples = preview.decode(bytes) { lock.withLock { cancelled } }
        } else {
            samples = dial
        }
        let outputRate = preview.map { Int($0.mode.audioRate) } ?? sampleRate
        let pcm = samples.prefix(samples.count / 2 * 2).map {
            $0.isFinite ? Int16(max(-1, min(1, $0)) * Float(Int16.max)) : 0
        }
        let wav = pcm.isEmpty ? nil : TransmissionArchive.wav(TransmissionAudio(samples: pcm, sampleRate: outputRate))
        let raw = includeIQ && !bytes.isEmpty ? bytes.prefix(Self.iqLimit) : nil
        let crop = detail ? TrainingDetail.spectrum(bytes.prefix(TrainingDetail.byteCount), center: center,
                                                  rate: rate, observedHz: entry.frequency) : nil
        return lock.withLock {
            if cancelled { return (nil, nil, nil, nil) }
            return (wav, raw, fineDetail ? crop : nil, wav == nil ? nil : preview?.frequency)
        }
    }
}

struct TrainingSample: Identifiable, Codable, Sendable {
    enum Verdict: String, Codable, CaseIterable { case pending = "Unreviewed", accepted = "Confirmed", rejected = "Rejected" }
    var id: UUID { entry.id }
    let entry: SignalDiscovery
    let runID: UUID?
    let centerHz: UInt32
    let rate: UInt32
    let iqBytes: Int
    let iqFormat: String?
    let audioBytes: Int
    let waterfall: SignalWaterfallPrint?
    let spectrum: SignalAudioPrint?
    var detail: TrainingDetail? = nil
    // Older captures with audio always used the dial.
    var previewFrequency: UInt32? = nil
    // Keep the initial evidence when a reviewer corrects a label or verdict.
    var decoderValidation: DecoderValidation? = nil
    var isDecoderConfirmed: Bool {
        verdict == .accepted && decoderValidation?.family == label
    }
    var verdict = Verdict.pending
    var label = ""
    var notes = ""
    var description: String {
        [entry.observation.frequencyLabel, entry.receiver, entry.setup?.label ?? "", SignalDiscovery.utc(entry.date)]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// One actor per journal serializes quota checks for simultaneous receivers.
/// Keep human decisions separate from schedule and fingerprint suggestions.
actor TrainingStore {
    nonisolated let root: URL
    private let fm = FileManager.default
    private let limit: Int
    private let sampleLimit: Int
    static let maximumSamples = 10_000
    static let maximumBytes = 4 * 1_024 * 1_024 * 1_024

    init(root: URL, limit: Int = TrainingStore.maximumBytes, sampleLimit: Int = TrainingStore.maximumSamples) {
        self.root = root
        self.limit = max(0, limit)
        self.sampleLimit = max(0, sampleLimit)
    }

    struct Inventory: Sendable {
        var samples = [TrainingSample]()
        var bytes = 0
        var unreadable = 0
    }
    nonisolated func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString) }

    // The journal owns one store across all receivers. Count files once on a
    // cold start, then update only after a write commits. A listing or an
    // external change to the root directory reconciles the on-disk totals.
    private struct Usage {
        var count = 0
        var bytes = 0
    }
    private var cachedUsage: (usage: Usage, revision: Date)?

    // Hold this store's actor through the metadata transaction so a review,
    // save or quota scan cannot interleave with the correction.
    func correctProfile(_ operation: @Sendable () throws -> HistoricalProfileResult) rethrows -> HistoricalProfileResult {
        defer { cachedUsage = nil }
        return try operation()
    }

    private var rootRevision: Date? {
        (try? fm.attributesOfItem(atPath: root.path)[.modificationDate]) as? Date
    }

    private func remember(_ usage: Usage) {
        cachedUsage = rootRevision.map { (usage, $0) }
    }

    private func usage() throws -> Usage {
        if let cachedUsage, cachedUsage.revision == rootRevision { return cachedUsage.usage }
        return try scan { _, _, _ in }
    }

    struct FileStamp: Equatable, Sendable {
        let size: Int
        let modified, changed: Date
    }
    typealias FileStamps = [String: FileStamp]

    // Read metadata for review only. Collecting a sample never needs to
    // decode earlier samples, load any of their audio or prepare their FFTs.
    private func scan(stamps: Bool = false, visit: (UUID, URL, FileStamps?) throws -> Void) throws -> Usage {
        cachedUsage = nil
        guard fm.fileExists(atPath: root.path) else { return Usage() }
        var usage = Usage()
        let keys: [URLResourceKey] = stamps
            ? [.fileSizeKey, .contentModificationDateKey, .attributeModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
            : [.fileSizeKey]
        let properties = Set(keys)
        for dir in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            try Task.checkCancellation()
            guard let id = UUID(uuidString: dir.lastPathComponent) else { continue }
            usage.count += 1
            var revisions: FileStamps? = stamps ? [:] : nil
            for file in try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys) {
                let values = try file.resourceValues(forKeys: properties)
                usage.bytes += values.fileSize ?? 0
                if stamps, let size = values.fileSize, let modified = values.contentModificationDate,
                   let changed = values.attributeModificationDate, values.isRegularFile == true,
                   values.isSymbolicLink != true {
                    revisions?[file.lastPathComponent] = FileStamp(size: size, modified: modified, changed: changed)
                } else {
                    revisions = nil
                }
            }
            try visit(id, dir, revisions)
        }
        remember(usage)
        return usage
    }

    func visitSamples(stamps: Bool, _ visit: (UUID, URL, FileStamps?) throws -> Void) throws -> Int {
        try scan(stamps: stamps, visit: visit).bytes
    }

    func readSample(_ id: UUID, at dir: URL) -> TrainingSample? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("Sample.json")),
              let sample = try? JSONDecoder().decode(TrainingSample.self, from: data), sample.id == id else { return nil }
        return sample
    }

    func list() throws -> Inventory {
        var result = Inventory()
        let bytes = try visitSamples(stamps: false) { id, dir, _ in
            if let sample = readSample(id, at: dir) { result.samples.append(sample) }
            else { result.unreadable += 1 }
        }
        result.bytes = bytes
        result.samples.sort { $0.entry.date > $1.entry.date }
        return result
    }

    /// Return only the media metadata that was successfully published.
    @discardableResult
    func save(_ entry: SignalDiscovery, media: SignalDiscoveryMedia, tap: TrainingTap?, run: UUID?,
              center: UInt32, rate: UInt32, reserveGB: Int) async throws -> TrainingSample {
        try Task.checkCancellation()
        let (clip, raw, detail, previewHz) = await tap?.finish(center: center, rate: rate, entry: entry)
            ?? (nil, nil, nil, nil)
        try Task.checkCancellation()
        let sample = TrainingSample(entry: entry, runID: run, centerHz: center, rate: rate,
            iqBytes: raw?.count ?? 0, iqFormat: raw == nil ? nil : "Interleaved unsigned 8-bit I,Q · full receiver span",
            audioBytes: clip?.count ?? 0, waterfall: SignalWaterfallPrint(rows: media.rows),
            spectrum: clip.flatMap(SignalAudioPrint.preview), detail: detail, previewFrequency: previewHz)
        return try publish(sample, rows: media.rows, clip: clip, raw: raw, tap: tap, reserveGB: reserveGB)
    }

    func saveDecoded(_ example: DecoderExample, source: DecoderTrainingSource, reserveGB: Int) throws -> TrainingSample {
        try Task.checkCancellation()
        let sample = try example.sample(source: source)
        let saved = try publish(sample, rows: example.crop.rows, clip: nil, raw: nil, tap: nil, reserveGB: reserveGB)
        NotificationCenter.default.post(name: .decoderTrainingSaved, object: self)
        return saved
    }

    private func publish(_ sample: TrainingSample, rows: [[Float]], clip: Data?, raw: Data?,
                         tap: TrainingTap?, reserveGB: Int) throws -> TrainingSample {
        let entry = sample.entry
        let detail = sample.detail
        var files = ["Sample.json": try JSONEncoder().encode(sample),
                     "Waterfall.json": try JSONEncoder().encode(rows)]
        files["Audio.wav"] = clip
        files["Capture.cu8"] = raw
        let size = files.values.reduce(0) { $0 + $1.count }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        var current = try usage()
        guard current.count < sampleLimit, current.bytes + size <= limit else {
            throw RadioError.message("Training library full. Make room in Training samples, then enable collection again.")
        }
        let free = try fm.attributesOfFileSystem(forPath: root.path)[.systemFreeSize] as? NSNumber
        guard let free, free.int64Value >= Int64(reserveGB) * 1_000_000_000 + Int64(size) + 4_000_000 else {
            throw RadioError.message("Training paused to preserve free disk space.")
        }
        let staging = root.appendingPathComponent(".pending-" + entry.id.uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        for (name, data) in files { try data.write(to: staging.appendingPathComponent(name)) }
        try Task.checkCancellation()
        func publish() throws { try fm.moveItem(at: staging, to: folder(entry.id)) }
        if let tap, clip != nil || raw != nil || detail != nil {
            try tap.publish(withDetail: detail != nil, publish)
        } else {
            try publish()
        }
        current.count += 1
        current.bytes += size
        remember(current)
        return sample
    }

    func review(_ sample: TrainingSample) throws {
        let name = sample.label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard sample.verdict == .pending || !name.isEmpty else {
            throw RadioError.message("Enter the classification you confirmed or rejected.")
        }
        guard name.count <= 128, sample.notes.count <= 1000 else { throw RadioError.message("Use a shorter label or note.") }
        let file = folder(sample.id).appendingPathComponent("Sample.json")
        // A review window can predate a historical profile correction.
        // Keep current capture metadata, replacing only editable review fields.
        let original = try Data(contentsOf: file)
        var updated = try JSONDecoder().decode(TrainingSample.self, from: original)
        guard updated.id == sample.id else { throw RadioError.message("The training sample changed. Refresh and try again.") }
        updated.verdict = sample.verdict
        updated.label = sample.label
        updated.notes = sample.notes
        let bytes = try JSONEncoder().encode(updated)
        let oldSize = original.count
        var current = try usage()
        current.bytes += bytes.count - oldSize
        guard current.bytes <= limit else { throw RadioError.message("Training library full.") }
        try bytes.write(to: file, options: .atomic)
        remember(current)
    }

    func media(_ id: UUID) throws -> (rows: [[Float]], audio: Data?) {
        let dir = folder(id)
        let rows = try JSONDecoder().decode([[Float]].self, from: Data(contentsOf: dir.appendingPathComponent("Waterfall.json")))
        return (rows, try? Data(contentsOf: dir.appendingPathComponent("Audio.wav")))
    }

    func remove(_ id: UUID) throws {
        cachedUsage = nil
        try fm.removeItem(at: folder(id))
    }
}

@MainActor final class TrainingCollector: ObservableObject {
    private var active: TrainingTap?
    private var detach: (() -> Void)?
    @Published var enabled = false {
        didSet { if !enabled { stopTap() } }
    }
    @Published var audio = false {
        didSet { if !audio, active?.usesDialAudio == true { stopTap() } }
    }
    @Published var candidateAudio = false {
        didSet { if !candidateAudio, active?.usesOffDialAudio == true { stopTap() } }
    }
    @Published var iq = false {
        didSet { if !iq { stopTap() } }
    }
    @Published var fineDetail = false {
        didSet { if !fineDetail { active?.cancelDetail() } }
    }
    func stopTap() {
        active?.cancel()
        detach?()
        detach = nil
        active = nil
    }
    @Published private(set) var saved = 0
    @Published private(set) var issue = ""
    private var previous = Date.distantPast
    private var recent = [UInt32: Date]()
    private var collecting = false

    func collect(hunt: SignalHunt, session: RadioSession, now: Date) {
        guard enabled, !collecting, now.timeIntervalSince(previous) >= 60 else { return }
        recent = recent.filter { now.timeIntervalSince($0.value) < 1800 }
        let eligible = hunt.liveHistory.rows.filter {
            $0.isLive && $0.signal.duration >= 5 && recent[$0.hint.group(for: $0.signal)] == nil
        }
        func priority(_ signal: WaterfallSignal) -> Int {
            if audio && signal.onDial { return 2 }
            if candidateAudio && TrainingAudio(signal) != nil { return 1 }
            return 0
        }
        guard let row = eligible.max(by: { a, b in
            let first = priority(a.signal), second = priority(b.signal)
            if first != second { return first < second }
            return a.signal.margin < b.signal.margin
        }) else { return }
        let signal = row.signal
        let draft = hunt.bookmark(row, session: session)
        guard let media = draft.media, !media.rows.isEmpty else { return }
        let state = signal.source
        let rate = audio && signal.onDial ? Int(state.mode.audioRate) : 0
        let preview = candidateAudio ? TrainingAudio(signal) : nil
        let store = hunt.journalStore.training
        let monitor = hunt.overnight
        let run = monitor.beginCaptureSave()
        let reserve = monitor.limits.reserveGB
        let radio = hunt.source(in: session) as? ReceiverRadio
        var tap: TrainingTap?
        if (rate > 0 || preview != nil || iq || fineDetail), let radio, let info = radio.songAudioState(),
           !info.replaying, info.mode == state.mode, info.frequency == state.tunedFrequency,
           let receiver = hunt.device ?? session.listeningReceiver, !session.phoneOwns(receiver),
           radio.snapshot().tuneEpoch == state.tuneEpoch, state.mode != .hdRadio {
            let candidate = TrainingTap(audioRate: rate, includeIQ: iq, fineDetail: fineDetail, preview: preview)
            radio.observeTraining(candidate, generation: info.generation)
            active = candidate
            detach = { [weak radio] in
                radio?.stopTraining(candidate)
                if radio?.songAudioState()?.generation != info.generation { candidate.cancel() }
            }
            tap = candidate
        }
        collecting = true
        previous = now
        recent[row.hint.group(for: signal)] = now
        Task(priority: .utility) {
            defer {
                active = nil
                collecting = false
                monitor.finishCaptureSave(run)
            }
            if tap != nil {
                try? await Task.sleep(for: .milliseconds(rate > 0 || preview != nil ? 3100 : 250))
                if Task.isCancelled || radio !== (hunt.source(in: session) as? ReceiverRadio) {
                    stopTap()
                } else {
                    detach?()
                    detach = nil
                }
            }
            guard !Task.isCancelled else { return }
            do {
                try await store.save(draft.entry, media: media, tap: tap, run: run,
                    center: state.tunedFrequency + state.tunerOffset, rate: state.inputRate, reserveGB: reserve)
                saved += 1
                issue = ""
                monitor.savedTraining(run)
            } catch is CancellationError {
                return
            } catch {
                issue = error.localizedDescription
                enabled = false
                hunt.issue = "Training · " + issue
            }
        }
    }
}
