import Combine
import Darwin
import Foundation

enum GPSSignalIQFormat: String, CaseIterable, Identifiable {
    case cs8 = "CS8"
    case cs16 = "CS16"

    var id: Self { self }
    var label: String { self == .cs8 ? "Signed 8-bit I/Q" : "Signed 16-bit I/Q" }
}

enum GNSSLiveSource: String, CaseIterable, Identifiable {
    case sdr = "SDR receiver", kenwood = "Kenwood USB GPS", kenwoodBluetooth = "Kenwood Bluetooth GPS"
    case radtel = "Radtel USB GPS", radtelBluetooth = "Radtel Bluetooth GPS"
    var id: Self { self }
    var isKenwood: Bool { self == .kenwood || self == .kenwoodBluetooth }
    var isRadtel: Bool { self == .radtel || self == .radtelBluetooth }
    var isRadio: Bool { isKenwood || isRadtel }
}

enum GPSSignalPocketSDR {
    static func sampleRate(for constellation: GNSSConstellation, sdrplay: Bool) -> UInt32 {
        guard sdrplay else { return 2_400_000 }
        switch constellation {
        case .gps: return 2_048_000
        case .glonass: return 10_000_000
        case .galileo, .beidou: return 6_000_000
        }
    }

    static func executable(preferredPath: String) -> URL? {
        let manager = FileManager.default
        if !preferredPath.isEmpty {
            return manager.isExecutableFile(atPath: preferredPath) ? URL(fileURLWithPath: preferredPath) : nil
        }
        let relative = "gps-lab/runtime/bin/pocket_trk"
        var locations: [URL] = []
        if let directory = Bundle.main.skywaveDecoderTools {
            locations.append(directory.appendingPathComponent(relative))
        }
        var parent = Bundle.main.bundleURL.deletingLastPathComponent()
        while parent.path != "/" {
            if parent.lastPathComponent == ".build" {
                locations.append(parent.appendingPathComponent("tools/" + relative))
                break
            }
            parent.deleteLastPathComponent()
        }
        locations += ["/opt/homebrew/bin/pocket_trk", "/opt/local/bin/pocket_trk", "/usr/local/bin/pocket_trk"]
            .map { URL(fileURLWithPath: $0) }
        return locations.first { manager.isExecutableFile(atPath: $0.path) }
    }

    static func arguments(input: URL, format: GPSSignalIQFormat, rate: Double, constellation: GNSSConstellation) -> [String] {
        let sampleRate = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), rate)
        let channels = constellation.searchRange
        return ["-sig", constellation.signal, "-prn", "\(channels.lowerBound)-\(channels.upperBound)",
                "-f", sampleRate, "-fo", String(constellation.centerMHz), "-fmt", format.rawValue,
                "-fd", "10000", "-nmea", "position.nmea", "-log", "tracking.csv", input.path]
    }
}

struct GPSSignalSpectrum {
    static let historyDepth = 80
    let sampleRate: UInt32
    let centerFrequency: UInt32
    var rows: [[Float]] = []
}

private final class GPSSpectrumTap: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [[Float]] = []
    // Only the IQ feed calls sample. The UI polls pending frames under the lock.
    private var nextFrame = ContinuousClock.now

    func sample(_ buffer: UnsafePointer<UInt8>, count: Int, signed16: Bool) {
        let now = ContinuousClock.now
        let fftSize = 4_096
        let byteCount = fftSize * (signed16 ? 4 : 2)
        guard now >= nextFrame, count >= byteCount else { return }
        nextFrame = now + .milliseconds(125)

        let bins: [Float]
        if signed16 {
            bins = ReceiverRadio.spectrum(signed16: UnsafeRawBufferPointer(start: buffer, count: byteCount),
                                          fftSize: fftSize, binCount: 512)
        } else {
            let samples = Array(UnsafeBufferPointer(start: buffer, count: byteCount))
            bins = ReceiverRadio.spectrum(samples, fftSize: fftSize, binCount: 512)
        }
        lock.withLock {
            pending.append(bins)
            if pending.count > GPSSignalSpectrum.historyDepth { pending.removeFirst() }
        }
    }

    func drain() -> [[Float]] {
        lock.withLock {
            let rows = pending
            pending.removeAll()
            return rows
        }
    }
}

