import Darwin
import Foundation

enum FTDigitalMode: String, CaseIterable, Identifiable, Sendable {
    case ft8 = "FT8", ft4 = "FT4", jt4 = "JT4", jt9 = "JT9", jt65 = "JT65"
    case q65 = "Q65", fst4 = "FST4", fst4w = "FST4W", msk144 = "MSK144", wspr = "WSPR"

    var id: Self { self }
    var decoderFlag: String { "--" + rawValue.lowercased() }

    var periods: [Double] {
        switch self {
        case .ft8: [15]
        case .ft4: [7.5]
        case .jt4, .jt9, .jt65: [60]
        case .q65: [15, 30, 60, 120, 300]
        case .fst4: [15, 30, 60, 120, 300, 900, 1800]
        case .fst4w: [120, 300, 900, 1800]
        case .msk144: [15, 30]
        case .wspr: [120]
        }
    }

    var defaultPeriod: Double {
        switch self {
        case .q65: 30
        case .fst4: 60
        default: periods[0]
        }
    }

    var submodes: [String] {
        switch self {
        case .q65: ["A", "B", "C", "D", "E"]
        case .jt4: ["A", "B", "C", "D", "E", "F", "G"]
        case .jt65: ["A", "B", "C"]
        default: []
        }
    }

    var usesAudioSearch: Bool {
        switch self {
        case .jt4, .jt65, .q65, .fst4, .fst4w, .msk144: true
        default: false
        }
    }

    var defaultTolerance: Int {
        switch self {
        case .fst4w: 100
        case .fst4, .msk144: 200
        default: 500
        }
    }

    var marker: Character {
        switch self {
        case .ft8: "~"
        case .ft4: "+"
        case .jt4: "$"
        case .jt9: "@"
        case .jt65: "#"
        case .q65: ":"
        case .fst4, .fst4w: "`"
        case .msk144: "&"
        case .wspr: " "
        }
    }

    var presets: [FTFrequencyPreset] {
        let frequencies: [UInt32]
        switch self {
        case .ft8: frequencies = [1_840_000, 3_573_000, 7_074_000, 10_136_000, 14_074_000, 18_100_000,
                                 21_074_000, 24_915_000, 28_074_000, 50_313_000, 144_174_000, 222_174_000, 432_174_000]
        case .ft4: frequencies = [3_575_000, 7_047_500, 10_140_000, 14_080_000, 18_104_000, 21_140_000,
                                 24_919_000, 28_180_000, 50_318_000, 144_170_000]
        case .jt9: frequencies = [136_000, 474_200, 1_839_000, 3_572_000, 5_357_000, 7_078_000, 10_140_000,
                                 14_078_000, 18_104_000, 21_078_000, 24_919_000, 28_078_000, 50_312_000]
        case .jt65: frequencies = [1_838_000, 3_570_000, 5_357_000, 7_076_000, 10_138_000, 14_076_000,
                                  18_102_000, 21_076_000, 24_917_000, 28_076_000, 50_276_000, 144_120_000,
                                  222_065_000, 432_065_000, 902_065_000, 1_296_065_000]
        case .q65: frequencies = [50_275_000, 144_180_000, 222_065_000, 432_065_000, 902_065_000, 1_296_065_000]
        case .jt4: frequencies = []
        case .fst4: frequencies = [136_000, 474_200, 1_839_000]
        case .fst4w:
            frequencies = [136_000, 474_200, 1_836_800] + WSPRBand.allCases.dropFirst().map(\.rawValue) + [50_293_000, 144_489_000]
        case .wspr:
            frequencies = [136_000, 474_200] + WSPRBand.allCases.map(\.rawValue) + [50_293_000, 144_489_000]
        case .msk144: frequencies = [50_260_000, 144_150_000, 432_360_000]
        }
        return frequencies.map(FTFrequencyPreset.init(frequency:))
    }

    var defaultFrequency: UInt32 {
        let preferredBand = self == .fst4 ? "160 m" : "20 m"
        return presets.first { $0.band == preferredBand }?.frequency ?? presets.first?.frequency ?? 0
    }
}

struct FTFrequencyPreset: Identifiable {
    let frequency: UInt32
    var id: UInt32 { frequency }

