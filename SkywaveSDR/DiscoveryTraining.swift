import Foundation

/// Attached to a single generation of the existing live Desk stream.
/// Only bounded copies happen here. Encoding and storage run off the radio queue.
final class TrainingTap: @unchecked Sendable {
    private let lock = NSLock()
    private let sampleRate: Int
    private let includeIQ: Bool
    private var fineDetail: Bool
    private var audio = [Float]()
    private var iq = Data()
    private var closed = false
    static let iqLimit = 131_072

    // One buffer serves both uses. Only the separately authorized prefix can
    // become Capture.cu8, even when the full FFT window is available.
    private var captureLimit: Int { fineDetail ? TrainingDetail.byteCount : (includeIQ ? Self.iqLimit : 0) }

    init(audioRate: Int, includeIQ: Bool, fineDetail: Bool = false) {
        self.sampleRate = audioRate
        self.includeIQ = includeIQ
        self.fineDetail = fineDetail
        audio.reserveCapacity(audioRate * 2 * 3)
        iq.reserveCapacity(captureLimit)
    }

    func cancelDetail() {
        lock.withLock {
            fineDetail = false
            if iq.count > captureLimit { iq = iq.prefix(captureLimit) }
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

    fileprivate func finish(center: UInt32, rate: UInt32, observedHz: Double) -> (wav: Data?, iq: Data?, detail: TrainingDetail?) {
        let (samples, bytes, detail) = lock.withLock {
            closed = true
            defer { audio = []; iq = Data() }
            return (audio, iq, fineDetail)
        }
        let pcm = samples.prefix(samples.count / 2 * 2).map {
            $0.isFinite ? Int16(max(-1, min(1, $0)) * Float(Int16.max)) : 0
        }
        let wav = pcm.isEmpty ? nil : TransmissionArchive.wav(TransmissionAudio(samples: pcm, sampleRate: sampleRate))
        let raw = includeIQ && !bytes.isEmpty ? bytes.prefix(Self.iqLimit) : nil
        let crop = detail ? TrainingDetail.spectrum(bytes, center: center, rate: rate, observedHz: observedHz) : nil
        return (wav, raw, crop)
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
    static let maximumBytes = 128_000_000
    init(root: URL, limit: Int = TrainingStore.maximumBytes) { self.root = root; self.limit = limit }

    struct Inventory: Sendable {
        var samples = [TrainingSample]()
        var bytes = 0
        var unreadable = 0
    }
    nonisolated func folder(_ id: UUID) -> URL { root.appendingPathComponent(id.uuidString) }

    func list() throws -> Inventory {
        guard fm.fileExists(atPath: root.path) else { return Inventory() }
        var result = Inventory()
        for dir in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            guard let id = UUID(uuidString: dir.lastPathComponent) else { continue }
            for file in try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]) {
                result.bytes += try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            }
            do {
                let bytes = try Data(contentsOf: dir.appendingPathComponent("Sample.json"))
                let item = try JSONDecoder().decode(TrainingSample.self, from: bytes)
                if item.id == id { result.samples.append(item) } else { result.unreadable += 1 }
            } catch { result.unreadable += 1 }
        }
        result.samples.sort { $0.entry.date > $1.entry.date }
        return result
    }

