import Darwin
import Foundation

enum WSPRBand: UInt32, CaseIterable, Identifiable, Sendable {
    case meters160 = 1_836_600, meters80 = 3_568_600, meters40 = 7_038_600
    case meters30 = 10_138_700, meters20 = 14_095_600, meters17 = 18_104_600
    case meters15 = 21_094_600, meters12 = 24_924_600, meters10 = 28_124_600

    var id: UInt32 { rawValue }
    var dialLabel: String { String(format: "%.4f MHz", Double(rawValue) / 1_000_000) }
    var label: String {
        switch self {
        case .meters160: "160 m"
        case .meters80: "80 m"
        case .meters40: "40 m"
        case .meters30: "30 m"
        case .meters20: "20 m"
        case .meters17: "17 m"
        case .meters15: "15 m"
        case .meters12: "12 m"
        case .meters10: "10 m"
        }
    }
}

struct WSPRGrid {
    let latitude: Double
    let longitude: Double

    init?(_ locator: String) {
        let code = Array(locator.uppercased().utf8)
        guard [4, 6].contains(code.count),
              (65...82).contains(code[0]), (65...82).contains(code[1]),
              (48...57).contains(code[2]), (48...57).contains(code[3]) else { return nil }
        var west = Double(code[0] - 65) * 20 + Double(code[2] - 48) * 2 - 180
        var south = Double(code[1] - 65) * 10 + Double(code[3] - 48) - 90
        var width = 2.0
        var height = 1.0
        if code.count == 6 {
            guard (65...88).contains(code[4]), (65...88).contains(code[5]) else { return nil }
            width /= 24
            height /= 24
            west += Double(code[4] - 65) * width
            south += Double(code[5] - 65) * height
        }
        latitude = south + height / 2
        longitude = west + width / 2
    }

    func bearing(to destination: WSPRGrid) -> Double? {
        let radians = Double.pi / 180
        let start = latitude * radians
        let end = destination.latitude * radians
        let delta = (destination.longitude - longitude) * radians
        let east = sin(delta) * cos(end)
        let north = cos(start) * sin(end) - sin(start) * cos(end) * cos(delta)
        guard hypot(east, north) > 1e-12 else { return nil }
        return (atan2(east, north) / radians + 360).truncatingRemainder(dividingBy: 360)
    }
}

struct WSPRSpot: Codable, Hashable, Identifiable, Sendable {
    enum Source: String, Codable, Sendable { case live, imported }
    let time: Date
    let callsign: String
    let locator: String?
    let frequency: Double
    let snr: Int
    let power: Int
    let source: Source
    let timingOffset: Double?

    var id: String { "\(source.rawValue)|\(time.timeIntervalSince1970)|\(stationKey)|\(frequency)" }
    var stationKey: String { "\(callsign)|\(locator ?? "")" }

    /// The first columns of wsprd and WSJT-X's ALL_WSPR.TXT log share this layout.
    static func parse(_ contents: String, source: Source) -> [Self] {
        let formatter = utcFormatter("yyyyMMdd HHmm")
        return contents.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 7, fields[0].count == 6, fields[1].count == 4,
                  let time = formatter.date(from: "20\(fields[0]) \(fields[1])"),
                  let snr = Int(fields[2]), (-80...80).contains(snr),
                  let offset = Double(fields[3]), offset.isFinite,
                  let frequency = Double(fields[4]), (0.001...2_000).contains(frequency) else { return nil }
            let callsign = String(fields[5]).uppercased().trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
            guard callsign == "..." || callsign.range(of: "^[A-Z0-9/]{3,12}$", options: .regularExpression) != nil else {
                return nil
            }
            let candidate = String(fields[6]).uppercased()
            let grid = WSPRGrid(candidate) == nil ? nil : candidate
            // WSJT-X uses a blank grid for a compound call, and some versions write "------".
            let powerIndex = grid != nil || candidate == "------" ? 7 : 6
            guard fields.indices.contains(powerIndex), let power = Int(fields[powerIndex]),
                  (0...60).contains(power) else { return nil }
            return Self(time: time, callsign: callsign, locator: grid, frequency: frequency,
                        snr: snr, power: power, source: source, timingOffset: offset)
        }
    }

    static func utcFormatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = format
        return formatter
    }
}

