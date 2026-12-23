import AVFoundation
import Foundation

struct SignalRecordingInfo: Codable, Sendable {
    var name: String
    var mode = ""
    var recordedAt: Date?
    var referenceID: String?
}

struct SignalRecording: Sendable {
    let measurements: SignalMeasurements
    let clip: Data
    let limited: Bool

    // Analyze native-rate, decoded PCM. Audio frequencies are never RF offsets.
    static func read(_ url: URL) throws -> Self {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let rate = format.sampleRate
        let channels = Int(format.channelCount)
        guard (8_000...192_000).contains(rate), (1...8).contains(channels),
              let analyzer = SignalAnalyzer(rate: rate, targetOffset: 0,
                  span: 35...min(12_000, rate / 2), audioOnly: true),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(analyzer.frameSize))
        else { throw RadioError.message("Use audio with 1–8 channels and a sample rate from 8 to 192 kHz.") }
        // A read past the last complete PCM block can throw eofErr on macOS.
        let length = file.length
        let limit = Int(min(length, AVAudioFramePosition(rate * 45)))
        let clipLimit = Int(rate * 10)
        var pcm = [Int16]()
        var mono = [Float](repeating: 0, count: analyzer.frameSize)
        var read = 0
        var rows = [[Float]]()
        while read < limit {
            try Task.checkCancellation()
            let count = min(analyzer.frameSize, limit - read)
            try file.read(into: buffer, frameCount: AVAudioFrameCount(count))
            let frames = Int(buffer.frameLength)
            guard frames > 0, let samples = buffer.floatChannelData else { break }
            for i in 0..<frames {
                var sum: Float = 0
                for c in 0..<channels { sum += samples[c][i] }
                mono[i] = sum.isFinite ? max(-1, min(1, sum / Float(channels))) : 0
                if read + i < clipLimit {
                    let sample = Int16(mono[i] * 32_767)
                    pcm.append(sample)
                    pcm.append(sample)
                }
            }
            read += frames
            if frames < analyzer.frameSize {
                for i in frames..<analyzer.frameSize { mono[i] = 0 }
            }
            analyzer.consumeAudio(mono)
            if let row = analyzer.result.rows.first { rows.append(row) }
            if frames < count { break }
        }
        guard read >= analyzer.frameSize else { throw RadioError.message("Choose a longer recording with playable audio.") }
        var measurements = analyzer.result
        measurements.seconds = Double(read) / rate
        // Keep a full-duration overview in 100 rows, with the latest audio on top.
        let strideSize = (rows.count + 99) / 100
        var ages = [Double]()
        measurements.rows = stride(from: 0, to: rows.count, by: strideSize).map { start in
            var row = rows[start]
            let end = min(rows.count, start + strideSize)
            // Exclude FFT padding from the last (possibly partial) group.
            ages.append(Double(max(0, read - end * analyzer.frameSize)) / rate)
            for next in rows[(start + 1)..<end] {
                for i in row.indices { row[i] = max(row[i], next[i]) }
            }
            return row
        }.reversed()
        measurements.waterfallAges = Array(ages.reversed())
        return Self(measurements: measurements,
                    clip: TransmissionArchive.wav(TransmissionAudio(samples: pcm, sampleRate: Int(rate))),
                    limited: length > limit)
    }
}
