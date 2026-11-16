import AVFoundation
import Foundation
import Speech

/// Only forwards receiver samples while the live speech engine is ready.
final class WeatherLiveAudio: @unchecked Sendable {
    private let lock = NSLock()
    private var input: AsyncStream<[Float]>.Continuation?

    func start() -> AsyncStream<[Float]> {
        lock.withLock {
            let (stream, continuation) = AsyncStream.makeStream(of: [Float].self, bufferingPolicy: .bufferingNewest(96))
            input = continuation
            return stream
        }
    }

    func append(_ samples: [Float]) {
        lock.withLock { _ = input?.yield(samples) }
    }

    func finish() {
        lock.withLock {
            input?.finish()
            input = nil
        }
    }
}

@available(macOS 26.0, *)
enum WeatherRadioSpeech {
    static func transcribe(_ recording: WeatherRadioRecording) async throws -> String {
        let transcriber = try await prepareTranscriber(live: false)
        let file = try AVAudioFile(forReading: recording.url)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        let text = try await withTaskCancellationHandler {
            async let output = collect(transcriber)
            do {
                guard let end = try await analyzer.analyzeSequence(from: file) else {
                    throw RadioError.message("This recording has no audio to transcribe.")
                }
                try await analyzer.finalizeAndFinish(through: end)
                return try await output
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: {
            Task { await analyzer.cancelAndFinishNow() }
        }

        try Task.checkCancellation()
        guard !text.isEmpty else { throw RadioError.message("No clear speech was recognized in this recording.") }
        try text.write(to: recording.transcriptURL, atomically: true, encoding: .utf8)
        return text
    }

    @MainActor
    static func transcribeLive(audio: WeatherLiveAudio, ready: () -> Void,
                               update: @escaping @MainActor (String, Bool) -> Void) async throws {
        let transcriber = try await prepareTranscriber(live: true)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw RadioError.message("No compatible live speech audio format is available.")
        }
        let conversion = try WeatherSpeechAudioConverter(output: format)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        try await analyzer.prepareToAnalyze(in: format)
        try Task.checkCancellation()
        let input = audio.start().compactMap { samples in
            try conversion.convert(samples).map { AnalyzerInput(buffer: $0) }
        }
        defer { audio.finish() }
        ready()

        try await withTaskCancellationHandler {
            async let captions: Void = readLiveResults(transcriber, update: update)
            do {
                if let end = try await analyzer.analyzeSequence(input) {
                    try await analyzer.finalizeAndFinish(through: end)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
                try await captions
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: {
            audio.finish()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    static func isResourceLimit(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == SFSpeechError.errorDomain &&
            error.code == SFSpeechError.Code.insufficientResources.rawValue
    }

    private static func prepareTranscriber(live: Bool) async throws -> SpeechTranscriber {
        guard SpeechTranscriber.isAvailable,
              let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en_US")) else {
            throw RadioError.message("On-device English transcription is unavailable on this Mac.")
        }
        let transcriber = live
            ? SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults, .fastResults], attributeOptions: [])
            : SpeechTranscriber(locale: locale, preset: .transcription)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await request.downloadAndInstall()
        }
        try Task.checkCancellation()
        return transcriber
    }

    @MainActor
    private static func readLiveResults(_ transcriber: SpeechTranscriber,
                                        update: @MainActor (String, Bool) -> Void) async throws {
        for try await result in transcriber.results {
            update(String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines), result.isFinal)
        }
    }

    private static func collect(_ transcriber: SpeechTranscriber) async throws -> String {
        var paragraphs: [String] = []
        for try await result in transcriber.results where result.isFinal {
            let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { paragraphs.append(text) }
        }
        return paragraphs.joined(separator: "\n\n")
    }
}

/// Each converter is consumed serially by one analyzer input sequence.
@available(macOS 26.0, *)
final class WeatherSpeechAudioConverter: @unchecked Sendable {
    private let converter: AVAudioConverter

    init(output: AVAudioFormat) throws {
        guard let source = AVAudioFormat(standardFormatWithSampleRate: ReceiverMode.weather.audioRate, channels: 1),
              let converter = AVAudioConverter(from: source, to: output) else {
            throw RadioError.message("Couldn’t convert receiver audio for live captions.")
        }
        converter.primeMethod = .none
        self.converter = converter
    }

    func convert(_ samples: [Float]) throws -> AVAudioPCMBuffer? {
        let frames = AVAudioFrameCount(samples.count / 2)
        guard frames > 0 else { return nil }
        let source = converter.inputFormat
        let output = converter.outputFormat
        let capacity = AVAudioFrameCount(ceil(Double(frames) * output.sampleRate / source.sampleRate)) + 128
        guard let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: frames),
              let mono = input.floatChannelData?[0],
              let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else {
            throw RadioError.message("Couldn’t allocate a live caption audio buffer.")
        }
        var offset = 0
        var error: NSError?
        let status = converter.convert(to: converted, error: &error) { requested, status in
            let count = min(Int(requested), Int(frames) - offset)
            guard count > 0 else {
                status.pointee = .noDataNow
                return nil
            }
            input.frameLength = AVAudioFrameCount(count)
            for frame in 0..<count {
                let sample = samples[(offset + frame) * 2]
                mono[frame] = sample.isFinite ? max(-1, min(1, sample)) : 0
            }
            offset += count
            status.pointee = .haveData
            return input
        }
        if status == .error {
            throw error ?? RadioError.message("Couldn’t convert a live caption audio buffer.")
        }
        return converted.frameLength > 0 ? converted : nil
    }
}