struct WSPRRecording: Sendable {
    static let sampleRate = 12_000
    static let captureSeconds = 114
    static let sampleCount = sampleRate * captureSeconds

    let start: Date
    let samples: [Int16]

    var fileName: String { WSPRSpot.utcFormatter("yyMMdd_HHmm").string(from: start) + ".wav" }

    func waveData() -> Data {
        let sampleBytes = UInt32(samples.count * 2)
        var data = Data(capacity: 44 + Int(sampleBytes))
        func append<T: FixedWidthInteger>(_ value: T) {
            var littleEndian = value.littleEndian
            Swift.withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: "RIFF".utf8)
        append(UInt32(36) + sampleBytes)
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(Self.sampleRate))
        append(UInt32(Self.sampleRate * 2))
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: "data".utf8)
        append(sampleBytes)
        // macOS runs on little-endian CPUs.
        samples.withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }

    static func readWave(_ url: URL) throws -> Self {
        let fileName = url.deletingPathExtension().lastPathComponent
        guard let stamp = fileName.range(of: #"\d{6}_\d{4}(?:\d{2})?$"#, options: .regularExpression),
              let date = WSPRSpot.utcFormatter("yyMMdd_HHmm").date(from: String(fileName[stamp].prefix(11))) else {
            throw WSPRError.message("Choose a WSJT-X WAV recording with a UTC date and time in its filename, such as 261108_2240.wav.")
        }
        let data = try WSPRFiles.read(url, maxBytes: 16_000_000)
        guard data.count >= 44, data.starts(with: "RIFF".utf8), data[8..<12].elementsEqual("WAVE".utf8) else {
            throw WSPRError.badWave
        }
        func integer<T: FixedWidthInteger>(_ type: T.Type, at index: Int) -> T {
            data.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: index, as: type)) }
        }

        var pcm = false
        var payload: Range<Int>?
        var offset = 12
        while offset + 8 <= data.count {
            let tag = data[offset..<offset + 4]
            let size = Int(integer(UInt32.self, at: offset + 4))
            let start = offset + 8
            guard size <= data.count - start else { throw WSPRError.badWave }
            if tag.elementsEqual("fmt ".utf8) {
                pcm = size >= 16 && integer(UInt16.self, at: start) == 1
                    && integer(UInt16.self, at: start + 2) == 1
                    && integer(UInt32.self, at: start + 4) == UInt32(sampleRate)
                    && integer(UInt16.self, at: start + 14) == 16
            } else if tag.elementsEqual("data".utf8) {
                payload = start..<start + size
            }
            if pcm, payload != nil { break }
            offset = start + size + (size % 2)
        }
        guard pcm, let payload, payload.count.isMultiple(of: 2),
              payload.count >= 112 * sampleRate * 2 else { throw WSPRError.badWave }
        let end = min(payload.upperBound, payload.lowerBound + sampleCount * 2)
        let samples = stride(from: payload.lowerBound, to: end, by: 2).map {
            integer(Int16.self, at: $0)
        }
        return Self(start: date, samples: samples)
    }
}

/// Sample counts preserve alignment even when USB callbacks arrive in bursts.
final class WSPRCapture: @unchecked Sendable {
    private static let audioRate = 48_000
    private let cycleFrames: Int
    private let sampleCount: Int
    private let discontinuityFrames: Int
    private let lock = NSLock()
    private var framePosition: Int?
    private var cycleStart = 0
    private var samples: [Int16] = []
    private let onRecording: @Sendable (WSPRRecording) -> Void