@MainActor
final class GPSSignalReceiver: ObservableObject {
    enum Source: String {
        case live = "RTL-SDR · Live", sdrplay = "SDRplay · Live", iq = "I/Q recording",
             nmea = "Imported NMEA", example = "Example data", kenwood = "Kenwood USB GPS · Live",
             kenwoodBluetooth = "Kenwood Bluetooth GPS · Live"
        case radtel = "Radtel USB GPS · Live", radtelBluetooth = "Radtel Bluetooth GPS · Live"
        var isRadtel: Bool { self == .radtel || self == .radtelBluetooth }
    }

    @Published private(set) var busy = false
    @Published private(set) var status = "Ready to listen for GPS L1 signals."
    @Published private(set) var problem = false
    @Published private(set) var fix: GPSSignalFix?
    @Published private(set) var satellites: [GPSSignalSatellite] = []
    @Published private(set) var navigation = GPSNavigationData()
    @Published private(set) var broadcastTime: GPSNavigationData.BroadcastTime?
    @Published private(set) var utcClock: GPSUTCClock?
    @Published private(set) var spectrum: GPSSignalSpectrum?
    @Published private(set) var source: Source?
    @Published private(set) var constellation: GNSSConstellation = .gps
    @Published private(set) var inputTelemetry: IQPipeTelemetry?
    private(set) var diagnosticFixAt: Date?
    private(set) var diagnosticNMEACount = 0

    private var parsed = GPSSignalData()
    private var process: Process?
    private var sampleFeed: IQPipeFeed?
    private var run: Task<Void, Never>?
    private var stopping = false
    private var kenwoodTask: Task<Void, Error>?
    private var kenwoodRun: UUID?
    private var externalRun: UUID?
    private weak var externalSession: RadioSession?
    private var receivedIQ = false
    private var requestedSDRplayGain = ReceiverGainSettings()
    private var externalAntenna: ReceiverAntenna?
    private var externalBiasT = false
    let bluetoothGPS: KenwoodBluetoothGPS
    let radtelGPS: RadtelGPS
    private var bluetoothObserver: AnyCancellable?
    private var radtelObserver: AnyCancellable?

    init(bluetoothGPS: KenwoodBluetoothGPS? = nil, radtelGPS: RadtelGPS? = nil) {
        self.bluetoothGPS = bluetoothGPS ?? KenwoodBluetoothGPS()
        self.radtelGPS = radtelGPS ?? RadtelGPS()
        bluetoothObserver = self.bluetoothGPS.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        radtelObserver = self.radtelGPS.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        self.radtelGPS.onUpdate = { [weak self] in
            guard let self, self.source?.isRadtel == true else { return }
            self.busy = self.radtelGPS.active
            self.status = self.radtelGPS.status; self.problem = self.radtelGPS.failed
            self.diagnosticFixAt = self.radtelGPS.fix?.timestamp
            self.fix = self.radtelGPS.fix.map {
                .init(latitude: $0.latitude, longitude: $0.longitude, altitude: nil, hdop: nil, satellitesUsed: 0, utc: "")
            }
            self.utcClock = nil; self.satellites = []
            if !self.busy { self.stopping = false }
        }
        self.bluetoothGPS.onUpdate = { [weak self] lines, fix in
            guard let self, self.source == .kenwoodBluetooth else { return }
            self.updateKenwood(lines: lines, fix: fix)
        }
        self.bluetoothGPS.onState = { [weak self] in
            guard let self, self.source == .kenwoodBluetooth else { return }
            self.busy = self.bluetoothGPS.active
            self.stopping = self.bluetoothGPS.stopping
            self.status = self.bluetoothGPS.status; self.problem = self.bluetoothGPS.failed
            if !self.busy { self.fix = nil; self.satellites = []; self.utcClock = nil }
        }
    }

    func startKenwoodBluetooth(_ id: UUID) {
        guard !busy else { return }
        reset(source: .kenwoodBluetooth, constellation: .gps)
        bluetoothGPS.start(id)
    }

