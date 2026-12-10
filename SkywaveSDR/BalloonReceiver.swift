import Accelerate
import Combine
import Darwin
import Foundation

struct BalloonDecoderTools {
    let tuner: URL?
    let demodulator: URL
    let decoder: URL

    static func locate(preferred: String) -> Self? {
        let manager = FileManager.default
        var directories: [URL] = []
        if !preferred.isEmpty {
            directories.append(URL(fileURLWithPath: preferred, isDirectory: true))
        }
        if let directory = Bundle.main.skywaveDecoderTools {
            directories.append(directory.appendingPathComponent("balloon"))
        }
        for folder in ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"] {
            directories.append(URL(fileURLWithPath: folder, isDirectory: true))
        }
        guard let folder = directories.first(where: {
            manager.isExecutableFile(atPath: $0.appendingPathComponent("fsk_demod").path) &&
            manager.isExecutableFile(atPath: $0.appendingPathComponent("rs41mod").path)
        }) else { return nil }
        let tuner = ([folder] + directories).map { $0.appendingPathComponent("rtl_fm") }
            .first { manager.isExecutableFile(atPath: $0.path) }
        return Self(tuner: tuner, demodulator: folder.appendingPathComponent("fsk_demod"),
                    decoder: folder.appendingPathComponent("rs41mod"))
    }

    func chain(frequency: UInt32, rtlDevice: UInt32?, iq: Pipe, messages: Pipe, diagnostics: Pipe) -> [Process] {
        let symbols = Pipe()
        let demod = Process()
        demod.executableURL = demodulator
        demod.arguments = ["--cs16", "--fsk_lower", "1200", "--fsk_upper", "22800",
                           "--soft-dec", "--mask", "5000", "--nsym", "300", "-p", "5",
                           "2", "48000", "4800", "-", "-"]
        demod.standardInput = iq
        demod.standardOutput = symbols
        demod.standardError = FileHandle.nullDevice

        let rs41 = Process()
        rs41.executableURL = decoder
        rs41.arguments = ["--ptu2", "--json", "--silent", "--softin", "-i", "--jsn_cfq", String(frequency)]
        rs41.standardInput = symbols
        rs41.standardOutput = messages
        rs41.standardError = FileHandle.nullDevice
        guard let rtlDevice, let tuner else { return [rs41, demod] }
        let capture = Process()
        capture.executableURL = tuner
        capture.arguments = ["-d", String(rtlDevice), "-M", "raw", "-F", "9", "-s", "48000",
                             "-f", String(frequency - 12_000), "-"]
        capture.standardInput = FileHandle.nullDevice
        capture.standardOutput = iq
        capture.standardError = diagnostics
        return [rs41, demod, capture]
    }
}

// Preserve the legacy demodulator's 48 kS/s complex input and 12 kHz offset.
// The RSP supplies signed I/Q at 144 kS/s. Filter before dropping two samples out of three.
struct BalloonSampleDecimator {
    private static let taps: [Float] = {
        let count = 241
        let center = (count - 1) / 2
        let cutoff = 24_000.0 / 144_000
        let kernel: [Double] = (0..<count).map { index in
            let offset = Double(index - center)
            let sinc = offset == 0 ? 2 * cutoff : sin(2 * .pi * cutoff * offset) / (.pi * offset)
            let angle = 2 * Double.pi * Double(index) / Double(count - 1)
            return sinc * (0.42 - 0.5 * cos(angle) + 0.08 * cos(2 * angle))
        }
        let sum = kernel.reduce(0, +)
        return kernel.map { Float($0 / sum) }
    }()

    private var realHistory = [Float](repeating: 0, count: Self.taps.count - 1)
    private var imaginaryHistory = [Float](repeating: 0, count: Self.taps.count - 1)
    private var phase = 0

    mutating func process(_ input: UnsafeMutablePointer<UInt8>, _ bytes: Int) -> Data {
        let count = bytes / 4
        let outputCount = max(0, (count - phase + 2) / 3)
        let start = phase
        let (real, imaginary) = input.withMemoryRebound(to: Int16.self, capacity: count * 2) { iq in
            let real = Self.filter(iq, count: count, outputCount: outputCount, phase: start, history: &realHistory)
            let imaginary = Self.filter(iq + 1, count: count, outputCount: outputCount, phase: start, history: &imaginaryHistory)
            return (real, imaginary)
        }
        phase = (phase + 3 - count % 3) % 3
        var output = [Int16](repeating: 0, count: outputCount * 2)
        for index in 0..<outputCount {
            output[2 * index] = Int16(clamping: Int(real[index].rounded()))
            output[2 * index + 1] = Int16(clamping: Int(imaginary[index].rounded()))
        }
        return output.withUnsafeBytes { Data($0) }
    }