    init(slotSeconds: Double = 120, captureSeconds: Double = Double(WSPRRecording.captureSeconds),
         clockTolerance: Double = 1, onRecording: @escaping @Sendable (WSPRRecording) -> Void) {
        cycleFrames = Int(slotSeconds * Double(Self.audioRate))
        sampleCount = Int(captureSeconds * Double(WSPRRecording.sampleRate))
        discontinuityFrames = Int(clockTolerance * Double(Self.audioRate))
        self.onRecording = onRecording
        samples.reserveCapacity(sampleCount)
    }

    func reset() {
        lock.withLock {
            framePosition = nil; cycleStart = 0
            samples.removeAll(keepingCapacity: true)
        }
    }

    func append(_ stereo: [Float], endingAt time: Date) {
        let frames = stereo.count / 2
        guard frames > 0 else { return }
        let endFrame = Int((time.timeIntervalSince1970 * Double(Self.audioRate)).rounded())
        lock.lock()
        if let position = framePosition, abs(position + frames - endFrame) > discontinuityFrames {
            // A clock change or an interrupted stream invalidates the current slot.
            framePosition = nil
            samples.removeAll(keepingCapacity: true)
        }
        let start = framePosition ?? endFrame - frames
        if framePosition == nil {
            // Skip the first partial slot, including initial tuner/USB settling.
            cycleStart = (start / cycleFrames + 1) * cycleFrames
        }
        let end = start + frames
        framePosition = end
        var recordings: [WSPRRecording] = []
        while end > cycleStart {
            let captureEnd = cycleStart + sampleCount * 4
            let begin = max(start, cycleStart)
            let first = begin + (4 - (begin - cycleStart) % 4) % 4
            let last = min(end, captureEnd)
            if first < last {
                // The existing 3.2 kHz USB audio filter protects this 4:1 downsample.
                for frame in stride(from: first, to: last, by: 4) {
                    let sample = stereo[(frame - start) * 2]
                    let value = sample.isFinite ? max(-1, min(1, sample)) : 0
                    samples.append(Int16((value * 32_767).rounded()))
                }
            }
            guard end >= captureEnd else { break }
            if samples.count == sampleCount {
                recordings.append(WSPRRecording(start: Date(timeIntervalSince1970: Double(cycleStart) / Double(Self.audioRate)),
                                                samples: samples))
            }
            samples = []
            samples.reserveCapacity(sampleCount)
            cycleStart += cycleFrames
        }
        lock.unlock()
        for recording in recordings { onRecording(recording) }
    }
}

enum WSPRError: LocalizedError {
    case badWave
    case message(String)

    var errorDescription: String? {
        switch self {
        case .badWave: "Choose a WSJT-X WSPR recording with 12 kHz mono, 16-bit audio and at least 112 seconds of samples."
        case .message(let message): message
        }
    }
}

enum WSPRFiles {
    static func read(_ url: URL, maxBytes: Int) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes else { throw WSPRError.message("The selected file is too large.") }
        return data
    }

    static func historyURL() throws -> URL {
        let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true)
        return base.appendingPathComponent("Skywave SDR/WSPR Spots.json")
    }
}

/// Runs the separately installed WSJT-X decoder with a private working folder.
final class WSPRDecoder: @unchecked Sendable {
    private let executable: URL
    private let directory: URL
    private let queue = DispatchQueue(label: "skywave.wspr.decoder", qos: .utility)