    func startRadtel(_ endpoint: RadioEndpoint) {
        guard !busy else { return }
        reset(source: endpoint.kind == .bluetoothLE ? .radtelBluetooth : .radtel, constellation: .gps)
        radtelGPS.start(endpoint)
    }

    func setSDRplayGain(_ gain: ReceiverGainSettings) {
        guard source == .sdrplay, busy, !stopping else { return }
        requestedSDRplayGain = gain
        sampleFeed?.setGain(gain)
    }

    private func publishExternalActivity(_ state: ExternalReceiverActivity.State? = nil) {
        guard externalRun != nil, let externalSession else { return }
        let telemetry = sampleFeed?.telemetry
        if inputTelemetry != telemetry { inputTelemetry = telemetry }
        externalSession.updateExternalReceiverActivity(.init(state: state ?? (stopping ? .stopping : receivedIQ ? .receiving : .starting),
            frequencies: [constellation.centerFrequency], detail: status,
            sampleRate: GPSSignalPocketSDR.sampleRate(for: constellation, sdrplay: source == .sdrplay),
            rfOverload: telemetry?.hardwareOverload, iqClipping: source == .sdrplay ? nil : telemetry?.iqClipping,
            gainError: telemetry?.gainError, signal: sampleFeed?.signal, sharesSignal: true, gain: telemetry?.gain,
            antenna: externalAntenna, biasT: externalBiasT), for: "GNSS Lab")
    }

    static func supports(_ device: RadioDevice, in session: RadioSession, constellation: GNSSConstellation) -> Bool {
        if constellation == .glonass { return device.family == .sdrplay }
        return device.family == .sdrplay || session.radio.snapshot().devices.filter { $0.family == .rtlSDR }.count == 1
    }

    func select(_ constellation: GNSSConstellation) {
        guard !busy else { return }
        reset(source: nil, constellation: constellation)
        status = "Ready to listen for \(constellation.rawValue) \(constellation.signalName)."
    }

    func startKenwood(portID: String, baud: Int = 9_600,
                      discover: @escaping @Sendable () -> [SerialPacketPort] = { SerialPacketPort.discover() },
                      connect: @escaping @Sendable (SerialPacketPort, Int) throws -> any SerialPacketTransport = { try SerialPacketConnection(port: $0, baud: $1, allowWrites: true) }) {
        guard !busy else { return }
        let token = UUID()
        guard KenwoodUseMonitor.shared.begin(id: token, portID: portID, owner: .gnss,
                                              stop: { [weak self] in self?.stop() }) else {
            status = KenwoodUseMonitor.shared.startBlocker(for: portID) ?? "The Kenwood is unavailable."
            return
        }
        reset(source: .kenwood, constellation: .gps)
        busy = true; stopping = false
        status = "Opening Kenwood GPS; its TNC mode and GPS output will be restored when stopped…"
        kenwoodRun = token
        KenwoodUseMonitor.shared.setDetail(token, status)
        let worker = Task.detached(priority: .utility) { [weak self] in
            guard let port = discover().first(where: { $0.id == portID }), port.supportsKenwoodSetup else {
                throw KenwoodControlError.message("Select a connected TH-D74 USB port.")
            }
            try await KenwoodControlSession(transport: connect(port, baud)).monitorGPS(batteryUpdate: { [weak self] reading in
                Task { @MainActor [weak self] in
                    guard let self, self.kenwoodRun == token, !self.stopping else { return }
                    KenwoodBatteryMonitor.shared.record(reading, for: portID)
                }
            }, settingsUpdate: { [weak self] settings in
                Task { @MainActor [weak self] in
                    guard let self, self.kenwoodRun == token, !self.stopping else { return }
                    KenwoodBandMonitor.shared.record(settings, for: portID)
                    KenwoodUseMonitor.shared.update(token, phase: .connected)
                    KenwoodUseMonitor.shared.setDetail(token, "Connected · configuring Kenwood USB GPS output…")
                }
            }) { [weak self] lines, fix in
                Task { @MainActor [weak self] in
                    guard let self, self.kenwoodRun == token, !self.stopping else { return }
                    self.updateKenwood(lines: lines, fix: fix)
                }
            }
        }
        kenwoodTask = worker
        run = Task { [self] in
            defer {
                KenwoodBandMonitor.shared.invalidate(portID)
                KenwoodUseMonitor.shared.end(token)
                kenwoodTask = nil; kenwoodRun = nil
                busy = false; stopping = false; run = nil
                fix = nil; satellites = []; utcClock = nil
            }
            do { try await worker.value }
            catch is CancellationError {
                status = "Kenwood GPS stopped; original radio mode and GPS output restored."
            } catch {
                SkywaveLog.failure(.receiver, "GNSS Lab Kenwood GPS input failed.", error)
                var message = error.localizedDescription
                if let serial = error as? SerialPacketError, case .system(_, let code) = serial, code == EBUSY {
                    message += " Stop APRS or any other session using this Kenwood USB port first."
                }
                showError(message)
            }
        }
    }

