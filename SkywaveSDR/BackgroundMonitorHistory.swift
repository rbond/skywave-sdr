import Combine
import Foundation

struct BackgroundMonitorHit: Identifiable, Codable, Sendable {
    let frequency: UInt32
    let mode: ReceiverMode
    let first: Date
    var last: Date
    var peak: Float?
    var count: Int
    var name: String?

    var id: PinnedStation.ID { .init(frequency: frequency, mode: mode) }
}

private enum SavedMonitorCapture {
    case journal(id: UUID, audio: Bool)
    case training(preview: Bool, decoded: Bool)
}

/// A session keeps the actual receiving setup and plan settings, even after
/// the plan is edited or deleted. Only the Discovery key goes into history.
struct BackgroundMonitorRun: Identifiable, Codable, Sendable {
    var id = UUID()
    let planID: UUID
    let name: String
    let receiverID: String
    let receiverName: String
    let setup: DiscoverySetup
    let isBandDiscovery: Bool
    let start: Date
    var through: Date
    var completion: String?
    var covered: TimeInterval = 0
    var checks = 0
    var position = 1
    let total: Int
    var visited = Set<Int>()
    var cycles = 0
    var frequency: UInt32
    var mode: ReceiverMode
    var lower: UInt32?
    var upper: UInt32?
    let ranges: [ActivityMonitorRange]
    let notify: Bool
    let recordAudio: Bool
    let threshold: Float
    var gaps = 0
    var signals = [BackgroundMonitorHit]()
    var truncated = false
    var startedBy: String?
    // Older runs have only totals. Don't invent a timeline or capture links.
    var listenAlong: Bool?
    var coverage: MonitorCoverage?
    var journalIDs: [UUID]?
    var journalClipCount: Int?
    var trainingCount: Int?
    // Missing on older sessions. New sessions count only saved off-dial WAVs.
    var trainingPreviewCount: Int? = 0
    var decoderSampleCount: Int? = 0
    // One entry per affected RF center, never one per detector frame.
    var dcSpikeChecks: [UInt32: Int]?
    var dcShift: MonitorDCShift?

    fileprivate mutating func savedCapture(_ capture: SavedMonitorCapture) {
        switch capture {
        case let .journal(journalID, audio):
            guard journalIDs?.contains(journalID) != true else { return }
            if journalIDs == nil { journalIDs = [] }
            journalIDs?.append(journalID)
            if audio { journalClipCount = (journalClipCount ?? 0) + 1 }
        case let .training(preview, decoded):
            if decoded { decoderSampleCount = (decoderSampleCount ?? 0) + 1 }
            trainingCount = (trainingCount ?? 0) + 1
            if preview { trainingPreviewCount = (trainingPreviewCount ?? 0) + 1 }
        }
    }

    fileprivate func canMergeFailure(_ next: Self) -> Bool {
        checks == 0 && covered == 0 && next.covered == 0 && gaps > 0 && completion == next.completion &&
        name == next.name && receiverID == next.receiverID && setup == next.setup &&
        isBandDiscovery == next.isBandDiscovery && frequency == next.frequency && mode == next.mode &&
        total == next.total && ranges == next.ranges && threshold == next.threshold &&
        recordAudio == next.recordAudio && notify == next.notify && listenAlong == next.listenAlong &&
        (0...60).contains(next.start.timeIntervalSince(through)) && Calendar.current.isDate(start, inSameDayAs: next.start)
    }
}

/// Serialize checkpoints, final writes and expiry so an older checkpoint
/// cannot replace a completed session. A crash leaves a readable partial run.
private final class MonitorArchive: Sendable {
    let folder: URL
    let queue = DispatchQueue(label: "skywave.monitor.sessions", qos: .utility)

