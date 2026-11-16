import AVFoundation
import Foundation

struct WeatherRadioRecording: Identifiable, Sendable {
    let url: URL
    let date: Date
    var id: String { url.lastPathComponent }
    var transcriptURL: URL { url.deletingPathExtension().appendingPathExtension("txt") }

    static func folder(for channel: WeatherChannel) -> URL {
        URL.applicationSupportDirectory.appendingPathComponent("Skywave SDR/Weather Radio/\(channel.name)",
                                                              isDirectory: true)
    }

    static func list(in folder: URL) throws -> [Self] {
        guard FileManager.default.fileExists(atPath: folder.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey, .isRegularFileKey],
                                                           options: .skipsHiddenFiles)
            .compactMap { url -> Self? in
                guard url.pathExtension.lowercased() == "wav",
                      let values = try? url.resourceValues(forKeys: [.creationDateKey, .isRegularFileKey]),
                      values.isRegularFile == true, let date = values.creationDate else { return nil }
                return Self(url: url, date: date)
            }
            .sorted { $0.date > $1.date }
    }
}

/// A serial writer keeps disk I/O off the receiver's audio callback.
final class WeatherRadioCapture: @unchecked Sendable {
    private let queue = DispatchQueue(label: "skywave.weather-radio.capture", qos: .utility)
    private let lock = NSLock()
    private var acceptingAudio = false
    // The writer, staging URL, and first error are owned by queue.
    private var file: AVAudioFile?
    private var staging: URL?
    private var recording: WeatherRadioRecording?
    private var failure: Error?

    func start(channel: WeatherChannel, in folder: URL? = nil) throws {
        try lock.withLock {
            guard !acceptingAudio else { throw RadioError.message("A recording is already in progress.") }
            try queue.sync {
                let folder = folder ?? WeatherRadioRecording.folder(for: channel)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let date = Date()
                let format = DateFormatter()
                format.locale = Locale(identifier: "en_US_POSIX")
                format.timeZone = TimeZone(secondsFromGMT: 0)
                format.dateFormat = "yyyyMMdd-HHmmss'Z'"
                let id = UUID().uuidString
                let stagedURL = folder.appendingPathComponent(".\(id).wav")
                let name = "\(channel.name)-\(format.string(from: date))-\(id.prefix(8)).wav"
                let settings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: ReceiverMode.weather.audioRate,
                    AVNumberOfChannelsKey: 1,
                    AVLinearPCMBitDepthKey: 16
                ]
                do {
                    file = try AVAudioFile(forWriting: stagedURL, settings: settings,
                                           commonFormat: .pcmFormatFloat32, interleaved: false)
                } catch {
                    try? FileManager.default.removeItem(at: stagedURL)
                    throw error
                }
                staging = stagedURL
                recording = WeatherRadioRecording(url: folder.appendingPathComponent(name), date: date)
                failure = nil
            }
            acceptingAudio = true
        }
    }

    func append(_ samples: [Float]) {
        guard !samples.isEmpty, samples.count.isMultiple(of: 2) else { return }
        lock.withLock {
            guard acceptingAudio else { return }
            queue.async { [self] in write(samples) }
        }
    }

    func finish() async throws -> (recording: WeatherRadioRecording, warning: String?) {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock {
                guard acceptingAudio else {
                    continuation.resume(throwing: RadioError.message("There’s no recording to save."))
                    return
                }
                acceptingAudio = false
                queue.async { [self] in continuation.resume(with: Result { try close() }) }
            }
        }
    }

    private func write(_ samples: [Float]) {
        guard let file, failure == nil else { return }
        let frameCount = AVAudioFrameCount(samples.count / 2)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frameCount),
              let mono = buffer.floatChannelData?[0] else {
            failure = RadioError.message("Couldn’t prepare the recording’s audio buffer.")
            return
        }
        buffer.frameLength = frameCount
        // The weather demodulator produces identical left and right channels.
        for index in 0..<Int(frameCount) {
            let sample = samples[index * 2]
            mono[index] = sample.isFinite ? max(-1, min(1, sample)) : 0
        }
        do { try file.write(from: buffer) }
        catch { failure = error }
    }

    private func close() throws -> (recording: WeatherRadioRecording, warning: String?) {
        guard let staging, let recording else { throw RadioError.message("Couldn’t locate the recording.") }
        let frameCount = file?.framePosition ?? 0
        file = nil
        self.staging = nil
        self.recording = nil
        if frameCount == 0 {
            try? FileManager.default.removeItem(at: staging)
            throw failure ?? RadioError.message("The receiver didn’t deliver audio for this recording.")
        }
        try FileManager.default.moveItem(at: staging, to: recording.url)
        return (recording, failure?.localizedDescription)
    }
}
