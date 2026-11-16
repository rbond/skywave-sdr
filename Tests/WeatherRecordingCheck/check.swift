import AVFoundation
import Foundation

@main
struct WeatherRecordingCheck {
    static func main() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let channel = WeatherChannel.all[0]
        let capture = WeatherRadioCapture()

        try capture.start(channel: channel, in: folder)
        let unfinished = try WeatherRadioRecording.list(in: folder)
        precondition(unfinished.isEmpty, "An unfinished WAV appeared in the recordings list.")
        capture.append(Array(repeating: [Float(0.25), -0.25], count: 400).flatMap { $0 })
        capture.append(Array(repeating: [Float(-0.5), 0.5], count: 600).flatMap { $0 })
        let result = try await capture.finish()
        precondition(result.warning == nil)

        let file = try AVAudioFile(forReading: result.recording.url)
        precondition(file.fileFormat.sampleRate == 48_000 && file.fileFormat.channelCount == 1)
        precondition(file.length == 1_000, "The recording lost audio frames at a block boundary.")
        let audio = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1_000)!
        try file.read(into: audio)
        let mono = audio.floatChannelData![0]
        precondition(abs(mono[399] - 0.25) < 0.001 && abs(mono[400] + 0.5) < 0.001)

        try "Weather forecast".write(to: result.recording.transcriptURL, atomically: true, encoding: .utf8)
        try capture.start(channel: channel, in: folder)
        do {
            _ = try await capture.finish()
            fatalError("A recording without audio should fail.")
        } catch is RadioError {}
        let recordings = try WeatherRadioRecording.list(in: folder)
        precondition(recordings.map(\.id) == [result.recording.id],
                     "Expected exactly the saved recording, found \(recordings.map { $0.url.path }).")
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        precondition(files.count == 2, "Expected only the completed WAV and its transcript.")
        print("PASS: weather recording creates a playable 48 kHz mono WAV, preserves sample order, and discards an empty recording")
    }
}