    init(root: URL) { folder = root.appendingPathComponent("BackgroundMonitoring") }
    private func file(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".plist") }

    func read() async throws -> ([BackgroundMonitorRun], Int) {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                continuation.resume(with: Result {
                    let fm = FileManager.default
                    guard fm.fileExists(atPath: folder.path) else { return ([], 0) }
                    let urls = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                    let decoder = PropertyListDecoder()
                    var records = [BackgroundMonitorRun]()
                    var skipped = 0
                    for url in urls where url.pathExtension == "plist" {
                        guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { continue }
                        guard let data = try? Data(contentsOf: url),
                              var run = try? decoder.decode(BackgroundMonitorRun.self, from: data),
                              run.id == id else { skipped += 1; continue }
                        if run.completion == nil {
                            run.completion = "Interrupted · Last checkpoint"
                            run.gaps += 1
                        }
                        records.append(run)
                    }
                    return (records, skipped)
                })
            }
        }
    }

    func update(_ run: BackgroundMonitorRun? = nil, removing ids: [UUID] = [],
                failure: @escaping @MainActor @Sendable (String) -> Void) {
        queue.async { [self] in
            do {
                if let run {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let encoder = PropertyListEncoder()
                    encoder.outputFormat = .binary
                    try encoder.encode(run).write(to: file(run.id), options: .atomic)
                }
                for id in ids where FileManager.default.fileExists(atPath: file(id).path) {
                    try FileManager.default.removeItem(at: file(id))
                }
            } catch {
                let detail = error.localizedDescription
                Task { @MainActor in failure(detail) }
            }
        }
    }
}

@MainActor final class BackgroundMonitorStore: ObservableObject {
    @Published private(set) var live = [UUID: BackgroundMonitorRun]()
    @Published private(set) var completed = [BackgroundMonitorRun]()
    @Published private(set) var issue: String?
    private let archive: MonitorArchive
    private let preferences: UserDefaults
    private var loading: Task<Void, Never>?
    private var loaded = false

    init(root: URL, preferences: UserDefaults) {
        archive = MonitorArchive(root: root)
        self.preferences = preferences
    }

    func load() async {
        if loaded { prune(); return }
        if loading == nil {
            loading = Task {
                defer { loading = nil }
                do {
                    let (saved, skipped) = try await archive.read()
                    // A receiver can already have started during the disk read.
                    let known = Set(completed.map(\.id) + live.values.map(\.id))
                    completed += saved.filter { !known.contains($0.id) }
                    completed.sort { $0.through > $1.through }
                    loaded = true
                    if skipped > 0 { issue = "Couldn’t read \(skipped) saved monitoring session(s)." }
                    prune()
                } catch { issue = error.localizedDescription }
            }
        }
        await loading?.value
    }

    func prune() {
        let cutoff = ChannelActivityLog.retentionStart(retention: .current(preferences))
        let expired = completed.drop(while: { $0.through >= cutoff })
        guard !expired.isEmpty else { return }
        let ids = expired.map(\.id)
        completed.removeLast(ids.count)
        archive.update(removing: ids) { [weak self] in self?.issue = $0 }
    }

    func publish(_ run: BackgroundMonitorRun, checkpoint: Bool) {
        if run.completion == nil {
            live[run.planID] = run
        } else {
            live.removeValue(forKey: run.planID)
            // A driver can report a device that fails to open for hours.
            // Collapse consecutive empty retries into one interruption record.
            if run.checks == 0, run.gaps > 0,
               let previous = completed.firstIndex(where: { $0.planID == run.planID }),
               completed[previous].canMergeFailure(run) {
                var failure = completed.remove(at: previous)
                failure.coverage?.interrupt(from: run.start, until: run.through, reason: run.completion ?? "Interrupted")
                failure.through = run.through
                failure.gaps += run.gaps
                completed.insert(failure, at: completed.firstIndex { $0.through < failure.through } ?? completed.endIndex)
                archive.update(failure, removing: [run.id]) { [weak self] in self?.issue = $0 }
                return
            }
            let index = completed.firstIndex { $0.through < run.through } ?? completed.endIndex
            completed.insert(run, at: index)
        }
        if checkpoint || run.completion != nil {
            archive.update(run) { [weak self] in self?.issue = $0 }
            prune()
        }
    }

    // Journal and training writes can finish after a pause or profile switch.
    // Only update the original run. A late save must never restore expired history.
    fileprivate func savedCapture(_ capture: SavedMonitorCapture, runID: UUID) {
        guard let index = completed.firstIndex(where: { $0.id == runID }) else { return }
        completed[index].savedCapture(capture)
        archive.update(completed[index]) { [weak self] in self?.issue = $0 }
    }

    func drain() async {
        await loading?.value
        await withCheckedContinuation { continuation in
            archive.queue.async { continuation.resume() }
        }
    }