    var band: String {
        switch frequency {
        case ..<300_000: "2200 m"
        case ..<1_000_000: "630 m"
        case ..<3_000_000: "160 m"
        case ..<5_000_000: "80 m"
        case ..<6_000_000: "60 m"
        case ..<9_000_000: "40 m"
        case ..<12_000_000: "30 m"
        case ..<17_000_000: "20 m"
        case ..<20_000_000: "17 m"
        case ..<24_000_000: "15 m"
        case ..<27_000_000: "12 m"
        case ..<40_000_000: "10 m"
        case ..<70_000_000: "6 m"
        case ..<150_000_000: "2 m"
        case ..<230_000_000: "1.25 m"
        case ..<450_000_000: "70 cm"
        case ..<1_000_000_000: "33 cm"
        default: "23 cm"
        }
    }
}

struct FTDecodeSettings: Sendable {
    let mode: FTDigitalMode
    let period: Double
    let submode: String
    let audioCenter: Int
    let tolerance: Int

    var arguments: [String] {
        var args = [mode.decoderFlag, "-p", String(period), "-c", "b", "-x", "b"]
        if !mode.submodes.isEmpty { args += ["-b", submode] }
        if mode.usesAudioSearch { args += ["-f", String(audioCenter), "-F", String(tolerance)] }
        if mode == .fst4 || mode == .fst4w {
            args += ["-L", String(max(100, audioCenter - tolerance)), "-H", String(min(3200, audioCenter + tolerance))]
        } else {
            args += ["-L", "100", "-H", "3200"]
        }
        if mode == .fst4 || mode == .fst4w || mode == .q65 { args += ["-d", "2"] }
        if mode == .jt65 { args += ["-d", "3"] }
        return args
    }

    var timeout: Double {
        switch mode {
        case .fst4, .fst4w: max(45, min(period * 0.5, 180))
        case .q65: 45
        default: 12
        }
    }
}

struct FTDecode: Identifiable, Equatable, Sendable {
    enum MessageKind: String, Sendable {
        case cq = "Calling CQ"
        case qrz = "Asking who called"
        case grid = "Grid report"
        case report = "Signal report"
        case reportAcknowledged = "Acknowledgment with signal report"
        case acknowledgment = "Acknowledgment"
        case acknowledgedSignOff = "Acknowledgment and sign-off"
        case signOff = "Sign-off"
        case beacon = "Beacon report"
        case other = "Other message"
    }

    struct MessageDetails: Equatable, Sendable {
        var kind = MessageKind.other
        var station: String?
        var recipient: String?
        var locator: String?
        var reportedSNR: Int?
        var transmitPower: Int?
    }

    let time: Date
    let mode: FTDigitalMode
    let frequency: UInt32
    let snr: Int
    let audioOffset: Int
    let timingOffset: Double?
    let message: String
    let details: MessageDetails

    let id: String
    init(time: Date, mode: FTDigitalMode, frequency: UInt32, snr: Int, audioOffset: Int,
         timingOffset: Double?, message: String, details: MessageDetails) {
        self.time = time; self.mode = mode; self.frequency = frequency; self.snr = snr
        self.audioOffset = audioOffset; self.timingOffset = timingOffset
        self.message = message; self.details = details
        // List diffing and selection look this up repeatedly. A decode is immutable,
        // so construct the existing deterministic identity once when it arrives.
        self.id = "\(time.timeIntervalSince1970)|\(mode)|\(frequency)|\(audioOffset)|\(message)"
    }
    var station: String? { details.station }
    var locator: String? { details.locator }
    var signalFrequency: Int64? {
        let (value, overflow) = Int64(frequency).addingReportingOverflow(Int64(audioOffset))
        return !overflow && value > 0 ? value : nil
    }

