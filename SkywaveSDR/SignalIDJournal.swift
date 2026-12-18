import Foundation
import ImageIO

struct SignalDiscovery: Codable, Identifiable, Sendable {
    enum Status: String, Codable, CaseIterable {
        case unknown = "Unidentified", possible = "Tentative", confirmed = "Confirmed"
    }
    let id: UUID
    var title: String
    var status = Status.unknown
    var notes = ""
    var setup: DiscoverySetup?
    var bookmark: DiscoveryBookmark?
    var dx: DXReport?
    let date: Date
    let recording: SignalRecordingInfo?
    let receiver, antenna: String
    let mode: ReceiverMode?
    let frequency: Double
    let dial: UInt32
    let filter: Int?
    let suggestions: [String]
    var measurements: SignalMeasurements

    init(target: SignalObservation, measurements: SignalMeasurements, filter: Int?, suggestions: [String]) {
        id = UUID()
        title = target.recording?.name ?? "\(target.frequencyLabel) \(target.mode)"
        date = target.capturedAt
        recording = target.recording
        receiver = target.receiverName
        antenna = target.antenna
        mode = recording == nil ? target.snapshot.mode : nil
        frequency = target.frequency
        dial = target.snapshot.tunedFrequency
        self.filter = filter
        self.suggestions = Array(suggestions.prefix(8))
        self.measurements = measurements
        self.measurements.rows = []
        if measurements.rows.isEmpty {
            self.measurements.lower = target.span.lowerBound
            self.measurements.upper = target.span.upperBound
        }
    }

    var observation: SignalObservation {
        var snapshot = RadioSnapshot()
        snapshot.tunedFrequency = dial
        if let mode {
            snapshot.mode = mode
            snapshot.inputRate = mode.radioRate
            snapshot.tunerOffset = mode.tunerOffset
        }
        return SignalObservation(snapshot: snapshot, rows: [], frequency: frequency, frozen: false, device: 0,
            generation: nil, capturedAt: date, receiverName: receiver, antenna: antenna, recording: recording, savedID: id)
    }

    func resembles(_ target: SignalObservation, _ current: SignalMeasurements) -> Bool {
        guard id != target.savedID, frequency > 0, target.frequency > 0,
              observation.mode == target.mode, abs(frequency - target.frequency) <= 1_000 else { return false }
        if let a = current.width, let b = measurements.width, (target.recording == nil) == (recording == nil) {
            return a > 0 && b > 0 && abs(log2(a / b)) < 1
        }
        return true
    }

    static func utc(_ date: Date) -> String {
        String(date.ISO8601Format().prefix(19)).replacingOccurrences(of: "T", with: " ") + " UTC"
    }
}

struct SignalDiscoveryMedia: Codable, Sendable {
    var rows: [[Float]]
    var clip: Data?

    init(target: SignalObservation, measurements: SignalMeasurements, clip: Data?) {
        self.clip = clip
        rows = measurements.rows
        if rows.isEmpty, !target.rows.isEmpty {
            // Save just the inspected slice of history, not the entire receiver bandwidth.
            let range = target.normalized
            rows = target.rows.prefix(100).compactMap { row in
                let low = Int(range.lowerBound * Double(row.count))
                let end = min(row.count, Int(ceil(range.upperBound * Double(row.count))))
                guard low < end else { return nil }
                return Array(row[low..<end])
            }
        }
    }
}

