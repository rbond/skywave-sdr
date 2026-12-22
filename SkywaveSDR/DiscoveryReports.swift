import Foundation

extension OvernightSession {
    var receiverGroup: String { receiverKey ?? "legacy-\(device)-\(receiver)" }

    // A night is named for the morning that ends it. Local noon keeps
    // staggered starts on either side of midnight in the same report.
    var morning: String { Self.morning(for: start) }

    static func morning(for start: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let date = calendar.component(.hour, from: start) < 12
            ? start : calendar.date(byAdding: .day, value: 1, to: start) ?? start
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

struct DiscoverySummary: Sendable {
    struct Entry: Identifiable, Sendable {
        let run: OvernightSession
        let signal: OvernightSignal
        var id: String { run.id.uuidString + "-\(signal.frequency)" }
    }

    // The latest live session always supersedes its on-disk checkpoint.
    // Orphaned checkpoints can be reviewed even with the radio unplugged.
    static func archived(_ rows: [OvernightSession]) -> [UUID: OvernightSession] {
        var result = [UUID: OvernightSession]()
        for var run in rows {
            if run.completion == nil { run.completion = "Interrupted · Last checkpoint" }
            result[run.id] = run
        }
        return result
    }

    let morning: String
    let runs: [OvernightSession]
    let monitors: [BackgroundMonitorRun]
    let inboxCounts: [UUID: Int]
    var sessions: Int { runs.count + monitors.count }
    var receivers: Int { Set(runs.map(\.receiverGroup)).union(monitors.map(\.receiverID)).count }
    var frequencies: Int {
        var values = Set(runs.flatMap { $0.signals.keys })
        for run in monitors { values.formUnion(run.signals.lazy.map(\.frequency)) }
        return values.count
    }
    var elapsed: Double {
        runs.reduce(0) { $0 + $1.expectedSeconds } + monitors.reduce(0) { $0 + $1.reportElapsed }
    }
    var covered: Double {
        runs.reduce(0) { $0 + $1.covered } + monitors.reduce(0) { $0 + $1.covered }
    }
    var coverage: Double { elapsed > 0 ? min(100, 100 * covered / elapsed) : 0 }
    var interruptions: Int { runs.reduce(0) { $0 + $1.gapCount } + monitors.reduce(0) { $0 + $1.gaps } }
    var clips: Int {
        let journal = runs.reduce(0) { $0 + $1.clips } + monitors.reduce(0) { $0 + ($1.journalClipCount ?? 0) }
        return journal + inboxCounts.values.reduce(0, +)
    }
    var traces: Int {
        runs.reduce(0) { $0 + $1.traces } + monitors.reduce(0) { $0 + ($1.journalIDs?.count ?? 0) }
    }
    var ranked: [Entry] {
        runs.flatMap { run in run.signals.values.map { Entry(run: run, signal: $0) } }
            .sorted { left, right in
                if left.signal.duration != right.signal.duration { return left.signal.duration > right.signal.duration }
                if left.signal.peak != right.signal.peak { return left.signal.peak > right.signal.peak }
                return left.id < right.id
            }
    }

    init(_ runs: [OvernightSession], morning: String, receiver: String? = nil,
         monitors: [BackgroundMonitorRun] = [], inbox: [TransmissionClip] = []) {
        self.morning = morning
        self.runs = runs.filter { $0.morning == morning && (receiver == nil || $0.receiverGroup == receiver) }
            .sorted { $0.start < $1.start }
        self.monitors = monitors.filter { $0.morning == morning && (receiver == nil || $0.receiverID == receiver) }
            .sorted { $0.start < $1.start }
        // Clips are opt-in, removable, and can outlive the associated run. Older
        // clips lack a run ID, so never attribute them by time or frequency.
        let ids = Set(self.monitors.map(\.id))
        var counts = [UUID: Int]()
        for clip in inbox {
            if let id = clip.monitorRunID, ids.contains(id) { counts[id, default: 0] += 1 }
        }
        inboxCounts = counts
    }

    var text: String {
        var lines = ["Skywave SDR · Combined morning report · " + morning,
            "\(receivers) receivers · \(sessions) sessions · \(frequencies) distinct frequency groups",
            String(format: "%.1f%% coverage across receivers", coverage) +
                " · \(OvernightSession.duration(covered)) monitored receiver time · \(OvernightSession.duration(elapsed - covered)) missing",
            "\(clips) recordings · \(traces) waterfall saves",
            "Simultaneous monitoring contributes time for each receiver. Matching frequencies count once in the total."]
        if !monitors.isEmpty { lines += monitoringLines }
        if !runs.isEmpty {
            lines += ["", "Receiver\tAntenna and location\tSession start UTC\tFrequency\tObserved\tAppearances\tPeak above noise\tActivity confidence\tUnconfirmed suggestion"]
        }
        for entry in ranked {
            let signal = entry.signal
            let label = signal.station ?? signal.context ?? signal.suggestion ?? "Unknown"
            lines.append([entry.run.receiver, entry.run.setup?.label ?? "Unassigned", SignalDiscovery.utc(entry.run.start), SignalReference.hz(Double(signal.frequency)),
                          OvernightSession.duration(signal.duration), String(signal.appearances),
                          String(format: "%.1f dB", signal.peak), signal.confidence, label].joined(separator: "\t"))
        }
        for run in runs { lines += ["", "────────────────", run.summary] }
        return lines.joined(separator: "\n")
    }
}

/// Individual JSON files remain authoritative. Rebuild the combined text on
/// the archive queue after a session finishes, including any late journal saves.
final class DiscoveryReports: Sendable {
    let root: URL
    private let queue = DispatchQueue(label: "skywave.discovery.reports", qos: .utility)
    var folder: URL { root.appending(path: "Overnight/Combined") }
    init(root: URL) { self.root = root }

    func archiveFiles() throws -> [URL] {
        let fm = FileManager.default
        let receivers = root.appendingPathComponent("Receivers")
        var dirs = [root.appendingPathComponent("Overnight")]
        if fm.fileExists(atPath: receivers.path) {
            dirs += try fm.contentsOfDirectory(at: receivers, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
                .map { $0.appendingPathComponent("Overnight") }
        }
        var files = [URL]()
        for dir in dirs where fm.fileExists(atPath: dir.path) {
            for file in try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
                where file.pathExtension == "json" && UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil {
                files.append(file)
            }
        }
        return files
    }

    private func read() throws -> [OvernightSession] {
        var results = [UUID: OvernightSession]()
        for file in try archiveFiles() {
            guard let data = try? Data(contentsOf: file),
                  let run = try? JSONDecoder().decode(OvernightSession.self, from: data) else { continue }
            results[run.id] = run
        }
        return Array(results.values)
    }

    func history() async throws -> [OvernightSession] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in continuation.resume(with: Result { try read() }) }
        }
    }

    func finished(_ run: OvernightSession, failure: @escaping @MainActor @Sendable (String) -> Void) {
        queue.async { [self] in
            do {
                HistoricalProfiles.writes.lock()
                defer { HistoricalProfiles.writes.unlock() }
                let complete = try read().filter { $0.completion != nil }
                let report = DiscoverySummary(complete, morning: run.morning)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let destination = folder.appendingPathComponent(run.morning + ".txt")
                try Data(report.text.utf8).write(to: destination, options: .atomic)
            } catch {
                let message = error.localizedDescription
                Task { @MainActor in failure(message) }
            }
        }
    }

    func waitForWrites() { queue.sync {} }
}
