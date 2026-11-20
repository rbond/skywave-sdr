import Darwin
import Foundation
import OSLog

final class SkywaveLog: @unchecked Sendable {
    enum Area: String, Sendable {
        case app, receiver, scan, decoder, database
    }

    enum Level: String, Sendable {
        case notice, warning, error

        var systemLevel: OSLogType {
            switch self {
            case .notice: .default
            case .warning: .default
            case .error: .error
            }
        }
    }

    static let folder = URL.libraryDirectory.appendingPathComponent("Logs/Skywave SDR", isDirectory: true)
    // Test processes can keep their simulated events out of the installed app log.
    static let shared = SkywaveLog(folder: ProcessInfo.processInfo.environment["SKYWAVE_TEST_LOG_DIRECTORY"]
        .flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0, isDirectory: true) : nil } ?? folder)
    private static let subsystem = "com.skywave.sdr"

    private let queue = DispatchQueue(label: "com.skywave.sdr.log", qos: .utility)
    private let directory: URL
    private let maximumBytes: UInt64
    private let timestamp = ISO8601DateFormatter()
    private var reportedWriteFailure = false

    init(folder: URL, maximumBytes: UInt64 = 2 * 1_024 * 1_024) {
        directory = folder
        self.maximumBytes = maximumBytes
        timestamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    static func event(_ area: Area, _ message: String, level: Level = .notice) {
        shared.record(area, message, level: level)
    }

    // Error descriptions and helper output can contain paths, coordinates, or packets.
    // Pass a fixed operation and record only the error class and numeric code.
    static func failure(_ area: Area, _ operation: String, _ error: Error) {
        let code = (error as NSError).code
        event(area, "\(operation) [\(String(reflecting: type(of: error))) \(code)]", level: .error)
    }

    static func decoderExit(_ name: String, status: Int32, signaled: Bool, expected: Bool) {
        let reason = signaled ? "signal" : "exit code"
        let outcome = expected ? "finished" : "stopped unexpectedly"
        event(.decoder, "\(name) \(outcome) (\(reason) \(status)).", level: expected ? .notice : .error)
    }

    func record(_ area: Area, _ message: String, level: Level = .notice) {
        let date = Date.now
        let line = message.prefix(1_000).split(whereSeparator: \.isNewline).joined(separator: " ")
        Logger(subsystem: Self.subsystem, category: area.rawValue)
            .log(level: level.systemLevel, "\(level.rawValue, privacy: .public) \(line, privacy: .public)")
        queue.async { [self] in
            let data = Data("\(timestamp.string(from: date)) [pid=\(getpid())] [\(level.rawValue)] [\(area.rawValue)] \(line)\n".utf8)
            do {
                try append(data)
                reportedWriteFailure = false
            } catch {
                guard !reportedWriteFailure else { return }
                reportedWriteFailure = true
                Logger(subsystem: Self.subsystem, category: Area.app.rawValue)
                    .error("Could not write the Skywave support log (code \((error as NSError).code)).")
            }
        }
    }

    func flush() { queue.sync {} }

    static func prepareFolder(_ directory: URL = folder) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    private func append(_ data: Data) throws {
        guard data.count <= maximumBytes else { return }
        try Self.prepareFolder(directory)
        let lock = try openLog(directory.appendingPathComponent(".lock"))
        defer { try? lock.close() }
        while flock(lock.fileDescriptor, LOCK_EX) != 0 {
            guard errno == EINTR else { throw posixError() }
        }
        defer { flock(lock.fileDescriptor, LOCK_UN) }

        let current = directory.appendingPathComponent("Skywave.log")
        let files = FileManager.default
        let size = files.fileExists(atPath: current.path) ? try current.resourceValues(forKeys: [.fileSizeKey]).fileSize : nil
        if UInt64(size ?? 0) + UInt64(data.count) > maximumBytes {
            let first = directory.appendingPathComponent("Skywave.log.1")
            let second = directory.appendingPathComponent("Skywave.log.2")
            if files.fileExists(atPath: second.path) { try files.removeItem(at: second) }
            if files.fileExists(atPath: first.path) { try files.moveItem(at: first, to: second) }
            try files.moveItem(at: current, to: first)
        }
        let log = try openLog(current)
        defer { try? log.close() }
        try log.write(contentsOf: data)
    }

    private func openLog(_ url: URL) throws -> FileHandle {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw posixError() }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private func posixError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
