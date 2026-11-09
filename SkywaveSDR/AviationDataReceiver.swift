import AppKit
import Combine
import Darwin
import Foundation

enum AviationDataMode {
    case weather, datalink

    var name: String { self == .weather ? "Cockpit Weather" : "Aircraft Data Inbox" }
    var helper: String { self == .weather ? "dump978" : "vdlm2dec" }
}

@MainActor
final class AviationDataReceiver: ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var status = "Ready to receive."
    private var processes: [Process] = []
    private var streams: [Pipe] = []
    private var launch: Task<Void, Never>?
    private var lease = false
    private var stopping = false
    private var problem: String?
    private var runID = UUID()

    static func program(_ name: String, folder: String = "") -> URL? {
        var candidates: [URL] = []
        if !folder.isEmpty {
            candidates.append(URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(name))
        }
        if let tools = Bundle.main.object(forInfoDictionaryKey: "SkywaveDeveloperToolsPath") as? String {
            candidates.append(URL(fileURLWithPath: tools).appendingPathComponent("aviation-data/bin/\(name)"))
        }
        candidates += ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)"].map { URL(fileURLWithPath: $0) }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    func report(_ message: String) { if !active { status = message } }

    func start(_ mode: AviationDataMode, folder: String, session: RadioSession, receiverID: UInt32? = nil,
               received: @escaping @MainActor ([String]) -> Void) {
        guard !active else { return }
        guard let decoder = Self.program(mode.helper, folder: folder),
              mode != .weather || Self.program("rtl_sdr", folder: folder) != nil else {
            let tools = mode == .weather ? "dump978 and rtl_sdr" : "vdlm2dec"
            status = "Choose a folder containing \(tools) to receive live data."
            return
        }

        active = true
        stopping = false
        problem = nil
        status = "Waiting for the V4…"
        let id = UUID()
        runID = id
        launch = Task {
            let acquired = await session.releaseForExternalReceiver(mode.name, receiverID: receiverID)
            guard acquired, let assigned = session.externalReceiverDevice else {
                active = false
                status = stopping ? "Reception stopped." : "The tuner is in use. Stop the current radio mode first."
                return
            }
            lease = true
            guard !stopping, !Task.isCancelled else { finish(session); return }

            let output = Pipe()
            let diagnostics = Pipe()
            streams = [output, diagnostics]
            watch(output) { [self] lines in
                guard runID == id else { return }
                received(lines)
            }
            let diagnosticLine: @MainActor ([String]) -> Void = { [self] lines in
                guard active, runID == id, !stopping, let latest = lines.last else { return }
                status = String(latest.prefix(320))
            }
            watch(diagnostics, lines: diagnosticLine)

            let child = Process()
            child.executableURL = decoder
            child.standardOutput = output
            child.standardError = diagnostics
            let device = String(assigned.id)
            do {
                switch mode {
                case .datalink:
                    child.arguments = ["-J", "-G", "-E", "-g", "395", "-r", device,
                                       "136.650", "136.700", "136.800", "136.975"]
                    try run(child, id: id, session: session)
                case .weather:
                    guard let rtl = Self.program("rtl_sdr", folder: folder) else { throw CocoaError(.fileNoSuchFile) }
                    let iq = Pipe()
                    streams.append(iq)
                    child.standardInput = iq
                    try run(child, id: id, session: session)
                    let tuner = Process()
                    let tunerDiagnostics = Pipe()
                    streams.append(tunerDiagnostics)
                    watch(tunerDiagnostics, lines: diagnosticLine)
                    tuner.executableURL = rtl
                    tuner.arguments = ["-d", device, "-f", "978000000", "-s", "2083334", "-g", "45", "-"]
                    tuner.standardOutput = iq
                    tuner.standardError = tunerDiagnostics
                    try run(tuner, id: id, session: session)
                }
                status = mode == .weather ? "Listening for 978 MHz ground broadcasts." : "Listening on four U.S. VDL Mode 2 channels."
            } catch {
                problem = "Could not start reception. \(error.localizedDescription)"
                if processes.isEmpty { finish(session) } else { terminate() }
            }
        }
    }

    func stop() {
        guard active else { return }
        stopping = true
        status = "Stopping reception…"
        launch?.cancel()
        terminate()
    }

    func stopForQuit() {
        stopping = true
        launch?.cancel()
        for child in processes where child.isRunning { kill(child.processIdentifier, SIGKILL) }
    }

    private func run(_ child: Process, id: UUID, session: RadioSession) throws {
        child.terminationHandler = { [weak self] process in
            let exitCode = process.terminationStatus
            Task { @MainActor [weak self] in
                guard let self, self.runID == id else { return }
                if !self.stopping, self.problem == nil {
                    self.problem = "The decoder exited (\(exitCode)). \(self.status)"
                }
                if self.processes.contains(where: { $0.isRunning }) { self.terminate() }
                else { self.finish(session) }
            }
        }
        try child.run()
        processes.append(child)
    }

    private func terminate() {
        let id = runID
        for child in processes where child.isRunning { child.interrupt() }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, self.runID == id else { return }
            for child in self.processes where child.isRunning { child.terminate() }
            try? await Task.sleep(for: .seconds(2))
            guard self.runID == id else { return }
            for child in self.processes where child.isRunning { kill(child.processIdentifier, SIGKILL) }
        }
    }

    private func finish(_ session: RadioSession) {
        guard active else { return }
        if lease {
            lease = false
            session.restoreAfterExternalReceiver()
        }
        // Release an unwired write end after a partial launch as well as normal exit.
        for stream in streams { try? stream.fileHandleForWriting.close() }
        streams.removeAll()
        processes.removeAll()
        active = false
        status = problem ?? "Reception stopped."
    }

    private func watch(_ pipe: Pipe, lines: @escaping @MainActor ([String]) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let reader = pipe.fileHandleForReading
            var pending = Data()
            while let chunk = try? reader.read(upToCount: 8_192), !chunk.isEmpty {
                pending.append(chunk)
                let parts = pending.split(separator: 10, omittingEmptySubsequences: false)
                let complete = parts.dropLast().compactMap { String(data: $0, encoding: .utf8) }.filter { !$0.isEmpty }
                pending = parts.last.map { Data($0.suffix(64 * 1024)) } ?? Data()
                if !complete.isEmpty { Task { @MainActor in lines(complete) } }
            }
            if let last = String(data: pending, encoding: .utf8), !last.isEmpty {
                Task { @MainActor in lines([last]) }
            }
        }
    }
}
