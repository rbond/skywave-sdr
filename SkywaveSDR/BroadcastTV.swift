import Foundation
import Darwin

enum BroadcastTV {
    static let sampleRate: UInt32 = 8_000_000
    static let captureSeconds = 8
    static let scanSeconds = 2
    static let channels = 2...36

    static func frequency(for channel: Int) -> UInt32 {
        let mhz: Int
        switch channel {
        case 2...4: mhz = 57 + 6 * (channel - 2)
        case 5...6: mhz = 79 + 6 * (channel - 5)
        case 7...13: mhz = 177 + 6 * (channel - 7)
        default: mhz = 473 + 6 * (channel - 14)
        }
        return UInt32(mhz * 1_000_000)
    }

    static func compatible(_ device: RadioDevice) -> Bool { device.family.supportsBroadcastTV }

    static var defaultRuntime: URL {
        let packaged = Bundle.main.resourceURL?.appendingPathComponent("DecoderTools/broadcast-tv/runtime")
        if let packaged, BroadcastTVDecoder(runtime: packaged).isAvailable { return packaged }
        #if DEBUG
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/broadcast-tv/bootstrap/runtime")
        #else
        return packaged ?? Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/DecoderTools/broadcast-tv/runtime")
        #endif
    }
}

struct BroadcastTVChannel: Identifiable {
    let number: Int
    let programs: [BroadcastTVProgram]
    var id: Int { number }
    var frequencyMHz: UInt32 { BroadcastTV.frequency(for: number) / 1_000_000 }
}

struct BroadcastTVSignal: Decodable {
    let pilotDB: Double
    let contrastDB: Double
    let packetErrorPercent: Double?
    var detected: Bool { pilotDB >= 15 && contrastDB >= 3 }
}

struct BroadcastTVProgram: Decodable, Identifiable {
    struct Tags: Decodable { let service_name: String? }
    struct Stream: Decodable { let codec_type: String? }
    let program_id: Int
    let tags: Tags?
    let streams: [Stream]
    var id: Int { program_id }
    var title: String { tags?.service_name ?? "Program \(id)" }
    var hasVideo: Bool { streams.contains { $0.codec_type == "video" } }
}

