import Foundation

/// Hold the exact file bytes reviewed by the owner. Never upload from an
/// automatically discovered directory or reopen a path after confirmation.
struct LiveRecording: Sendable {
    enum Format: String, CaseIterable, Sendable {
        case wav, cu8, cs16le, cf32le
        var label: String {
            switch self {
            case .wav: "PCM WAV audio"
            case .cu8: "I/Q · unsigned 8-bit"
            case .cs16le: "I/Q · signed 16-bit LE"
            case .cf32le: "I/Q · float 32-bit LE"
            }
        }

        var stride: Int {
            switch self {
            case .wav: 0
            case .cu8: 2
            case .cs16le: 4
            case .cf32le: 8
            }
        }
    }

    let bytes: Data
    let format: Format
    let frames: Int
    let wavRate: UInt32?
    let captured: Date
    static let limit = 32 * 1024 * 1024

    static func read(_ url: URL, as format: Format) async throws -> Self {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize,
              (1...limit).contains(size) else { throw LiveContributionError.invalid("Choose a regular file of at most 32 MiB.") }
        if format != .wav {
            let extensionName = url.pathExtension.lowercased()
            let raw = ["raw", "iq", "bin", "sigmf-data"]
            let typed: [Format: [String]] = [.cu8: ["cu8", "u8", "iq8"], .cs16le: ["cs16", "cs16le", "s16", "iq16"],
                                             .cf32le: ["cf32", "cf32le", "cfile", "iq32"]]
            guard raw.contains(extensionName) || typed[format]?.contains(extensionName) == true else {
                throw LiveContributionError.invalid("Select a matching raw I/Q file, such as .cu8, .cs16, .cf32, .iq or .sigmf-data.")
            }
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: size + 1) ?? Data()
        guard size == data.count else { throw LiveContributionError.invalid("Choose a finished recording.") }
        try Task.checkCancellation()
        return try Self(data, format: format, captured: info.contentModificationDate ?? .now)
    }

    init(_ data: Data, format: Format, captured: Date) throws {
        self.captured = captured
        self.format = format
        guard (1...Self.limit).contains(data.count) else { throw LiveContributionError.invalid("File must be 1 byte to 32 MiB.") }
        if format == .wav {
            (bytes, frames, wavRate) = try Self.pcmOnly(data)
        } else {
            guard data.count.isMultiple(of: format.stride), !data.starts(with: "RIFF".utf8) else {
                throw LiveContributionError.invalid("Choose raw interleaved I/Q samples matching the selected format.")
            }
            frames = data.count / format.stride
            wavRate = nil
            bytes = data
        }
    }

    func metadata(slot: LiveSlot, title: String, frequency: UInt32, rate: UInt32,
                  date: Date, ttl: Int) throws -> LiveRecordingMetadata {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...128).contains(title.unicodeScalars.count),
              title.rangeOfCharacter(from: .controlCharacters) == nil,
              (1...100_000_000).contains(rate), wavRate == nil || wavRate == rate, frequency > 0,
              LiveStationItem.time(date) > 0, date <= Date.now.addingTimeInterval(60),
              (60...604800).contains(ttl) else { throw LiveContributionError.invalid("Check the title, frequency, date and sample rate.") }
        let ms = max(1, Int((Double(frames) * 1000 / Double(rate)).rounded()))
        return .init(kind: format == .wav ? "clips" : "iq", receiver: slot.rawValue, title: title,
                     timestampMs: LiveStationItem.time(date), frequency: frequency, sampleRate: rate,
                     durationMs: ms, format: format.rawValue, ttlSeconds: ttl)
    }

    /// Strip BEXT/INFO, paths, user comments and other ancillary chunks. Accept
    /// only a single uncompressed little-endian integer PCM stream.
    private static func pcmOnly(_ bytes: Data) throws -> (Data, Int, UInt32) {
        let bad = LiveContributionError.invalid("Choose a complete mono or stereo PCM WAV recording (8, 16, 24 or 32-bit).")
        func word(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 }
        func long(_ i: Int) -> Int { word(i) | word(i + 2) << 16 }
        guard bytes.count >= 44, bytes.starts(with: "RIFF".utf8), long(4) == bytes.count - 8,
              bytes[8..<12].elementsEqual("WAVE".utf8) else { throw bad }
        var fmt: Range<Int>?, pcm: Range<Int>?
        var offset = 12
        while offset + 8 <= bytes.count {
            let tag = bytes[offset..<(offset + 4)]
            let length = long(offset + 4)
            offset += 8
            guard length <= bytes.count - offset else { throw bad }
            if tag.elementsEqual("fmt ".utf8) {
                guard length >= 16, fmt == nil, word(offset) == 1 else { throw bad }
                fmt = offset..<(offset + 16)
            } else if tag.elementsEqual("data".utf8) {
                guard length > 0, pcm == nil else { throw bad }
                pcm = offset..<(offset + length)
            }
            offset += length + length % 2
        }
        guard let fmt, let pcm else { throw bad }
        let start = fmt.lowerBound
        let channels = word(start + 2), rate = long(start + 4), stride = word(start + 12), bits = word(start + 14)
        guard (1...2).contains(channels), (4000...384000).contains(rate), [8,16,24,32].contains(bits),
              stride == channels * (bits / 8), long(start + 8) == stride * rate,
              pcm.count.isMultiple(of: stride) else { throw bad }
        var result = Data("RIFF".utf8)
        func append(_ value: Int) {
            var little = UInt32(value).littleEndian
            withUnsafeBytes(of: &little) { result.append(contentsOf: $0) }
        }
        append(36 + pcm.count + pcm.count % 2)
        result.append(contentsOf: "WAVEfmt ".utf8)
        append(16)
        result.append(bytes[fmt])
        result.append(contentsOf: "data".utf8)
        append(pcm.count)
        result.append(bytes[pcm])
        if pcm.count % 2 != 0 { result.append(0) }
        return (result, pcm.count / stride, UInt32(rate))
    }
}
