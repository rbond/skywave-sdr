import AppKit
import Combine
import Darwin
import Foundation

enum AviationDataMode {
    case weather, datalink, acars

    var name: String {
        switch self {
        case .weather: "Cockpit Weather"
        case .datalink: "Aircraft Data Inbox"
        case .acars: "ACARS Inbox"
        }
    }
    func helper(piped: Bool) -> String {
        if self == .weather { return "dump978" }
        if self == .acars { return "acarsdec" }
        return piped ? "vdlm2dec-iq" : "vdlm2dec"
    }
    var frequency: UInt32 {
        switch self {
        case .weather: 978_000_000
        case .datalink: 137_025_000
        case .acars: 131_325_000
        }
    }
    var sampleRate: UInt32 {
        switch self {
        case .weather: 2_083_334
        case .datalink: 2_000_000
        case .acars: 2_048_000
        }
    }

    static let acarsChannels: [UInt32] = [130_825_000, 131_125_000, 131_525_000, 131_550_000,
                                          131_650_000, 131_725_000, 131_825_000]
    static let acarsAdditionalChannels: [UInt32] = [129_125_000, 130_025_000, 130_425_000, 130_450_000]

    static func mhz(_ hz: UInt32) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), Double(hz) / 1_000_000)
    }

    func acarsArguments(channels: [UInt32], center: UInt32) -> [String] {
        ["--output", "json:file:path=-", "--iqfile", "file=/dev/stdin,sr=\(sampleRate),format=U8",
         "-T", "-A", "-i", "Skywave", "-c", Self.mhz(center)] + channels.map(Self.mhz)
    }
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
    private var signalTask: Task<Void, Never>?
    private var problem: String?
    private var runID = UUID()
    private weak var activeSession: RadioSession?
    private var activity: ExternalReceiverActivity?
    private var ownerName = ""

    private func publishActivity(_ state: ExternalReceiverActivity.State) {
        guard lease, var activity else { return }
        activity.state = state
        activity.signal = sampleFeed?.signal
        activity.sampleRate = activity.signal?.sampleRate ?? activity.sampleRate
        activity.gain = sampleFeed?.telemetry?.gain
        activity.rfOverload = sampleFeed?.telemetry?.hardwareOverload
        activity.iqClipping = sampleFeed?.telemetry?.iqClipping
        activity.gainError = sampleFeed?.telemetry?.gainError
        self.activity = activity
        activeSession?.updateExternalReceiverActivity(activity, for: ownerName)
    }

    private func receivedSamples(id: UUID) {
        guard active, lease, !stopping, runID == id else { return }
        publishActivity(.receiving)
    }

    static func program(_ name: String, folder: String = "") -> URL? {
        var candidates: [URL] = []
        if !folder.isEmpty {
            candidates.append(URL(fileURLWithPath: folder, isDirectory: true).appendingPathComponent(name))
        }
        if let tools = Bundle.main.skywaveDecoderTools {
            let directory = name == "acarsdec" ? "acars" : "aviation-data"
            candidates.append(tools.appendingPathComponent("\(directory)/bin/\(name)"))
        }
        candidates += ["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)"].map { URL(fileURLWithPath: $0) }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    func report(_ message: String) { if !active { status = message } }

    func start(_ mode: AviationDataMode, folder: String, session: RadioSession, receiverID: UInt32? = nil,
               antenna: ReceiverAntenna = .a, acarsChannel: UInt32? = nil,
               received: @escaping @MainActor ([String]) -> Void) {
        guard !active else { return }
        guard let device = session.receiverForExternalReception(mode.name, requestedID: receiverID) else {
            status = "Choose an available receiver to start listening."
            return
        }
        let piped = true // Skywave owns I/Q on both SDR families so the desk can share the live signal.
        let acarsChannels = acarsChannel.map { [$0] } ?? AviationDataMode.acarsChannels
        // Offset a single channel from the tuner DC spike.
        let frequency = mode == .acars ? acarsChannel.map { $0 + 100_000 } ?? mode.frequency : mode.frequency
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
        launch = Task { [self] in
            let acquired = await session.releaseForExternalReceiver(mode.name, receiverID: device.id,
                                                                    frequency: frequency)
            guard acquired, let assigned = session.externalReceiver(for: mode.name) else {
                active = false
                status = stopping ? "Reception stopped." : "The tuner is in use. Stop the current radio mode first."
                return
            }
            lease = true
            activeSession = session
            ownerName = mode.name
            let channels = mode == .acars ? acarsChannels : mode == .datalink
                ? [136_650_000, 136_700_000, 136_800_000, 136_975_000] : [mode.frequency]
            activity = ExternalReceiverActivity(state: .starting, frequencies: channels,
                                                detail: "Starting receiver and decoder…", sampleRate: mode.sampleRate, sharesSignal: true, antenna: assigned.family == .sdrplay ? antenna : nil)
            publishActivity(.starting)
            guard !stopping, !Task.isCancelled else { await finish(session); return }

            let output = Pipe()
            let diagnostics = Pipe()
            streams = [output, diagnostics]
            watch(output) { [self] lines in
                guard runID == id else { return }
                receivedSamples(id: id)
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
                } else if mode == .acars {
                    child.arguments = mode.acarsArguments(channels: acarsChannels, center: frequency)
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
                    let feed = IQPipeFeed(gain: assigned.family == .rtlSDR ? ReceiverGainSettings(rtlManualGain: 395) : nil, monitorSamples: true, previewRate: mode.sampleRate)
                    sampleFeed = feed
                    signalTask = Task { [weak self] in
                        while !Task.isCancelled {
                            guard let self, self.runID == id, self.lease, !self.stopping else { return }
                            self.publishActivity(self.activity?.state ?? .starting)
                            try? await Task.sleep(for: .milliseconds(200))
                        }
                    }
                    let samplesStarted: @Sendable () -> Void = { [weak self] in
                        Task { @MainActor [weak self] in self?.receivedSamples(id: id) }
                    }
                    feedTask = Task.detached(priority: .utility) {
                        feed.stream(radio: radio, device: assigned.id, antenna: antenna, to: iq.fileHandleForWriting,
                                    onFirstSamples: samplesStarted) {
                            try $0.configure(frequency: frequency, sampleRate: mode.sampleRate)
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
                switch mode {
                case .weather: status = "Listening for 978 MHz ground broadcasts."
                case .datalink: status = "Listening on four U.S. VDL Mode 2 channels."
                case .acars:
                    status = acarsChannel.map { "Listening for aircraft on \(AviationDataMode.mhz($0)) MHz." }
                        ?? "Listening for aircraft on \(acarsChannels.count) VHF ACARS channels."
                }
                activity?.detail = status
                publishActivity(piped ? .starting : .listening)
            } catch {
                SkywaveLog.failure(.decoder, "Could not start \(mode.name).", error)
                problem = "Could not start reception. \(error.localizedDescription)"
                activity?.detail = problem ?? status
                publishActivity(.failed)
                if processes.isEmpty { await finish(session) } else { terminate() }
            }
        }
    }

    func stop() {
        guard active else { return }
        stopping = true
        status = "Stopping reception…"
        publishActivity(.stopping)
        launch?.cancel()
        signalTask?.cancel(); signalTask = nil
        sampleFeed?.cancel()
        terminate()
    }

    func stopForQuit() {
        stopping = true
        launch?.cancel()
        signalTask?.cancel(); signalTask = nil
        sampleFeed?.cancel()
        for child in processes where child.isRunning { kill(child.processIdentifier, SIGKILL) }
    }

    private func run(_ child: Process, id: UUID, session: RadioSession) throws {
        let name = ownerName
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
        signalTask?.cancel(); signalTask = nil
        sampleFeed?.cancel()
        await feedTask?.value
        if !stopping, let error = sampleFeed?.error { problem = error }
        sampleFeed = nil
        feedTask = nil
        if lease {
            lease = false
            session.restoreAfterExternalReceiver(ownerName)
        }
        activity = nil
        activeSession = nil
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
            // A decoder may emit only one short message at a time. Read bytes
            // as they arrive, even while the child's write end stays open.
            while true {
                let chunk = reader.availableData
                guard !chunk.isEmpty else { break }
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