// Cancels the blocking USB read or decoder process before the caller releases its receiver.
final class BroadcastTVJob: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var interrupt: (() -> Void)?

    func cancel() {
        lock.withLock {
            cancelled = true
            interrupt?()
        }
    }

    func capture(radio: ReceiverRadio, device: UInt32, antenna: ReceiverAntenna, frequency: UInt32, to url: URL,
                 seconds: Int = BroadcastTV.captureSeconds) async throws {
        try await Task.detached(priority: .userInitiated) {
            try self.checkCancellation()
            let connection = try radio.openIQ(device: device, antenna: antenna)
            defer { connection.close() }
            try connection.configureBroadcastTV(frequency: frequency, sampleRate: BroadcastTV.sampleRate)
            let file = try Self.createFile(url)
            defer { try? file.close() }
            try self.begin(interrupt: { connection.cancel() })
            defer { self.end() }

            let targetBytes = Int(BroadcastTV.sampleRate) * 4 * seconds
            let settleBytes = Int(BroadcastTV.sampleRate) * 4 / 2
            var settled = 0
            var written = 0
            var writeError: Error?
            try connection.read { buffer, count in
                let skipped = min(count, settleBytes - settled)
                settled += skipped
                let size = min(count - skipped, targetBytes - written)
                guard size > 0 else { return true }
                do {
                    try file.write(contentsOf: Data(bytesNoCopy: buffer.advanced(by: skipped), count: size, deallocator: .none))
                    written += size
                    return written < targetBytes
                } catch {
                    writeError = error
                    return false
                }
            }
            try self.checkCancellation()
            if let writeError { throw writeError }
            guard written == targetBytes else { throw RadioError.message("The receiver stopped before the TV capture finished.") }
            try file.close()
        }.value
    }

    func run(_ tool: URL, _ arguments: [String], in folder: URL, output: URL? = nil,
             allowEndOfFile: Bool = false) async throws {
        try await Task.detached(priority: .userInitiated) {
            let logURL = folder.appendingPathComponent("decoder.log")
            let log = try Self.createFile(logURL)
            let stdout = try output.map(Self.createFile)
            defer {
                try? log.close()
                try? stdout?.close()
            }
            let process = Self.process(tool, arguments, folder: folder)
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = stdout ?? log
            process.standardError = log

            try self.lock.withLock {
                guard !self.cancelled else { throw CancellationError() }
                try process.run()
                self.interrupt = { if process.isRunning { process.terminate() } }
            }
            defer { self.end() }
            process.waitUntilExit()
            let succeeded = process.terminationReason == .exit && process.terminationStatus == 0
            let details = succeeded ? "" : ((try? String(contentsOf: logURL, encoding: .utf8))?
                .split(whereSeparator: \.isNewline).suffix(2).joined(separator: " ") ?? "")
            // ffprobe can reach EOF before finding a usable transport stream on an empty or weak RF channel.
            let noTransport = allowEndOfFile && process.terminationReason == .exit && process.terminationStatus == 1 &&
                details.hasSuffix(": End of file")
            SkywaveLog.decoderExit("Broadcast TV helper", status: process.terminationStatus,
                                   signaled: process.terminationReason == .uncaughtSignal,
                                   expected: succeeded || noTransport || self.lock.withLock { self.cancelled })
            try self.checkCancellation()
            guard succeeded || noTransport else {
                throw RadioError.message(details.isEmpty ? "\(tool.lastPathComponent) exited with an error." : details)
            }
        }.value
    }

    func stream(radio: ReceiverRadio, device: UInt32, antenna: ReceiverAntenna, frequency: UInt32,
                program: Int?, decoder: BroadcastTVDecoder, folder: URL) async throws {
        guard let script = Bundle.main.url(forResource: "ATSCDecode", withExtension: "py") else {
            throw RadioError.message("The ATSC decoder script is missing from this Skywave build.")
        }
        try await Task.detached(priority: .userInitiated) {
            let connection = try radio.openIQ(device: device, antenna: antenna)
            defer { connection.close() }
            try connection.configureBroadcastTV(frequency: frequency, sampleRate: BroadcastTV.sampleRate)

            let samples = Pipe()
            let transport = Pipe()
            let sampleWriter = samples.fileHandleForWriting
            guard fcntl(sampleWriter.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
                throw RadioError.message("Couldn’t open the live TV sample pipe.")
            }

            let status = folder.appendingPathComponent("transport.json")
            let demodulator = Self.process(decoder.tool("python"), ["-I", "-B", script.path, "--live", status.path], folder: folder)
            demodulator.standardInput = samples.fileHandleForReading
            demodulator.standardOutput = transport.fileHandleForWriting
            let decodeLog = try Self.createFile(folder.appendingPathComponent("live-decoder.log"))
            demodulator.standardError = decodeLog

            let encoder = Self.process(decoder.tool("ffmpeg"), decoder.liveArguments(program: program), folder: folder)
            encoder.standardInput = transport.fileHandleForReading
            let encodeLog = try Self.createFile(folder.appendingPathComponent("live-player.log"))
            encoder.standardOutput = encodeLog
            encoder.standardError = encodeLog

            var launched: [Process] = []
            defer {
                try? samples.fileHandleForReading.close()
                try? sampleWriter.close()
                try? transport.fileHandleForReading.close()
                try? transport.fileHandleForWriting.close()
                let shuttingDown = launched.filter(\.isRunning)
                for process in shuttingDown { process.terminate() }
                for process in launched {
                    process.waitUntilExit()
                    let name = process === encoder ? "Broadcast TV encoder" : "Broadcast TV decoder"
                    SkywaveLog.decoderExit(name, status: process.terminationStatus,
                                           signaled: process.terminationReason == .uncaughtSignal,
                                           expected: shuttingDown.contains(process) || self.lock.withLock { self.cancelled })
                }
                try? decodeLog.close()
                try? encodeLog.close()
            }

            try self.lock.withLock {
                guard !self.cancelled else { throw CancellationError() }
                try encoder.run()
                launched.append(encoder)
                try demodulator.run()
                launched.append(demodulator)
                self.interrupt = {
                    connection.cancel()
                    for process in [demodulator, encoder] where process.isRunning { process.terminate() }
                }
            }
            defer { self.end() }
            try samples.fileHandleForReading.close()
            try transport.fileHandleForWriting.close()
            try transport.fileHandleForReading.close()

            let ready = status.deletingPathExtension().appendingPathExtension("ready")
            let deadline = ContinuousClock.now + .seconds(10)
            while !FileManager.default.fileExists(atPath: ready.path) {
                try self.checkCancellation()
                guard demodulator.isRunning, encoder.isRunning, ContinuousClock.now < deadline else {
                    throw RadioError.message("The live TV decoder couldn’t start. Check the decoder folder.")
                }
                try await Task.sleep(for: .milliseconds(50))
            }

            var warmupBytes = Int(BroadcastTV.sampleRate) * 4 / 2
            try connection.read { buffer, count in
                guard demodulator.isRunning, encoder.isRunning else { return false }
                let skip = min(warmupBytes, count)
                warmupBytes -= skip
                guard count > skip else { return true }
                do {
                    try sampleWriter.write(contentsOf: Data(bytesNoCopy: buffer.advanced(by: skip), count: count - skip, deallocator: .none))
                    return true
                } catch {
                    return false
                }
            }
            try self.checkCancellation()
            throw RadioError.message("Live TV stopped producing video. Check the RF channel, program number, and antenna.")
        }.value
    }

    private static func process(_ tool: URL, _ arguments: [String], folder: URL) -> Process {
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        process.currentDirectoryURL = folder
        var environment = ProcessInfo.processInfo.environment
        environment["XDG_CONFIG_HOME"] = folder.path
        environment["XDG_STATE_HOME"] = folder.path
        environment["XDG_CACHE_HOME"] = folder.path
        process.environment = environment
        return process
    }

    private func begin(interrupt: @escaping () -> Void) throws {
        try lock.withLock {
            guard !cancelled else { throw CancellationError() }
            self.interrupt = interrupt
        }
    }

    private func end() { lock.withLock { interrupt = nil } }

    func checkCancellation() throws {
        if lock.withLock({ cancelled }) { throw CancellationError() }
    }

    private static func createFile(_ url: URL) throws -> FileHandle {
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw RadioError.message("Couldn’t create a temporary TV file.")
        }
        return try FileHandle(forWritingTo: url)
    }
}