    init(executable: URL) throws {
        self.executable = executable
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("Skywave-WSPR-\(UUID().uuidString)",
                                                                                  isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    static func executable(at location: URL) -> URL? {
        let candidates: [URL]
        if location.pathExtension.lowercased() == "app" {
            candidates = ["Contents/MacOS/wsprd", "Contents/Resources/bin/wsprd", "Contents/Resources/wsprd"]
                .map { location.appendingPathComponent($0) }
        } else {
            candidates = location.lastPathComponent == "wsprd" ? [location] : []
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static func findInstalled() -> URL? {
        let projectHelper = "wsjt-x/wsprd-arm64/wsprd"
        if let tools = Bundle.main.skywaveDecoderTools,
           let helper = executable(at: tools.appendingPathComponent(projectHelper)) {
            return helper
        }
        #if DEBUG
        var ancestor = Bundle.main.bundleURL
        while ancestor.pathComponents.count > 1 {
            ancestor.deleteLastPathComponent()
            let project = ancestor.deletingLastPathComponent().appendingPathComponent("SkywaveSDR.xcodeproj/project.pbxproj")
            if ancestor.lastPathComponent == ".build", FileManager.default.fileExists(atPath: project.path),
               let helper = executable(at: ancestor.appendingPathComponent("tools/\(projectHelper)")) {
                return helper
            }
        }
        #endif
        let appFolders = [URL(fileURLWithPath: "/Applications", isDirectory: true),
                          FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
        for folder in appFolders {
            for name in ["wsjtx.app", "WSJT-X.app", "WSJT-X/wsjtx.app"] {
                if let executable = executable(at: folder.appendingPathComponent(name)) { return executable }
            }
        }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let locations = path.split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin"]
        return locations.filter { $0.hasPrefix("/") }.compactMap { folder in
            executable(at: URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent("wsprd"))
        }.first
    }

    func submit(_ recording: WSPRRecording, frequency: UInt32, source: WSPRSpot.Source,
                completion: @escaping @Sendable (Result<[WSPRSpot], Error>) -> Void) {
        queue.async { [self] in
            let result = Result { try decode(recording, frequency: frequency, source: source) }
            if case .failure(let error) = result { SkywaveLog.failure(.decoder, "WSPR decoding failed.", error) }
            completion(result)
        }
    }

    private func decode(_ recording: WSPRRecording, frequency: UInt32, source: WSPRSpot.Source) throws -> [WSPRSpot] {
        let wave = directory.appendingPathComponent(recording.fileName)
        let log = directory.appendingPathComponent("ALL_WSPR.TXT")
        let errors = directory.appendingPathComponent("decoder-errors.txt")
        try recording.waveData().write(to: wave)
        defer {
            try? FileManager.default.removeItem(at: wave)
            try? FileManager.default.removeItem(at: log)
            try? FileManager.default.removeItem(at: errors)
        }
        try Data().write(to: errors)
        let stderr = try FileHandle(forWritingTo: errors)
        defer { try? stderr.close() }

        let process = Process()
        process.executableURL = executable
        process.currentDirectoryURL = directory
        let dial = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), Double(frequency) / 1_000_000)
        process.arguments = ["-a", directory.path, "-f", dial, "-w", wave.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = stderr
        let terminated = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in terminated.signal() }
        try process.run()
        if terminated.wait(timeout: .now() + 60) == .timedOut {
            if process.isRunning { process.terminate() }
            if terminated.wait(timeout: .now() + 2) == .timedOut, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
            throw WSPRError.message("The WSPR decoder timed out.")
        }
        if process.terminationStatus != 0 {
            SkywaveLog.decoderExit("WSPR decoder", status: process.terminationStatus,
                                   signaled: process.terminationReason == .uncaughtSignal, expected: false)
            let details = (try? WSPRFiles.read(errors, maxBytes: 32_768))
                .flatMap { String(data: $0, encoding: .utf8) }?
                .split(whereSeparator: \.isNewline).first
            throw WSPRError.message(details.map { "WSPR decoder failed · \($0.prefix(170))" } ?? "The WSPR decoder could not read this recording.")
        }
        let output = try WSPRFiles.read(log, maxBytes: 1_000_000)
        return WSPRSpot.parse(String(decoding: output, as: UTF8.self), source: source)
    }
}
