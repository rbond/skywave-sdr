import Foundation
import Combine

struct OvernightLimits: Equatable {
    var clips = 30
    var traces = 100
    var reserveGB = 2
    func enoughSpace(_ bytes: Int64?) -> Bool {
        // Reserve includes slack for a stereo WAV, waterfall and entry metadata.
        guard let bytes else { return false }
        return bytes >= Int64(reserveGB) * 1_000_000_000 + 4_000_000
    }
}

/// Serialize checkpoints so a late background write cannot replace the finished report.
final class OvernightArchive: Sendable {
    let folder: URL
    private let queue = DispatchQueue(label: "skywave.overnight", qos: .utility)
    init(folder: URL) { self.folder = folder }

    private func write(_ run: OvernightSession) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(run.id.uuidString)
        try JSONEncoder().encode(run).write(to: file.appendingPathExtension("json"), options: .atomic)
        if run.completion != nil {
            try Data(run.summary.utf8).write(to: file.appendingPathExtension("txt"), options: .atomic)
        }
    }

    func save(_ run: OvernightSession) throws {
        try queue.sync { try write(run) }
    }

    func checkpoint(_ run: OvernightSession, failure: @escaping @MainActor @Sendable (String) -> Void) {
        queue.async { [self] in
            do { try write(run) }
            catch {
                let message = error.localizedDescription
                Task { @MainActor in failure(message) }
            }
        }
    }

    func latest() throws -> OvernightSession? {
        try queue.sync {
            let fm = FileManager.default
            guard fm.fileExists(atPath: folder.path) else { return nil }
            let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
                .filter { $0.pathExtension == "json" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
            func date(_ url: URL) -> Date {
                (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            }
            guard let file = files.max(by: { date($0) < date($1) }) else { return nil }
            var run = try JSONDecoder().decode(OvernightSession.self, from: Data(contentsOf: file))
            if run.completion == nil {
                run.completion = "Interrupted · Last checkpoint"
                try write(run)
            }
            return run
        }
    }
}

@MainActor final class OvernightMonitor: ObservableObject {
    @Published private(set) var report: OvernightSession?
    @Published private(set) var health: OvernightHealth = .stalled
    @Published private(set) var freeBytes: Int64?
    @Published private(set) var storagePaused = false
    @Published var limits = OvernightLimits()
    @Published var keepAwake = true
    @Published var issue = ""
    let archive: OvernightArchive
    private var activity: NSObjectProtocol?
    private var timer: Task<Void, Never>?
    private var lastRow: Int?
    private var lastWrite = Date.distantPast
    private var lastSpace = Date.distantPast
    private var usedClips = 0
    private var usedTraces = 0
    private let available: () -> Int64?

    init(folder: URL, available: (() -> Int64?)? = nil) {
        archive = OvernightArchive(folder: folder)
        self.available = available ?? {
            var path = folder
            let fm = FileManager.default
            while !fm.fileExists(atPath: path.path) && path.path != "/" { path.deleteLastPathComponent() }
            let attrs = try? fm.attributesOfFileSystem(forPath: path.path)
            return (attrs?[.systemFreeSize] as? NSNumber)?.int64Value
        }
    }

    var running: Bool { report != nil && report?.completion == nil }
    var holdingAwake: Bool { activity != nil }
    var runID: UUID? { running ? report?.id : nil }
    var clipAllowed: Bool { !storagePaused && usedClips < limits.clips }
    var traceAllowed: Bool { !storagePaused && usedTraces < limits.traces }

    func load() {
        if report == nil {
            do { report = try archive.latest() }
            catch { issue = error.localizedDescription }
        }
        refreshSpace(at: .now)
    }

    func refreshSpace(at now: Date) {
        lastSpace = now
        freeBytes = available()
        let blocked = !limits.enoughSpace(freeBytes)
        if running && blocked && !storagePaused { report?.storagePauses += 1 }
        storagePaused = blocked
    }

    func allowCapture(clip: Bool, at now: Date) -> Bool {
        guard running else { return true }
        guard clip ? clipAllowed : traceAllowed else { return false }
        refreshSpace(at: now)
        return !storagePaused
    }

    func reserve(clip: Bool) {
        if clip { usedClips += 1 } else { usedTraces += 1 }
    }

    func saved(_ id: UUID?, clip: Bool) {
        guard let id, id == report?.id else { return }
        if clip { report?.clips += 1 } else { report?.traces += 1 }
        persist()
    }

    @discardableResult func begin(_ run: OvernightSession) -> Bool {
        guard !running, run.deadline > run.start, run.deadline.timeIntervalSince(run.start) <= 86400 else { return false }
        issue = ""
        do { try archive.save(run) }
        catch { issue = "Couldn’t start the report. " + error.localizedDescription; return false }
        report = run
        health = .stalled
        lastWrite = run.start
        lastRow = nil
        usedClips = 0
        usedTraces = 0
        storagePaused = false
        refreshSpace(at: run.start)
        if run.keepAwake {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                reason: "Skywave SDR overnight signal monitoring")
        }
        return true
    }

    func start(session: RadioSession, hunt: SignalHunt, deadline: Date) {
        let snapshot = session.radio.snapshot()
        let now = Date()
        guard snapshot.receiving, !snapshot.replaying, !session.listeningBusy, snapshot.mode != .adsb, snapshot.mode != .ais,
              let receiver = session.listeningReceiver, !session.phoneOwns(receiver) else {
            issue = "Start live SDR listening in Receiver Desk before starting an overnight session."
            return
        }
        guard deadline > now, deadline.timeIntervalSince(now) <= 86400 else {
            issue = "Choose an end time within the next 24 hours."
            return
        }
        let run = OvernightSession(start: now, deadline: deadline, device: session.selectedDevice, receiver: receiver.name,
            dial: snapshot.tunedFrequency, mode: snapshot.mode, keepAwake: keepAwake)
        guard begin(run) else { return }
        hunt.enabled = true
        Task { await hunt.prepare() }
        timer = Task { [weak self, weak session, weak hunt] in
            while !Task.isCancelled {
                guard let deadline = self?.report?.deadline else { return }
                // Avoid an extra fraction-of-a-second poll at the end of a run,
                // which could sample the same frame twice and report a false stall.
                let remaining = deadline.timeIntervalSinceNow
                let wait = remaining <= 1.5 ? max(0.01, remaining) : 1
                do { try await Task.sleep(for: .seconds(wait)) } catch { return }
                guard !Task.isCancelled, let self, self.running else { return }
                guard let session, let hunt else { self.end(at: .now, reason: "Receiver closed"); return }
                let now = Date()
                self.tick(at: now, snapshot: session.radio.snapshot(), device: session.selectedDevice,
                          busy: session.listeningBusy, detector: hunt.detector, signals: hunt.signals, hints: hunt.hints)
                if now >= deadline {
                    hunt.endOvernight(reason: "Timer finished", at: now)
                    return
                }
            }
        }
    }

    func matches(_ snapshot: RadioSnapshot, device: UInt32) -> Bool {
        guard let run = report else { return false }
        return device == run.device && snapshot.tunedFrequency == run.dial && snapshot.mode == run.mode
    }

    func tick(at now: Date, snapshot: RadioSnapshot, device: UInt32, busy: Bool, detector: WaterfallDetector,
              signals: [WaterfallSignal], hints: [UUID: HuntHint]) {
        guard running, let run = report else { return }
        let state: OvernightHealth
        if now.timeIntervalSince(run.through) > 2.5 { state = .interrupted }
        else if snapshot.streamFailure != nil || (!snapshot.running && !snapshot.devices.contains { $0.id == run.device }) {
            state = .disconnected
        } else if !snapshot.running { state = .stopped }
        else if !matches(snapshot, device: device) { state = .changed }
        else if busy || snapshot.replaying { state = .unavailable }
        else if !snapshot.receiving || detector.floor == nil || lastRow == detector.row { state = .stalled }
        else { state = signals.isEmpty ? .quiet : .active }
        lastRow = detector.row
        if health != state { health = state }
        report?.sample(until: now, health: state, noise: detector.floor, detections: signals, hints: hints)
        if now.timeIntervalSince(lastSpace) >= 30 { refreshSpace(at: now) }
        if now.timeIntervalSince(lastWrite) >= 60 { persist() }
    }

    func end(at now: Date, reason: String) {
        guard running, let run = report else { return }
        timer?.cancel()
        timer = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity); self.activity = nil }
        if now.timeIntervalSince(run.through) > 1.5 {
            // For manual stops end at the last sample, unless the clock stalled.
            report?.sample(until: now, health: .interrupted, noise: nil, detections: [], hints: [:])
        }
        report?.completion = reason
        persist()
    }

    private func persist() {
        guard let report else { return }
        lastWrite = report.through
        if running {
            archive.checkpoint(report) { [weak self] message in self?.issue = "Checkpoint failed. " + message }
        } else {
            do { try archive.save(report) }
            catch { issue = "Couldn’t save the report. " + error.localizedDescription }
        }
    }
}
