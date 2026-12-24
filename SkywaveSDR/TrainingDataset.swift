import Foundation

extension TrainingWaterfall {
    static func prepare(_ input: [[Float]], measurements: SignalMeasurements,
                        confirmedControl: Bool = false) throws -> TrainingWaterfall {
        guard let width = input.first?.count, width > 0 else { throw Issue.dimensions }
        guard !measurements.clipped else { throw Issue.clipped }
        let span = measurements.upper - measurements.lower
        let binHz = span / Double(width)
        guard measurements.seconds.isFinite, measurements.seconds >= 0,
              measurements.margin?.isFinite != false,
              measurements.width.map({ $0 > 0 && $0 <= span }) ?? true,
              measurements.waterfallBinHz.map({ $0 > 0 && $0 <= binHz * 1.000001 }) ?? true else {
            throw Issue.measurements
        }
        return try prepare(input, binHz: binHz, confirmedControl: confirmedControl)
    }
}

/// A read-only snapshot. A decoder setting, schedule hit or journal suggestion
/// is never a class. Rejected labels are negative feedback about that label only.
struct TrainingDataset: Sendable {
    struct Group: Hashable, Sendable {
        let session: String
        let frequency: UInt32
    }

    struct Item: Identifiable, Sendable {
        let sample: TrainingSample
        let waterfall: TrainingWaterfall?
        let audio: Bool
        let iq: Bool
        let problem: String?
        var exclusion: String?
        var fileStamps: TrainingStore.FileStamps?
        var id: UUID { sample.id }
        var group: Group {
            let entry = sample.entry
            let session = sample.runID?.uuidString ?? String(entry.date.ISO8601Format().prefix(10))
            let hz = min(Double(UInt32.max), max(0, entry.frequency.rounded()))
            return Group(session: session, frequency: entry.bookmark?.group ?? UInt32(hz))
        }
        var label: String {
            sample.label.split(whereSeparator: \.isWhitespace).joined(separator: " ").uppercased()
        }
        var resolved: Bool { sample.entry.measurements.width != nil }
        var mediaIssue: Bool { (sample.audioBytes > 0 && !audio) || (sample.iqBytes > 0 && !iq) }
        var confirmed: Bool { sample.verdict == .accepted && !label.isEmpty }
        var eligible: Bool { confirmed && waterfall != nil && exclusion == nil }
        var warning: String? {
            if sample.verdict == .pending, problem == TrainingWaterfall.Issue.lowContrast.rawValue {
                return "Low contrast. If you can verify noise or interference, choose Family → Noise / interference, then Confirmed and Save review. Leave uncertain captures unreviewed."
            }
            if let problem { return problem }
            if let exclusion { return exclusion }
            if sample.verdict == .accepted && label.isEmpty { return "Missing classification" }
            if mediaIssue { return "Check optional audio or I/Q files" }
            if !resolved { return "Width unresolved" }
            return nil
        }

        // Pick clear traces first. No ranking score implies a class probability.
        static func preferred(_ a: Self, _ b: Self) -> Bool {
            if a.resolved != b.resolved { return a.resolved }
            let x = a.sample.entry.measurements.margin ?? -.infinity
            let y = b.sample.entry.measurements.margin ?? -.infinity
            if x != y { return x > y }
            if a.sample.entry.date != b.sample.entry.date { return a.sample.entry.date > b.sample.entry.date }
            return a.id.uuidString < b.id.uuidString
        }
    }

    let items: [Item]
    let unreadable: Int
    let bytes: Int

    init(items: [Item], unreadable: Int = 0, bytes: Int = 0) {
        self.unreadable = unreadable
        self.bytes = bytes
        var assessed = items
        let candidates = items.indices.filter { items[$0].confirmed && items[$0].waterfall != nil }
        // Group by the existing channel and receiver run, or UTC day for manual
        // captures. Independently catch duplicate model inputs across sessions.
        let groups = Dictionary(grouping: candidates) { items[$0].group }
        let inputs = Dictionary(grouping: candidates) { items[$0].waterfall!.pixels }
        for bucket in Array(groups.values) + Array(inputs.values) where bucket.count > 1 {
            let labels = Set(bucket.map { index in
                let label = items[index].label
                return SignalModelEvaluation.canonicalLabel(label) == "Other" ? SignalModelEvaluation.controlLabel : label
            })
            if labels.count > 1 {
                for i in bucket { assessed[i].exclusion = "Conflicting confirmed labels" }
            }
        }
        var seenGroups = Set<Group>(), seenInputs = Set<[UInt8]>()
        for index in candidates.sorted(by: { Item.preferred(items[$0], items[$1]) }) {
            let item = items[index]
            guard assessed[index].exclusion == nil, let pixels = item.waterfall?.pixels else { continue }
            if seenGroups.contains(item.group) || seenInputs.contains(pixels) {
                assessed[index].exclusion = "Repeat held out of export"
            } else {
                seenGroups.insert(item.group)
                seenInputs.insert(pixels)
            }
        }
        self.items = assessed
    }

    /// One pending example per unrepresented session and frequency. A rejection
    /// does not silently label or reject the remaining captures in that group.
    static func reviewQueue(_ items: [Item]) -> [Item] {
        var seen = Set(items.filter { $0.confirmed && $0.waterfall != nil }.map(\.group))
        let pending = items.filter { $0.sample.verdict == .pending && $0.waterfall != nil }
        return pending.sorted(by: Item.preferred).filter { seen.insert($0.group).inserted }
    }