    func waitForWrites() { archive.queue.sync {} }
}

/// One recorder per reserved SDR. Keep measurements local until publishing
/// progress, and never count retunes, settling or stale samples as coverage.
@MainActor final class BackgroundMonitorRecorder {
    private let store: BackgroundMonitorStore
    private let notebook: DiscoveryNotebook
    private(set) var run: BackgroundMonitorRun
    private var indices = [PinnedStation.ID: Int]()
    private var lastPublish = ContinuousClock.now
    private var lastSave = ContinuousClock.now
    private var measured = false
    private var detected = false
    private var interrupted = false
    private var bandIndex: Int?
    private var enteringBand = false

    init(store: BackgroundMonitorStore, session: RadioSession, plan: ActivityMonitorPlan, device: RadioDevice, first: PinnedStation, total: Int) {
        self.store = store
        notebook = session.discoveryFleet.notebook
        let setup = session.discoveryFleet.receptionProfile(for: device, cached: nil).setup
        let now = Date()
        run = BackgroundMonitorRun(planID: plan.id, name: plan.name, receiverID: device.discoveryKey,
            receiverName: device.discoveryLabel, setup: setup, isBandDiscovery: plan.isBandDiscovery,
            start: now, through: now, total: total, frequency: first.frequency, mode: first.mode,
            ranges: plan.ranges, notify: plan.notify, recordAudio: plan.recordAudio, threshold: plan.threshold)
        run.startedBy = plan.startedBy
        run.listenAlong = plan.listenAlong == true
        run.coverage = MonitorCoverage(start: now, ranges: plan.isBandDiscovery ? plan.ranges : [])
        store.publish(run, checkpoint: true)
    }

    func begin(_ station: PinnedStation, position: Int, range: SpectrumRange?) {
        // Adjacent slices of one requested range form one patrol visit.
        if let range {
            let index = run.ranges.firstIndex { $0.mode == station.mode && $0.lower <= range.lower && range.upper <= $0.upper }
            enteringBand = enteringBand || index != bandIndex || position <= run.position
            bandIndex = index
        }
        run.position = position
        run.frequency = station.frequency
        run.mode = station.mode
        run.lower = range?.lower
        run.upper = range?.upper
        measured = false
        detected = false
        interrupted = false
        store.publish(run, checkpoint: false)
    }

    /// Split continuous sessions every 24 hours and when the antenna/site changes.
    /// Return true so the caller also resets its interval and detector state.
    func splitIfNeeded(setup: DiscoverySetup, at now: Date) -> Bool {
        let changed = run.setup != setup
        guard changed || now.timeIntervalSince(run.start) >= 86400 else { return false }
        finish(changed ? "Profile changed" : "Continued in next session", at: now)
        run = BackgroundMonitorRun(planID: run.planID, name: run.name, receiverID: run.receiverID,
            receiverName: run.receiverName, setup: setup, isBandDiscovery: run.isBandDiscovery,
            start: now, through: now, position: run.position, total: run.total, frequency: run.frequency,
            mode: run.mode, lower: run.lower, upper: run.upper, ranges: run.ranges, notify: run.notify,
            recordAudio: run.recordAudio, threshold: run.threshold, startedBy: run.startedBy,
            listenAlong: run.listenAlong, coverage: MonitorCoverage(start: now, ranges: run.isBandDiscovery ? run.ranges : []))
        enteringBand = bandIndex != nil
        indices.removeAll()
        measured = false
        detected = false
        interrupted = false
        lastSave = .now
        store.publish(run, checkpoint: true)
        return true
    }

    func interval(_ period: DateInterval?, valid: Bool, at now: Date, noise: Float? = nil, active: Bool? = nil) {
        let previous = run.through
        run.through = now
        if let period {
            run.covered += period.duration
            run.coverage?.measure(period, noise: noise, active: active)
            if let bandIndex {
                if enteringBand { run.coverage?.bands[bandIndex].visits += 1 }
                enteringBand = false
                run.coverage?.bands[bandIndex].covered += period.duration
            }
            interrupted = false
            if !run.isBandDiscovery && !measured {
                check()
                measured = true
            }
        } else if !valid || measured || interrupted {
            if !interrupted { run.gaps += 1 }
            run.coverage?.interrupt(from: previous, until: now, reason: valid ? "No fresh samples" : "Unreliable reading",
                                    continuing: interrupted)
            interrupted = true
        }
        if run.isBandDiscovery && period != nil { measured = true }
    }