    static func parse(_ output: String, mode: FTDigitalMode, start: Date, frequency: UInt32) -> [Self] {
        var seen = Set<String>()
        return output.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(maxSplits: 5, whereSeparator: \.isWhitespace)
            guard fields.count == 6, [4, 6].contains(fields[0].count), fields[0].allSatisfy(\.isNumber),
                  let snr = Int(fields[1]), let offset = Int(fields[3]),
                  fields[4].first == mode.marker,
                  fields[4].dropFirst().allSatisfy({ $0 == "*" || $0 == "#" }) else { return nil }
            let message = fields[5].components(separatedBy: "  ")[0].trimmingCharacters(in: .whitespaces)
            guard !message.isEmpty else { return nil }
            let timingOffset = Double(fields[2]).flatMap { $0.isFinite ? $0 : nil }
            let result = Self(time: start, mode: mode, frequency: frequency, snr: snr, audioOffset: offset,
                              timingOffset: timingOffset, message: message, details: messageDetails(message, mode: mode))
            return seen.insert(result.id).inserted ? result : nil
        }
    }

    static func fromWSPR(_ spot: WSPRSpot, dial: UInt32) -> Self {
        let message = [spot.callsign, spot.locator ?? "", "\(spot.power) dBm"].filter { !$0.isEmpty }.joined(separator: " ")
        return Self(time: spot.time, mode: .wspr, frequency: dial, snr: spot.snr,
                    audioOffset: Int((spot.frequency * 1_000_000 - Double(dial)).rounded()),
                    timingOffset: spot.timingOffset, message: message,
                    details: MessageDetails(kind: .beacon, station: callsign(spot.callsign), locator: spot.locator,
                                            transmitPower: spot.power))
    }

    private static func messageDetails(_ message: String, mode: FTDigitalMode) -> MessageDetails {
        let words = message.split(whereSeparator: \.isWhitespace).map(String.init)
        guard let first = words.first else { return MessageDetails() }
        if mode == .fst4w {
            let grid = words.count > 2 && WSPRGrid(words[1]) != nil ? words[1] : nil
            let power = words.count > 1 ? words.last.flatMap(Int.init) : nil
            return MessageDetails(kind: .beacon, station: callsign(first), locator: grid,
                                  transmitPower: power.flatMap { (0...60).contains($0) ? $0 : nil })
        }

        let callingCQ = first == "CQ"
        let askingQRZ = first == "QRZ"
        let recipient = callsign(first)
        guard callingCQ || askingQRZ || recipient != nil || first == "<...>" else { return MessageDetails() }
        var sender = 1
        if callingCQ, words.count >= 3,
           words[1].range(of: #"^(?:[A-Z]{1,4}|[0-9]{3})$"#, options: .regularExpression) != nil {
            sender = 2
        }
        let kind: MessageKind = callingCQ ? .cq : askingQRZ ? .qrz : .other
        let station = words.indices.contains(sender) ? callsign(words[sender]) : nil
        guard station != nil || (words.indices.contains(sender) && words[sender] == "<...>") else {
            return MessageDetails(kind: kind)
        }
        var details = MessageDetails(kind: kind, station: station, recipient: recipient)
        let payload = words.dropFirst(sender + 1)
        let grid = payload.first == "R" ? payload.dropFirst().first : payload.first
        if let grid, grid != "RR73", WSPRGrid(grid) != nil {
            details.locator = grid
            if details.kind == .other { details.kind = .grid }
        }
        guard details.kind == .other, payload.count == 1, let report = payload.first else { return details }
        switch report {
        case "RRR": details.kind = .acknowledgment
        case "RR73": details.kind = .acknowledgedSignOff
        case "73": details.kind = .signOff
        default:
            let acknowledged = report.hasPrefix("R")
            let value = acknowledged ? String(report.dropFirst()) : report
            if value.range(of: #"^[+-][0-9]{2}$"#, options: .regularExpression) != nil {
                details.kind = acknowledged ? .reportAcknowledged : .report
                details.reportedSNR = Int(value)
            }
        }
        return details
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

    func decode(_ recording: WSPRRecording, settings: FTDecodeSettings, frequency: UInt32) throws -> [FTDecode] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("Skywave-FT-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }

        let name = WSPRSpot.utcFormatter(settings.period >= 60 ? "yyMMdd_HHmm" : "yyMMdd_HHmmss")
            .string(from: recording.start) + ".wav"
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
        process.arguments = settings.arguments + ["-a", directory.path, "-t", directory.path, name]
        var environment = ProcessInfo.processInfo.environment
        environment["OMP_NUM_THREADS"] = "2"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        if finished.wait(timeout: .now() + settings.timeout) == .timedOut {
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
        return FTDecode.parse(lines, mode: settings.mode, start: recording.start, frequency: frequency)
    }
}
