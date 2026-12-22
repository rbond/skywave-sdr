import Combine
import Foundation

struct TransmissionClip: Codable, Identifiable, Sendable {
    let id: UUID
    let stationName: String
    let frequency: UInt32
    let mode: ReceiverMode
    let capturedAt: Date
    let duration: TimeInterval
    let audioBytes: Int
    // Older recordings and pin scans have no monitoring provenance. Time
    // alone cannot disambiguate simultaneous receivers on the same channel.
    var monitorRunID: UUID? = nil

    var frequencyLabel: String {
        PinnedStation(frequency: frequency, mode: mode, name: stationName).frequencyLabel
    }

    var exportName: String {
        let safeName = stationName.map { character in
            character.isLetter || character.isNumber || character == "-" ? character : "_"
        }
        return "Skywave-\(String(safeName.prefix(48)))-\(id.uuidString.prefix(8))"
    }
}

actor TransmissionArchive {
    static let maximumClips = 64
    static let maximumAudioBytes = 256 * 1_024 * 1_024
    // Previous versions recorded up to 120 seconds. Keep those clips readable.
    private static let maximumArchivedDuration = 120.0

    private let folder: URL

    init(folder: URL) {
        self.folder = folder
    }

    func list() throws -> [TransmissionClip] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        let folders = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil,
                                                                  options: .skipsHiddenFiles)
        return folders.compactMap { directory -> TransmissionClip? in
            guard let id = UUID(uuidString: directory.lastPathComponent),
                  let data = try? Data(contentsOf: directory.appendingPathComponent("clip.json")),
                  let clip = try? JSONDecoder().decode(TransmissionClip.self, from: data),
                  clip.id == id, (0.2...Self.maximumArchivedDuration).contains(clip.duration),
                  (1...Self.maximumAudioBytes).contains(clip.audioBytes), clip.audioBytes.isMultiple(of: 4),
                  let size = try? audioURL(id).resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size == clip.audioBytes + 44 else { return nil }
            return clip
        }
        .sorted { $0.capturedAt > $1.capturedAt }
    }

    func save(_ clip: TransmissionClip, audio: TransmissionAudio) throws {
        let clips = try list()
        let usedBytes = clips.reduce(0) { $0 + $1.audioBytes }
        guard clips.count < Self.maximumClips, clip.audioBytes <= Self.maximumAudioBytes - usedBytes else {
            throw RadioError.message("Transmission Inbox is full. Remove a clip to record more.")
        }

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let staging = folder.appendingPathComponent(".\(clip.id.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        do {
            try Self.wav(audio).write(to: staging.appendingPathComponent("audio.wav"))
            try JSONEncoder().encode(clip).write(to: staging.appendingPathComponent("clip.json"))
            try FileManager.default.moveItem(at: staging, to: clipFolder(clip.id))
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    func remove(_ id: UUID) throws {
        try FileManager.default.removeItem(at: clipFolder(id))
    }

    func audioURL(_ id: UUID) -> URL {
        clipFolder(id).appendingPathComponent("audio.wav")
    }

    func export(_ id: UUID, to destination: URL) throws {
        let data = try Data(contentsOf: audioURL(id), options: .mappedIfSafe)
        try data.write(to: destination, options: .atomic)
    }

    private func clipFolder(_ id: UUID) -> URL {
        folder.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    static func wav(_ audio: TransmissionAudio) -> Data {
        let audioBytes = UInt32(audio.samples.count * MemoryLayout<Int16>.size)
        let rate = UInt32(audio.sampleRate)
        var data = Data(capacity: 44 + Int(audioBytes))
        func text(_ value: String) { data.append(contentsOf: value.utf8) }
        func integer<T: FixedWidthInteger>(_ value: T) {
            var little = value.littleEndian
            Swift.withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }

        text("RIFF"); integer(audioBytes + 36); text("WAVE")
        text("fmt "); integer(UInt32(16)); integer(UInt16(1)); integer(UInt16(2))
        integer(rate); integer(rate * 4); integer(UInt16(4)); integer(UInt16(16))
        text("data"); integer(audioBytes)
        // macOS architectures are little-endian, as required by PCM WAV.
        audio.samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}

@MainActor
final class TransmissionInbox: ObservableObject {
    @Published private(set) var clips: [TransmissionClip] = []
    @Published private(set) var error: String?
    private let archive: TransmissionArchive
    private var pendingSaves = 0
    var hasPendingSaves: Bool { pendingSaves > 0 }
    private var changes = 0

    init(folder: URL? = nil) {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        archive = TransmissionArchive(folder: folder ?? support.appendingPathComponent("Skywave SDR/Transmission Inbox"))
    }

    func reload() async {
        let start = changes
        do {
            let result = try await archive.list()
            if start == changes { clips = result }
        } catch {
            self.error = "Couldn’t open the Transmission Inbox. \(error.localizedDescription)"
        }
    }

    func noteRecordingIssue(_ message: String) {
        error = message
    }

    /// A monitor can finish its last clip during sleep or shutdown.
    func drain() async {
        let deadline = ContinuousClock.now + .seconds(2)
        while pendingSaves > 0 && ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(20)) }
            catch { return }
        }
    }

    func save(_ audio: TransmissionAudio, station: PinnedStation, at date: Date, monitorRunID: UUID? = nil) {
        guard audio.duration >= 0.2 else { return }
        guard pendingSaves < 4 else {
            error = "The inbox is still saving clips. This clip was skipped."
            return
        }
        pendingSaves += 1
        let clip = TransmissionClip(id: UUID(), stationName: station.name, frequency: station.frequency, mode: station.mode,
                                    capturedAt: date, duration: audio.duration,
                                    audioBytes: audio.samples.count * MemoryLayout<Int16>.size,
                                    monitorRunID: monitorRunID)
        Task {
            defer { pendingSaves -= 1 }
            do {
                try await archive.save(clip, audio: audio)
                changes += 1
                clips.append(clip)
                clips.sort { $0.capturedAt > $1.capturedAt }
                error = nil
                await reload()
            } catch {
                self.error = "Couldn’t save the clip. \(error.localizedDescription)"
            }
        }
    }

    func audioURL(_ clip: TransmissionClip) async -> URL {
        await archive.audioURL(clip.id)
    }

    func remove(_ clip: TransmissionClip) async {
        do {
            try await archive.remove(clip.id)
            changes += 1
            clips.removeAll { $0.id == clip.id }
            error = nil
        } catch {
            self.error = "Couldn’t remove the clip. \(error.localizedDescription)"
        }
    }

    func export(_ clip: TransmissionClip, to destination: URL) async {
        do {
            try await archive.export(clip.id, to: destination)
            error = nil
        } catch {
            self.error = "Couldn’t export the clip. \(error.localizedDescription)"
        }
    }
}
