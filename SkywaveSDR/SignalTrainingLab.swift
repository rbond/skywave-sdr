import CryptoKit
import Foundation

/// Partition complete reception nights, including every receiver that was
/// active together. A capture from the test night must never enter the fit.
struct SignalTrainingPlan: Sendable {
    typealias Example = SignalModelTrainer.Example

    struct Summary: Codable, Sendable, Equatable {
        let training: [String: Int]
        let testing: [String: Int]
        let nights: Int
        let reservedMorning: String?
        let fingerprint: Data
        // Older reports have only the full input fingerprint.
        let testFingerprint: Data?
        var trainCount: Int { training.values.reduce(0, +) }
        var testCount: Int { testing.values.reduce(0, +) }
    }

    let summary: Summary
    let training: [Example]
    let holdout: [Example]
    let unsupported: Int
    let scaleExcluded: Int
    let qualityExcluded: Int
    let unreviewed: Int

    init(items: [TrainingDataset.Item], runs: [OvernightSession]) {
        // Keep a run together even when its archive is missing or it crossed noon.
        var starts = [UUID: Date]()
        var pending = 0
        for item in items {
            let sample = item.sample
            if let id = sample.runID {
                starts[id] = min(starts[id] ?? sample.entry.date, sample.entry.date)
            }
            if sample.verdict == .pending { pending += 1 }
        }
        for run in runs { starts[run.id] = run.start }
        let mornings = starts.mapValues { OvernightSession.morning(for: $0) }
        var rows = [(id: UUID, morning: String, example: Example)]()
        var labels = 0, scales = 0, quality = 0
        for item in items where item.sample.verdict == .accepted {
            guard item.eligible, let image = item.waterfall else { quality += 1; continue }
            guard let label = SignalModelEvaluation.canonicalLabel(item.label) else { labels += 1; continue }
            let hz = image.effectiveBinHz
            guard SignalClassifier.supports(label, binHz: hz) else { scales += 1; continue }
            let morning = item.sample.runID.flatMap { mornings[$0] } ?? OvernightSession.morning(for: item.sample.entry.date)
            rows.append((item.id, morning, Example(label: label, image: image)))
        }
        rows.sort { $0.id.uuidString < $1.id.uuidString }
        let nights = Set(rows.map(\.morning))
        let reserved = nights.count > 1 ? nights.max() : nil
        var digest = SHA256(), testDigest = SHA256()
        var train = [Example](), test = [Example]()
        for row in rows {
            let image = row.example.image
            // Bind saved scores to the exact reviewed inputs and split without
            // keeping personal notes, locations or media in the report.
            let tag = "\(row.id)|\(row.morning)|\(row.example.label)|\(image.originalRows)|\(image.originalColumns)|\(image.effectiveBinHz)|"
            let header = Data(tag.utf8), pixels = Data(image.pixels)
            digest.update(data: header)
            digest.update(data: pixels)
            if row.morning == reserved {
                testDigest.update(data: header)
                testDigest.update(data: pixels)
                test.append(row.example)
            } else { train.append(row.example) }
        }
        self.training = train
        self.holdout = test
        self.summary = Summary(training: Dictionary(grouping: train, by: \.label).mapValues(\.count),
                               testing: Dictionary(grouping: test, by: \.label).mapValues(\.count),
                               nights: nights.count, reservedMorning: reserved, fingerprint: Data(digest.finalize()),
                               testFingerprint: test.isEmpty ? nil : Data(testDigest.finalize()))
        self.unreviewed = pending
        self.unsupported = labels
        self.scaleExcluded = scales
        self.qualityExcluded = quality
    }
}

struct SignalTrainingReport: Codable, Sendable {
    let created: Date
    let bundledVersion: String
    let candidateVersion: String
    let plan: SignalTrainingPlan.Summary
    let comparisons: [SignalModelTrainer.Comparison]
    let modelDigest: Data

    func matches(_ summary: SignalTrainingPlan.Summary) -> Bool {
        plan.fingerprint == summary.fingerprint && plan.training == summary.training &&
        plan.testing == summary.testing && plan.reservedMorning == summary.reservedMorning &&
        bundledVersion == SignalClassifier.version && candidateVersion == SignalModelTrainer.version
    }

    // Reject inconsistent or unbounded counts before adding or displaying
    // values from a report on disk. A bad report must not hide earlier runs.
    var isConsistent: Bool {
        // Experiments remain readable across a change of the model vocabulary.
        let labels = bundledVersion == "1.0" ? ["AM", "NFM", "WFM", "SSB", "FSK", "Carrier", "Other"]
            : SignalClassifier.families
        let outputs = Set(labels.dropLast() + ["Unknown"])
        for groups in [plan.training, plan.testing] {
            guard groups.allSatisfy({ labels.contains($0.key) && (1...TrainingStore.maximumSamples).contains($0.value) })
            else { return false }
        }
        guard modelDigest.count == 32, plan.fingerprint.count == 32, (plan.testFingerprint?.count ?? 32) == 32,
              !plan.training.isEmpty, (plan.nights == 1) == plan.testing.isEmpty,
              (plan.reservedMorning == nil) == plan.testing.isEmpty, plan.nights > 0,
              plan.trainCount + plan.testCount <= TrainingStore.maximumSamples else { return false }
        var expected: Set<String> = ["Held out", "Changed conditions"]
        if !plan.testing.isEmpty { expected.insert("Your captures") }
        let synthetic = Dictionary(uniqueKeysWithValues: labels.map { ($0, 200) })
        for pair in comparisons {
            let name = pair.bundled.name
            guard pair.candidate.name == name, expected.remove(name) != nil else { return false }
            let counts = name == "Your captures" ? plan.testing : synthetic
            for score in [pair.bundled, pair.candidate] {
                guard score.matrix.count == counts.count else { return false }
                for (family, row) in score.matrix {
                    guard let count = counts[family],
                          row.allSatisfy({ outputs.contains($0.key) && (0...count).contains($0.value) }),
                          row.values.reduce(0, +) == count else { return false }
                }
            }
        }
        return expected.isEmpty
    }