struct BroadcastTVDecoder {
    let runtime: URL

    func tool(_ name: String) -> URL { runtime.appendingPathComponent("bin").appendingPathComponent(name) }

    var isAvailable: Bool {
        ["python", "ffprobe", "ffmpeg"].allSatisfy { FileManager.default.isExecutableFile(atPath: tool($0).path) }
    }

    func liveArguments(program: Int?) -> [String] {
        let stream = program.map { "0:p:\($0)" } ?? "0"
        return [
            "-hide_banner", "-loglevel", "fatal", "-nostdin", "-y", "-f", "mpegts",
            "-probesize", "4000000", "-analyzeduration", "3000000", "-dts_delta_threshold", "2", "-i", "pipe:0",
            "-map", "\(stream):v:0", "-map", "\(stream):a:0?",
            "-vf", "yadif=deint=interlaced", "-c:v", "libx264", "-threads", "2", "-preset", "ultrafast",
            "-pix_fmt", "yuv420p", "-fps_mode", "vfr", "-force_key_frames", "expr:gte(t,n_forced*2)", "-c:a", "aac",
            "-f", "segment", "-segment_time", "2", "-reset_timestamps", "1",
            "-segment_list", "segments.csv", "-segment_list_size", "8", "-segment_list_flags", "+live",
            "segment-%09d.mp4"
        ]
    }

    func decode(_ iq: URL, in folder: URL, job: BroadcastTVJob, measureSignal: Bool = true) async throws -> BroadcastTVSignal? {
        guard let script = Bundle.main.url(forResource: "ATSCDecode", withExtension: "py") else {
            throw RadioError.message("The ATSC decoder script is missing from this Skywave build.")
        }
        let signal = folder.appendingPathComponent("signal.json")
        var arguments = ["-I", "-B", script.path, iq.path, transport(in: folder).path]
        if measureSignal { arguments += ["--signal", signal.path] }
        try await job.run(tool("python"), arguments, in: folder)
        guard measureSignal else { return nil }
        return try JSONDecoder().decode(BroadcastTVSignal?.self, from: Data(contentsOf: signal))
    }

    func transport(in folder: URL) -> URL { folder.appendingPathComponent("broadcast.ts") }

    func programs(in folder: URL, job: BroadcastTVJob, scanning: Bool = false) async throws -> [BroadcastTVProgram] {
        struct Response: Decodable { let programs: [BroadcastTVProgram]? }
        let transport = transport(in: folder)
        let size = try transport.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0 else { return [] }
        let result = folder.appendingPathComponent("programs.json")
        try await job.run(tool("ffprobe"), ["-v", "error", "-f", "mpegts", "-show_programs", "-show_entries",
                                          "program=program_id:program_tags=service_name:stream=codec_type",
                                          "-of", "json", transport.path], in: folder, output: result, allowEndOfFile: scanning)
        let response = try JSONDecoder().decode(Response.self, from: Data(contentsOf: result))
        return (response.programs ?? []).filter(\.hasVideo)
    }

    func prepare(_ program: BroadcastTVProgram, in folder: URL, job: BroadcastTVJob) async throws -> URL {
        let movie = folder.appendingPathComponent("program-\(program.id).mp4")
        if FileManager.default.fileExists(atPath: movie.path) { return movie }
        do {
            try await job.run(tool("ffmpeg"), [
                "-hide_banner", "-loglevel", "error", "-y",
                "-i", transport(in: folder).path, "-map", "0:p:\(program.id):v:0", "-map", "0:p:\(program.id):a:0?",
                "-t", String(BroadcastTV.captureSeconds),
                "-vf", "yadif=deint=interlaced", "-c:v", "libx264", "-preset", "ultrafast", "-pix_fmt", "yuv420p",
                "-c:a", "aac", "-movflags", "+faststart", movie.path
            ], in: folder)
            return movie
        } catch {
            try? FileManager.default.removeItem(at: movie)
            throw error
        }
    }
}