    func save(_ entry: SignalDiscovery, media: SignalDiscoveryMedia, tap: TrainingTap?, run: UUID?,
              center: UInt32, rate: UInt32, reserveGB: Int) throws {
        try Task.checkCancellation()
        let (clip, raw, detail) = tap?.finish(center: center, rate: rate, observedHz: entry.frequency) ?? (nil, nil, nil)
        try Task.checkCancellation()
        let sample = TrainingSample(entry: entry, runID: run, centerHz: center, rate: rate,
            iqBytes: raw?.count ?? 0, iqFormat: raw == nil ? nil : "Interleaved unsigned 8-bit I,Q · full receiver span",
            audioBytes: clip?.count ?? 0, waterfall: SignalWaterfallPrint(rows: media.rows),
            spectrum: clip.flatMap(SignalAudioPrint.preview), detail: detail)
        var files = ["Sample.json": try JSONEncoder().encode(sample),
                     "Waterfall.json": try JSONEncoder().encode(media.rows)]
        files["Audio.wav"] = clip
        files["Capture.cu8"] = raw
        let size = files.values.reduce(0) { $0 + $1.count }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let inventory = try list()
        guard inventory.samples.count + inventory.unreadable < 500, inventory.bytes + size <= limit else {
            throw RadioError.message("Training library full. Review or delete samples to continue.")
        }
        let free = try fm.attributesOfFileSystem(forPath: root.path)[.systemFreeSize] as? NSNumber
        guard let free, free.int64Value >= Int64(reserveGB) * 1_000_000_000 + Int64(size) + 4_000_000 else {
            throw RadioError.message("Training paused to preserve free disk space.")
        }
        let staging = root.appendingPathComponent(".pending-" + entry.id.uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        for (name, data) in files { try data.write(to: staging.appendingPathComponent(name)) }
        try fm.moveItem(at: staging, to: folder(entry.id))
    }

    func review(_ sample: TrainingSample) throws {
        let name = sample.label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard sample.verdict == .pending || !name.isEmpty else {
            throw RadioError.message("Enter the classification you confirmed or rejected.")
        }
        guard name.count <= 128, sample.notes.count <= 1000 else { throw RadioError.message("Use a shorter label or note.") }
        let file = folder(sample.id).appendingPathComponent("Sample.json")
        let bytes = try JSONEncoder().encode(sample)
        let oldSize = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard try list().bytes - oldSize + bytes.count <= limit else { throw RadioError.message("Training library full.") }
        try bytes.write(to: file, options: .atomic)
    }

    func media(_ id: UUID) throws -> (rows: [[Float]], audio: Data?) {
        let dir = folder(id)
        let rows = try JSONDecoder().decode([[Float]].self, from: Data(contentsOf: dir.appendingPathComponent("Waterfall.json")))
        return (rows, try? Data(contentsOf: dir.appendingPathComponent("Audio.wav")))
    }

    func remove(_ id: UUID) throws { try fm.removeItem(at: folder(id)) }
}

@MainActor final class TrainingCollector: ObservableObject {
    private var active: (tap: TrainingTap, detach: () -> Void)?
    @Published var enabled = false {
        didSet { if !enabled { stopTap() } }
    }
    @Published var audio = false {
        didSet { if !audio { stopTap() } }
    }
    @Published var iq = false {
        didSet { if !iq { stopTap() } }
    }
    @Published var fineDetail = false {
        didSet { if !fineDetail { active?.tap.cancelDetail() } }
    }
    func stopTap(complete: Bool = false) {
        if !complete { active?.tap.cancelDetail() }
        active?.detach()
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
        guard let row = eligible.max(by: { a, b in
            if audio && a.signal.onDial != b.signal.onDial { return b.signal.onDial }
            return a.signal.margin < b.signal.margin
        }) else { return }
        let signal = row.signal
        let draft = hunt.bookmark(row, session: session)
        guard let media = draft.media, !media.rows.isEmpty else { return }
        let state = signal.source
        let rate = audio && signal.onDial ? Int(state.mode.audioRate) : 0
        let store = hunt.journalStore.training
        let monitor = hunt.overnight
        let run = monitor.runID
        let reserve = monitor.limits.reserveGB
        let radio = hunt.source(in: session) as? ReceiverRadio
        var tap: TrainingTap?
        if (rate > 0 || iq || fineDetail), let radio, let info = radio.songAudioState(),
           !info.replaying, info.mode == state.mode, info.frequency == state.tunedFrequency,
           radio.snapshot().tuneEpoch == state.tuneEpoch, state.mode != .hdRadio {
            let candidate = TrainingTap(audioRate: rate, includeIQ: iq, fineDetail: fineDetail)
            radio.observeTraining(candidate, generation: info.generation)
            active = (candidate, { [weak radio] in
                radio?.stopTraining(candidate)
                if radio?.songAudioState()?.generation != info.generation { candidate.cancelDetail() }
            })
            tap = candidate
        }
        collecting = true
        previous = now
        recent[row.hint.group(for: signal)] = now
        Task {
            defer { collecting = false }
            if tap != nil {
                try? await Task.sleep(for: .milliseconds(rate > 0 ? 3100 : 250))
                stopTap(complete: !Task.isCancelled)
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
