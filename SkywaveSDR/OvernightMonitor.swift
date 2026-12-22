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
        HistoricalProfiles.writes.lock()
        defer { HistoricalProfiles.writes.unlock() }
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
    @Published private var pendingSaves = [UUID: Int]()
    @Published private(set) var health: OvernightHealth = .stalled
    @Published private(set) var freeBytes: Int64?
    @Published private(set) var storagePaused = false
    @Published var limits = OvernightLimits()
    @Published var keepAwake = true
    @Published var issue = ""
    let archive: OvernightArchive
    var didFinish: ((OvernightSession) -> Void)?
    @Published var patrolEnabled = false
    private(set) var patrol: DiscoveryPatrol?
    private weak var owner: SignalHunt?
    private weak var desk: RadioSession?
    @Published var until = true
    @Published var minutes = 480
    @Published var endTime = Calendar.current.nextDate(after: .now, matching: DateComponents(hour: 7, minute: 0), matchingPolicy: .nextTime) ?? Date().addingTimeInterval(28800)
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

    // The last audio clip and training capture can reach disk after the
    // timer ends. Keep a finished run read-only until its final saves settle.
    func beginCaptureSave() -> UUID? {
        guard let id = runID else { return nil }
        pendingSaves[id, default: 0] += 1
        return id
    }

    func finishCaptureSave(_ id: UUID?) {
        guard let id, let count = pendingSaves[id] else { return }
        pendingSaves[id] = count > 1 ? count - 1 : nil
    }

    func hasPendingSaves(for id: UUID) -> Bool { pendingSaves[id] != nil }

    func updateHistoricalProfile(_ result: HistoricalProfileResult) {
        guard report?.id == result.run.id, !running, result.run.completion != nil else { return }
        report = result.run
    }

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

    func savedTraining(_ run: UUID?) {
        guard let run, var current = report, run == current.id else { return }
        current.trainingCount = (current.trainingCount ?? 0) + 1
        report = current
        persist()
    }

    func saved(_ id: UUID?, clip: Bool, discovery: UUID? = nil) {
        guard let id, id == report?.id else { return }
        if let discovery { report?.discoveryIDs?.append(discovery) }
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
        let snapshot = hunt.snapshot(session)
        let now = Date()
        guard !running else { return }
        if let message = hunt.startIssue(in: session) { issue = message; return }
        guard let receiver = hunt.device ?? session.listeningReceiver else { return }
        guard deadline > now, deadline.timeIntervalSince(now) <= 86400 else {
            issue = "Choose an end time within the next 24 hours."
            return
        }
        if let other = session.activityMonitors.overlapOnDesk(receiver, from: now, until: deadline) {
            issue = "Overlaps “\(other.name)” in Background Monitoring. Choose an earlier end or pause that plan."
            return
        }
        var plan: DiscoveryPatrol?
        if patrolEnabled {
            do {
                plan = try DiscoveryPatrol(bands: hunt.options.patrolBands ?? PatrolBand.shortwave,
                                           hunt: hunt, session: session, at: now, deadline: deadline)
            } catch { issue = error.localizedDescription; return }
        }
        let mode = plan?.mode ?? snapshot.mode
        var run = OvernightSession(start: now, deadline: deadline, device: receiver.id, receiver: hunt.device?.discoveryLabel ?? receiver.name,
            dial: snapshot.tunedFrequency, mode: mode, keepAwake: keepAwake)
        run.receiverKey = hunt.device?.discoveryKey
        run.setup = hunt.options.setup
        run.discoveryIDs = []
        run.monitoredRange = plan == nil ? hunt.range : nil
        run.patrol = plan?.coverage
        let useHunting = plan?.mode == .shortwaveAM
        let profile = useHunting ? SpectrumProfile.shortwave : hunt.profile.resolved(mode, hunting: hunt.hunting)
        run.explorerSettings = "\(profile.rawValue) · \(hunt.sensitivity.rawValue) sensitivity · \(hunt.minimumSeconds) s minimum" +
            (hunt.suppressNoise ? " · Local noise" : "") + (hunt.groupRelated ? " · Grouped" : "")
        guard begin(run) else { return }
        owner = hunt
        desk = session
        patrol = plan
        if useHunting {
            hunt.profile = .automatic
            hunt.hunting = true
        }
        hunt.enabled = true
        Task { await hunt.prepare() }
        guard advancePatrol(at: now, hunt: hunt, session: session) else { return }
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
                self.tick(at: now, snapshot: hunt.snapshot(session), device: hunt.device?.id ?? session.selectedDevice,
                          busy: hunt.source(in: session) == nil, detector: hunt.detector, signals: hunt.signals, hints: hunt.hints)
                if now >= deadline {
                    hunt.endOvernight(reason: "Timer finished", at: now)
                    return
                }
                guard self.advancePatrol(at: now, hunt: hunt, session: session) else { return }
            }
        }
    }

    @discardableResult func advancePatrol(at now: Date, hunt: SignalHunt, session: RadioSession) -> Bool {
        guard let patrol else { return true }
        do {
            if try patrol.advance(hunt: hunt, session: session, now: now) {
                lastRow = nil
                report?.patrolIndex = patrol.clock.index
                if let i = patrol.clock.index { report?.patrol?[i].visits += 1 }
                persist()
            }
            return true
        } catch {
            issue = "Patrol stopped · " + error.localizedDescription
            // Relinquish the dial before ending. Never undo a manual or remote change.
            hunt.range = patrol.savedRange
            hunt.profile = patrol.savedProfile
            self.patrol = nil
            hunt.endOvernight(reason: issue, at: now)
            return false
        }
    }

    func matches(_ snapshot: RadioSnapshot, device: UInt32) -> Bool {
        guard let run = report else { return false }
        return device == run.device && patrol?.clock.waiting != true &&
            snapshot.tunedFrequency == (patrol?.expected ?? run.dial) && snapshot.mode == run.mode
    }

    func tick(at now: Date, snapshot: RadioSnapshot, device: UInt32, busy: Bool, detector: WaterfallDetector,
              signals: [WaterfallSignal], hints: [UUID: HuntHint]) {
        guard running, let run = report else { return }
        let state: OvernightHealth
        if now.timeIntervalSince(run.through) > 2.5 { state = .interrupted }
        else if patrol?.clock.waiting == true { state = .waiting }
        else if patrol?.tuningSince != nil && (!snapshot.receiving || snapshot.tunedFrequency != patrol?.expected || snapshot.mode != run.mode) { state = .settling }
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
        if let owner {
            if let patrol { patrol.finish(hunt: owner, session: desk) }
            owner.notebook.finish(owner.discoverySource.key)
            report?.highlights = DiscoveryHighlight.select(run: run, windows: owner.notebook.windows, source: owner.discoverySource)
        }
        if patrol != nil || report?.patrol != nil { patrolEnabled = false }
        patrol = nil
        owner = nil
        desk = nil
        report?.completion = reason
        persist()
    }

    private func persist() {
        guard let report else { return }
        lastWrite = report.through
        if running {
            archive.checkpoint(report) { [weak self] message in self?.issue = "Checkpoint failed. " + message }
        } else {
            do {
                try archive.save(report)
                didFinish?(report)
            }
            catch { issue = "Couldn’t save the report. " + error.localizedDescription }
        }
    }
}