    private static func filter(_ input: UnsafePointer<Int16>, count: Int, outputCount: Int, phase: Int,
                               history: inout [Float]) -> [Float] {
        let previous = history.count
        var samples = history + [Float](repeating: 0, count: count)
        var output = [Float](repeating: 0, count: outputCount)
        samples.withUnsafeMutableBufferPointer { samples in
            guard let base = samples.baseAddress else { return }
            vDSP_vflt16(input, 2, base + previous, 1, vDSP_Length(count))
            if outputCount > 0 {
                vDSP_desamp(base + phase, 3, taps, &output, vDSP_Length(outputCount), vDSP_Length(taps.count))
            }
        }
        history = Array(samples.suffix(previous))
        return output
    }
}

private final class BalloonDiagnosticTail: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes = Data()

    func append(_ data: Data) {
        lock.withLock {
            bytes.append(data)
            if bytes.count > 4_096 { bytes = Data(bytes.suffix(4_096)) }
        }
    }

    var lastLine: String? {
        lock.withLock {
            String(decoding: bytes, as: UTF8.self).split(whereSeparator: \.isNewline).last.map(String.init)
        }
    }
}

@MainActor
final class BalloonReceiver: ObservableObject {
    @Published private(set) var tracks: [BalloonTelemetry.TrackID: BalloonTrack] = [:]
    @Published private(set) var busy = false
    @Published private(set) var status = "Enter a local RS41 frequency, or load a sample flight."
    @Published private(set) var failed = false

    private var children: [Process] = []
    private var stopRequested = false
    private var captureTask: Task<Void, Never>?
    private var sampleFeed: IQPipeFeed?

    func start(frequency: UInt32, tools: BalloonDecoderTools, session: RadioSession, receiverID: UInt32? = nil,
               antenna: ReceiverAntenna = .a) {
        guard !busy else { return }
        busy = true
        failed = false
        stopRequested = false
        status = "Connecting to the receiver…"
        captureTask = Task {
            guard await session.releaseForExternalReceiver("Weather Balloon Tracker", receiverID: receiverID,
                                                            frequency: frequency,
                                                            compatible: { $0.family == .sdrplay || tools.tuner != nil }),
                  let device = session.externalReceiver(for: "Weather Balloon Tracker") else {
                finish(Task.isCancelled ? "Reception stopped." : "Stop the current receiver activity and try again.",
                       failed: !Task.isCancelled)
                return
            }
            guard !stopRequested && !Task.isCancelled else {
                session.restoreAfterExternalReceiver("Weather Balloon Tracker")
                finish("Reception stopped.")
                return
            }
            let messages = Pipe()
            let diagnostics = Pipe()
            let iq = Pipe()
            let feedFinished = DispatchGroup()
            do {
                let rtlDevice = device.family == .rtlSDR ? try session.rtlDeviceIndex(for: device) : nil
                let chain = tools.chain(frequency: frequency, rtlDevice: rtlDevice, iq: iq, messages: messages, diagnostics: diagnostics)
                let radio = session.radio as? ReceiverRadio
                if rtlDevice == nil {
                    guard radio != nil, fcntl(iq.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
                        throw RadioError.message("Couldn’t open the balloon sample pipe.")
                    }
                    try? diagnostics.fileHandleForWriting.close()
                }
                for stage in chain {
                    try stage.run()
                    children.append(stage)
                }
                if rtlDevice == nil, let radio {
                    let feed = IQPipeFeed()
                    sampleFeed = feed
                    DispatchQueue.global(qos: .utility).async(group: feedFinished) {
                        var decimator = BalloonSampleDecimator()
                        feed.stream(radio: radio, device: device.id, antenna: antenna, to: iq.fileHandleForWriting,
                                    transform: { decimator.process($0, $1) }) {
                            try $0.configureBalloon(frequency: frequency - 12_000)
                        }
                    }
                }
                status = "Listening for RS41 frames at \(String(format: "%.3f", Double(frequency) / 1e6)) MHz…"
            } catch {
                SkywaveLog.failure(.decoder, "Could not start the weather balloon decoder.", error)
                status = "Couldn’t start the RS41 receiver. \(error.localizedDescription)"
                failed = true
                // A pipe with no writer was never handed to a child. Close those endpoints here.
                try? diagnostics.fileHandleForWriting.close()
                try? messages.fileHandleForWriting.close()
                try? iq.fileHandleForWriting.close()
                signalChildren(force: true)
            }
            consume(messages: messages, diagnostics: diagnostics, session: session, feedFinished: feedFinished)
        }
    }