    private func updateKenwood(lines: [String], fix current: KenwoodGPSFix?) {
        diagnosticNMEACount = min(1_000_000_000, diagnosticNMEACount + lines.count)
        diagnosticFixAt = current?.timestamp
        KenwoodUseMonitor.shared.update(kenwoodRun, phase: current == nil ? .connected : .receiving)
        for line in lines { parsed.ingestNMEA(line) }
        satellites = parsed.satellites(live: true).map { satellite in
            var satellite = satellite
            if current == nil { satellite.used = false }
            return satellite
        }
        let metadata = parsed.currentFix(live: true)
        fix = current.map { current in
            let matched = metadata.flatMap { abs($0.latitude - current.latitude) < 0.00001 && abs($0.longitude - current.longitude) < 0.00001 ? $0 : nil }
            let seconds = Int(current.timestamp.timeIntervalSince1970).quotientAndRemainder(dividingBy: 86_400).remainder
            return GPSSignalFix(latitude: current.latitude, longitude: current.longitude, altitude: matched?.altitude,
                                hdop: matched?.hdop, satellitesUsed: matched?.satellitesUsed ?? 0, utc: GPSUTCClock.text(seconds: seconds))
        }
        status = current != nil ? "Kenwood USB GPS position received · \(diagnosticNMEACount) NMEA sentences · \(satellites.count) satellites reported."
            : "Kenwood GPS connected · no current fix. Enable GPS (400), USB GPS output (981) and give the radio a clear view of the sky."
        if let kenwoodRun { KenwoodUseMonitor.shared.setDetail(kenwoodRun, status) }
    }

