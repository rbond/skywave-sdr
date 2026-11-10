import Darwin
import Foundation

enum FTDigitalMode: String, CaseIterable, Identifiable, Sendable {
    case ft8 = "FT8", ft4 = "FT4"
    var id: Self { self }
    var slotSeconds: Double { self == .ft8 ? 15 : 7.5 }
    var decoderFlag: String { self == .ft8 ? "--ft8" : "--ft4" }
    var marker: Substring { self == .ft8 ? "~" : "+" }
}

enum FTDigitalBand: String, CaseIterable, Identifiable {
    case m80 = "80 m", m40 = "40 m", m30 = "30 m", m20 = "20 m", m17 = "17 m"
    case m15 = "15 m", m12 = "12 m", m10 = "10 m", m6 = "6 m"
    var id: Self { self }

    func frequency(for mode: FTDigitalMode) -> UInt32 {
        let frequencies: (UInt32, UInt32)
        switch self {
        case .m80: frequencies = (3_573_000, 3_575_000)
        case .m40: frequencies = (7_074_000, 7_047_500)
        case .m30: frequencies = (10_136_000, 10_140_000)
        case .m20: frequencies = (14_074_000, 14_080_000)
        case .m17: frequencies = (18_100_000, 18_104_000)
        case .m15: frequencies = (21_074_000, 21_140_000)
        case .m12: frequencies = (24_915_000, 24_919_000)
        case .m10: frequencies = (28_074_000, 28_180_000)
        case .m6: frequencies = (50_313_000, 50_318_000)
        }
        return mode == .ft8 ? frequencies.0 : frequencies.1
    }
}

struct FTDecode: Identifiable, Sendable {
    let time: Date
    let mode: FTDigitalMode
    let frequency: UInt32
    let snr: Int
    let audioOffset: Int
    let message: String
    let station: String?
    let locator: String?

    var id: String { "\(time.timeIntervalSince1970)|\(mode)|\(frequency)|\(audioOffset)|\(message)" }

    static func parse(_ output: String, mode: FTDigitalMode, start: Date, frequency: UInt32) -> [Self] {
        var seen = Set<String>()
        return output.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(maxSplits: 5, whereSeparator: \.isWhitespace)
            guard fields.count == 6, fields[0].count == 6, fields[0].allSatisfy(\.isNumber),
                  let snr = Int(fields[1]), let offset = Int(fields[3]), fields[4] == mode.marker else { return nil }
            let message = fields[5].trimmingCharacters(in: .whitespaces)
            let location = reportedLocation(message)
            let result = Self(time: start, mode: mode, frequency: frequency, snr: snr, audioOffset: offset,
                              message: message, station: location?.station, locator: location?.grid)
            return seen.insert(result.id).inserted ? result : nil
        }
    }

    private static func reportedLocation(_ message: String) -> (station: String, grid: String)? {
        let words = message.split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.count >= 3 else { return nil }
        var sender = 1
        if words[0] == "CQ", words.count >= 4,
           words[1].range(of: #"^(?:[A-Z]{1,4}|[0-9]{3})$"#, options: .regularExpression) != nil {
            sender = 2
        } else if words[0] != "CQ", words[0] != "QRZ", words[0] != "<...>", callsign(words[0]) == nil {
            return nil
        }
        var gridIndex = sender + 1
        if words.indices.contains(gridIndex), words[gridIndex] == "R" { gridIndex += 1 }
        guard words.indices.contains(gridIndex), let station = callsign(words[sender]),
              words[gridIndex] != "RR73", WSPRGrid(words[gridIndex]) != nil else { return nil }
        return (station, words[gridIndex])
    }

    private static func callsign(_ word: String) -> String? {
        let call = word.trimmingCharacters(in: CharacterSet(charactersIn: "<>"))
        guard (3...15).contains(call.count),
              call.range(of: #"^[A-Z0-9/]+$"#, options: .regularExpression) != nil,
              call.contains(where: \.isNumber), call.contains(where: \.isLetter) else { return nil }
        return call
    }
}

struct FTDecoder: Sendable {
    let executable: URL

    static func executable(at location: URL) -> URL? {
        let candidate = location.pathExtension.lowercased() == "app"
            ? location.appendingPathComponent("Contents/MacOS/jt9") : location
        guard candidate.lastPathComponent == "jt9", FileManager.default.isExecutableFile(atPath: candidate.path) else { return nil }
        return candidate
    }

    static func findInstalled() -> URL? {
        if let tools = Bundle.main.skywaveDecoderTools {
            for path in ["wsjt-x/jt9-arm64/bin/jt9", "wsjt-x/wsjtx.app"] {
                if let decoder = executable(at: tools.appendingPathComponent(path)) { return decoder }
            }
        }
        let folders = [URL(fileURLWithPath: "/Applications", isDirectory: true),
                       FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
        for folder in folders {
            for name in ["wsjtx.app", "WSJT-X.app", "WSJT-X/wsjtx.app"] {
                if let executable = executable(at: folder.appendingPathComponent(name)) { return executable }
            }
        }
        return nil
    }

    func decode(_ recording: WSPRRecording, mode: FTDigitalMode, frequency: UInt32) throws -> [FTDecode] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Skywave-FT-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let name = WSPRSpot.utcFormatter("yyMMdd_HHmmss").string(from: recording.start) + ".wav"
        try recording.waveData().write(to: directory.appendingPathComponent(name))
        let output = directory.appendingPathComponent("output.txt")
        let errors = directory.appendingPathComponent("errors.txt")
        try Data().write(to: output)
        try Data().write(to: errors)
        let stdout = try FileHandle(forWritingTo: output)
        defer { try? stdout.close() }
        let stderr = try FileHandle(forWritingTo: errors)
        defer { try? stderr.close() }

        let process = Process()
        process.executableURL = executable
        process.currentDirectoryURL = directory
        process.arguments = [mode.decoderFlag, "-p", String(mode.slotSeconds), "-L", "100", "-H", "3200",
                             "-c", "b", "-x", "b", "-a", directory.path, "-t", directory.path, name]
        var environment = ProcessInfo.processInfo.environment
        environment["OMP_NUM_THREADS"] = "2"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        if finished.wait(timeout: .now() + 12) == .timedOut {
            if process.isRunning { process.terminate() }
            if finished.wait(timeout: .now() + 1) == .timedOut, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
            throw RadioError.message("The WSJT-X decoder timed out.")
        }
        let lines = String(decoding: try WSPRFiles.read(output, maxBytes: 1_000_000), as: UTF8.self)
        guard process.terminationStatus == 0, lines.contains("<DecodeFinished>") else {
            let details = (try? WSPRFiles.read(errors, maxBytes: 16_384))
                .map { String(decoding: $0, as: UTF8.self) }?.split(whereSeparator: \.isNewline).first
            throw RadioError.message(details.map { "WSJT-X decoder failed · \($0.prefix(160))" }
                ?? "The WSJT-X decoder did not complete. Choose a current Apple Silicon build of WSJT-X.")
        }
        return FTDecode.parse(lines, mode: mode, start: recording.start, frequency: frequency)
    }
}
