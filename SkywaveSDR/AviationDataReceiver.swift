import AppKit
import Combine
import Darwin
import Foundation

enum AviationDataMode {
    case weather, datalink

    var name: String { self == .weather ? "Cockpit Weather" : "Aircraft Data Inbox" }
    func helper(piped: Bool) -> String {
        if self == .weather { return "dump978" }
        return piped ? "vdlm2dec-iq" : "vdlm2dec"
    }
    var frequency: UInt32 { self == .weather ? 978_000_000 : 137_025_000 }
    var sampleRate: UInt32 { self == .weather ? 2_083_334 : 2_000_000 }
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
    private var finishing = false
    private var sampleFeed: IQPipeFeed?
    private var feedTask: Task<Void, Never>?
    private var problem: String?
    private var runID = UUID()

    static func program(_ name: String, folder: String = "") -> URL? {
        var candidates: [URL] = []
        if !folder.isEmpty {
            candidates.append(URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(name))
        }
        if let tools = Bundle.main.skywaveDecoderTools {
            candidates.append(tools.appendingPathComponent("aviation-data/bin/\(name)"))
        }
        candidates += ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)"].map { URL(fileURLWithPath: $0) }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    func report(_ message: String) { if !active { status = message } }

    func start(_ mode: AviationDataMode, folder: String, session: RadioSession, receiverID: UInt32? = nil,
               antenna: ReceiverAntenna = .a,
               received: @escaping @MainActor ([String]) -> Void) {
        guard !active else { return }
        guard let device = session.receiverForService(receiverID) else {
            status = "Connect and select a receiver to start listening."
            return
        }
        let piped = device.family == .sdrplay
        let helper = mode.helper(piped: piped)
        let tuner = mode == .weather && !piped ? Self.program("rtl_sdr", folder: folder) : nil
        guard let decoder = Self.program(helper, folder: folder),
              mode != .weather || piped || tuner != nil else {
            let tools = mode == .weather && !piped ? "dump978 and rtl_sdr" : helper
            status = "Choose a folder containing \(tools) to receive live data."
            return
        }

        active = true
        stopping = false
        problem = nil
        status = "Waiting for \(device.name)…"
        let id = UUID()
        runID = id
        launch = Task {
            let acquired = await session.releaseForExternalReceiver(mode.name, receiverID: device.id,
                                                                    frequency: mode.frequency)
            guard acquired, let assigned = session.externalReceiverDevice else {
                active = false
                status = stopping ? "Reception stopped." : "The tuner is in use. Stop the current radio mode first."
                return
            }
            lease = true
            guard !stopping, !Task.isCancelled else { await finish(session); return }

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
            do {
                let rtlIndex = piped ? nil : try session.rtlDeviceIndex(for: assigned)
                if mode == .datalink {
                    let input = String(rtlIndex ?? mode.frequency)
                    child.arguments = ["-J", "-G", "-E", "-g", "395", "-r", input,
                                       "136.650", "136.700", "136.800", "136.975"]
                }
                if piped {
                    let iq = Pipe()
                    guard let radio = session.radio as? ReceiverRadio,
                          fcntl(iq.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
                        throw RadioError.message("Couldn’t open the aviation sample pipe.")
                    }
                    streams.append(iq)
                    child.standardInput = iq
                    try run(child, id: id, session: session)
                    let feed = IQPipeFeed()
                    sampleFeed = feed
                    feedTask = Task.detached(priority: .utility) {
                        feed.stream(radio: radio, device: assigned.id, antenna: antenna, to: iq.fileHandleForWriting) {
                            try $0.configure(frequency: mode.frequency, sampleRate: mode.sampleRate)
                        }
                    }
                } else if let tuner, let rtlIndex {
                    let iq = Pipe()
                    streams.append(iq)
                    child.standardInput = iq
                    try run(child, id: id, session: session)
                    let capture = Process()
                    let tunerDiagnostics = Pipe()
                    streams.append(tunerDiagnostics)
                    watch(tunerDiagnostics, lines: diagnosticLine)
                    capture.executableURL = tuner
                    capture.arguments = ["-d", String(rtlIndex), "-f", String(mode.frequency),
                                         "-s", String(mode.sampleRate), "-g", "45", "-"]
                    capture.standardOutput = iq
                    capture.standardError = tunerDiagnostics
                    try run(capture, id: id, session: session)
                } else {
                    try run(child, id: id, session: session)
                }
                status = mode == .weather ? "Listening for 978 MHz ground broadcasts." : "Listening on four U.S. VDL Mode 2 channels."
            } catch {
                SkywaveLog.failure(.decoder, "Could not start \(mode.name).", error)
                problem = "Could not start reception. \(error.localizedDescription)"
                if processes.isEmpty { await finish(session) } else { terminate() }
            }
        }
    }

    func stop() {
        guard active else { return }
        stopping = true
        status = "Stopping reception…"
        launch?.cancel()
        sampleFeed?.cancel()
        terminate()
    }

    func stopForQuit() {
        stopping = true
        launch?.cancel()
        sampleFeed?.cancel()
        for child in processes where child.isRunning { kill(child.processIdentifier, SIGKILL) }
    }

    private func run(_ child: Process, id: UUID, session: RadioSession) throws {
        let name = session.externalReceiverName ?? "Aviation data decoder"
        child.terminationHandler = { [weak self] process in
            let exitCode = process.terminationStatus
            let signaled = process.terminationReason == .uncaughtSignal
            Task { @MainActor [weak self] in
                guard let self, self.runID == id else { return }
                SkywaveLog.decoderExit(name, status: exitCode, signaled: signaled, expected: self.stopping)
                if !self.stopping, self.problem == nil {
                    self.problem = "The decoder exited (\(exitCode)). \(self.status)"
                }
                if self.processes.contains(where: { $0.isRunning }) { self.terminate() }
                else { await self.finish(session) }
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

    private func finish(_ session: RadioSession) async {
        guard active, !finishing else { return }
        finishing = true
        sampleFeed?.cancel()
        await feedTask?.value
        if !stopping, let error = sampleFeed?.error { problem = error }
        sampleFeed = nil
        feedTask = nil
        if lease {
            lease = false
            session.restoreAfterExternalReceiver()
        }
        // Release an unwired write end after a partial launch as well as normal exit.
        for stream in streams { try? stream.fileHandleForWriting.close() }
        streams.removeAll()
        processes.removeAll()
        active = false
        finishing = false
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