    func stop() {
        guard busy, !stopRequested else { return }
        stopRequested = true
        status = "Stopping balloon reception…"
        captureTask?.cancel()
        sampleFeed?.cancel()
        signalChildren(force: false)
        let run = children.first
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, let run, self.children.first === run else { return }
            self.signalChildren(force: true)
        }
    }

    func stopForApplicationTermination() {
        sampleFeed?.cancel()
        signalChildren(force: true)
    }

    private func signalChildren(force: Bool) {
        for child in children.reversed() where child.isRunning {
            if force { kill(child.processIdentifier, SIGKILL) }
            else { child.terminate() }
        }
    }

    private func consume(messages: Pipe, diagnostics: Pipe, session: RadioSession, feedFinished: DispatchGroup) {
        let running = children
        let feed = sampleFeed
        let diagnosticTail = BalloonDiagnosticTail()
        let diagnosticsFinished = DispatchGroup()
        // rtl_fm must be able to report errors while the telemetry pipe stays open.
        // Waiting until exit to read stderr can fill that pipe and stall reception.
        DispatchQueue.global(qos: .utility).async(group: diagnosticsFinished) {
            let handle = diagnostics.fileHandleForReading
            defer { try? handle.close() }
            while true {
                let data = handle.availableData
                guard !data.isEmpty else { break }
                diagnosticTail.append(data)
            }
        }
        DispatchQueue.global(qos: .utility).async {
            var pending = Data()
            let handle = messages.fileHandleForReading
            defer { try? handle.close() }
            while true {
                // RS41 reports are small and sparse; do not wait for an 8 KB batch.
                let data = handle.availableData
                guard !data.isEmpty else { break }
                pending.append(data)
                let lines = pending.split(separator: 10, omittingEmptySubsequences: false)
                let points = lines.dropLast().compactMap { BalloonTelemetry.read(Data($0), source: .live) }
                pending = lines.last.map { Data($0.suffix(16_384)) } ?? Data()
                guard !points.isEmpty else { continue }
                DispatchQueue.main.async {
                    self.ingest(points)
                    if !self.stopRequested { self.status = "Receiving RS41 telemetry." }
                }
            }
            // Output EOF also covers a downstream error. Ensure the upstream USB owner exits.
            for child in running.reversed() where child.isRunning { kill(child.processIdentifier, SIGKILL) }
            for child in running { child.waitUntilExit() }
            feed?.cancel()
            feedFinished.wait()
            diagnosticsFinished.wait()
            let detail = diagnosticTail.lastLine
            DispatchQueue.main.async {
                for child in running {
                    SkywaveLog.decoderExit("Weather balloon decoder stage", status: child.terminationStatus,
                                           signaled: child.terminationReason == .uncaughtSignal, expected: self.stopRequested)
                }
                session.restoreAfterExternalReceiver("Weather Balloon Tracker")
                if self.stopRequested { self.finish("Reception stopped.") }
                else if self.failed { self.finish(self.status, failed: true) }
                else if let error = feed?.error { self.finish(error, failed: true) }
                else {
                    self.finish(detail.map { "Balloon receiver stopped. \($0)" } ?? "Balloon receiver stopped.",
                                failed: true)
                }
            }
        }
    }

    func importLog(_ url: URL) async {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let points = try await Task.detached(priority: .utility) {
                let file = try FileHandle(forReadingFrom: url)
                defer { try? file.close() }
                let limit = 8 * 1024 * 1024
                let data = try file.read(upToCount: limit + 1) ?? Data()
                guard data.count <= limit else { throw CocoaError(.fileReadTooLarge) }
                return data.split(separator: 10).compactMap { BalloonTelemetry.read(Data($0), source: .imported) }
            }.value
            guard !points.isEmpty else {
                show("No RS41 position records found. Choose an rs41mod JSON Lines log.", failed: true)
                return
            }
            ingest(points)
            show("Imported \(points.count.formatted()) RS41 position records.")
        } catch {
            show("Couldn’t read the balloon log. \(error.localizedDescription)", failed: true)
        }
    }

    func loadSample() {
        ingest(BalloonTrack.sample())
        show("Sample flight loaded.")
    }

    func show(_ status: String, failed: Bool = false) {
        self.status = status
        self.failed = failed
    }

    private func finish(_ status: String, failed: Bool = false) {
        children = []
        sampleFeed = nil
        busy = false
        stopRequested = false
        captureTask = nil
        show(status, failed: failed)
    }

    private func ingest(_ points: [BalloonTelemetry]) {
        var next = tracks
        for point in points {
            if next[point.track] != nil { next[point.track]?.append(point) }
            else { next[point.track] = BalloonTrack(point) }
        }
        let newest = next.values.sorted { $0.latest.time > $1.latest.time }.prefix(24)
        tracks = Dictionary(uniqueKeysWithValues: newest.map { ($0.id, $0) })
    }
}
