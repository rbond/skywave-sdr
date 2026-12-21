import AVFoundation
import Foundation

struct RadtelAudioSource: Codable, Equatable, Sendable {
    let slot: Int?
    let label: String
    let frequencyHz: UInt64?
    let mode: String?
    let stateReadAt: Date?
    var key: String { "\(slot ?? -1):\(label):\(frequencyHz ?? 0):\(mode ?? "unknown")" }
}

/// Explicit recordings preserve received samples only. Separate WAV parts and
/// a manifest mark source changes, quiet periods and gaps instead of joining
/// unrelated audio or inventing sample-accurate wall-clock silence.
final class RadtelAudioRecording: @unchecked Sendable {
    struct Part: Codable, Sendable {
        let file: String
        let source: RadtelAudioSource
        let receivedFrom: Date
        var receivedThrough: Date
        var frames: Int
        var endedBecause: String?
    }
    struct Manifest: Codable {
        let sampleRate: Int
        let channels: Int
        let encoding: String
        let timing: String
        let parts: [Part]
        let issue: String?

        init(parts: [Part], issue: String?) {
            sampleRate = FerriteAudioBlock.sampleRate
            channels = 1
            encoding = "16-bit PCM decoded from Ferrite G.711 mu-law"
            timing = "Host receipt times; parts contain received samples, not a continuous wall-clock timeline. Frequencies are last-read radio state."
            self.parts = parts
            self.issue = issue
        }
    }
    let folder: URL
    private let queue = DispatchQueue(label: "skywave.radtel-audio-recording", qos: .utility)
    private let lock = NSLock()
    private var accepting = true
    private var queuedFrames = 0
    private var queueFailed = false
    // Everything below is owned by queue.
    private var file: AVAudioFile?
    private var parts: [Part] = []
    private var issue: String?
    private var frameCount = 0
    private let maximumFrames: Int
    init(folder: URL, maximumFrames: Int = 12_000 * 7_200) throws {
        self.folder = folder; self.maximumFrames = maximumFrames
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    var failed: Bool { lock.withLock { queueFailed } }
    @discardableResult func append(_ samples: [Float], source: RadtelAudioSource, at date: Date) -> Bool {
        guard !samples.isEmpty else { return true }
        return lock.withLock {
            guard accepting, !queueFailed, queuedFrames + samples.count <= 24_000 else {
                if accepting { queueFailed = true }
                return false
            }
            queuedFrames += samples.count
            queue.async { [self] in
                defer { lock.withLock { queuedFrames -= samples.count } }
                guard issue == nil else { return }
                do {
                    guard frameCount + samples.count <= maximumFrames else { throw RadioError.message("The recording reached its two-hour sample limit.") }
                    if let previous = parts.last, previous.source.key != source.key { cutOnQueue("Audio source or last-read tuning changed") }
                    if file == nil {
                        let name = String(format: "part-%03d.wav", parts.count + 1)
                        let url = folder.appendingPathComponent(name)
                        file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey:kAudioFormatLinearPCM,
                            AVSampleRateKey:FerriteAudioBlock.sampleRate, AVNumberOfChannelsKey:1, AVLinearPCMBitDepthKey:16],
                            commonFormat: .pcmFormatFloat32, interleaved: false)
                        try FileManager.default.setAttributes([.posixPermissions:0o600], ofItemAtPath: url.path)
                        parts.append(.init(file: name, source: source, receivedFrom: date, receivedThrough: date, frames: 0))
                    }
                    guard let file, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(samples.count)),
                          let output = buffer.floatChannelData?[0] else { throw RadioError.message("Could not prepare the recording buffer.") }
                    buffer.frameLength = AVAudioFrameCount(samples.count)
                    for (i, sample) in samples.enumerated() { output[i] = sample.isFinite ? max(-1,min(1,sample)) : 0 }
                    try file.write(from: buffer)
                    frameCount += samples.count
                    parts[parts.count-1].frames += samples.count; parts[parts.count-1].receivedThrough = date
                } catch {
                    issue = "Recording stopped after a disk, buffer or duration error. Previously written parts were retained."
                    lock.withLock { queueFailed = true }; cutOnQueue("Recording error")
                }
            }
            return true
        }
    }
    func boundary(_ reason: String) { queue.async { [self] in cutOnQueue(reason) } }
    private func cutOnQueue(_ reason: String) {
        if file != nil, !parts.isEmpty { parts[parts.count-1].endedBecause = reason }
        file = nil
    }
    func finish() async throws -> (URL, String?) {
        lock.withLock { accepting = false }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do {
                    cutOnQueue("Recording stopped")
                    let warning = issue ?? (lock.withLock { queueFailed } ? "Recording stopped because its bounded disk queue could not keep up." : nil)
                    let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted,.sortedKeys]; encoder.dateEncodingStrategy = .iso8601
                    let data = try encoder.encode(Manifest(parts: parts, issue: warning))
                    let url = folder.appendingPathComponent("recording.json")
                    try data.write(to: url, options: .atomic)
                    try FileManager.default.setAttributes([.posixPermissions:0o600], ofItemAtPath: url.path)
                    continuation.resume(returning: (folder, warning ?? (parts.isEmpty ? "No receive audio arrived; the recording contains no WAV parts." : nil)))
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
}