// A discovery is one directory. Listing or editing notes never reads or rewrites the audio.
actor SignalJournalStore {
    static let shared = SignalJournalStore()
    let folder: URL
    nonisolated let training: TrainingStore
    init(folder: URL = URL.applicationSupportDirectory.appending(path: "Skywave SDR/Signal ID/Discoveries")) {
        self.folder = folder
        training = TrainingStore(root: folder.appendingPathComponent("Training"))
    }

    private func directory(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString) }

    func list() throws -> (records: [SignalDiscovery], unreadable: Int) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return ([], 0) }
        let urls = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        var records = [SignalDiscovery]()
        var unreadable = 0
        for url in urls {
            guard let id = UUID(uuidString: url.lastPathComponent) else { continue }
            do {
                let data = try Data(contentsOf: url.appendingPathComponent("entry.json"))
                let record = try JSONDecoder().decode(SignalDiscovery.self, from: data)
                if record.id == id { records.append(record) } else { unreadable += 1 }
            } catch { unreadable += 1 }
        }
        return (records.sorted { $0.date > $1.date }, unreadable)
    }

    func save(_ record: SignalDiscovery, media: SignalDiscoveryMedia?) throws {
        HistoricalProfiles.writes.lock()
        defer { HistoricalProfiles.writes.unlock() }
        let fm = FileManager.default
        let destination = directory(record.id)
        if let media {
            let json = try JSONEncoder().encode(record)
            let staging = folder.appendingPathComponent(".saving-" + UUID().uuidString)
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: staging) }
            try json.write(to: staging.appendingPathComponent("entry.json"))
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try encoder.encode(media).write(to: staging.appendingPathComponent("capture.plist"))
            try fm.moveItem(at: staging, to: destination)
        } else {
            // A journal editor opened before a session correction owns the
            // user’s annotations, never the latest antenna or location.
            let file = destination.appendingPathComponent("entry.json")
            var updated = try JSONDecoder().decode(SignalDiscovery.self, from: Data(contentsOf: file))
            guard updated.id == record.id else { throw RadioError.message("The discovery changed. Refresh and try again.") }
            updated.title = record.title
            updated.notes = record.notes
            updated.status = record.status
            updated.dx = record.dx
            try JSONEncoder().encode(updated).write(to: file, options: .atomic)
        }
    }

    func media(_ id: UUID) throws -> SignalDiscoveryMedia {
        let data = try Data(contentsOf: directory(id).appendingPathComponent("capture.plist"))
        return try PropertyListDecoder().decode(SignalDiscoveryMedia.self, from: data)
    }

    func remove(_ id: UUID) throws {
        HistoricalProfiles.writes.lock()
        defer { HistoricalProfiles.writes.unlock() }
        try FileManager.default.removeItem(at: directory(id))
    }

    func export(_ record: SignalDiscovery, into parent: URL) async throws -> URL {
        let capture = try media(record.id)
        let fm = FileManager.default
        let suffix = UUID().uuidString
        let destination = parent.appendingPathComponent("Skywave Discovery " + suffix.prefix(8))
        let staging = parent.appendingPathComponent(".skywave-" + suffix)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(record).write(to: staging.appendingPathComponent("Discovery.json"))
        let target = record.observation
        let date = target.scheduleTime.map(SignalDiscovery.utc) ?? "Imported " + SignalDiscovery.utc(record.date)
        let summary = [record.title, record.status.rawValue, date, target.frequencyLabel,
                       record.mode?.rawValue ?? target.mode, target.sourceLabel,
                       record.setup?.label ?? "", record.confirmedDX?.label ?? "", record.notes, record.suggestions.joined(separator: "\n")]
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        try Data(summary.utf8).write(to: staging.appendingPathComponent("Discovery.txt"))
        try capture.clip?.write(to: staging.appendingPathComponent("Audio.wav"))
        if !capture.rows.isEmpty {
            let image = await MainActor.run {
                WaterfallImageCache().image(rows: capture.rows, historyDepth: capture.rows.count, horizontalRange: 0...1)
            }
            let url = staging.appendingPathComponent("Waterfall.png")
            guard let image, let writer = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
            else { throw RadioError.message("Couldn’t prepare the waterfall image.") }
            CGImageDestinationAddImage(writer, image, nil)
            guard CGImageDestinationFinalize(writer) else { throw RadioError.message("Couldn’t export the waterfall.") }
        }
        try fm.moveItem(at: staging, to: destination)
        return destination
    }
}
