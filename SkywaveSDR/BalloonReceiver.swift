import Combine
import Darwin
import Foundation

struct BalloonDecoderTools {
    let tuner: URL
    let demodulator: URL
    let decoder: URL

    static func locate(preferred: String) -> Self? {
        let manager = FileManager.default
        var directories: [URL] = []
        if !preferred.isEmpty {
            directories.append(URL(fileURLWithPath: preferred, isDirectory: true))
        }
        if let directory = Bundle.main.object(forInfoDictionaryKey: "SkywaveDeveloperToolsPath") as? String {
            directories.append(URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent("balloon"))
        }
        for folder in ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"] {
            directories.append(URL(fileURLWithPath: folder, isDirectory: true))
        }
        guard let folder = directories.first(where: {
            manager.isExecutableFile(atPath: $0.appendingPathComponent("fsk_demod").path) &&
            manager.isExecutableFile(atPath: $0.appendingPathComponent("rs41mod").path)
        }),
              let tuner = ([folder] + directories).map({ $0.appendingPathComponent("rtl_fm") })
                .first(where: { manager.isExecutableFile(atPath: $0.path) }) else { return nil }
        return Self(tuner: tuner, demodulator: folder.appendingPathComponent("fsk_demod"),
                    decoder: folder.appendingPathComponent("rs41mod"))
    }

    func chain(frequency: UInt32, device: UInt32, messages: Pipe, diagnostics: Pipe) -> [Process] {
        let iq = Pipe()
        let symbols = Pipe()
        let capture = Process()
        capture.executableURL = tuner
        capture.arguments = ["-d", String(device), "-M", "raw", "-F", "9", "-s", "48000",
                             "-f", String(frequency - 12_000), "-"]
        capture.standardInput = FileHandle.nullDevice
        capture.standardOutput = iq
        capture.standardError = diagnostics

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
        return [rs41, demod, capture]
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

    func start(frequency: UInt32, tools: BalloonDecoderTools, session: RadioSession, receiverID: UInt32? = nil) {
        guard !busy else { return }
        busy = true
        failed = false
        stopRequested = false
        status = "Connecting to the receiver…"
        captureTask = Task {
            guard await session.releaseForExternalReceiver("Weather Balloon Tracker", receiverID: receiverID),
                  let device = session.externalReceiverDevice else {
                finish(Task.isCancelled ? "Reception stopped." : "Stop the current receiver activity and try again.",
                       failed: !Task.isCancelled)
                return
            }
            guard !stopRequested && !Task.isCancelled else {
                session.restoreAfterExternalReceiver()
                finish("Reception stopped.")
                return
            }
            let messages = Pipe()
            let diagnostics = Pipe()
            let chain = tools.chain(frequency: frequency, device: device.id, messages: messages, diagnostics: diagnostics)
            do {
                for stage in chain {
                    try stage.run()
                    children.append(stage)
                }
                status = "Listening for RS41 frames at \(String(format: "%.3f", Double(frequency) / 1e6)) MHz…"
            } catch {
                status = "Couldn’t start the RS41 receiver. \(error.localizedDescription)"
                failed = true
                // A pipe with no writer was never handed to a child. Close those endpoints here.
                try? diagnostics.fileHandleForWriting.close()
                try? messages.fileHandleForWriting.close()
                signalChildren(force: true)
            }
            consume(messages: messages, diagnostics: diagnostics, session: session)
        }
    }

    func stop() {
        guard busy, !stopRequested else { return }
        stopRequested = true
        status = "Stopping balloon reception…"
        captureTask?.cancel()
        signalChildren(force: false)
        let run = children.first
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, let run, self.children.first === run else { return }
            self.signalChildren(force: true)
        }
    }

    func stopForApplicationTermination() { signalChildren(force: true) }

    private func signalChildren(force: Bool) {
        for child in children.reversed() where child.isRunning {
            if force { kill(child.processIdentifier, SIGKILL) }
            else { child.terminate() }
        }
    }

    private func consume(messages: Pipe, diagnostics: Pipe, session: RadioSession) {
        let running = children
        DispatchQueue.global(qos: .utility).async {
            var pending = Data()
            let handle = messages.fileHandleForReading
            while let data = try? handle.read(upToCount: 8_192), !data.isEmpty {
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
            let diagnosticData = (try? diagnostics.fileHandleForReading.readToEnd()) ?? Data()
            let detail = String(decoding: diagnosticData.suffix(4_096), as: UTF8.self)
                .split(whereSeparator: \.isNewline).last.map(String.init)
            DispatchQueue.main.async {
                session.restoreAfterExternalReceiver()
                if self.stopRequested { self.finish("Reception stopped.") }
                else if self.failed { self.finish(self.status, failed: true) }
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