    private func check() {
        run.checks += 1
        run.visited.insert(run.position)
    }

    func channelHit(_ station: PinnedStation, margin: Float?, at date: Date) {
        hit(station.id, name: station.name == run.name ? nil : station.name,
            peak: margin, at: date, increment: !detected)
        detected = true
    }

    func movedCenter(from original: UInt32, to station: PinnedStation) {
        // The first fresh frame establishes a new interval. This is still
        // the same band visit, with no interruption in receiver service.
        measured = false
        interrupted = false
        run.frequency = station.frequency
        run.dcShift = MonitorDCShift(original: original, shifted: station.frequency + station.mode.tunerOffset)
        store.publish(run, checkpoint: true)
    }

    func bandCheck(_ readings: [UInt32: DiscoveryReading], at date: Date, spike: UInt32? = nil) {
        if let spike {
            if run.dcShift?.shifted == spike {
                // The new center is outside the monitored band. Its line
                // corroborates the shift, but isn't an additional missed check.
                run.dcShift?.followed = true
            } else if let lower = run.lower, let upper = run.upper, lower <= spike, spike <= upper {
                if run.dcSpikeChecks == nil { run.dcSpikeChecks = [:] }
                run.dcSpikeChecks?[spike, default: 0] += 1
            }
        }
        check()
        run.coverage?.check(at: date, bandIndex: bandIndex, detected: readings.values.contains(where: \.visible))
        for (hz, value) in readings where value.visible {
            hit(.init(frequency: hz, mode: run.mode), name: value.station,
                peak: Float(value.margin), at: date, increment: true)
        }
    }

    private func hit(_ id: PinnedStation.ID, name: String?, peak: Float?, at date: Date, increment: Bool) {
        let margin = peak.flatMap { $0.isFinite ? $0 : nil }
        if let i = indices[id] {
            run.signals[i].last = date
            if let margin { run.signals[i].peak = max(run.signals[i].peak ?? margin, margin) }
            if increment { run.signals[i].count += 1 }
            if let name { run.signals[i].name = name }
        } else if run.signals.count < 2048 {
            indices[id] = run.signals.count
            run.signals.append(.init(frequency: id.frequency, mode: id.mode, first: date,
                                     last: date, peak: margin, count: 1, name: name))
        } else { run.truncated = true }
    }

    func completedCycle() { run.cycles += 1 }

    func savedTrainingSample(_ sample: TrainingSample) {
        guard let runID = sample.runID else { return }
        // TrainingTap supplies a preview frequency only for a nonempty off-dial recording.
        savedCapture(.training(preview: sample.previewFrequency != nil && sample.audioBytes > 0, decoded: sample.isDecoderConfirmed), runID: runID)
    }

    func savedCapture(runID: UUID, journalID: UUID, audio: Bool = false) {
        savedCapture(.journal(id: journalID, audio: audio), runID: runID)
    }

    private func savedCapture(_ capture: SavedMonitorCapture, runID: UUID) {
        if run.id == runID && run.completion == nil {
            run.savedCapture(capture)
            store.publish(run, checkpoint: true)
        } else {
            store.savedCapture(capture, runID: runID)
        }
    }

    func publish() {
        let now = ContinuousClock.now
        guard now - lastPublish >= .seconds(1) else { return }
        lastPublish = now
        let checkpoint = now - lastSave >= .seconds(60)
        if checkpoint { lastSave = now }
        store.publish(run, checkpoint: checkpoint)
    }

    func finish(_ reason: String, interrupted: Bool = false, at now: Date = .now) {
        if run.isBandDiscovery { notebook.finishMonitoring(run.id) }
        if interrupted {
            run.gaps += 1
            run.coverage?.interrupt(from: run.through, until: now, reason: reason)
        }
        run.through = max(run.through, now)
        let highlights = MonitorCoverage.highlights(for: run, windows: notebook.windows, history: store.completed)
        run.coverage?.highlights = highlights
        run.completion = reason
        store.publish(run, checkpoint: true)
    }
}