    struct Change {
        let accuracyPoints: Double?
        let controlsRejected: Int?
    }

    /// Synthetic test partitions are fixed for a given version. For real
    /// captures a matching date and class balance alone cannot prove identity.
    func change(in pair: SignalModelTrainer.Comparison, from previous: Self) -> Change? {
        let name = pair.bundled.name
        guard bundledVersion == previous.bundledVersion, candidateVersion == previous.candidateVersion,
              let old = previous.comparisons.first(where: { $0.bundled.name == name }),
              old.bundled.matrix == pair.bundled.matrix else { return nil }
        if name == "Your captures" {
            guard plan.reservedMorning == previous.plan.reservedMorning, plan.testing == previous.plan.testing,
                  plan.fingerprint == previous.plan.fingerprint ||
                    (plan.testFingerprint != nil && plan.testFingerprint == previous.plan.testFingerprint)
            else { return nil }
        }
        let now = pair.candidate, before = old.candidate
        let targets = now.count - now.controls
        return Change(accuracyPoints: targets == 0 ? nil : 100 * Double(now.correct - before.correct) / Double(targets),
                      controlsRejected: now.controls == 0 ? nil : now.rejectedControls - before.rejectedControls)
    }
}

/// A local experiment never writes into the application bundle. Publish the
/// model and its comparison together only after every evaluation succeeds.
actor SignalTrainingLab {
    static let shared = SignalTrainingLab()
    static let modelName = "SkywaveModulation-local.mlmodel"
    static let reportName = "Comparison.json"

    struct Saved: Sendable {
        let report: SignalTrainingReport
        let folder: URL
    }

    private let fm = FileManager.default

    func plan(items: [TrainingDataset.Item], runs: [OvernightSession]) -> SignalTrainingPlan {
        SignalTrainingPlan(items: items, runs: runs)
    }

    private func folders(in root: URL) throws -> [URL] {
        guard fm.fileExists(atPath: root.path) else { return [] }
        return try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .filter { $0.lastPathComponent.hasPrefix("Run-") }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    private func readReport(at folder: URL) throws -> Saved {
        let report = try JSONDecoder().decode(SignalTrainingReport.self,
            from: Data(contentsOf: folder.appendingPathComponent(Self.reportName)))
        guard report.isConsistent else { throw RadioError.message("The saved comparison is incomplete.") }
        return Saved(report: report, folder: folder)
    }

    func verify(_ saved: Saved) throws {
        let model = try Data(contentsOf: saved.folder.appendingPathComponent(Self.modelName), options: .mappedIfSafe)
        guard saved.report.modelDigest == Data(SHA256.hash(data: model)) else {
            throw RadioError.message("The saved model and comparison do not match. Run Train & compare again.")
        }
    }

    func latest(in root: URL) throws -> Saved? {
        guard let folder = try folders(in: root).first else { return nil }
        let saved = try readReport(at: folder)
        try verify(saved)
        return saved
    }

    struct History: Sendable {
        var runs = [Saved]()
        var unreadable = 0
    }

    // The picker needs only the small reports. Verify model bytes on demand
    // for the chosen run and the one it is being compared with.
    func history(in root: URL) throws -> History {
        var history = History()
        for folder in try folders(in: root) {
            try Task.checkCancellation()
            do { history.runs.append(try readReport(at: folder)) }
            catch { history.unreadable += 1 }
        }
        return history
    }

    func train(_ plan: SignalTrainingPlan, in root: URL, bundle: Bundle = .main,
               progress: @Sendable (String) -> Void) throws -> Saved {
        try Task.checkCancellation()
        guard !plan.training.isEmpty else {
            throw RadioError.message("Confirm a usable waterfall with a supported family before training.")
        }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let id = UUID().uuidString
        let staging = root.appendingPathComponent(".pending-" + id, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        let file = staging.appendingPathComponent(Self.modelName)
        let comparisons = try SignalModelTrainer.fit(training: plan.training, holdout: plan.holdout,
            bundle: bundle, destination: file, progress: progress)
        try Task.checkCancellation()
        let report = SignalTrainingReport(created: Date(), bundledVersion: SignalClassifier.version,
            candidateVersion: SignalModelTrainer.version, plan: plan.summary, comparisons: comparisons,
            modelDigest: Data(SHA256.hash(data: try Data(contentsOf: file))))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(to: staging.appendingPathComponent(Self.reportName), options: .atomic)
        let stamp = Int64(report.created.timeIntervalSince1970 * 1000)
        let folder = root.appendingPathComponent("Run-\(stamp)-\(id)", isDirectory: true)
        try Task.checkCancellation()
        try fm.moveItem(at: staging, to: folder)
        return Saved(report: report, folder: folder)
    }
}