    struct Package: Codable {
        struct Example: Codable {
            let id: UUID
            let label: String
            let sessionGroup: String
            let frequencyGroupHz: UInt32
            let originalColumns: Int
            let originalRows: Int
            let binHz: Double
            let widthHz: Double?
            let pixels: [UInt8]
            var confirmedByDecoder: String? = nil
        }
        let schema: Int
        let rows: Int
        let columns: Int
        let orientation: String
        let examples: [Example]
    }

    func package(only ids: Set<UUID>? = nil) throws -> Package {
        let examples = items.compactMap { item -> Package.Example? in
            guard item.eligible, ids?.contains(item.id) != false, let image = item.waterfall else { return nil }
            return Package.Example(id: item.id, label: item.label, sessionGroup: item.group.session,
                frequencyGroupHz: item.group.frequency, originalColumns: image.originalColumns,
                originalRows: image.originalRows, binHz: image.effectiveBinHz,
                widthHz: item.sample.entry.measurements.width, pixels: image.pixels,
                confirmedByDecoder: item.sample.isDecoderConfirmed ? item.sample.decoderValidation?.mode : nil)
        }.sorted { $0.id.uuidString < $1.id.uuidString }
        guard !examples.isEmpty else { throw RadioError.message("No confirmed, usable waterfalls to export.") }
        return Package(schema: 1, rows: TrainingWaterfall.rows, columns: TrainingWaterfall.columns,
            orientation: "Row-major, newest first, increasing frequency, relative power 0–255", examples: examples)
    }
}

extension TrainingStore {
    // A review or a new capture changes only a few items. Reuse validated
    // crops from the open window while all their files still match. Rebuild
    // group exclusions across the entire set even if only one label changed.
    // Manual refresh, export and training omit the snapshot to reread files.
    func assess(reusing previous: TrainingDataset? = nil) throws -> TrainingDataset {
        let prior = Dictionary(uniqueKeysWithValues: (previous?.items ?? []).map { ($0.id, $0) })
        var items = [TrainingDataset.Item]()
        var unreadable = 0
        let bytes = try visitSamples(stamps: true) { id, dir, stamps in
            if let stamps, var cached = prior[id], cached.fileStamps == stamps {
                cached.exclusion = nil
                items.append(cached)
                return
            }
            guard let sample = readSample(id, at: dir) else { unreadable += 1; return }
            let audio = Self.validAudio(dir.appendingPathComponent("Audio.wav"), bytes: sample.audioBytes)
            let iq = sample.iqBytes > 0 && sample.iqBytes <= TrainingTap.iqLimit && sample.iqBytes.isMultiple(of: 2) &&
                Self.fileSize(dir.appendingPathComponent("Capture.cu8")) == sample.iqBytes
            let (image, problem) = reviewedWaterfall(for: sample, in: dir)
            items.append(TrainingDataset.Item(sample: sample, waterfall: image, audio: audio, iq: iq,
                                              problem: problem, fileStamps: stamps))
        }
        items.sort { $0.sample.entry.date > $1.sample.entry.date }
        return TrainingDataset(items: items, unreadable: unreadable, bytes: bytes)
    }

    // The training library and the overnight report apply the same checks.
    // Raw capture files remain unchanged when the reviewer changes a label.
    func reviewedWaterfall(for sample: TrainingSample, in dir: URL) -> (TrainingWaterfall?, String?) {
        let file = dir.appendingPathComponent("Waterfall.json")
        do {
            guard let count = Self.fileSize(file), (1...2_000_000).contains(count) else {
                throw RadioError.message("Missing or invalid waterfall")
            }
            let rows = try JSONDecoder().decode([[Float]].self, from: Data(contentsOf: file))
            let control = sample.verdict == .accepted && SignalModelEvaluation.canonicalLabel(sample.label) == "Other"
            let image = try TrainingWaterfall.prepare(rows, measurements: sample.entry.measurements, confirmedControl: control)
            return (image, nil)
        } catch {
            return (nil, (error as? TrainingWaterfall.Issue)?.rawValue ?? "Missing or unreadable waterfall")
        }
    }

    private static func fileSize(_ url: URL) -> Int? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
        return values.fileSize
    }

    // TrainingTap always writes a 44-byte header and 16-bit stereo frames.
    private static func validAudio(_ url: URL, bytes: Int) -> Bool {
        guard (48...600_000).contains(bytes), bytes.isMultiple(of: 4), fileSize(url) == bytes,
              let data = try? Data(contentsOf: url), data.count == bytes else { return false }
        return data.starts(with: "RIFF".utf8) && data[8..<16].elementsEqual("WAVEfmt ".utf8) &&
            data[36..<40].elementsEqual("data".utf8) && data.withUnsafeBytes {
                UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 40, as: UInt32.self)) == bytes - 44
            }
    }

    // Re-read reviews and media at export, including any changes from another window.
    func exportDataset(to url: URL, only ids: Set<UUID>? = nil) throws -> Int {
        let packet = try assess().package(only: ids)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try encoder.encode(packet).write(to: url, options: .atomic)
        return packet.examples.count
    }
}