    func start(executable: URL, session: RadioSession, input: URL? = nil,
               format: GPSSignalIQFormat = .cs8, rate: Double = 2.4, gain: Int = 30,
               receiverID: UInt32? = nil, antenna: ReceiverAntenna = .a, biasT: Bool = false,
               sdrGain: ReceiverGainSettings = ReceiverGainSettings()) {
        guard !busy else { return }
        let constellation = self.constellation
        let signal = "\(constellation.rawValue) \(constellation.signalName)"
        let searching = "Searching for \(signal). A first fix can take several minutes."
        let live = input == nil
        let device = live ? session.receiverForExternalReception("GNSS Lab", requestedID: receiverID) {
            Self.supports($0, in: session, constellation: constellation)
        } : nil
        if live && device == nil {
            session.radio.discover()
            showError(constellation == .glonass ? "Connect an SDRplay receiver for live GLONASS reception."
                      : "Connect an SDRplay receiver or one RTL-SDR for live reception.")
            return
        }
        guard rate.isFinite, (1.0...20.0).contains(rate) else {
            showError("Enter a recording sample rate between 1 and 20 MS/s.")
            return
        }
        let sdrplay = device?.family == .sdrplay
        guard live || constellation != .glonass || rate >= 9 else {
            showError("Use 9 MS/s or more to cover all GLONASS L1 frequency channels.")
            return
        }
        reset(source: live ? (sdrplay ? .sdrplay : .live) : .iq, constellation: constellation)
        let liveSampleRate = GPSSignalPocketSDR.sampleRate(for: constellation, sdrplay: sdrplay)
        let spectrumTap = live ? GPSSpectrumTap() : nil
        if live { spectrum = GPSSignalSpectrum(sampleRate: liveSampleRate, centerFrequency: constellation.centerFrequency) }
        status = live ? "Opening \(device?.name ?? "the receiver") at \(constellation.centerLabel)…" : "Opening the recorded signal…"
        busy = true
        stopping = false
        requestedSDRplayGain = sdrGain
        externalAntenna = device?.family == .sdrplay ? antenna : nil
        externalBiasT = biasT
        let id = UUID()
        run = Task { [self, session] in
            var acquired = false
            let accessed = input?.startAccessingSecurityScopedResource() ?? false
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("Skywave-GPS-\(UUID())", isDirectory: true)
            defer {
                externalRun = nil; externalSession = nil; receivedIQ = false; inputTelemetry = nil
                if acquired { session.restoreAfterExternalReceiver("GNSS Lab") }
                if accessed { input?.stopAccessingSecurityScopedResource() }
                try? FileManager.default.removeItem(at: root)
                process = nil
                sampleFeed = nil
                busy = false
                stopping = false
                run = nil
            }
            if live {
                acquired = await session.releaseForExternalReceiver("GNSS Lab", receiverID: device?.id,
                                                                     frequency: constellation.centerFrequency,
                                                                     compatible: { Self.supports($0, in: session, constellation: constellation) })
                guard acquired else {
                    if stopping { status = "Satellite reception stopped." }
                    else { showError("The USB receiver is busy. Stop the other receiver mode and try again.") }
                    return
                }
                externalRun = id; externalSession = session; receivedIQ = false
                publishExternalActivity()
            }
            if stopping { status = "Satellite reception stopped."; return }

            do {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
                let child = Process()
                child.executableURL = executable
                child.currentDirectoryURL = root
                let source: (pipe: Pipe, feed: IQPipeFeed, radio: ReceiverRadio, deviceID: UInt32)?
                if let device {
                    let pipe = Pipe()
                    guard let radio = session.radio as? ReceiverRadio,
                          fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
                        throw RadioError.message("Couldn’t open the GNSS sample pipe.")
                    }
                    source = (pipe, IQPipeFeed(gain: sdrplay ? requestedSDRplayGain : ReceiverGainSettings(rtlManualGain: gain * 10),
                        sampleFormat: sdrplay ? .signed16 : .unsigned8, monitorSamples: true,
                        previewRate: GPSSignalPocketSDR.sampleRate(for: constellation, sdrplay: sdrplay)), radio, device.id)
                    child.standardInput = pipe
                    child.arguments = GPSSignalPocketSDR.arguments(input: URL(fileURLWithPath: "/dev/stdin"),
                                                                   format: sdrplay ? .cs16 : .cs8,
                                                                   rate: Double(liveSampleRate) / 1_000_000,
                                                                   constellation: constellation)
                } else {
                    guard let input else { throw RadioError.message("Choose a GNSS I/Q recording.") }
                    source = nil
                    child.standardInput = FileHandle.nullDevice
                    child.arguments = GPSSignalPocketSDR.arguments(input: input, format: format, rate: rate, constellation: constellation)
                }
                child.standardOutput = FileHandle.nullDevice
                let errorFile = root.appendingPathComponent("decoder-errors.txt")
                try Data().write(to: errorFile)
                let errors = try FileHandle(forWritingTo: errorFile)
                defer { try? errors.close() }
                child.standardError = errors
                let lib = executable.deletingLastPathComponent().deletingLastPathComponent()
                    .appendingPathComponent("lib/SoapySDR/modules0.8")
                if FileManager.default.fileExists(atPath: lib.path) {
                    var environment = ProcessInfo.processInfo.environment
                    environment["SOAPY_SDR_PLUGIN_PATH"] = lib.path
                    child.environment = environment
                }
                try child.run()
                SkywaveLog.event(.decoder, "GNSS decoder started (\(live ? "live" : "recording")).")
                process = child
                sampleFeed = source?.feed
                let feedTask = source.map { source in
                    Task.detached(priority: .utility) {
                        source.feed.stream(radio: source.radio, device: source.deviceID, antenna: antenna,
                                           to: source.pipe.fileHandleForWriting,
                                           transform: { buffer, count in
                            spectrumTap?.sample(buffer, count: count, signed16: sdrplay)
                            if sdrplay { return Data(bytesNoCopy: buffer, count: count, deallocator: .none) }
                            return Self.signedRTLSamples(buffer, count)
                        }, onFirstSamples: { [weak self] in
                            Task { @MainActor [weak self] in
                                guard let self, self.externalRun == id, !self.stopping, self.process?.isRunning == true else { return }
                                self.receivedIQ = true
                                self.publishExternalActivity()
                            }
                        }) {
                            try $0.configureGPS(constellation: constellation, biasT: biasT, gain: gain)
                        }
                    }
                }
                var tracking = LineReader(url: root.appendingPathComponent("tracking.csv"))
                var nmea = LineReader(url: root.appendingPathComponent("position.nmea"))
                status = searching
                repeat {
                    tracking.read { parsed.ingestTracking($0) }
                    nmea.read { parsed.ingestNMEA($0) }
                    refresh(live: live)
                    updateSpectrum(from: spectrumTap)
                    if !stopping {
                        if fix != nil { status = "\(constellation.rawValue) position fix received." }
                        else if !satellites.isEmpty { status = "Tracking satellites · waiting for a position fix." }
                        else { status = searching }
                    }
                    publishExternalActivity()
                    if child.isRunning { try? await Task.sleep(for: .milliseconds(350)) }
                } while child.isRunning
                child.waitUntilExit()
                SkywaveLog.decoderExit("GNSS decoder", status: child.terminationStatus,
                                       signaled: child.terminationReason == .uncaughtSignal,
                                       expected: stopping || (!live && child.terminationStatus == 0))
                publishExternalActivity(stopping ? .stopping : .failed)
                source?.feed.cancel()
                await feedTask?.value
                tracking.read(drain: true) { parsed.ingestTracking($0) }
                nmea.read(drain: true) { parsed.ingestNMEA($0) }
                refresh(live: live)
                updateSpectrum(from: spectrumTap)
                if stopping { status = "Satellite reception stopped." }
                else if let error = source?.feed.error { showError(error) }
                else if child.terminationStatus != 0 || live {
                    let handle = try? FileHandle(forReadingFrom: errorFile)
                    defer { try? handle?.close() }
                    let bytes = (try? handle?.read(upToCount: 8_192)) ?? Data()
                    let detail = String(decoding: bytes, as: UTF8.self).split(whereSeparator: \.isNewline).last
                    showError(detail.map { "GNSS decoder stopped · \($0.prefix(170))" }
                              ?? "GNSS decoder stopped (exit \(child.terminationStatus)).")
                } else {
                    status = fix == nil ? "Recording complete · no position fix decoded." : "Recording complete · position fix decoded."
                }
                publishExternalActivity(problem ? .failed : .stopping)
            } catch {
                SkywaveLog.failure(.decoder, "Could not run the GNSS decoder.", error)
                showError("Couldn’t run the GNSS decoder. \(error.localizedDescription)")
                publishExternalActivity(.failed)
            }
        }
    }

    private nonisolated static func signedRTLSamples(_ buffer: UnsafeMutablePointer<UInt8>, _ count: Int) -> Data {
        // RTL offset-binary bytes become Pocket SDR's signed 8-bit I/Q.
        for index in 0..<count { buffer[index] ^= 0x80 }
        return Data(bytesNoCopy: buffer, count: count, deallocator: .none)
    }

    func stop() {
        guard busy, !stopping else { return }
        stopping = true
        if source?.isRadtel == true { radtelGPS.stop(); return }
        if source == .kenwoodBluetooth { bluetoothGPS.stop(); return }
        if source == .kenwood {
            KenwoodUseMonitor.shared.update(kenwoodRun, phase: .stopping)
            status = "Stopping Kenwood GPS and restoring its original settings…"
            if let kenwoodRun { KenwoodUseMonitor.shared.setDetail(kenwoodRun, status) }
            kenwoodRun = nil
            kenwoodTask?.cancel()
            return
        }
        status = "Stopping satellite reception…"
        publishExternalActivity(.stopping)
        sampleFeed?.cancel()
        guard let child = process, child.isRunning else { return }
        child.interrupt()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard self?.process === child, child.isRunning else { return }
            child.terminate()
            try? await Task.sleep(for: .seconds(2))
            guard self?.process === child, child.isRunning else { return }
            kill(child.processIdentifier, SIGKILL)
        }
    }

    func importNMEA(_ url: URL) {
        guard !busy else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let limit = 4 * 1024 * 1024
            let data = try handle.read(upToCount: limit + 1) ?? Data()
            guard data.count <= limit else { throw CocoaError(.fileReadTooLarge) }
            reset(source: .nmea, constellation: constellation)
            for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
                parsed.ingestNMEA(String(line))
            }
            refresh(live: false)
            status = fix != nil || !satellites.isEmpty ? "Loaded \(url.lastPathComponent)." : "No position fix or \(constellation.rawValue) satellites found in this NMEA log."
        } catch {
            showError("Couldn’t read the NMEA file. \(error.localizedDescription)")
        }
    }

    func loadExample() {
        guard !busy else { return }
        reset(source: .example, constellation: .gps)
        let example = ["GPGGA,123519,3748.246,N,12224.738,W,1,06,0.9,25.2,M,-30.2,M,,",
                       "GPGSA,A,3,03,06,10,14,22,29,,,,,,,1.4,0.9,1.1,1",
                       "GPGSV,2,1,07,03,19,178,32,06,62,083,44,10,40,251,39,14,33,312,37",
                       "GPGSV,2,2,07,22,59,151,42,29,21,035,33,31,09,282,25"]
        for line in example {
            let checksum = line.utf8.reduce(UInt8(0), ^)
            parsed.ingestNMEA("$" + line + String(format: "*%02X", checksum))
        }
        refresh(live: false)
        status = "Example satellite measurements and position."
    }

    func showError(_ message: String) {
        problem = true
        status = message
    }

    private func reset(source: Source?, constellation: GNSSConstellation) {
        diagnosticFixAt = nil
        diagnosticNMEACount = 0
        self.source = source
        self.constellation = constellation
        parsed = GPSSignalData(constellation: constellation)
        satellites = []
        navigation = GPSNavigationData()
        broadcastTime = nil
        utcClock = nil
        spectrum = nil
        fix = nil
        problem = false
    }

    private func refresh(live: Bool) {
        let updated = parsed.satellites(live: live)
        if updated != satellites { satellites = updated }
        let updatedFix = parsed.currentFix(live: live)
        if updatedFix != fix {
            fix = updatedFix
            diagnosticFixAt = live && updatedFix != nil ? .now : nil
        }
        if parsed.navigation != navigation { navigation = parsed.navigation }
        let time = parsed.currentBroadcastTime(live: live)
        if broadcastTime != time { broadcastTime = time }
        if live, let clock = parsed.liveClock(), utcClock != clock,
           utcClock.map({ clock.receivedAt >= $0.receivedAt }) ?? true {
            utcClock = clock
        }
    }

    private func updateSpectrum(from tap: GPSSpectrumTap?) {
        guard let tap, var spectrum else { return }
        let newRows = tap.drain()
        guard !newRows.isEmpty else { return }
        spectrum.rows.insert(contentsOf: newRows.reversed(), at: 0)
        if spectrum.rows.count > GPSSignalSpectrum.historyDepth {
            spectrum.rows.removeLast(spectrum.rows.count - GPSSignalSpectrum.historyDepth)
        }
        self.spectrum = spectrum
    }

    private struct LineReader {
        let url: URL
        private var handle: FileHandle?
        private var pending = Data()

        init(url: URL) { self.url = url }

        mutating func read(drain: Bool = false, receive: (String) -> Void) {
            if handle == nil { handle = try? FileHandle(forReadingFrom: url) }
            guard let handle else { return }
            repeat {
                guard let chunk = try? handle.read(upToCount: 131_072), !chunk.isEmpty else { return }
                pending.append(chunk)
                guard let end = pending.lastIndex(of: 10) else {
                    if pending.count > 4096 { pending.removeAll() }
                    continue
                }
                for line in String(decoding: pending[..<end], as: UTF8.self).split(whereSeparator: \.isNewline) {
                    receive(String(line))
                }
                pending = Data(pending[pending.index(after: end)...])
            } while drain
        }
    }
}
