import Combine
import Foundation

final class FakeRadio: ScanRadio, @unchecked Sendable {
    var frequency: UInt32=94_900_000
    var mode=ReceiverMode.hdRadio
    var program: UInt32=1
    var running=true
    var muted=false
    var audioVolume:Float=0.25
    var audioMuted=false
    var listeningSquelch: [String: ReceiverSquelchSettings] = [:]
    var epoch=0
    var frame=0
    var freezeFrame = false
    var replaying = false
    var signalLevel: Float = -40
    var measuring = false
    func setRFMeasurement(_ enabled: Bool) { measuring = enabled }
    var audioTapForEpochEpoch: Int?
    func setAudioTap(epoch: Int, receive: @escaping @Sendable ([Float], Date) -> Void) { audioTapForEpochEpoch = epoch }
    func clearAudioTap() { audioTapForEpochEpoch = nil }
    static let captureSampleRate = 20
    var recordingEnabled = false
    private var capture: TransmissionCapture?
    func setTransmissionCapture(_ enabled: Bool) { recordingEnabled = enabled }
    func transmissionCapture(epoch: Int) -> TransmissionCapture? {
        guard recordingEnabled, self.epoch == epoch else { return nil }
        return capture
    }
    var weather=false
    var digitalLock=false
    var fmStereoLocked = false
    var fmOverload = false
    var fmRDSReceiving = false
    var fmPI: UInt16? = 0x1234
    var fail=false
    var signals: [UInt32] = []
    var dcSpike = false
    var devices = [RadioDevice(id: 0, name: "Test receiver")]
    var startedDevice: UInt32?
    private var antenna = ReceiverAntenna.a
    var startedAntenna: ReceiverAntenna?
    func setAntenna(_ antenna: ReceiverAntenna) { self.antenna = antenna }
    func discover() {}
    func tune(_ f: UInt32) { frequency=f }
    func tune(_ f: UInt32,mode: ReceiverMode?) { frequency=f; if let mode { self.mode=mode } }
    func scanTune(_ f: UInt32, mode: ReceiverMode) -> Int {
        frequency = f
        self.mode = mode
        epoch += 1
        capture = recordingEnabled ? TransmissionCapture(sampleRate: Self.captureSampleRate) : nil
        return epoch
    }
    func settings()->(frequency:UInt32,mode:ReceiverMode,program:UInt32,running:Bool) { (frequency,mode,program,running) }
    func setScanMuted(_ value:Bool) { muted=value }
    func selectHDProgram(_ value:UInt32) { program=value }
    func setMode(_ value:ReceiverMode) { mode=value }
    func setForceMono(_ value:Bool) {}
    func setAudio(volume:Float,muted:Bool) { audioVolume=volume; audioMuted=muted }
    var deskMonitoringAudio = true
    var starts = 0, stops = 0
    func setMonitoringAudio(_ enabled: Bool) { deskMonitoringAudio = enabled }
    func setListeningSquelch(_ settings: [String: ReceiverSquelchSettings]) { listeningSquelch = settings }
    var serviceGain: ReceiverGainSettings?
    func setServiceGain(_ gain: ReceiverGainSettings?) { serviceGain = gain }
    func start(device:UInt32,frequency:UInt32) {
        starts += 1
        startedDevice=device; startedAntenna=antenna; running=true; self.frequency=frequency
    }
    func stop() { stops += 1; running=false }
    func snapshot()->RadioSnapshot {
        var result=RadioSnapshot()
        result.running=running && !fail; result.status=fail ? "Disconnected" : "Receiving"
        if !freezeFrame { frame += 1 }
        result.frame = frame
        result.replaying = replaying
        result.mode = mode
        result.tunedFrequency=frequency; result.tuneEpoch=epoch
        if mode == .adsb, let startedDevice {
            result.deskGainDevice = startedDevice
            if devices.first(where: { $0.id == startedDevice })?.family == .rtlSDR {
                result.rtlTunerGains = [0, 125, 297, 496]
            }
        }
        result.spectrum=[Float](repeating:-75,count:256)
        for i in 124...132 { result.spectrum[i] = -35 }
        result.hd.synchronized=digitalLock
        result.stereoLocked = mode == .broadcastFM && fmStereoLocked
        if weather && mode == .hdRadio {
            let data=try! Data(contentsOf:URL(fileURLWithPath:"SkywaveSDR/Assets.xcassets/AppIcon.appiconset/icon_16x16@1x.png"))
            result.hd.weather.accept(type:13,sequence:1,timestamp:Date().timeIntervalSince1970,north:40,west: -80,south:30,east: -70,name:"test",data:data)
        }
        result.devices = devices
        result.tunerOffset = mode.tunerOffset
        result.activitySpectrum = [Float](repeating: -85, count: 8192)
        if dcSpike {
            result.activitySpectrum[4095...4097] = [-66, -60, -66]
        }
        for signal in signals {
            let bin = 4096 + Int((Double(Int64(signal) - Int64(frequency) - Int64(result.tunerOffset)) / 250).rounded())
            if result.activitySpectrum.indices.contains(bin) { result.activitySpectrum[bin] = signalLevel }
        }
        if measuring {
            result.rfReading = RFReading.measure(result.activitySpectrum, rate: result.inputRate,
                                                offset: result.tunerOffset, wide: false)
        }
        result.carrierMargin=30
        result.rds.pi=fmPI; result.rds.station="TEST FM"; result.rds.text="Scan test"
        if mode == .broadcastFM {
            result.rds.receiving = fmRDSReceiving
            if fmOverload {
                result.rfOverload = true
                result.deskGainDevice = startedDevice
                result.activitySpectrum = []
                for i in 119...137 { result.spectrum[i] = -35 }
            }
        }
        return result
    }
}

private final class ReindexingRTLBackend: IQReceiverBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var inventory = RTLDeviceInventory()
    private var enumerated = [
        RadioDevice(id: 0, name: "RTL A", identity: "rtl:A"),
        RadioDevice(id: 1, name: "RTL B", identity: "rtl:B")
    ]

    func discover() throws -> [RadioDevice] {
        lock.withLock { inventory.resolve(enumerated).map(\.device) }
    }

    func rtlDeviceIndex(for id: UInt32) throws -> UInt32 {
        try lock.withLock {
            guard let entry = inventory.resolve(enumerated).first(where: { $0.device.id == id }) else {
                throw RadioError.message("Receiver unavailable")
            }
            return entry.index
        }
    }

    func removeFirstDongle() {
        lock.withLock { enumerated = [RadioDevice(id: 0, name: "RTL B", identity: "rtl:B")] }
    }

    func open(device: UInt32, antenna: ReceiverAntenna) throws -> any IQReceiverConnection {
        _ = try rtlDeviceIndex(for: device)
        return TestSweepConnection()
    }
}

private final class TestSweepConnection: IQReceiverConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func configure(frequency: UInt32, sampleRate: UInt32) throws {
        if CellularBand.low600.downlink.contains(frequency) {
            throw RadioError.message("Simulated transient tuner error")
        }
    }

    func read(_ receive: @escaping (UnsafeMutablePointer<UInt8>, Int) -> Bool) throws {
        var block = [UInt8](repeating: 127, count: 4_096)
        while !lock.withLock({ cancelled }) {
            if !block.withUnsafeMutableBufferPointer({ receive($0.baseAddress!, $0.count) }) { return }
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    func cancel() { lock.withLock { cancelled = true } }
    func close() {}
}

private final class PhoneInventoryBackend: IQReceiverBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var devices: [RadioDevice]
    init(_ devices: [RadioDevice]) { self.devices = devices }
    func discover() throws -> [RadioDevice] { lock.withLock { devices } }
    func remove(_ id: UInt32) { lock.withLock { devices.removeAll { $0.id == id } } }
    func open(device: UInt32, antenna: ReceiverAntenna) throws -> any IQReceiverConnection { TestSweepConnection() }
}

private final class TestPacketConnection: SerialPacketTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var delivered = false
    private var disconnected = false
    private var closed = false
    var isClosed: Bool { lock.withLock { closed } }
    private let source: APRSInputSource
    private(set) var writes = 0
    init(source: APRSInputSource) { self.source = source }
    func disconnect() { lock.withLock { disconnected = true } }
    func read() throws -> [UInt8]? {
        Thread.sleep(forTimeInterval: 0.005)
        return try lock.withLock {
            if disconnected { throw SerialPacketError.unavailable }
            guard !delivered else { return nil }
            delivered = true
            if source == .kiss {
                let packet = try APRSOutboundPacket.beacon(from: "N0TEST", path: "", latitude: 39.656, longitude: -104.98, symbol: "-", comment: "Test")
                return KISSFrame.data(packet.ax25)
            }
            return Array("N0TEST>APRS:!3939.38N/10459.00W>Test position\r\n".utf8)
        }
    }
    func close() { lock.withLock { closed = true } }
    func write(_ bytes: [UInt8]) throws {
        try lock.withLock {
            if disconnected { throw SerialPacketError.unavailable }
            writes += 1
        }
    }
}

private final class QuietACARSConnection: IQReceiverConnection, @unchecked Sendable {
    let lock = NSLock()
    var emitSamples = false
    var failConfiguration = false
    var cancelled = false
    var closed = false
    var configuredFrequency: UInt32?
    var signed16Samples = false
    var clipSamples = false
    var overload: Bool?
    var failGain = false
    var streamFailure: SDRplayFailure?
    var gains: [ReceiverGainSettings] = []
    var hardwareOverload: Bool? { lock.withLock { overload } }
    func configureGPS(constellation: GNSSConstellation, biasT: Bool, gain: Int) throws {
        try configure(frequency: constellation.centerFrequency, sampleRate: 2_048_000)
    }
    func applyDeskGain(_ gain: ReceiverGainSettings) throws {
        try lock.withLock {
            gains.append(gain)
            if failGain { throw RadioError.message("Simulated GNSS gain failure") }
        }
    }
    func configure(frequency: UInt32, sampleRate: UInt32) throws {
        try lock.withLock {
            if failConfiguration { throw RadioError.message("Simulated ACARS configuration failure") }
            configuredFrequency = frequency
        }
    }
    func read(_ receive: @escaping (UnsafeMutablePointer<UInt8>, Int) -> Bool) throws {
        var bytes = [UInt8](repeating: 127, count: 4096)
        while !lock.withLock({ cancelled }) {
            if let failure = lock.withLock({ streamFailure }) { throw failure }
            let (emit, wide, clip) = lock.withLock { (emitSamples, signed16Samples, clipSamples) }
            if emit {
                for index in bytes.indices { bytes[index] = wide ? (clip ? (index.isMultiple(of: 2) ? 255 : 127) : 0) : (clip ? 0 : 127) }
                if !bytes.withUnsafeMutableBufferPointer({ receive($0.baseAddress!, $0.count) }) { return }
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
    }
    func cancel() { lock.withLock { cancelled = true } }
    func close() { lock.withLock { closed = true } }
}

private struct QuietACARSBackend: IQReceiverBackend {
    let devices: [RadioDevice]
    let receiverID: UInt32
    let connection: QuietACARSConnection
    func discover() throws -> [RadioDevice] { devices }
    func open(device: UInt32, antenna: ReceiverAntenna) throws -> any IQReceiverConnection {
        precondition(device == receiverID, "ACARS opened the wrong receiver")
        return connection
    }
}

@main struct ScanChecks {
    private final class RemoteTapCounts: @unchecked Sendable {
        let lock = NSLock()
        var remote = 0
        var decoder = 0
    }

    @MainActor static func checkIPhoneAudioTap() async throws {
        let device = RadioDevice(id: 0, name: "Simulated RTL-SDR")
        let connection = QuietACARSConnection(); connection.emitSamples = true
        let radio = ReceiverRadio(backend: QuietACARSBackend(devices: [device], receiverID: device.id, connection: connection), monitorAudio: false)
        let counts = RemoteTapCounts()
        radio.setAudioTap(epoch: 0) { samples, _ in
            precondition(!samples.isEmpty)
            counts.lock.withLock { counts.decoder += 1 }
        }
        radio.setRemoteAudioTap { samples, rate, stereo in
            precondition(!stereo, "Weather audio must stay mono for stereo-capable phones")
            precondition(!samples.isEmpty && samples.count.isMultiple(of: 2) && rate == 48_000)
            counts.lock.withLock { counts.remote += 1 }
        }
        radio.setAudio(volume: 0, muted: true)
        radio.tune(162_550_000, mode: .weather)
        radio.start(device: device.id, frequency: 162_550_000)
        defer { radio.stop() }
        try await SDRplayRecoveryChecks.wait { counts.lock.withLock { counts.remote > 4 && counts.decoder > 4 } }
        radio.setScanMuted(true)
        try await Task.sleep(for: .milliseconds(100))
        let (remoteBefore, decoderBefore) = counts.lock.withLock { (counts.remote, counts.decoder) }
        try await SDRplayRecoveryChecks.wait { counts.lock.withLock { counts.decoder > decoderBefore + 4 } }
        precondition(counts.lock.withLock { counts.remote == remoteBefore }, "Scan audio leaked to the remote")
        radio.setScanMuted(false)
        try await SDRplayRecoveryChecks.wait { counts.lock.withLock { counts.remote > remoteBefore + 4 } }
        radio.setRemoteAudioTap(nil)
        try await Task.sleep(for: .milliseconds(100))
        let (remoteAfter, decoderAfter) = counts.lock.withLock { (counts.remote, counts.decoder) }
        try await SDRplayRecoveryChecks.wait { counts.lock.withLock { counts.decoder > decoderAfter + 4 } }
        precondition(counts.lock.withLock { counts.remote == remoteAfter }, "Remote tap did not detach")
        radio.stop()
        await radio.waitUntilStopped()
        precondition(connection.lock.withLock { connection.closed })
        print("PASS: iPhone audio and decoder taps coexist, Mac mute is independent, scan audio is suppressed, remote detaches without affecting capture, and the receiver closes")
    }

    @MainActor static func checkGNSSActivityAndGain() async throws {
        @MainActor func wait(_ condition: () -> Bool) async throws {
            for _ in 0..<1000 { if condition() { return }; try await Task.sleep(for: .milliseconds(10)) }
            preconditionFailure("Timed out waiting for GNSS activity/gain")
        }
        let quiet = [UInt8](repeating: 127, count: 1000), clipped = [UInt8](repeating: 0, count: 1000)
        precondition(!Data().withUnsafeBytes { IQSampleClipping.detected(in: $0, format: .unsigned8) })
        precondition(!quiet.withUnsafeBytes { IQSampleClipping.detected(in: $0, format: .unsigned8) })
        precondition(clipped.withUnsafeBytes { IQSampleClipping.detected(in: $0, format: .unsigned8) })
        precondition([Int16.max, .min].withUnsafeBytes { IQSampleClipping.detected(in: $0, format: .signed16) })
        precondition(![Int16](repeating: 0, count: 100).withUnsafeBytes { IQSampleClipping.detected(in: $0, format: .signed16) })
        for state in [ExternalReceiverActivity.State.starting, .stopping, .failed] { precondition(!state.isReceiving) }
        precondition(ExternalReceiverActivity.State.receiving.isReceiving && ExternalReceiverActivity.State.listening.isReceiving)
        let folder = URL(fileURLWithPath: ".build/gnss-status-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let helper = folder.appendingPathComponent("pocket_trk")
        try "#!/usr/bin/env python3\nimport sys\nwhile sys.stdin.buffer.read(4096): pass\n".write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let rtl = RadioDevice(id: 0, name: "RTL-SDR", family: .rtlSDR)
        let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay", family: .sdrplay)
        for target in [rtl, rsp] {
            for desk in [rtl, rsp] {
                let connection = QuietACARSConnection()
                connection.signed16Samples = target.family == .sdrplay
                connection.overload = target.family == .sdrplay ? false : nil
                let radio = ReceiverRadio(backend: QuietACARSBackend(devices: [rtl, rsp], receiverID: target.id, connection: connection), monitorAudio: false)
                radio.discover()
                try await wait { radio.snapshot().devices.count == 2 }
                let path = folder.appendingPathComponent(UUID().uuidString)
                let session = RadioSession(radio: radio, preferences: ProfilePreferences(), pinDatabaseURL: path.appendingPathExtension("sqlite"), transmissionFolder: path.appendingPathExtension("clips"))
                session.selectReceiver(desk.id)
                let other = target == rtl ? rsp : rtl
                let acquired = await session.releaseForExternalReceiver("Companion", receiverID: other.id, frequency: 131_550_000)
                precondition(acquired)
                let companion = ExternalReceiverActivity(state: .receiving, frequencies: [131_550_000], detail: "Other receiver")
                session.updateExternalReceiverActivity(companion, for: "Companion")
                let receiver = GPSSignalReceiver()
                if target == rsp && desk == rtl { receiver.select(.glonass) }
                let initial = ReceiverGainSettings(rspLNA: 1, rspAutomaticIF: false, rspIFReduction: 43)
                receiver.start(executable: helper, session: session, receiverID: target.id, sdrGain: initial)
                try await wait { connection.lock.withLock { connection.configuredFrequency != nil } }
                try await Task.sleep(for: .milliseconds(400))
                precondition(session.externalReservation(for: "GNSS Lab")?.activity?.state == .starting)
                connection.lock.withLock { connection.emitSamples = true }
                try await wait { session.externalReservation(for: "GNSS Lab")?.activity?.state == .receiving }
                precondition(receiver.fix == nil && receiver.satellites.isEmpty, "The test unexpectedly decoded navigation data")
                let activity = session.externalReservation(for: "GNSS Lab")!.activity!
                precondition(activity.frequencies == [receiver.constellation.centerFrequency] && activity.iqClipping == (target == rsp ? nil : false))
                precondition(activity.sampleRate == GPSSignalPocketSDR.sampleRate(for: receiver.constellation, sdrplay: target == rsp))
                precondition(session.foregroundExternalReceiver?.name == (target == desk ? "GNSS Lab" : "Companion"))
                if target == rsp {
                    precondition(connection.lock.withLock { connection.gains.last } == initial)
                    let changed = ReceiverGainSettings(rspLNA: 5, rspAutomaticIF: false, rspIFReduction: 59)
                    receiver.setSDRplayGain(changed)
                    try await wait { connection.lock.withLock { connection.gains.last == changed } }
                    connection.lock.withLock { connection.failGain = true }
                    receiver.setSDRplayGain(ReceiverGainSettings(rspLNA: 2))
                    try await wait { receiver.inputTelemetry?.gainError != nil }
                    precondition(receiver.busy && session.externalReservation(for: "GNSS Lab")?.activity?.state == .receiving)
                    connection.lock.withLock { connection.failGain = false; connection.overload = true }
                    receiver.setSDRplayGain(changed)
                    try await wait { receiver.inputTelemetry?.gainError == nil && receiver.inputTelemetry?.hardwareOverload == true }
                } else {
                    receiver.setSDRplayGain(initial)
                    precondition(connection.lock.withLock { connection.gains == [ReceiverGainSettings(rtlManualGain: 300)] })
                    precondition(receiver.inputTelemetry?.hardwareOverload == nil)
                }
                connection.lock.withLock { connection.clipSamples = true }
                try await wait { receiver.inputTelemetry?.iqClipping == true }
                connection.lock.withLock { connection.clipSamples = false; if target == rsp { connection.overload = false } }
                try await wait { receiver.inputTelemetry?.iqClipping == false && receiver.inputTelemetry?.hardwareOverload != true }
                precondition(session.externalReservation(for: "Companion")?.activity == companion && session.deskGain == ReceiverGainSettings())
                receiver.stop()
                precondition(session.externalReservation(for: "GNSS Lab")?.activity?.state == .stopping)
                try await wait { !receiver.busy }
                precondition(receiver.inputTelemetry == nil && session.externalReservation(for: "GNSS Lab") == nil && connection.lock.withLock { connection.closed })
                precondition(session.externalReservation(for: "Companion")?.activity == companion)
                session.restoreAfterExternalReceiver("Companion")
            }
        }
        let bad = QuietACARSConnection(); bad.failConfiguration = true
        let radio = ReceiverRadio(backend: QuietACARSBackend(devices: [rtl], receiverID: rtl.id, connection: bad), monitorAudio: false)
        radio.discover(); try await wait { !radio.snapshot().devices.isEmpty }
        let session = RadioSession(radio: radio, preferences: ProfilePreferences(), pinDatabaseURL: folder.appendingPathComponent("failed.sqlite"), transmissionFolder: folder.appendingPathComponent("failed-clips"))
        var falselyReceiving = false
        let observation = session.externalReceiverTelemetry.$activities.sink { activities in
            if activities["GNSS Lab"]?.state == .receiving { falselyReceiving = true }
        }
        let receiver = GPSSignalReceiver(); receiver.start(executable: helper, session: session, receiverID: rtl.id)
        try await wait { !receiver.busy }
        precondition(receiver.problem && !falselyReceiving && session.externalReservation(for: "GNSS Lab") == nil)
        observation.cancel()
        print("PASS: GNSS sample-driven Starting/Receiving/Stopping with no fix, RTL/SDRplay and both desk roles, native-format clipping, hardware overload, live gain/error recovery and owner-isolated cleanup")
    }

    @MainActor static func checkAPRSGain() async throws {
        let rtl = RadioDevice(id: 0, name: "RTL", family: .rtlSDR, identity: "aprs-rtl")
        let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "RSP", family: .sdrplay, identity: "aprs-rsp")
        for deskDevice in [rtl, rsp] {
            for target in [rtl, rsp] {
                for aprsFirst in [false, true] {
                    let desk = FakeRadio(), spare = FakeRadio()
                    desk.devices = [rtl, rsp]; spare.devices = desk.devices; desk.running = false; spare.running = false
                    let root = URL(fileURLWithPath: ".build/aprs-gain-\(UUID())")
                    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                    defer { try? FileManager.default.removeItem(at: root) }
                    let prefs = ProfilePreferences()
                    let session = RadioSession(radio: desk, preferences: prefs, pinDatabaseURL: root.appendingPathComponent("pins.sqlite"), transmissionFolder: root.appendingPathComponent("clips"), backgroundRadio: spare)
                    session.selectReceiver(deskDevice.id)
                    let other = target == rtl ? rsp : rtl
                    let aprsRadio = target == deskDevice ? desk : spare, peer = target == deskDevice ? spare : desk
                    let initial = ReceiverGainSettings(rtlManualGain: 297, rspLNA: 3, rspAutomaticIF: false, rspIFReduction: 44)
                    let peerGain = ReceiverGainSettings(rtlManualGain: 125, rspLNA: 1)
                    session.setAPRSGain(initial, for: target); session.setFTGain(peerGain, for: other)
                    func startAPRS() -> Bool { session.startAPRSListening(receiverID: target.id, antenna: .b) { _, _ in } }
                    func startPeer() -> Bool { session.startFTListening(frequency: 14_074_000, receiverID: other.id, antenna: .a) { _, _ in } }
                    precondition(aprsFirst ? startAPRS() && startPeer() : startPeer() && startAPRS())
                    for _ in 0..<100 where aprsRadio.audioTapForEpochEpoch == nil || peer.audioTapForEpochEpoch == nil { try await Task.sleep(for: .milliseconds(10)) }
                    precondition(aprsRadio.serviceGain == initial && peer.serviceGain == peerGain)
                    let lower = ReceiverGainSettings(rtlManualGain: 125, rspLNA: 5, rspAutomaticIF: false, rspIFReduction: 59)
                    session.setAPRSGain(lower, for: target)
                    precondition(aprsRadio.serviceGain == lower && peer.serviceGain == peerGain && session.deskGain == ReceiverGainSettings())
                    session.stopAPRSListening()
                    for _ in 0..<100 where session.assignedReceiver(for: .aprs) != nil { try await Task.sleep(for: .milliseconds(10)) }
                    precondition(aprsRadio.serviceGain == nil && peer.running)
                    precondition(startAPRS())
                    for _ in 0..<100 where aprsRadio.audioTapForEpochEpoch == nil { try await Task.sleep(for: .milliseconds(10)) }
                    precondition(aprsRadio.serviceGain == lower)
                    session.stopAPRSListening(); session.stopFTListening()
                    for _ in 0..<100 where session.scanning { try await Task.sleep(for: .milliseconds(10)) }
                    let restored = RadioSession(radio: desk, preferences: prefs, pinDatabaseURL: root.appendingPathComponent("pins.sqlite"), transmissionFolder: root.appendingPathComponent("clips"), backgroundRadio: spare)
                    precondition(restored.aprsGain(for: target) == lower && restored.ftGain(for: other) == peerGain && restored.aprsGain(for: other) == ReceiverGainSettings())
                }
            }
        }
        print("PASS: APRS RTL/SDRplay gain startup/live changes/persistence/restart/cleanup, both desk/start roles, and isolation from the other SDR and Receiver Desk")
    }

    @MainActor static func checkExternalDecoderIndependence() async throws {
        let devices = [RadioDevice(id: 0, name: "RTL test"),
                       RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "RSP test", family: .sdrplay)]
        for desk in devices {
            for releaseForegroundFirst in [false, true] {
                let radio = FakeRadio(), spare = FakeRadio()
                radio.devices = devices; spare.devices = devices; radio.running = false; spare.running = false
                let root = URL(fileURLWithPath: ".build/external-review-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: root) }
                let prefs = UserDefaults(suiteName: "ExternalReview-\(UUID().uuidString)")!
                let session = RadioSession(radio: radio, preferences: prefs, pinDatabaseURL: root.appendingPathComponent("pins.sqlite"),
                                           transmissionFolder: root.appendingPathComponent("clips"), backgroundRadio: spare)
                session.updateReceiverSelection(devices); session.selectReceiver(desk.id)
                radio.frequency = 101_100_000; radio.mode = .broadcastFM; radio.running = true
                let other = devices.first { $0.id != desk.id }!
                let acquiredFirst = await session.releaseForExternalReceiver("ACARS Inbox", receiverID: desk.id, frequency: 131_325_000)
                let acquiredSecond = await session.releaseForExternalReceiver("Backyard Sensors", receiverID: other.id, frequency: 433_920_000)
                precondition(acquiredFirst && acquiredSecond && session.externalReceiverReservations.count == 2)
                precondition(session.receiverForExternalReception("Third", requestedID: nil) == nil)
                precondition(session.receiverForExternalReception("ACARS Inbox", requestedID: other.id) == nil)
                session.updateExternalReceiverActivity(.init(state: .receiving, frequencies: [433_920_000], detail: "Sensors"), for: "Backyard Sensors")
                session.updateExternalReceiverActivity(.init(state: .listening, frequencies: [131_325_000], detail: "ACARS"), for: "ACARS Inbox")
                session.updateExternalReceiverFrequency(915_000_000, for: "Backyard Sensors")
                precondition(session.externalReservation(for: "Backyard Sensors")?.frequency == 915_000_000)
                precondition(session.externalReservation(for: "ACARS Inbox")?.activity?.detail == "ACARS")
                precondition(session.externalReceiverDevice == desk && session.externalReceiverFrequency == 131_325_000)
                session.restoreAfterExternalReceiver("Unknown")
                precondition(session.externalReceiverReservations.count == 2)
                let first = releaseForegroundFirst ? "ACARS Inbox" : "Backyard Sensors"
                let second = releaseForegroundFirst ? "Backyard Sensors" : "ACARS Inbox"
                session.restoreAfterExternalReceiver(first)
                session.restoreAfterExternalReceiver(first)
                precondition(session.externalReceiverReservations.count == 1 && session.externalReceiver(for: second) != nil)
                precondition(radio.running == releaseForegroundFirst)
                session.restoreAfterExternalReceiver(second)
                precondition(!session.scanning && !session.listeningBusy && radio.running && radio.frequency == 101_100_000)
                precondition(!spare.running)
                // Closing the desk must suppress restoration when the final reservation ends.
                let closing = await session.releaseForExternalReceiver("Close test", receiverID: desk.id)
                precondition(closing)
                session.receiverDeskClosed()
                session.updateExternalReceiverActivity(.init(state: .receiving, frequencies: [101_100_000], detail: "Samples after desk close"), for: "Close test")
                session.restoreAfterExternalReceiver("Close test")
                precondition(!radio.running)
            }
        }
        print("PASS: two external decoders use separate SDRs in either desk arrangement; updates, release order, duplicate cleanup and desk-close restoration stay isolated")
    }

    @MainActor static func checkSampleReceptionStatus() async throws {
        let device = RadioDevice(id: 0, name: "Quiet RTL test")
        let connection = QuietACARSConnection()
        let radio = ReceiverRadio(backend: QuietACARSBackend(devices: [device], receiverID: device.id, connection: connection), monitorAudio: false)
        radio.tune(1_090_000_000, mode: .adsb)
        radio.start(device: device.id, frequency: 1_090_000_000)
        for _ in 0..<200 where radio.snapshot().tunedFrequency == 0 { try await Task.sleep(for: .milliseconds(5)) }
        precondition(radio.snapshot().running && !radio.snapshot().receiving)
        precondition(radio.snapshot().status.hasPrefix("Starting") && radio.snapshot().spectrum.isEmpty)
        connection.lock.withLock { connection.emitSamples = true }
        for _ in 0..<200 where !radio.snapshot().receiving { try await Task.sleep(for: .milliseconds(5)) }
        precondition(radio.snapshot().receiving && radio.snapshot().status.hasPrefix("Receiving"))
        radio.stop(); await radio.waitUntilStopped()
        precondition(!radio.snapshot().receiving)
        print("PASS: SDR status stays Starting without samples, becomes Receiving on valid samples, and clears on Stop")
    }

    @MainActor static func main() async throws {
        if CommandLine.arguments.contains("--activity-monitors") {
            try await checkActivityMonitors()
            return
        }
        if CommandLine.arguments.contains("--channel-activity") {
            try await checkActivityHistory()
            await checkChannelActivityStorage()
            return
        }
        if CommandLine.arguments.contains("--desk-independence") {
            try await checkDeskIndependence()
            return
        }
        if CommandLine.arguments.contains("--iphone-receivers") {
            try await checkIPhoneReceivers()
            return
        }
        if CommandLine.arguments.contains("--iphone-aprs") {
            try await checkIPhoneAPRS()
            return
        }
        if CommandLine.arguments.contains("--iphone-audio") {
            try await checkIPhoneAudioTap()
            return
        }
        if CommandLine.arguments.contains("--sdrplay-recovery") {
            try await SDRplayRecoveryChecks.run()
            try await checkSDRplayStreamFailure()
            return
        }
        if CommandLine.arguments.contains("--independent-receivers") {
            await checkIndependentReceptionPairs()
            return
        }
        if CommandLine.arguments.contains("--review-regressions") {
            try await checkExternalDecoderIndependence()
            try await checkSampleReceptionStatus()
            return
        }
        if CommandLine.arguments.contains("--gnss-aprs-gains") {
            try await checkGNSSActivityAndGain()
            try await checkAPRSGain()
            return
        }
        try await checkExternalDecoderIndependence()
        try await checkSampleReceptionStatus()
        try await checkGNSSActivityAndGain()
        try await checkAPRSGain()
        if CommandLine.arguments.contains("--kenwood-audio-fixtures") {
            try await KenwoodDigitalChecks.checkHelperFixtures()
            return
        }
        if CommandLine.arguments.contains("--kenwood-digital") {
            try await KenwoodDigitalChecks.run()
            return
        }
        if CommandLine.arguments.contains("--usb-activity") {
            await checkUSBPacketReceiverIndependence()
            return
        }
        if CommandLine.arguments.contains("--kenwood-receiver") {
            await checkKenwoodSetupIndependence()
            return
        }
        if CommandLine.arguments.contains("--acars-banner") {
            try await checkACARSActivity()
            await checkAircraftCompanionReception()
            return
        }
        try await checkRTLReindexAndScanRecovery()
        checkGPSFixLossAndLicenseEdges()
        checkWeatherSensorReceptionStatus()
        try checkLocationProfiles()
        await checkBackgroundPinScan()
        await checkGMRSAntennaSelection()
        await checkAircraftCompanionReception()
        try await checkACARSActivity()
        await checkDigitalModesGain()
        await checkWSPRGain()
        await checkUSBPacketReceiverIndependence()
        await checkKenwoodSetupIndependence()
        await checkIndependentReceptionPairs()
        precondition(FMScanSignal.frequencies.count==100 && FMScanSignal.frequencies.first==88_100_000 && FMScanSignal.frequencies.last==107_900_000)
        precondition(FMScanSignal.margin([Float](repeating:-75,count:256))==0)
        var spur=[Float](repeating:-75,count:256); spur[128] = -10
        precondition(FMScanSignal.margin(spur)==0,"Single DC spur mistaken for station")
        let database = URL(fileURLWithPath: ".build/scan-check-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: database) }
        let inboxFolder = database.deletingPathExtension().appendingPathExtension("clips")
        defer { try? FileManager.default.removeItem(at: inboxFolder) }
        let fake = FakeRadio()
        let suite = "ScanCheck-\(UUID())"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let session = RadioSession(radio: fake, preferences: preferences, pinDatabaseURL: database, transmissionFolder: inboxFolder)
        let released = await session.releaseForExternalReceiver("Weather Sensor Test", frequency: 433_920_000)
        precondition(released && !fake.running && session.externalReceiverName == "Weather Sensor Test" &&
                     session.externalReceiverFrequency == 433_920_000)
        let duplicate = await session.releaseForExternalReceiver("Satellite Test", frequency: 1_694_100_000)
        precondition(!duplicate && session.externalReceiverFrequency == 433_920_000,
                     "A second tool changed the active receiver assignment")
        session.startScan(threshold: 12, rdsSeconds: 0)
        precondition(session.activeBand == nil && !fake.running, "A scan interrupted the external receiver")
        session.restoreAfterExternalReceiver()
        precondition(!session.scanning && session.externalReceiverName == nil && session.externalReceiverFrequency == nil && fake.running &&
                     fake.frequency == 94_900_000 && fake.mode == .hdRadio && fake.program == 1)
        fake.running = false
        let releasedWhileStopped = await session.releaseForExternalReceiver("Satellite Test")
        precondition(releasedWhileStopped)
        session.restoreAfterExternalReceiver()
        precondition(!fake.running, "External mode resumed a previously stopped receiver")
        fake.running = true
        precondition(session.startWSPRListening(frequency: 14_095_600) { _, _ in })
        for _ in 0..<100 where fake.audioTapForEpochEpoch == nil { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.activeBand == .wspr && fake.frequency == 14_095_600 && fake.mode == .amateurUSB &&
                     fake.audioTapForEpochEpoch == fake.epoch && fake.muted)
        let duringWSPR = await session.releaseForExternalReceiver("Weather Sensor Test")
        precondition(!duringWSPR)
        session.stopWSPRListening()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(fake.audioTapForEpochEpoch == nil && fake.running && fake.frequency == 94_900_000 &&
                     fake.mode == .hdRadio && !fake.muted)
        precondition(session.startNAVTEXListening { _, _ in })
        for _ in 0..<100 where fake.audioTapForEpochEpoch == nil { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.activeBand == .navtex && fake.frequency == 516_300 && fake.mode == .amateurUSB &&
                     fake.audioTapForEpochEpoch == fake.epoch && fake.muted)
        session.startAISTracking()
        precondition(session.activeBand == .navtex, "AIS interrupted NAVTEX")
        session.stopNAVTEXListening()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(fake.audioTapForEpochEpoch == nil && fake.running && fake.frequency == 94_900_000 && !fake.muted)
        session.startAISTracking()
        for _ in 0..<100 where fake.mode != .ais { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.activeBand == .ais && fake.frequency == 162_000_000 && fake.mode == .ais && fake.muted)
        precondition(!session.startNAVTEXListening { _, _ in }, "NAVTEX interrupted AIS")
        session.stopAISTracking()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(fake.running && fake.frequency == 94_900_000 && fake.mode == .hdRadio && !fake.muted)
        session.startScan(threshold:12,rdsSeconds:0)
        try? await Task.sleep(for:.seconds(1.2))
        precondition(session.results.first?.rds.station=="TEST FM","Station result missing")
        session.cancelScan()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for:.milliseconds(10)) }
        precondition(!session.scanning && fake.frequency==94_900_000 && fake.mode == .hdRadio && fake.program==1 && fake.running && !fake.muted,"Cancellation did not restore listening settings")
        fake.running=false
        session.startScan(threshold:12,rdsSeconds:0)
        try? await Task.sleep(for:.milliseconds(100)); session.cancelScan()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for:.milliseconds(10)) }
        precondition(!fake.running && !fake.muted && fake.mode == .hdRadio,"Stopped receiver not restored")
        fake.fail=true
        session.startScan(threshold:12,rdsSeconds:0)
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for:.milliseconds(10)) }
        precondition(!session.scanning && !fake.muted && session.scanStatus.contains("Disconnected"),"Receiver failure not handled")
        fake.fail=false; fake.running=true
        session.startAMScan(threshold:15)
        try? await Task.sleep(for:.seconds(1.2))
        precondition(session.amResults.first?.id==540_000 && session.amResults.first?.rds.pi==nil,"AM scan candidate/mode incorrect")
        precondition(session.activeBand == .am && fake.mode == .broadcastAM,"AM scan uses wrong decoder")
        session.startScan(threshold:12,rdsSeconds:0)
        precondition(session.activeBand == .am,"Second scan took over the tuner")
        session.cancelScan()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for:.milliseconds(10)) }
        precondition(fake.mode == .hdRadio && !fake.muted,"AM did not restore prior mode")
        session.listen(810_000,mode:.broadcastAM)
        precondition(fake.frequency==810_000 && fake.mode == .broadcastAM && session.tuneRequest?.mode == .broadcastAM,"AM result tuning failed")
        precondition(AMScanSignal.frequencies.count==117 && AMScanSignal.frequencies.first==540_000 && AMScanSignal.frequencies.last==1_700_000)
        var seed:UInt64=42
        func noise()->Double { seed=seed &* 6364136223846793005 &+ 1; return (Double(seed>>32)/Double(UInt32.max)-0.5)*0.02 }
        func rf(station:Bool)->[UInt8] {
            var bytes:[UInt8]=[]
            for n in 0..<8192 {
                let t=Double(n)/2048000, p = -2*Double.pi*128000*Double(n)/2048000
                let envelope=station ? 0.35*(1+0.3*sin(2*Double.pi*1000*t)) : 0
                let adjacent = -2*Double.pi*118000*t
                let i=0.15+envelope*cos(p)+0.1*cos(adjacent)+noise()
                let q=envelope*sin(p)+0.1*sin(adjacent)+noise()
                bytes += [UInt8(max(0,min(255,127.5+127*i))),UInt8(max(0,min(255,127.5+127*q)))]
            }
            return bytes
        }
        let good=AMScanSignal.margin(ReceiverRadio.spectrum(rf(station:true),fftSize:8192,binCount:8192))
        let empty=AMScanSignal.margin(ReceiverRadio.spectrum(rf(station:false),fftSize:8192,binCount:8192))
        precondition(good>25 && empty<15,"AM carrier detection failed: \(good), \(empty)")
        session.volume=0.6; session.muted=true
        precondition(fake.audioVolume==0.6 && fake.audioMuted,"Shared audio controls not propagated")
        session.listen(CBChannel.all[18].frequency,mode:.cbAM)
        precondition(fake.frequency==27_185_000 && fake.mode == .cbAM && session.tuneRequest?.mode == .cbAM,"CB channel did not sync main tuning")
        let device = fake.devices[0]
        let manual = ReceiverSquelchSettings(mode: .manual, threshold: 18)
        let adaptive = ReceiverSquelchSettings(mode: .adaptive, margin: 8)
        precondition(session.squelchSettings(for: device, mode: .cbAM).mode == .off)
        session.setSquelchSettings(manual, for: device, mode: .cbAM)
        session.setSquelchSettings(adaptive, for: device, mode: .gmrsFM)
        precondition(session.squelchSettings(for: device, mode: .cbAM) == manual &&
                     fake.listeningSquelch[ReceiverMode.cbAM.rawValue] == manual, "Two-way FM changed CB squelch")
        for mode in ReceiverMode.allCases where mode.isPersonalFM {
            precondition(session.squelchSettings(for: device, mode: mode) == adaptive &&
                         fake.listeningSquelch[mode.rawValue] == adaptive, "Missing shared FM squelch for \(mode.rawValue)")
        }
        precondition(session.squelchSettings(for: device, mode: .weather).mode == .off &&
                     session.squelchSettings(for: device, mode: .broadcastFM).mode == .off,
                     "Two-way FM squelch leaked into NOAA or broadcast listening")
        for service in PersonalRadioService.allCases {
            session.listen(service.channels[0].frequency,mode:service.mode)
            precondition(fake.frequency==service.channels[0].frequency && fake.mode==service.mode && session.tuneRequest?.mode==service.mode,"Personal radio routing failed")
        }
        let original=fake.frequency, originalMode=fake.mode
        fake.digitalLock=true
        session.findWeatherStation(frequencies:[88_100_000],lockSeconds:0.1,weatherSeconds:0.2,persist:false)
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for:.milliseconds(10)) }
        precondition(!session.scanning && fake.frequency==original && fake.mode==originalMode && session.weatherSearchStatus.contains("No image"),"HD lock alone counted as weather")
        session.findWeatherStation(frequencies:[88_100_000],persist:false)
        try? await Task.sleep(for:.milliseconds(50)); session.cancelScan()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for:.milliseconds(10)) }
        precondition(fake.frequency==original && fake.mode==originalMode && !fake.muted,"Weather cancellation failed")
        fake.weather=true
        session.findWeatherStation(frequencies:[88_100_000],persist:false)
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for:.milliseconds(10)) }
        precondition(!session.scanning && session.weatherPreset==88_100_000 && fake.frequency==88_100_000 && fake.mode == .hdRadio && !fake.muted,"Weather discovery failed")
        let cb = ActivityService.cb.bands[0]
        precondition(cb.channels.count == 40 && ActivityService.murs.bands.count == 2)
        precondition(ActivityService.frs.bands.flatMap(\.channels).count == 22)
        precondition(ActivityService.gmrs.bands.flatMap(\.channels).count == 30)
        let listening = fake.settings()
        fake.signals = [462_562_500, 467_550_000]
        session.monitorActivity(.gmrs)
        for _ in 0..<200 where session.activityLevels[467_550_000] == nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        precondition((session.activityLevels[462_562_500] ?? 0) >= ActivityBand.activeThreshold)
        precondition((session.activityLevels[467_550_000] ?? 0) >= ActivityBand.activeThreshold)
        precondition((session.activityLevels[467_575_000] ?? 0) < ActivityBand.activeThreshold)
        session.cancelScan()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(fake.frequency == listening.frequency && fake.mode == listening.mode && !fake.muted)
        session.monitorActivity(.cb)
        session.listenFromActivity(27_185_000, service: .cb)
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(fake.frequency == 27_185_000 && fake.mode == .cbAM && !fake.muted)
        let calling = PinnedStation(frequency: 462_562_500, mode: .gmrsFM, name: "Calling")
        let quiet = PinnedStation(frequency: 462_587_500, mode: .gmrsFM, name: "Quiet")
        let saved = fake.settings()
        fake.signals = [calling.frequency]
        session.scanPins([quiet, calling], priority: [calling.id], threshold: 14)
        for _ in 0..<150 where session.pinScanHit == nil { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.pinScanHit == calling.id && !fake.muted, "Pinned scan did not pause and open audio")
        fake.signals = []
        for _ in 0..<250 where session.pinScanHit != nil { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.pinScanHit == nil && fake.muted, "Pinned scan did not resume after quiet")
        session.cancelScan()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(fake.frequency == saved.frequency && fake.mode == saved.mode && !fake.muted && !fake.measuring)
        precondition(session.transmissionInbox.clips.isEmpty, "Pinned scan recorded without opt-in")
        await session.channelActivity.flush()
        let recent = DateInterval(start: Date().addingTimeInterval(-7_200), end: Date().addingTimeInterval(3_600))
        let history = try! await session.channelActivity.read(calling.id, during: recent)
        let total = history.map(\.totals).reduce(into: ChannelActivityTotals()) { $0.add($1) }
        precondition(total.active > 0 && total.monitored > total.active,
                     "Scan My Pins did not log both active and quiet time without recording")
        let unchecked = PinnedStation.ID(frequency: 162_550_000, mode: .weather)
        let uncheckedHistory = try! await session.channelActivity.read(unchecked, during: recent)
        precondition(uncheckedHistory.isEmpty, "The scan attributed monitored time to an unchecked channel")
        try await checkActivityMonitors()
        try await checkActivityHistory()
        await checkChannelActivityStorage()

        fake.signals = [calling.frequency]
        session.scanPins([calling], priority: [], threshold: 14, recordActivity: true)
        for _ in 0..<100 where session.pinScanHit != calling.id { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.pinScanHit == calling.id && fake.recordingEnabled)
        let recordingEpoch = fake.epoch
        guard let capture = fake.transmissionCapture(epoch: recordingEpoch) else {
            preconditionFailure("Pinned scan did not attach a capture buffer to the tuned channel")
        }

        // Feed a single decoded audio batch across two boundaries and into the final clip.
        // The receiver continues to report the same active signal the entire time.
        let framesPerClip = FakeRadio.captureSampleRate * TransmissionCapture.maximumSeconds
        let first = [Float](repeating: 0.1, count: framesPerClip * 2)
        let second = [Float](repeating: 0.4, count: framesPerClip * 2)
        let tail = [Float](repeating: 0.7, count: FakeRadio.captureSampleRate * 2)
        capture.append(first + second + tail)
        for _ in 0..<200 where session.transmissionInbox.clips.count < 2 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        precondition(session.transmissionInbox.clips.count == 2 && session.scanning && session.pinScanHit == calling.id,
                     "Continuous signal did not save two clips while the scan stayed active")
        precondition(fake.epoch == recordingEpoch, "Rolling clips retuned the active channel")
        session.cancelScan()
        for _ in 0..<200 where session.scanning || session.transmissionInbox.clips.count < 3 {
            try? await Task.sleep(for: .milliseconds(10))
        }
        precondition(!session.scanning && !fake.recordingEnabled && fake.frequency == saved.frequency && fake.mode == saved.mode,
                     "Stopping capture did not restore previous reception")
        let clips = session.transmissionInbox.clips
        precondition(clips.count == 3 && clips.allSatisfy { $0.frequency == calling.frequency && $0.mode == calling.mode },
                     "Stopping capture did not save the partial clip with the right channel")
        let archive = TransmissionArchive(folder: inboxFolder)
        var clipsBySample: [Int16: (duration: TimeInterval, count: Int)] = [:]
        for clip in clips {
            let url = await archive.audioURL(clip.id)
            let pcm = try! Data(contentsOf: url).dropFirst(44)
            let samples = pcm.withUnsafeBytes { bytes in
                stride(from: 0, to: bytes.count, by: 2).map {
                    Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $0, as: Int16.self))
                }
            }
            guard let firstSample = samples.first, samples.allSatisfy({ $0 == firstSample }) else {
                preconditionFailure("A clip contained missing audio or samples from another segment")
            }
            clipsBySample[firstSample] = (clip.duration, samples.count)
        }
        for (value, expectedCount) in [(Float(0.1), first.count), (0.4, second.count), (0.7, tail.count)] {
            let expectedSample = Int16(value * Float(Int16.max))
            let expectedDuration = Double(expectedCount / 2) / Double(FakeRadio.captureSampleRate)
            precondition(clipsBySample[expectedSample]?.count == expectedCount
                         && clipsBySample[expectedSample]?.duration == expectedDuration,
                         "Clip audio was lost, duplicated, or truncated across a rollover")
        }
        print("PASS: opt-in recording, two gapless rolls on a continuous channel, and partial clip on stop")

        // An existing clip from the previous two-minute format must still load.
        let legacyAudio = TransmissionAudio(samples: [Int16](repeating: 1, count: 30 * 2 * FakeRadio.captureSampleRate),
                                            sampleRate: FakeRadio.captureSampleRate)
        let legacyClip = TransmissionClip(id: UUID(), stationName: "Older clip", frequency: calling.frequency,
                                          mode: calling.mode, capturedAt: Date.distantPast, duration: legacyAudio.duration,
                                          audioBytes: legacyAudio.samples.count * MemoryLayout<Int16>.size)
        try! await archive.save(legacyClip, audio: legacyAudio)
        let reloaded = try! await archive.list()
        precondition(reloaded.contains { $0.id == legacyClip.id }, "Shorter recording segments hid a previously saved clip")

        session.togglePin(calling)
        fake.signals = [calling.frequency]
        session.measureAntenna(.pins, second: false)
        for _ in 0..<150 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.antennaA[calling.id]?.margin ?? 0 > 14)
        session.togglePin(calling)
        session.togglePin(quiet)
        fake.signals = []
        session.measureAntenna(.pins, second: true)
        for _ in 0..<150 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.antennaB[calling.id]?.margin == 0 && session.antennaB[quiet.id] == nil,
                     "Run B did not reuse run A's channel list")
        print("PASS: pinned scanner hold and resume, restoration, and paired antenna runs")
        // Each retained slice starts where the preceding slice ends on the 8 kHz grid.
        var nextEdge = FullFMSpectrum.lowerHz
        for slice in FullFMSpectrum.slices {
            let captureEdge = slice.center - 1_024_000
            precondition(captureEdge + UInt32(slice.source.lowerBound) * FullFMSpectrum.binWidth == nextEdge)
            nextEdge = captureEdge + UInt32(slice.source.upperBound) * FullFMSpectrum.binWidth
        }
        precondition(nextEdge == FullFMSpectrum.upperHz)
        var setupBins = [Float](repeating: -85, count: FullFMSpectrum.binCount)
        for frequency: UInt32 in [88_100_000, 107_900_000] {
            let center = Int((frequency - FullFMSpectrum.lowerHz) / FullFMSpectrum.binWidth)
            for bin in (center - 4)...(center + 4) { setupBins[bin] = -45 }
        }
        let setupSweep = FullFMSpectrum(bins: setupBins, capturedAt: Date(), duration: 4)
        let setupCandidates = Set(SetupFMCandidate.from(setupSweep).map(\.id))
        precondition(setupCandidates == [88_100_000, 107_900_000], "Setup did not pick the two strong edge stations")
        let beforeFullSweep = fake.settings()
        session.refreshFullFMSpectrum()
        for _ in 0..<700 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.fullFMSpectrum?.bins.count == 2_500 && !session.scanning)
        precondition(fake.frequency == beforeFullSweep.frequency && fake.mode == beforeFullSweep.mode && !fake.muted)
        let completed = session.fullFMSpectrum?.capturedAt
        session.refreshFullFMSpectrum()
        session.cancelScan()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.fullFMSpectrum?.capturedAt == completed && !fake.muted)
        print("PASS: full FM coverage, stitched snapshot, restore and cancellation")
        let beforeTracking = fake.settings()
        session.startAircraftTracking()
        for _ in 0..<100 where fake.mode != .adsb { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.activeBand == .aircraft && fake.frequency == 1_090_000_000 && fake.muted)
        session.listen(94_900_000)
        precondition(fake.frequency == 1_090_000_000, "A tuning request interrupted aircraft tracking")
        session.stopAircraftTracking()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(fake.frequency == beforeTracking.frequency && fake.mode == beforeTracking.mode &&
                     fake.running == beforeTracking.running && !fake.muted)
        print("PASS: aircraft tuner ownership and restoration")
        print("PASS: band activity channel coverage, offset mapping, sweep, cancellation and listen handoff")
        print("PASS: weather discovery, HD lock without image, cancellation and restoration")
        print("PASS: GMRS/FRS/MURS tuning and shared adaptive two-way FM squelch")
        print("PASS: shared volume/mute, independent manual CB squelch and CB channel routing")
        print("PASS: AM band plan, carrier detection with DC/adjacent interference, scan ownership, metadata isolation, restoration and result tuning")
        print("PASS: US band plan, signal/DC screening, RDS results, cancellation/settings restoration, stopped receiver restoration, failure cleanup")
    }

    @MainActor private static func checkDeskIndependence() async throws {
        let rtl = RadioDevice(id: 0, name: "RTL-SDR QA", family: .rtlSDR)
        let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay QA", family: .sdrplay)
        for first in [rtl, rsp] {
            let second = first == rtl ? rsp : rtl
            let main = FakeRadio(); main.running = false; main.devices = [rtl, rsp]
            let spare = FakeRadio(); spare.running = false; spare.devices = [rtl, rsp]
            var engines: [FakeRadio] = [main]
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DeskIndependence-\(UUID())")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let suite = "DeskIndependence-\(UUID())"
            let preferences = UserDefaults(suiteName: suite)!
            defer { preferences.removePersistentDomain(forName: suite) }
            let session = RadioSession(radio: main, preferences: preferences,
                pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"), backgroundRadio: spare, independentRadioFactory: { monitor in
                    let value = FakeRadio(); value.running = false; value.devices = [rtl, rsp]; value.deskMonitoringAudio = monitor
                    engines.append(value); return value
                })
            session.updateReceiverSelection([rtl, rsp]); session.receiverDeskOpened()
            var selection = ReceiverDeskSelection()
            precondition(selection.select(first.id, in: session))
            session.listen(94_900_000, mode: .broadcastFM); session.volume = 0.37
            let firstEngine = session.radio as! FakeRadio
            let manual = ReceiverSquelchSettings(mode: .manual, threshold: 16)
            let adaptive = ReceiverSquelchSettings(mode: .adaptive, margin: 5)
            session.setSquelchSettings(manual, for: first, mode: .broadcastFM)
            precondition(selection.select(second.id, in: session) && session.selectedDevice == second.id, "Free second SDR has no Desk controls")
            precondition(firstEngine.running && firstEngine.stops == 0)
            session.listen(100_100_000, mode: .broadcastFM); session.volume = 0.63; session.muted = true
            let secondEngine = session.radio as! FakeRadio
            precondition(firstEngine !== secondEngine && secondEngine.running)
            precondition(session.squelchSettings(for: second, mode: .broadcastFM).mode == .off,
                         "Second SDR inherited squelch from the first")
            session.setSquelchSettings(adaptive, for: second, mode: .broadcastFM)
            let transport = TestKenwoodTransport(), audio = FakeDeskAudio()
            let kenwood = KenwoodDigitalChecks.model(transport, audio)
            await kenwood.start(portID: KenwoodDigitalChecks.port.id, audioID: KenwoodDigitalChecks.device.id, listeningBand: .a)
            try await KenwoodDigitalChecks.wait { kenwood.listening }
            for _ in 0..<3 {
                precondition(selection.select(first.id, in: session) && session.selectedDevice == first.id)
                precondition(session.volume == 0.37 && !session.muted)
                precondition(session.squelchSettings(for: first, mode: .broadcastFM) == manual &&
                             firstEngine.listeningSquelch[ReceiverMode.broadcastFM.rawValue] == manual)
                precondition(selection.select(second.id, in: session) && session.selectedDevice == second.id)
                precondition(session.volume == 0.63 && session.muted)
                precondition(session.squelchSettings(for: second, mode: .broadcastFM) == adaptive &&
                             secondEngine.listeningSquelch[ReceiverMode.broadcastFM.rawValue] == adaptive &&
                             firstEngine.listeningSquelch[ReceiverMode.broadcastFM.rawValue] == manual,
                             "Changing Desk selection replaced a receiver’s squelch")
            }
            precondition(engines.count == 2 && firstEngine.starts == 1 && secondEngine.starts == 1)
            precondition(firstEngine.stops == 0 && secondEngine.stops == 0 && kenwood.listening)
            let rows = session.deskReceiverActivities
            precondition(rows.count == 2 && rows.first { $0.device == first }?.frequency == 94_900_000)
            precondition(rows.first { $0.device == second }?.frequency == 100_100_000 && rows.first { $0.device == second }?.muted == true)
            firstEngine.fail = true
            precondition(session.deskReceiverActivities.first { $0.device == first }?.failed == true, "A parked receiver error lost its status row")
            firstEngine.fail = false
            precondition(session.receiverForService(first.id) == nil, "Decoder can steal parked Mac playback")
            let router = IPhoneReceiverRouter(session: session, findPorts: { [] }, findAudio: { [] })
            let key = IPhoneReceiverRouter.key(first), owner = UUID()
            precondition(router.snapshot(key).running && router.settings(key).frequency == 94_900_000)
            try router.listen(key, owner: owner)
            precondition(session.phoneSession(for: first)?.isUsing(firstEngine) == true)
            router.release(owner)
            precondition(firstEngine.running && firstEngine.stops == 0 && session.phoneSession(for: first) == nil)
            session.stopDeskReceiver(second)
            precondition(!secondEngine.running && firstEngine.running && kenwood.listening)
            precondition(session.deskReceiverActivities.count == 1 && session.deskReceiverActivities[0].device == first)
            precondition(selection.select(first.id, in: session))
            session.listen(101_100_000, mode: .broadcastFM)
            precondition(firstEngine.frequency == 101_100_000 && secondEngine.frequency == 100_100_000)
            try router.listen(key, owner: owner)
            session.receiverDeskClosed(); await kenwood.stopAndWait()
            precondition(firstEngine.running && !secondEngine.running && session.deskReceiverActivities.isEmpty)
            router.release(owner)
            try await KenwoodDigitalChecks.wait { session.phoneReceiverSessions.isEmpty }
            precondition(!firstEngine.running && !kenwood.busy)
        }
        print("PASS: RTL/SDRplay in both orders retain independent tuning, playback, volume/mute, squelch and live status while Kenwood listens. Targeted Stop and phone sharing/close cleanup stay isolated.")
    }

    @MainActor private static func checkIPhoneAPRS() async throws {
        let keys = ["aprsStationCallsign", "aprsTransmitPath"]
        let original = keys.map { UserDefaults.standard.object(forKey: $0) }
        defer { for (key, value) in zip(keys, original) { UserDefaults.standard.set(value, forKey: key) } }
        UserDefaults.standard.set("N0TEST-7", forKey: keys[0])
        UserDefaults.standard.set("WIDE1-1", forKey: keys[1])
        let port = SerialPacketPort(id: "remote-aprs-test", name: "TH-D74", path: "/dev/test", isKenwood: true)
        let connection = TestPacketConnection(source: .kiss)
        let input = APRSSerialInput(discover: { [port] }, connect: { _, _, _ in connection }, verify: { _, source in TestKenwoodTransport.packetSettings(mode: source == .kiss ? .kiss : .aprs) }, maximumReconnects: 0)
        let beacon = APRSBeaconTransmitter()
        let inboxURL = URL(fileURLWithPath: ".build/iphone-aprs-inbox-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: inboxURL) }
        let bridge = KenwoodRemoteAPRS(serial: input, beacon: beacon, inbox: APRSMessageInbox(historyURL: inboxURL))
        input.refreshPorts()
        let owner = UUID(), other = UUID()
        let draft = RemoteBeaconDraft(id: UUID(), latitude: 34, longitude: -84, symbol: "[", comment: "Phone test", positionDescription: "Manual test position")
        precondition((try? bridge.prepare(draft, owner: owner)) == nil)
        input.start(portID: port.id, source: .kiss, baud: 9_600, allowTransmit: false) { bridge.receive($0, from: input) }
        for _ in 0..<100 where input.packetCount == 0 { try await Task.sleep(for: .milliseconds(10)) }
        precondition(input.isConnected && bridge.snapshot().connected && bridge.snapshot().stations.count == 1)
        precondition(bridge.snapshot().valid && (try? bridge.prepare(draft, owner: owner)) == nil)
        await input.stopAndWait()
        input.start(portID: port.id, source: .kiss, baud: 9_600, allowTransmit: true) { bridge.receive($0, from: input) }
        for _ in 0..<100 where !input.isConnected { try await Task.sleep(for: .milliseconds(10)) }
        precondition(input.canTransmit)
        let position = APRSPacket(tnc2: "N1TEST>APRS:!3400.00N/08400.00W>Position")!
        bridge.receive(position, from: input)
        let preview = try bridge.prepare(draft, owner: owner)
        precondition(preview.tnc2 == "N0TEST-7>APRS,WIDE1-1:=3400.00N/08400.00W[Phone test")
        // Receiving normal traffic must not invalidate a reviewed beacon.
        bridge.receive(APRSPacket(tnc2: "N1TEST>APRS::N0TEST-7 :Hello from RF{01")!, from: input)
        let state = bridge.snapshot()
        precondition(state.valid && state.packets.first?.message?.contains("Hello from RF") == true)
        precondition(state.stations.first(where: { $0.id == "N1TEST" })?.latitude == 34)
        _ = await bridge.send(token: preview.token, owner: other)
        precondition(connection.writes == 0)
        let sent = await bridge.send(token: preview.token, owner: owner)
        precondition(sent.id == draft.id && sent.message.contains("handed") && connection.writes == 1)
        _ = await bridge.send(token: preview.token, owner: owner)
        precondition(connection.writes == 1)
        let repeated = try bridge.prepare(draft, owner: owner)
        let limited = await bridge.send(token: repeated.token, owner: owner)
        precondition(limited.message.contains("10 seconds") && connection.writes == 1)
        let setup = try bridge.prepare(draft, owner: owner)
        bridge.setPaused(true)
        _ = await bridge.send(token: setup.token, owner: owner)
        precondition(connection.writes == 1 && (try? bridge.prepare(draft, owner: owner)) == nil)
        bridge.setPaused(false)
        let changed = try bridge.prepare(draft, owner: owner)
        UserDefaults.standard.set("N0TEST-8", forKey: keys[0])
        _ = await bridge.send(token: changed.token, owner: owner)
        precondition(connection.writes == 1)
        let stopped = try bridge.prepare(draft, owner: owner)
        await input.stopAndWait()
        _ = await bridge.send(token: stopped.token, owner: owner)
        precondition(connection.writes == 1 && !bridge.snapshot().connected && bridge.snapshot().beaconBlocker != nil)
        let retained = bridge.snapshot().stations.count
        bridge.receive(position, from: input)
        precondition(bridge.snapshot().stations.count == retained)
        bridge.stop()
        precondition((try? bridge.prepare(draft, owner: owner)) == nil)
        let genericPort = SerialPacketPort(id: "generic-test", name: "Other TNC", path: "/dev/test", isKenwood: false)
        let genericConnection = TestPacketConnection(source: .kiss)
        let generic = APRSSerialInput(discover: { [genericPort] }, connect: { _, _, _ in genericConnection }, maximumReconnects: 0)
        let genericBridge = KenwoodRemoteAPRS(serial: generic, inbox: APRSMessageInbox(historyURL: inboxURL))
        generic.refreshPorts()
        generic.start(portID: genericPort.id, source: .kiss, baud: 9_600, allowTransmit: true) { genericBridge.receive($0, from: generic) }
        for _ in 0..<100 where !generic.isConnected { try await Task.sleep(for: .milliseconds(10)) }
        let before = genericBridge.snapshot().packets.count
        genericBridge.receive(position, from: generic)
        precondition(!genericBridge.snapshot().connected && genericBridge.snapshot().packets.count == before)
        precondition((try? genericBridge.prepare(draft, owner: owner)) == nil && genericConnection.writes == 0)
        _ = try genericBridge.setRemoteRunning(false, allowTransmit: false)
        precondition(generic.isRunning, "Phone stopped a generic TNC")
        await generic.stopAndWait()
        try await checkIPhoneAPRSService()
        print("PASS: actual Kenwood APRS bridge with fake USB: receive-only TX gate, KISS packet preview, retained positions/messages, traffic during review, one write, cross-peer/replay/settings/stop rejection")
    }

    @MainActor private static func checkIPhoneReceivers() async throws {
        let rtl = RadioDevice(id: 0, name: "RTL-SDR", identity: "phone-rtl")
        let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay RSP2pro", family: .sdrplay, identity: "phone-rsp")
        // Production engines start with empty state. FakeRadio fixtures with an
        // already populated list used to hide this desk-adoption regression.
        let backend = PhoneInventoryBackend([rtl, rsp])
        let primary = ReceiverRadio(backend: backend, monitorAudio: false)
        primary.discover()
        try await SDRplayRecoveryChecks.wait { primary.snapshot().devices.count == 2 }
        let dbInventory = URL(fileURLWithPath: ".build/phone-inventory-\(UUID()).sqlite")
        defer { try? FileManager.default.removeItem(at: dbInventory) }
        let inventorySession = RadioSession(radio: primary, preferences: UserDefaults(suiteName: "PhoneInventory-\(UUID())")!, pinDatabaseURL: dbInventory)
        inventorySession.updateReceiverSelection(primary.snapshot().devices)
        inventorySession.selectReceiver(rsp.id)
        let inventoryOwner = UUID()
        let stream = try inventorySession.acquirePhoneReceiver(rtl, owner: inventoryOwner)
        precondition(stream.radio.snapshot().devices == [rtl, rsp], "New phone engine lost the shared receiver inventory")
        stream.radio.tune(94_900_000, mode: .broadcastFM)
        stream.radio.start(device: rtl.id, frequency: 94_900_000)
        try await SDRplayRecoveryChecks.wait { stream.radio.snapshot().receiving }
        inventorySession.selectReceiver(rtl.id)
        inventorySession.updateReceiverSelection(inventorySession.radio.snapshot().devices)
        precondition(inventorySession.receiverDevices.contains(rsp) && inventorySession.availableReceivers.contains(rsp))
        let inventoryRouter = IPhoneReceiverRouter(session: inventorySession, findPorts: { [] }, findAudio: { [] })
        precondition(inventoryRouter.choices().contains { $0.id == IPhoneReceiverRouter.key(rsp) })
        precondition(inventorySession.snapshot(forReceiver: rtl.id)?.tunedFrequency == 94_900_000)
        var deskSelection = ReceiverDeskSelection()
        precondition(deskSelection.select(rsp.id, in: inventorySession))
        inventorySession.updateReceiverSelection(inventorySession.radio.snapshot().devices)
        precondition(inventorySession.selectedDevice == rsp.id && inventorySession.availableReceivers.contains(rsp))
        precondition(stream.radio.snapshot().receiving && stream.radio.settings().frequency == 94_900_000)
        // A genuine refreshed unplug still removes the idle device.
        backend.remove(rsp.id)
        primary.discover()
        try await SDRplayRecoveryChecks.wait { primary.snapshot().devices == [rtl] }
        precondition(primary.independentReceiver().snapshot().devices == [rtl])
        inventorySession.receiverDeskClosed()
        inventorySession.releasePhoneReceiver(owner: inventoryOwner)
        try await SDRplayRecoveryChecks.wait { inventorySession.phoneReceiverSessions.isEmpty }
        print("PASS: production phone-engine adoption and desk handoff retain SDRplay in Mac/phone choices; refreshed unplug still removes idle devices")
        for phoneFirst in [true, false] {
            let desk = FakeRadio(), spare = FakeRadio()
            desk.running = false; spare.running = false
            desk.devices = [rtl, rsp]; spare.devices = [rtl, rsp]
            var created: [FakeRadio] = []
            let db = URL(fileURLWithPath: ".build/phone-receivers-\(UUID()).sqlite")
            let clips = db.deletingPathExtension().appendingPathExtension("clips")
            defer { try? FileManager.default.removeItem(at: db); try? FileManager.default.removeItem(at: clips) }
            let session = RadioSession(radio: desk, pinDatabaseURL: db, transmissionFolder: clips, backgroundRadio: spare,
                independentRadioFactory: { _ in
                    let engine = FakeRadio(); engine.running = false; engine.devices = [rtl, rsp]; created.append(engine); return engine
                })
            session.updateReceiverSelection([rtl, rsp])
            session.selectReceiver(phoneFirst ? rtl.id : rsp.id)
            if !phoneFirst { session.listen(162_550_000, mode: .weather) }
            let phone = UUID(), secondPhone = UUID()
            let route = try session.acquirePhoneReceiver(rtl, owner: phone)
            route.radio.tune(100_000_000, mode: .broadcastFM); route.radio.start(device: rtl.id, frequency: 100_000_000)
            let unchangedPhone = route.radio.settings()
            if phoneFirst {
                var selection = ReceiverDeskSelection()
                precondition(selection.select(rsp.id, in: session) && session.selectedDevice == rsp.id)
                session.listen(162_550_000, mode: .weather)
            }
            precondition(session.listeningReceiver == rsp && session.radio.snapshot().running)
            precondition(route.radio.settings().frequency == unchangedPhone.frequency && route.radio.settings().running)
            precondition(!route.isUsing(session.radio), "Phone and Mac retuning still share an engine")
            session.phoneReceiverAudiences = ["sdr:\(rtl.identity)": [.init(id: phone, name: "Bob's iPhone", streaming: true)]]
            session.updateUSBAPRSActivity(.init(receiverName: "TH-D74", source: .kiss, isConnected: true, status: "Receiving", packetCount: 3))
            let phoneActivities = session.phoneReceiverActivities
            precondition(session.selectedDevice == rsp.id && phoneActivities.count == 1)
            precondition(phoneActivities[0].device == rtl && phoneActivities[0].audience == "Streaming to Bob's iPhone")
            precondition(phoneActivities[0].frequency == 100_000_000 && phoneActivities[0].mode == ReceiverMode.broadcastFM.rawValue)
            precondition(session.usbAPRSActivity?.packetCount == 3, "Phone status replaced Kenwood APRS status")
            session.phoneReceiverAudiences["sdr:\(rtl.identity)"] = [.init(id: phone, name: "Bob's iPhone", streaming: false)]
            precondition(session.phoneReceiverActivities.isEmpty, "Idle phone produced a streaming banner")
            session.phoneReceiverAudiences["sdr:\(rtl.identity)"] = [.init(id: phone, name: "Bob's iPhone", streaming: true)]
            session.listen(146_520_000, mode: .amateurFM)
            precondition(route.radio.settings().frequency == 100_000_000 && session.radio.settings().frequency == 146_520_000)
            route.radio.tune(101_100_000, mode: .broadcastFM)
            precondition(session.radio.settings().frequency == 146_520_000)
            precondition(session.snapshot(forReceiver: rtl.id)?.tunedFrequency == 101_100_000)
            precondition(session.snapshot(forReceiver: rsp.id)?.tunedFrequency == 146_520_000)
            precondition(session.receiverForService(rtl.id) == nil && session.phoneReceiverIssue(rtl) == nil)
            let shared = try session.acquirePhoneReceiver(rtl, owner: secondPhone)
            precondition(shared === route && route.owners.count == 2)
            session.releasePhoneReceiver(owner: secondPhone)
            precondition(route.radio.settings().running && route.owners == [phone])
            session.receiverDeskClosed()
            precondition(!session.radio.snapshot().running && route.radio.snapshot().running)
            // Re-adopting the phone's engine preserves the USB stream and shared control.
            session.selectReceiver(rtl.id)
            precondition(session.selectedDevice == rtl.id && route.isUsing(session.radio) && session.radio.snapshot().running)
            session.listen(99_500_000, mode: .broadcastFM)
            precondition(route.radio.settings().frequency == 99_500_000)
            session.receiverDeskOpened()
            session.releasePhoneReceiver(owner: phone)
            precondition(session.phoneReceiverSessions.isEmpty && session.radio.snapshot().running, "A phone disconnect stopped an open desk")
            _ = try session.acquirePhoneReceiver(rtl, owner: phone)
            session.receiverDeskClosed()
            precondition(route.radio.snapshot().running, "Closing the desk stopped an attached phone")
            session.releasePhoneReceiver(owner: phone)
            for _ in 0..<100 where !session.phoneReceiverSessions.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            precondition(session.phoneReceiverSessions.isEmpty && !session.radio.snapshot().running)
            precondition(session.phoneReceiverActivities.isEmpty)
            session.radio.stop()
            // Decoder ownership is symmetric: a phone cannot steal a receiver.
            precondition(session.startAPRSListening(receiverID: rsp.id) { _, _ in })
            precondition(session.phoneReceiverIssue(rsp) != nil)
            precondition((try? session.acquirePhoneReceiver(rsp, owner: UUID())) == nil)
            session.stopAPRSListening()
            for _ in 0..<100 where session.scanning { try await Task.sleep(for: .milliseconds(10)) }
            _ = created
        }
        print("PASS: phone RTL + Mac SDRplay in both start orders, stream-preserving desk handoff/adoption, independent tuning, shared phones, disconnect cleanup, desk-close continuity and decoder ownership")
        let a = UUID(), b = UUID()
        precondition(PhoneReceiverAudience.label([]) == nil)
        precondition(PhoneReceiverAudience.label([.init(id: a, name: "Bob's iPhone", streaming: true)]) == "Streaming to Bob's iPhone")
        precondition(PhoneReceiverAudience.label([.init(id: a, name: "Bob's iPhone", streaming: false)]) == "Selected on Bob's iPhone")
        precondition(PhoneReceiverAudience.label([.init(id: a, name: "Phone A", streaming: true), .init(id: b, name: "Phone B", streaming: true)]) == "Streaming to Phone A, Phone B")
        let db = URL(fileURLWithPath: ".build/phone-kenwood-\(UUID()).sqlite")
        defer { try? FileManager.default.removeItem(at: db) }
        let desk = FakeRadio(); desk.running = false; desk.devices = [rtl, rsp]
        let session = RadioSession(radio: desk, pinDatabaseURL: db)
        session.updateReceiverSelection([rtl, rsp])
        let transport = TestKenwoodTransport(), audio = FakeDeskAudio()
        let model = KenwoodDigitalChecks.model(transport, audio)
        let port = KenwoodDigitalChecks.port, input = KenwoodDigitalChecks.device
        let router = IPhoneReceiverRouter(session: session, findPorts: { [port] }, findAudio: { [input] }, makeKenwood: { model })
        let key = "kenwood:\(port.id)", owner = UUID(), aprs = UUID()
        precondition(router.choices().count == 3 && router.choices().first { $0.id == key }?.available == true)
        let pins = [PinnedStation(frequency: 94_900_000, mode: .broadcastFM, name: "Broadcast FM"),
                    PinnedStation(frequency: 462_637_500, mode: .gmrsFM, name: "GMRS 4"),
                    PinnedStation(frequency: 14_074_000, mode: .amateurUSB, name: "HF USB"),
                    PinnedStation(frequency: 128_125_000, mode: .aviationAM, name: "Airport AM")]
        let aPins = router.compatiblePins(pins, for: key, band: .a)
        let bPins = router.compatiblePins(pins, for: key, band: .b)
        let sdrPins = router.compatiblePins(pins, for: IPhoneReceiverRouter.key(rtl), band: .a)
        precondition(aPins.map(\.name) == ["GMRS 4"] && bPins.count == 4 && sdrPins.count == 4)
        let filter = RemotePinFilter(total: pins.count, compatible: aPins.count, context: "Kenwood Band A")
        precondition(filter.valid && filter.hidden == 3 && filter.summary.contains("1 of 4"))
        precondition(router.compatiblePins([], for: key, band: .a).isEmpty)
        precondition(KenwoodUseMonitor.shared.begin(id: aprs, portID: port.id, owner: .kiss))
        precondition(router.issue(key)?.contains("KISS APRS") == true)
        do { try await router.tune(key, owner: owner, frequency: 144_390_000, mode: "FM"); preconditionFailure("Phone interrupted Kenwood APRS") }
        catch { precondition(!model.busy && !audio.started) }
        KenwoodUseMonitor.shared.end(aprs)
        try await router.tune(key, owner: owner, frequency: 144_390_000, mode: "FM")
        try await KenwoodDigitalChecks.wait { model.listening }
        precondition(KenwoodUseMonitor.shared.use(for: port.id)?.owner == .iPhoneRemote)
        precondition(KenwoodUseMonitor.shared.phoneAudioUses.count == 1)
        precondition(KenwoodUseMonitor.shared.phoneAudioUses.first?.listeningFrequency == 144_390_000)
        precondition(router.snapshot(key).receiving && router.settings(key).frequency == 144_390_000)
        router.release(owner)
        try await KenwoodDigitalChecks.wait { !model.busy && KenwoodUseMonitor.shared.use(for: port.id) == nil }
        precondition(KenwoodUseMonitor.shared.phoneAudioUses.isEmpty)
        precondition(audio.stopped && !desk.running)
        transport.memories[0] = 2; transport.frequencies[0] = 146_520_000
        let baseline = try await transport.session().run()
        precondition(router.modes(key, band: .a) == ["FM", "NFM"])
        do { try await router.tune(key, owner: owner, frequency: 14_074_000, mode: "USB", band: .a); preconditionFailure("Band A accepted HF/SSB") } catch {}
        try await router.tune(key, owner: owner, frequency: 145_025_000, mode: "NFM", band: .a)
        try await KenwoodDigitalChecks.wait { model.listening }
        precondition(router.listeningBand(key) == .a && model.receiverState?.band == .a)
        precondition(router.settings(key, band: .a).frequency == 145_025_000)
        precondition(KenwoodUseMonitor.shared.use(for: port.id)?.listeningBand == .a)
        precondition(KenwoodUseMonitor.shared.phoneAudioUses.first?.listeningFrequency == 145_025_000)
        precondition(KenwoodUseMonitor.shared.phoneAudioUses.first?.listeningMode == KenwoodReceiveMode.nfm.rawValue)
        model.tune(frequency: "145.520000", mode: .fm)
        try await KenwoodDigitalChecks.wait { KenwoodUseMonitor.shared.phoneAudioUses.first?.listeningFrequency == 145_520_000 }
        precondition(KenwoodUseMonitor.shared.phoneAudioUses.first?.listeningMode == KenwoodReceiveMode.fm.rawValue)
        do { try await router.tune(key, owner: UUID(), frequency: 433_000_000, mode: "FM"); preconditionFailure("Legacy/default Band B command retuned an active Band A session") } catch {}
        precondition(model.listening && model.receiverState?.frequency == 145_520_000)
        let phoneUse = KenwoodUseMonitor.shared.phoneAudioUses.first!
        KenwoodUseMonitor.shared.stop(phoneUse.id)
        precondition(KenwoodUseMonitor.shared.phoneAudioUses.first?.phase == .stopping)
        router.release(owner)
        try await KenwoodDigitalChecks.wait { !model.busy && KenwoodUseMonitor.shared.use(for: port.id) == nil }
        let restored = try await transport.session().run(); precondition(restored == baseline)
        try await KenwoodDigitalChecks.wait { router.issue(key) == nil }
        let beforeCurrent = transport.commands.count
        try await router.tune(key, owner: owner, frequency: 144_390_000, mode: "FM", band: .a, useCurrentTuning: true)
        try await KenwoodDigitalChecks.wait { model.listening }
        precondition(model.receiverState?.frequency == 146_520_000 && model.receiverState?.memoryMode == 2)
        precondition(!transport.commands.dropFirst(beforeCurrent).contains { $0.hasPrefix("FQ 0,") || $0.hasPrefix("VM 0,") || $0.hasPrefix("MD 0,") })
        router.release(owner)
        try await KenwoodDigitalChecks.wait { !model.busy && KenwoodUseMonitor.shared.use(for: port.id) == nil }
        let afterCurrent = try await transport.session().run(); precondition(afterCurrent == baseline)
        print("PASS: all three receiver choices, APRS-busy Kenwood exclusion, native phone Kenwood audio/tuning, ownership, restoration and phone-name labels")
        print("PASS: phone Band A NFM routing, mode/frequency limits, legacy Band B isolation, shared owner band metadata and Call/hidden-VFO restoration")
        print("PASS: phone Start Current Tuning preserves Band A Call frequency/source until Stop restores the full baseline")
        print("PASS: global iPhone Kenwood owner metadata follows tuning, Mac Stop preserves restoration, and A/B/SDR pin filters report compatible/hidden counts")
    }

    @MainActor private static func checkIPhoneAPRSService() async throws {
        let suite = "Skywave-Remote-APRS-\(UUID())"
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let port = SerialPacketPort(id: "phone-start-test", name: "TH-D74", path: "/dev/test", isKenwood: true)
        let connection = TestPacketConnection(source: .kiss)
        let input = APRSSerialInput(discover: { [port] }, connect: { _, _, _ in connection }, verify: { _, source in TestKenwoodTransport.packetSettings(mode: source == .kiss ? .kiss : .aprs) }, maximumReconnects: 0)
        let inboxURL = URL(fileURLWithPath: ".build/iphone-start-inbox-\(UUID()).json")
        defer { try? FileManager.default.removeItem(at: inboxURL) }
        let service = KenwoodRemoteAPRS(serial: input, inbox: APRSMessageInbox(historyURL: inboxURL), preferences: prefs)
        var banner: APRSSerialActivity?
        service.onActivity = { banner = $0 }
        precondition((try? service.setRemoteRunning(true, allowTransmit: false)) == nil, "Missing KISS setup was accepted")
        prefs.set("kiss", forKey: "aprsInputSource")
        prefs.set(port.id, forKey: "aprsSerialPortID")
        prefs.set("N0TEST-7", forKey: "aprsStationCallsign")
        prefs.set("WIDE1-1", forKey: "aprsTransmitPath")
        let occupied = UUID()
        precondition(KenwoodUseMonitor.shared.begin(id: occupied, portID: port.id, owner: .receiverDesk))
        precondition((try? service.setRemoteRunning(true, allowTransmit: false)) == nil && !input.isRunning)
        KenwoodUseMonitor.shared.end(occupied)
        service.setPaused(true)
        precondition((try? service.setRemoteRunning(true, allowTransmit: false)) == nil)
        service.setPaused(false)
        _ = try service.setRemoteRunning(true, allowTransmit: false)
        for _ in 0..<100 where input.packetCount == 0 { try await Task.sleep(for: .milliseconds(10)) }
        precondition(input.isRunning && input.isConnected && banner?.isConnected == true)
        precondition(!input.canTransmit && service.snapshot().stations.count == 1 && service.snapshot().service?.canStop == true)
        let identity = input.transmissionIdentity
        _ = try service.setRemoteRunning(true, allowTransmit: true)
        precondition(identity == input.transmissionIdentity && !input.canTransmit, "Repeated Start reopened USB or enabled TX")
        // There is no APRS window/subscriber: the session owns reception and the inbox.
        service.receive(APRSPacket(tnc2: "N1TEST>APRS::N0TEST-7 :Window closed{01")!, from: input)
        precondition(service.inbox.records.count == 1 && service.usbHistory.recent.count == 2)
        precondition(connection.writes == 0, "Starting or receiving silently transmitted")
        _ = try service.setRemoteRunning(false, allowTransmit: false)
        await input.stopAndWait()
        for _ in 0..<100 where KenwoodUseMonitor.shared.use(for: port.id) != nil { try await Task.sleep(for: .milliseconds(10)) }
        precondition(!input.isRunning && banner == nil)
        prefs.set("bad callsign", forKey: "aprsStationCallsign")
        precondition((try? service.setRemoteRunning(true, allowTransmit: true)) == nil && !input.isRunning)
        prefs.set("N0TEST-7", forKey: "aprsStationCallsign")
        _ = try service.setRemoteRunning(true, allowTransmit: true)
        for _ in 0..<100 where !input.isConnected { try await Task.sleep(for: .milliseconds(10)) }
        precondition(input.canTransmit && service.snapshot().service?.transmitEnabled == true)
        service.receive(APRSPacket(tnc2: "N1TEST>APRS::N0TEST-7 :No auto ack{02")!, from: input)
        try await Task.sleep(for: .milliseconds(40))
        precondition(connection.writes == 0, "Remote start enabled automatic acknowledgements")
        service.stop(); await input.stopAndWait()
        for _ in 0..<100 where KenwoodUseMonitor.shared.use(for: port.id) != nil { try await Task.sleep(for: .milliseconds(10)) }
        prefs.set("missing-port", forKey: "aprsSerialPortID")
        precondition((try? service.setRemoteRunning(true, allowTransmit: false)) == nil && !input.isRunning)
        precondition(service.snapshot().valid)
        print("PASS: phone-started APRS without a window, busy/setup/missing-port gates, idempotent Start, receive-only default, explicit TX, no automatic ACK, shared inbox/banner and clean Stop")
    }

    @MainActor static func checkSDRplayStreamFailure() async throws {
        let device = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "Injected SDRplay", family: .sdrplay)
        let connection = QuietACARSConnection(); connection.emitSamples = true
        let radio = ReceiverRadio(backend: QuietACARSBackend(devices: [device], receiverID: device.id, connection: connection),
                                  monitorAudio: false)
        radio.tune(14_074_000, mode: .amateurUSB)
        radio.start(device: device.id, frequency: 14_074_000)
        try await SDRplayRecoveryChecks.wait { radio.snapshot().receiving }
        connection.lock.withLock { connection.streamFailure = SDRplayFailure(code: -5, message: "Injected SDRplay timeout") }
        try await SDRplayRecoveryChecks.wait { !radio.snapshot().running }
        await radio.waitUntilStopped()
        let failed = radio.snapshot()
        precondition(failed.streamFailure?.code == -5 && !failed.receiving && failed.spectrum.isEmpty && failed.activitySpectrum.isEmpty)
        precondition(connection.lock.withLock { connection.closed })
        print("PASS: actual ReceiverRadio acquisition preserves the typed SDRplay failure through cleanup and clears stale signal plots")
    }

    private final class ProfilePreferences: UserDefaults {
        private var selected = 0
        private var strings: [String: String] = [:]
        private var blobs: [String: Data] = [:]
        override func integer(forKey defaultName: String) -> Int { selected }
        override func set(_ value: Int, forKey defaultName: String) { selected = value }
        override func string(forKey defaultName: String) -> String? { strings[defaultName] }
        override func set(_ value: Any?, forKey defaultName: String) {
            strings[defaultName] = value as? String
            blobs[defaultName] = value as? Data
        }
        override func data(forKey defaultName: String) -> Data? { blobs[defaultName] }
    }

    @MainActor private static func checkDigitalModesGain() async {
        let rtl = RadioDevice(id: 0, name: "RTL-SDR", family: .rtlSDR, identity: "rtl:gain-test")
        let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "RSP2pro", family: .sdrplay, identity: "rsp:gain-test")
        let preferences = ProfilePreferences()
        let legacyRTL = ReceiverGainSettings(rtlManualGain: 297)
        preferences.set(try! JSONEncoder().encode([rtl.identity: legacyRTL]), forKey: "DigitalModesRTLTunerGains")
        let database = URL(fileURLWithPath: ".build/digital-gain-\(UUID().uuidString).sqlite")
        let clips = database.deletingPathExtension().appendingPathExtension("clips")
        defer {
            try? FileManager.default.removeItem(at: database)
            try? FileManager.default.removeItem(at: clips)
        }
        for deskReceiver in [rtl, rsp] {
            let desk = FakeRadio()
            let spare = FakeRadio()
            desk.devices = [rtl, rsp]
            spare.devices = desk.devices
            desk.running = false
            spare.running = false
            let session = RadioSession(radio: desk, preferences: preferences, pinDatabaseURL: database,
                                       transmissionFolder: clips, backgroundRadio: spare)
            session.selectReceiver(deskReceiver.id)
            precondition(session.ftTunerGain(for: rtl) == 297, "Existing RTL-SDR Digital Modes gain was not restored")
            let deskGain = ReceiverGainSettings(rtlManualGain: 125, rspLNA: 1, rspAutomaticIF: true)
            session.setDeskGain(deskGain)
            let rspGain = ReceiverGainSettings(rspLNA: 4, rspAutomaticIF: false, rspIFReduction: 47)
            session.setFTGain(rspGain, for: rsp)
            precondition(session.deskGain == deskGain && session.ftGain(for: rtl) == legacyRTL)

            for target in [rtl, rsp] {
                let other = target == rtl ? rsp : rtl
                let digital = target == deskReceiver ? desk : spare
                let weather = target == deskReceiver ? spare : desk
                let wx = WeatherChannel.all[0]
                // Start the other service first so Digital Modes occupies the concurrent slot.
                precondition(session.startNOAAWeather(wx, receiverID: other.id, antenna: .a) { _, _ in })
                precondition(session.startFTListening(frequency: 28_074_000, receiverID: target.id, antenna: .b) { _, _ in })
                for _ in 0..<100 where digital.audioTapForEpochEpoch == nil || weather.audioTapForEpochEpoch == nil {
                    try? await Task.sleep(for: .milliseconds(10))
                }
                precondition(digital.serviceGain == (target == rtl ? legacyRTL : rspGain))
                precondition(weather.serviceGain == nil && weather.running)
                if target == rtl {
                    session.setFTTunerGain(402, for: rtl)
                    precondition(digital.serviceGain?.rtlManualGain == 402)
                    session.setFTTunerGain(nil, for: rtl)
                    precondition(digital.serviceGain?.rtlManualGain == nil)
                    session.setFTTunerGain(297, for: rtl)
                } else {
                    var updated = rspGain
                    updated.rspAutomaticIF = true
                    updated.rspLNA = 2
                    session.setFTGain(updated, for: rsp)
                    precondition(digital.serviceGain == updated && session.ftTunerGain(for: rtl) == 297)
                }
                precondition(weather.serviceGain == nil && session.deskGain == deskGain,
                             "Digital Modes gain changed Receiver Desk or another active receiver")
                session.stopFTListening()
                for _ in 0..<100 where session.assignedReceiver(for: .ftDigital) != nil {
                    try? await Task.sleep(for: .milliseconds(10))
                }
                precondition(digital.serviceGain == nil && weather.running)
                session.stopNOAAWeather(channelID: wx.id)
                for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
            }
            let reloaded = RadioSession(radio: desk, preferences: preferences, pinDatabaseURL: database,
                                         transmissionFolder: clips, backgroundRadio: spare)
            precondition(reloaded.ftGain(for: rtl) == legacyRTL)
            precondition(reloaded.ftGain(for: rsp) == ReceiverGainSettings(rspLNA: 2, rspAutomaticIF: true, rspIFReduction: 47))
        }
        print("PASS: Digital Modes RTL/SDRplay gain restoration, live routing, automatic/manual gain, cleanup, and Receiver Desk isolation")
    }

    @MainActor private static func checkWSPRGain() async {
        let rtl = RadioDevice(id: 0, name: "RTL-SDR", family: .rtlSDR, identity: "rtl:wspr-gain")
        let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "RSP2pro", family: .sdrplay, identity: "rsp:wspr-gain")
        for deskReceiver in [rtl, rsp] {
            for target in [rtl, rsp] {
                for wsprFirst in [false, true] {
                    let desk = FakeRadio()
                    let spare = FakeRadio()
                    desk.devices = [rtl, rsp]
                    spare.devices = desk.devices
                    desk.running = false
                    spare.running = false
                    let preferences = ProfilePreferences()
                    let database = URL(fileURLWithPath: ".build/wspr-gain-\(UUID().uuidString).sqlite")
                    let clips = database.deletingPathExtension().appendingPathExtension("clips")
                    defer {
                        try? FileManager.default.removeItem(at: database)
                        try? FileManager.default.removeItem(at: clips)
                    }
                    let session = RadioSession(radio: desk, preferences: preferences, pinDatabaseURL: database,
                                               transmissionFolder: clips, backgroundRadio: spare)
                    session.selectReceiver(deskReceiver.id)
                    let deskGain = ReceiverGainSettings(rtlManualGain: 125, rspLNA: 1)
                    session.setDeskGain(deskGain)
                    let ftGain = ReceiverGainSettings(rtlManualGain: 297, rspLNA: 3, rspAutomaticIF: true)
                    let wsprGain = ReceiverGainSettings(rtlManualGain: 402, rspLNA: 4, rspAutomaticIF: false, rspIFReduction: 48)
                    precondition(session.wsprGain(for: target) == ReceiverGainSettings())
                    for receiver in [rtl, rsp] {
                        session.setFTGain(ftGain, for: receiver)
                        session.setWSPRGain(wsprGain, for: receiver)
                    }
                    let other = target == rtl ? rsp : rtl
                    let wsprRadio = target == deskReceiver ? desk : spare
                    let ftRadio = target == deskReceiver ? spare : desk
                    func startWSPR() -> Bool {
                        session.startWSPRListening(frequency: WSPRBand.meters20.rawValue, receiverID: target.id,
                                                   antenna: .b) { _, _ in }
                    }
                    func startFT() -> Bool {
                        session.startFTListening(frequency: 28_074_000, receiverID: other.id, antenna: .a) { _, _ in }
                    }
                    if wsprFirst { precondition(startWSPR() && startFT()) }
                    else { precondition(startFT() && startWSPR()) }
                    for _ in 0..<100 where wsprRadio.audioTapForEpochEpoch == nil || ftRadio.audioTapForEpochEpoch == nil {
                        try? await Task.sleep(for: .milliseconds(10))
                    }
                    precondition(wsprRadio.serviceGain == wsprGain && ftRadio.serviceGain == ftGain)
                    var automatic = wsprGain
                    automatic.rtlManualGain = nil
                    automatic.rspAutomaticIF = true
                    automatic.rspLNA = 2
                    session.setWSPRGain(automatic, for: target)
                    precondition(wsprRadio.serviceGain == automatic && ftRadio.serviceGain == ftGain)
                    precondition(session.deskGain == deskGain && session.ftGain(for: target) == ftGain)
                    session.setFTGain(ReceiverGainSettings(), for: other)
                    precondition(ftRadio.serviceGain == ReceiverGainSettings() && wsprRadio.serviceGain == automatic)

                    session.stopWSPRListening()
                    for _ in 0..<100 where session.assignedReceiver(for: .wspr) != nil {
                        try? await Task.sleep(for: .milliseconds(10))
                    }
                    precondition(wsprRadio.serviceGain == nil && ftRadio.running)
                    precondition(startWSPR())
                    for _ in 0..<100 where wsprRadio.audioTapForEpochEpoch == nil { try? await Task.sleep(for: .milliseconds(10)) }
                    precondition(wsprRadio.serviceGain == automatic)
                    session.stopFTListening()
                    for _ in 0..<100 where session.assignedReceiver(for: .ftDigital) != nil {
                        try? await Task.sleep(for: .milliseconds(10))
                    }
                    precondition(ftRadio.serviceGain == nil && wsprRadio.running)
                    session.stopWSPRListening()
                    for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
                    precondition(wsprRadio.serviceGain == nil && !desk.running && !spare.running)
                    let reloaded = RadioSession(radio: desk, preferences: preferences, pinDatabaseURL: database,
                                                 transmissionFolder: clips, backgroundRadio: spare)
                    precondition(reloaded.wsprGain(for: target) == automatic && reloaded.wsprGain(for: other) == wsprGain)
                    precondition(reloaded.ftGain(for: target) == ftGain && reloaded.ftGain(for: other) == ReceiverGainSettings())
                }
            }
        }
        print("PASS: WSPR RTL/SDRplay gains, both start orders and desk assignments, live updates, persistence, restart, and Digital Modes/Desk isolation")
    }

    @MainActor private static func checkUSBPacketReceiverIndependence() async {
        let rtl = RadioDevice(id: 0, name: "RTL-SDR", family: .rtlSDR)
        let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "RSP2pro", family: .sdrplay)
        let port = SerialPacketPort(id: "kenwood-test", name: "TH-D74", path: "/dev/test", isKenwood: true)
        var checked = 0
        for source in [APRSInputSource.kenwood, .kiss] {
            for deskReceiver in [rtl, rsp] {
                for usbFirst in [false, true] {
                    for stopUSBFirst in [false, true] {
                        let desk = FakeRadio(), spare = FakeRadio()
                        desk.devices = [rtl, rsp]; spare.devices = desk.devices
                        desk.running = false; spare.running = false
                        let database = URL(fileURLWithPath: ".build/usb-independence-\(UUID().uuidString).sqlite")
                        let clips = database.deletingPathExtension().appendingPathExtension("clips")
                        defer {
                            try? FileManager.default.removeItem(at: database)
                            try? FileManager.default.removeItem(at: clips)
                        }
                        let session = RadioSession(radio: desk, preferences: ProfilePreferences(), pinDatabaseURL: database,
                                                   transmissionFolder: clips, backgroundRadio: spare)
                        session.selectReceiver(deskReceiver.id)
                        let connection = TestPacketConnection(source: source)
                        let input = APRSSerialInput(discover: { [port] }, connect: { _, _, _ in connection }, verify: { _, source in TestKenwoodTransport.packetSettings(mode: source == .kiss ? .kiss : .aprs) },
                                                    retryDelay: .milliseconds(10), maximumReconnects: 1)
                        let activityUpdates = input.$activity.sink { session.updateUSBAPRSActivity($0) }
                        defer { activityUpdates.cancel() }
                        input.refreshPorts()
                        var packets = 0
                        func startUSB() {
                            input.start(portID: port.id, source: source, baud: 9_600, allowTransmit: source == .kiss) { _ in packets += 1 }
                        }
                        if usbFirst { startUSB() }
                        precondition(session.startFTListening(frequency: 14_074_000, receiverID: rsp.id, antenna: .b) { _, _ in })
                        session.startAircraftTracking(receiverID: rtl.id, antenna: .a)
                        if !usbFirst { startUSB() }
                        for _ in 0..<200 where !input.isConnected || packets == 0 || !desk.running || !spare.running {
                            try? await Task.sleep(for: .milliseconds(10))
                        }
                        precondition(input.isConnected && packets == 1 && desk.running && spare.running)
                        precondition(!session.receiverActivities.contains(.aprs), "USB APRS reserved an SDR activity")
                        precondition(session.usbAPRSActivity?.receiverName == port.name &&
                                     session.usbAPRSActivity?.source == source &&
                                     session.usbAPRSActivity?.packetCount == 1 &&
                                     session.usbAPRSActivity?.isConnected == true,
                                     "Receiver Desk did not show USB APRS alongside the SDR activities")
                        let digital = deskReceiver == rsp ? desk : spare
                        let aircraft = deskReceiver == rtl ? desk : spare
                        let digitalEpoch = digital.epoch, aircraftEpoch = aircraft.epoch
                        func checkSDRs() {
                            precondition(session.assignedReceiver(for: .ftDigital) == rsp && session.assignedReceiver(for: .aircraft) == rtl)
                            precondition(digital.running && digital.frequency == 14_074_000 && digital.mode == .amateurUSB && digital.epoch == digitalEpoch)
                            precondition(aircraft.running && aircraft.frequency == AircraftSignalDecoder.frequency && aircraft.mode == .adsb && aircraft.epoch == aircraftEpoch)
                        }
                        checkSDRs()
                        if source == .kiss {
                            let beacon = try! APRSOutboundPacket.beacon(from: "N0TEST", path: "", latitude: 33.95, longitude: -84.55, symbol: "-", comment: "Test")
                            do { try await input.sendAX25(beacon.ax25) } catch { preconditionFailure("KISS write failed: \(error)") }
                            checkSDRs()
                        }
                        if stopUSBFirst {
                            input.stop()
                            precondition(session.usbAPRSActivity == nil)
                            precondition(!KenwoodUseMonitor.shared.begin(id: UUID(), portID: port.id, owner: .ais), "A closing port accepted another owner")
                            for _ in 0..<200 where KenwoodUseMonitor.shared.use(for: port.id) != nil { try? await Task.sleep(for: .milliseconds(10)) }
                            precondition(KenwoodUseMonitor.shared.use(for: port.id) == nil)
                            checkSDRs()
                            startUSB()
                            for _ in 0..<100 where !input.isConnected { try? await Task.sleep(for: .milliseconds(10)) }
                            connection.disconnect()
                            for _ in 0..<100 where input.isRunning { try? await Task.sleep(for: .milliseconds(10)) }
                            precondition(!input.isRunning && input.status.contains("exhausted"))
                            precondition(session.usbAPRSActivity == nil)
                            checkSDRs()
                        }
                        session.stopFTListening()
                        for _ in 0..<100 where session.assignedReceiver(for: .ftDigital) != nil {
                            try? await Task.sleep(for: .milliseconds(10))
                        }
                        precondition(aircraft.running && session.assignedReceiver(for: .aircraft) == rtl)
                        session.stopAircraftTracking()
                        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
                        precondition(!session.scanning)
                        if !stopUSBFirst {
                            precondition(input.isRunning && input.isConnected && session.usbAPRSActivity?.isConnected == true)
                        }
                        await input.stopAndWait()
                        precondition(session.usbAPRSActivity == nil && KenwoodUseMonitor.shared.use(for: port.id) == nil)
                        checked += 1
                    }
                }
            }
        }
        print("PASS: \(checked) Kenwood/KISS USB + SDRplay Digital Modes + RTL aircraft combinations, KISS transmit isolation, either desk/start/stop order, USB reconnect failure isolation and independent release")
    }

    @MainActor private static func checkKenwoodSetupIndependence() async {
        let rtl = RadioDevice(id: 0, name: "RTL-SDR", family: .rtlSDR)
        let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "RSP2pro", family: .sdrplay)
        let port = SerialPacketPort(id: "kenwood-setup", name: "TH-D74", path: "/dev/test-setup", isKenwood: true)
        for deskReceiver in [rtl, rsp] {
            let desk = FakeRadio(), spare = FakeRadio()
            desk.devices = [rtl, rsp]; spare.devices = desk.devices
            desk.running = false; spare.running = false
            let database = URL(fileURLWithPath: ".build/kenwood-setup-\(UUID().uuidString).sqlite")
            let clips = database.deletingPathExtension().appendingPathExtension("clips")
            defer { try? FileManager.default.removeItem(at: database); try? FileManager.default.removeItem(at: clips) }
            let session = RadioSession(radio: desk, preferences: ProfilePreferences(), pinDatabaseURL: database,
                                       transmissionFolder: clips, backgroundRadio: spare)
            session.selectReceiver(deskReceiver.id)
            precondition(session.startFTListening(frequency: 14_074_000, receiverID: rsp.id, antenna: .b) { _, _ in })
            session.startAircraftTracking(receiverID: rtl.id, antenna: .a)
            for _ in 0..<100 where !desk.running || !spare.running { try? await Task.sleep(for: .milliseconds(10)) }
            let digital = deskReceiver == rsp ? desk : spare
            let aircraft = deskReceiver == rtl ? desk : spare
            let de = digital.epoch, ae = aircraft.epoch
            func checkSDRs() {
                precondition(digital.running && digital.frequency == 14_074_000 && digital.mode == .amateurUSB && digital.epoch == de)
                precondition(aircraft.running && aircraft.frequency == AircraftSignalDecoder.frequency && aircraft.mode == .adsb && aircraft.epoch == ae)
                precondition(session.assignedReceiver(for: .ftDigital) == rsp && session.assignedReceiver(for: .aircraft) == rtl)
            }
            let packets = TestPacketConnection(source: .kiss)
            let input = APRSSerialInput(discover: { [port] }, connect: { _, _, _ in packets }, verify: { _, source in TestKenwoodTransport.packetSettings(mode: source == .kiss ? .kiss : .aprs) })
            let beacon = APRSBeaconTransmitter(minuteDuration: .milliseconds(30))
            input.refreshPorts()
            input.start(portID: port.id, source: .kiss, baud: 9_600, allowTransmit: true,
                        onDisconnect: { beacon.stop() }) { _ in }
            for _ in 0..<100 where !input.isConnected { try? await Task.sleep(for: .milliseconds(10)) }
            let position = try! APRSOutboundPacket.beacon(from: "N0TEST", path: "", latitude: 34, longitude: -84, symbol: "-", comment: "Test")
            try! beacon.start(position, every: 1, send: input.packetSender()!)
            for _ in 0..<100 where beacon.sentCount < 2 { try? await Task.sleep(for: .milliseconds(10)) }
            precondition(beacon.sentCount >= 2)
            checkSDRs()
            await input.stopAndWait()
            precondition(!beacon.isAutomatic && !beacon.isSending)
            precondition(packets.isClosed && !input.isRunning && !input.transmitEnabled)
            let radio = TestKenwoodTransport(); radio.mode = 2
            let setup = KenwoodSetupModel(discover: { [port] }, connect: { _, _ in
                precondition(packets.isClosed, "Setup opened the serial port before packet reception released it")
                return radio
            })
            let read = await setup.execute(portID: port.id, baud: 9_600, apply: false)
            precondition(read?.mode == .kiss)
            checkSDRs()
            setup.draft.speed = .baud9600
            let applied = await setup.execute(portID: port.id, baud: 9_600, apply: true)
            precondition(applied?.speed == .baud9600 && applied?.mode == .kiss)
            checkSDRs()
            for mode in [KenwoodTNCMode.aprs, .kiss] {
                setup.prepare(for: mode)
                checkSDRs()
                let guided = await setup.execute(portID: port.id, baud: 9_600, apply: true)
                precondition(guided?.mode == mode && guided?.speed == .baud1200)
                checkSDRs()
                setup.useManualSetup()
                setup.draft.speed = .baud9600
                setup.draft.squelch = mode == .aprs ? 4 : 5
                let manual = await setup.execute(portID: port.id, baud: 9_600, apply: true)
                precondition(manual?.mode == mode && manual?.speed == .baud9600)
                precondition(manual?.bands[setup.draft.band]?.squelch == setup.draft.squelch && radio.squelches[0] == setup.draft.squelch)
                checkSDRs()
            }
            let gps = try! await radio.session().readGPS(timeout: .milliseconds(30))
            precondition(gps.fix == nil && radio.mode == 2 && radio.gpsMode == [1, 0] && radio.gpsSentences == [0, 0, 0, 1, 0, 0])
            checkSDRs()
            radio.gpsSentence = TestKenwoodTransport.currentGPSReports
            let lab = GPSSignalReceiver()
            lab.startKenwood(portID: port.id, discover: { [port] }, connect: { _, _ in radio })
            for _ in 0..<1_000 where lab.fix == nil || lab.satellites.count < 2 { try? await Task.sleep(for: .milliseconds(5)) }
            precondition(lab.busy && lab.source == .kenwood && lab.fix != nil && lab.satellites.count == 2 && !lab.problem)
            precondition(lab.spectrum == nil && lab.navigation.subframes.isEmpty && lab.broadcastTime == nil && lab.utcClock == nil)
            precondition(lab.satellites.allSatisfy { $0.doppler == nil && $0.carrierFrequency == nil })
            checkSDRs()
            radio.lock.withLock { radio.gpsSentence = TestKenwoodTransport.nmea("GPRMC,000000,V,,,,,,,181126,,,N") }
            for _ in 0..<500 where lab.fix != nil { try? await Task.sleep(for: .milliseconds(5)) }
            precondition(lab.fix == nil && lab.busy && !lab.satellites.contains(where: \.used))
            lab.stop()
            for _ in 0..<1_000 where lab.busy { try? await Task.sleep(for: .milliseconds(5)) }
            precondition(!lab.busy && !lab.problem && radio.mode == 2 && radio.gpsMode == [1, 0] && radio.gpsSentences == [0, 0, 0, 1, 0, 0] && radio.closed)
            checkSDRs()
            input.start(portID: port.id, source: .kiss, baud: 9_600) { _ in }
            for _ in 0..<100 where !input.isConnected { try? await Task.sleep(for: .milliseconds(10)) }
            precondition(input.isConnected && !input.canTransmit)
            checkSDRs()
            await input.stopAndWait()
            let audioDevice = KenwoodAudioDevice(id: "kenwood-test-audio", name: "ADC stream IN", sampleRate: 48000)
            let usbAudio = FakeDeskAudio()
            let deskModel = KenwoodDeskModel(discover: { [port] }, audioDevices: { [audioDevice] },
                connect: { _, _ in radio }, audioInput: { usbAudio }, permission: { true }, monitorAudio: false)
            session.receiverDeskClosed()
            checkSDRs()
            await deskModel.start(portID: port.id, audioID: audioDevice.id,
                                  initialFrequency: 128_125_000, initialMode: .am)
            for _ in 0..<1500 where !deskModel.listening { try? await Task.sleep(for: .milliseconds(5)) }
            precondition(deskModel.listening && !deskModel.problem)
            precondition(deskModel.receiverState?.frequency == 128_125_000 &&
                         deskModel.receiverState?.mode == KenwoodReceiveMode.am.rawValue &&
                         deskModel.receiverState?.memoryMode == 0 && usbAudio.deviceID == audioDevice.id)
            checkSDRs()
            deskModel.tune(frequency: "146.520", mode: .nfm)
            for _ in 0..<1000 where deskModel.receiverState?.frequency != 146_520_000 { try? await Task.sleep(for: .milliseconds(5)) }
            precondition(deskModel.receiverState?.frequency == 146_520_000)
            checkSDRs()
            await deskModel.stopAndWait()
            precondition(!deskModel.busy && radio.mode == 2 && radio.frequencies[0] == 144_390_000 && radio.closed && usbAudio.stopped)
            session.receiverDeskOpened()
            checkSDRs()
            session.stopFTListening(); session.stopAircraftTracking()
            for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
            precondition(!session.scanning)
        }
        print("PASS: Kenwood automatic beaconing, setup, GPS, GNSS and Receiver Desk audio/tuning/source handoff/cleanup leave both SDRs tuned and streaming, for either Receiver Desk assignment")
    }

    @MainActor private static func checkIndependentReceptionPairs() async {
        struct Reception {
            let band: ScanBand?
            let frequency: UInt32
            let mode: ReceiverMode
        }
        let wx = WeatherChannel.all[0]
        let helper = "Independent helper check"
        let modes = [
            Reception(band: .ftDigital, frequency: 14_074_000, mode: .amateurUSB),
            Reception(band: .aircraft, frequency: AircraftSignalDecoder.frequency, mode: .adsb),
            Reception(band: .wspr, frequency: 14_095_600, mode: .amateurUSB),
            Reception(band: .noaaWeather(wx.id), frequency: wx.frequency, mode: .weather),
            Reception(band: .aprs, frequency: APRSDecoder.frequency, mode: .amateurFM),
            Reception(band: .ais, frequency: AISSignalDecoder.frequency, mode: .ais),
            Reception(band: .navtex, frequency: NAVTEXDecoder.dialFrequency, mode: .amateurUSB),
            Reception(band: .rtty, frequency: 14_083_000, mode: .amateurUSB),
            Reception(band: .weatherFax, frequency: 6_338_600, mode: .amateurUSB),
            Reception(band: .aviationWeather, frequency: 128_125_000, mode: .aviationAM),
            Reception(band: .hfAviation, frequency: 8_864_000, mode: .aviationHF),
            Reception(band: .meshtastic, frequency: 906_875_000, mode: .amateurFM),
            Reception(band: .channel("Independent check"), frequency: 462_562_500, mode: .gmrsFM),
            Reception(band: nil, frequency: 433_920_000, mode: .amateurFM)
        ]
        let rtl = RadioDevice(id: 0, name: "RTL-SDR", family: .rtlSDR)
        let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "RSP2pro", family: .sdrplay)
        var checked = 0
        for deskReceiver in [rtl, rsp] {
            for a in modes.indices {
                for b in modes.indices where b > a {
                    for reverseStart in [false, true] {
                        for reverseStop in [false, true] {
                            let desk = FakeRadio()
                            let spare = FakeRadio()
                            desk.devices = [rtl, rsp]
                            spare.devices = desk.devices
                            desk.running = false
                            spare.running = false
                            let database = URL(fileURLWithPath: ".build/reception-pair-\(UUID().uuidString).sqlite")
                            let clips = database.deletingPathExtension().appendingPathExtension("clips")
                            defer {
                                try? FileManager.default.removeItem(at: database)
                                try? FileManager.default.removeItem(at: clips)
                            }
                            let session = RadioSession(radio: desk, preferences: ProfilePreferences(), pinDatabaseURL: database,
                                                       transmissionFolder: clips, backgroundRadio: spare)
                            session.selectReceiver(deskReceiver.id)
                            func assigned(_ reception: Reception) -> RadioDevice? {
                                reception.band.map { session.assignedReceiver(for: $0) } ?? session.externalReceiver(for: helper)
                            }
                            func available(_ reception: Reception, id: UInt32?) -> RadioDevice? {
                                if let band = reception.band {
                                    return session.receiverForDigitalReception(band, frequency: reception.frequency,
                                                                                mode: reception.mode, requestedID: id, antenna: .b)
                                }
                                return session.receiverForExternalReception(helper, requestedID: id)
                            }
                            func start(_ reception: Reception, id: UInt32?) async -> Bool {
                                switch reception.band {
                                case .ftDigital: return session.startFTListening(frequency: reception.frequency, receiverID: id, antenna: .b) { _, _ in }
                                case .aircraft: session.startAircraftTracking(receiverID: id, antenna: .b)
                                case .wspr: return session.startWSPRListening(frequency: reception.frequency, receiverID: id, antenna: .b) { _, _ in }
                                case .noaaWeather: return session.startNOAAWeather(wx, receiverID: id, antenna: .b) { _, _ in }
                                case .aviationWeather: return session.startAviationWeather(frequency: reception.frequency, station: "KRYY ATIS", receiverID: id, antenna: .b)
                                case .hfAviation: return session.startHFAviation(frequency: reception.frequency, station: "Gander Radio", receiverID: id, antenna: .b)
                                case .aprs: return session.startAPRSListening(receiverID: id, antenna: .b) { _, _ in }
                                case .ais: session.startAISTracking(receiverID: id, antenna: .b)
                                case .navtex: return session.startNAVTEXListening(receiverID: id, antenna: .b) { _, _ in }
                                case .rtty: return session.startRTTY(frequency: reception.frequency, receiverID: id, antenna: .b) { _, _ in }
                                case .weatherFax: return session.startWeatherFax(frequency: reception.frequency, receiverID: id) { _, _ in }
                                case .meshtastic: session.startMeshtasticMonitor(frequency: reception.frequency, receiverID: id, antenna: .b)
                                case .channel(let owner): session.listenOnChannel(reception.frequency, mode: reception.mode, owner: owner,
                                                                                 receiverID: id, antenna: .b)
                                case nil: return await session.releaseForExternalReceiver(helper, receiverID: id, frequency: reception.frequency)
                                default: preconditionFailure("Unexpected reception mode")
                                }
                                return assigned(reception) != nil
                            }
                            func stop(_ reception: Reception) {
                                switch reception.band {
                                case .ftDigital: session.stopFTListening()
                                case .aircraft: session.stopAircraftTracking()
                                case .wspr: session.stopWSPRListening()
                                case .noaaWeather: session.stopNOAAWeather(channelID: wx.id)
                                case .aviationWeather: session.stopAviationWeather()
                                case .hfAviation: session.stopHFAviation()
                                case .aprs: session.stopAPRSListening()
                                case .ais: session.stopAISTracking()
                                case .navtex: session.stopNAVTEXListening()
                                case .rtty: session.stopRTTY()
                                case .weatherFax: session.stopWeatherFax()
                                case .meshtastic: session.stopMeshtasticMonitor()
                                case .channel(let owner): session.stopChannel(owner: owner)
                                case nil: session.restoreAfterExternalReceiver()
                                default: preconditionFailure("Unexpected reception mode")
                                }
                            }
                            let first = reverseStart ? modes[b] : modes[a]
                            let second = reverseStart ? modes[a] : modes[b]
                            let firstDevice = reverseStart ? rtl : rsp
                            let secondDevice = reverseStart ? rsp : rtl
                            let context = "\(String(describing: first.band)) on \(firstDevice.name), \(String(describing: second.band)) on \(secondDevice.name), desk \(deskReceiver.name)"
                            let startedFirst = await start(first, id: firstDevice.id)
                            precondition(startedFirst, "First reception failed: \(context). \(session.receiverRequestError ?? "")")
                            precondition(available(second, id: firstDevice.id) == nil, "A second mode claimed an occupied radio")
                            precondition(available(second, id: nil) == secondDevice, "Auto did not find the free radio")
                            let startedSecond = await start(second, id: nil)
                            precondition(startedSecond, "Second reception failed: \(context)")
                            for _ in 0..<100 where (modes[a].band != nil && !(deskReceiver == rsp ? desk : spare).running) ||
                                (modes[b].band != nil && !(deskReceiver == rtl ? desk : spare).running) {
                                try? await Task.sleep(for: .milliseconds(10))
                            }
                            precondition(assigned(modes[a]) == rsp && assigned(modes[b]) == rtl)
                            for (reception, device) in [(modes[a], rsp), (modes[b], rtl)] where reception.band != nil {
                                let radio = device == deskReceiver ? desk : spare
                                precondition(radio.running && radio.frequency == reception.frequency && radio.mode == reception.mode)
                            }
                            precondition(available(first, id: nil) == nil && available(second, id: nil) == nil)
                            if modes[a].band == .ftDigital && modes[b].band == .aircraft {
                                let gain = ReceiverGainSettings(rspLNA: 3, rspAutomaticIF: false, rspIFReduction: 46)
                                session.setFTGain(gain, for: rsp)
                                let digital = deskReceiver == rsp ? desk : spare
                                let aircraft = deskReceiver == rtl ? desk : spare
                                precondition(digital.serviceGain == gain && aircraft.running && aircraft.mode == .adsb &&
                                             aircraft.frequency == AircraftSignalDecoder.frequency && aircraft.serviceGain == ReceiverGainSettings())
                            }
                            let aircraftDevice = session.assignedReceiver(for: .aircraft)
                            if let aircraftDevice {
                                let aircraft = aircraftDevice == deskReceiver ? desk : spare
                                let peer = aircraftDevice == deskReceiver ? spare : desk
                                let peerGain = peer.serviceGain, peerEpoch = peer.epoch
                                let starts = aircraft.starts, stops = aircraft.stops, epoch = aircraft.epoch
                                precondition(aircraft.serviceGain == ReceiverGainSettings())
                                if aircraftDevice == rtl {
                                    session.setAircraftGain(.init(rtlManualGain: 123), for: rtl)
                                    precondition(aircraft.serviceGain == ReceiverGainSettings(), "Unsupported RTL gain accepted")
                                }
                                let gain = aircraftDevice == rsp
                                    ? ReceiverGainSettings(rspLNA: 2, rspAutomaticIF: false, rspIFReduction: 44)
                                    : ReceiverGainSettings(rtlManualGain: 297)
                                session.setAircraftGain(gain, for: aircraftDevice)
                                precondition(aircraft.serviceGain == gain && session.aircraftGain(for: aircraftDevice) == gain, context)
                                precondition(aircraft.running && aircraft.epoch == epoch && aircraft.starts == starts && aircraft.stops == stops, context)
                                precondition(peer.serviceGain == peerGain && peer.epoch == peerEpoch, context)
                            }
                            let stopFirst = reverseStop ? modes[b] : modes[a]
                            let remaining = reverseStop ? modes[a] : modes[b]
                            stop(stopFirst)
                            for _ in 0..<100 where assigned(stopFirst) != nil { try? await Task.sleep(for: .milliseconds(10)) }
                            precondition(assigned(stopFirst) == nil && assigned(remaining) != nil && session.scanning)
                            if let band = remaining.band { precondition(session.snapshot(for: band).running) }
                            if let aircraftDevice {
                                let aircraft = aircraftDevice == deskReceiver ? desk : spare
                                let expected = remaining.band == .aircraft ? session.aircraftGain(for: aircraftDevice) : nil
                                precondition(aircraft.serviceGain == expected, context)
                            }
                            stop(remaining)
                            for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
                            precondition(!session.scanning && !desk.running && !spare.running)
                            if aircraftDevice != nil { precondition(desk.serviceGain == nil && spare.serviceGain == nil, context) }
                            checked += 1
                        }
                    }
                }
            }
        }
        print("PASS: \(checked) independent receiver combinations, both start/stop orders, both desk assignments, Auto selection, occupied-radio rejection, and live SDRplay and RTL aircraft gain isolation")
    }

    @MainActor private static func checkAircraftCompanionReception() async {
        let rtl = RadioDevice(id: 0, name: "RTL-SDR", family: .rtlSDR)
        let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "RSP2pro", family: .sdrplay)
        let acars = AviationDataMode.acars.name
        for deskReceiver in [rtl, rsp] {
            for useACARS in [false, true] {
                for aircraftFirst in [false, true] {
                    for stopAircraftFirst in [false, true] {
                        let desk = FakeRadio()
                        let spare = FakeRadio()
                        desk.devices = [rtl, rsp]
                        spare.devices = desk.devices
                        desk.running = false
                        spare.running = false
                        let database = URL(fileURLWithPath: ".build/aircraft-companion-\(UUID().uuidString).sqlite")
                        let clips = database.deletingPathExtension().appendingPathExtension("clips")
                        defer {
                            try? FileManager.default.removeItem(at: database)
                            try? FileManager.default.removeItem(at: clips)
                        }
                        let session = RadioSession(radio: desk, preferences: ProfilePreferences(),
                                                   pinDatabaseURL: database, transmissionFolder: clips, backgroundRadio: spare)
                        session.selectReceiver(deskReceiver.id)
                        let aircraftRadio = deskReceiver == rsp ? desk : spare
                        let aprsRadio = deskReceiver == rtl ? desk : spare

                        func startCompanion() async {
                            if useACARS {
                                precondition(session.receiverForExternalReception(acars, requestedID: nil) == rtl)
                                let acquired = await session.releaseForExternalReceiver(acars, receiverID: rtl.id,
                                                                                        frequency: AviationDataMode.acars.frequency)
                                precondition(acquired && session.externalReceiver(for: acars) == rtl)
                            } else {
                                precondition(session.receiverForDigitalReception(.aprs, frequency: APRSDecoder.frequency,
                                                                                 mode: .amateurFM, requestedID: nil) == rtl)
                                precondition(session.startAPRSListening { _, _ in })
                            }
                        }
                        func stopCompanion() {
                            if useACARS { session.restoreAfterExternalReceiver() }
                            else { session.stopAPRSListening() }
                        }

                        if aircraftFirst {
                            session.startAircraftTracking(receiverID: rsp.id, antenna: .b)
                            precondition(session.receiverForDigitalReception(.aprs, frequency: APRSDecoder.frequency,
                                                                             mode: .amateurFM, requestedID: rsp.id) == nil)
                            let busy = await session.releaseForExternalReceiver(acars, receiverID: rsp.id)
                            precondition(!busy && session.externalReceiverName == nil)
                            await startCompanion()
                        } else {
                            // Explicitly choose RTL when no receiver is occupied yet.
                            if useACARS {
                                let acquired = await session.releaseForExternalReceiver(acars, receiverID: rtl.id,
                                                                                        frequency: AviationDataMode.acars.frequency)
                                precondition(acquired)
                            } else {
                                precondition(session.startAPRSListening(receiverID: rtl.id) { _, _ in })
                            }
                            precondition(session.receiverForDigitalReception(.aircraft, frequency: AircraftSignalDecoder.frequency,
                                                                             mode: .adsb, requestedID: rtl.id) == nil)
                            session.startAircraftTracking(antenna: .b)
                        }
                        for _ in 0..<100 where !aircraftRadio.running || (!useACARS && aprsRadio.audioTapForEpochEpoch == nil) {
                            try? await Task.sleep(for: .milliseconds(10))
                        }
                        precondition(session.assignedReceiver(for: .aircraft) == rsp && aircraftRadio.running &&
                                     aircraftRadio.mode == .adsb && aircraftRadio.startedAntenna == .b)
                        precondition(session.receiverForDigitalReception(.aircraft, frequency: AircraftSignalDecoder.frequency,
                                                                         mode: .adsb, requestedID: rtl.id) == nil)
                        precondition(session.receiverForExternalReception(acars, requestedID: rsp.id) == nil)
                        precondition(session.receiverForExternalReception("Another decoder", requestedID: nil) == nil)
                        if !useACARS {
                            precondition(session.assignedReceiver(for: .aprs) == rtl && aprsRadio.mode == .amateurFM &&
                                         aprsRadio.frequency == APRSDecoder.frequency && aprsRadio.audioTapForEpochEpoch != nil)
                        }

                        if stopAircraftFirst {
                            session.stopAircraftTracking()
                            for _ in 0..<100 where session.assignedReceiver(for: .aircraft) != nil {
                                try? await Task.sleep(for: .milliseconds(10))
                            }
                            precondition(!aircraftRadio.running && session.scanning)
                            if useACARS { precondition(session.externalReceiver(for: acars) == rtl) }
                            else { precondition(aprsRadio.running && session.receiverActivities.contains(.aprs)) }
                            stopCompanion()
                        } else {
                            stopCompanion()
                            for _ in 0..<100 where session.assignedReceiver(for: .aprs) != nil {
                                try? await Task.sleep(for: .milliseconds(10))
                            }
                            precondition(aircraftRadio.running && session.assignedReceiver(for: .aircraft) == rsp)
                            if !useACARS { precondition(!aprsRadio.running && aprsRadio.audioTapForEpochEpoch == nil) }
                            session.stopAircraftTracking()
                        }
                        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
                        precondition(!session.scanning && !desk.running && !spare.running)
                    }
                }
            }
        }
        print("PASS: SDRplay aircraft with RTL-SDR APRS/ACARS, either desk assignment, both start/stop orders, and occupied receiver rejection")
    }

    @MainActor private static func checkACARSActivity() async throws {
        let rtl = RadioDevice(id: 0, name: "RTL-SDR", family: .rtlSDR)
        let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay", family: .sdrplay)
        let folder = URL(fileURLWithPath: ".build/acars-banner-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let helper = folder.appendingPathComponent("acarsdec")
        // Consume synthetic IQ silently: no decoded output is needed to prove reception.
        try "#!/usr/bin/env python3\nimport sys\nwhile sys.stdin.buffer.read(4096): pass\n".write(to: helper, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        for target in [rtl, rsp] {
            for desk in [rtl, rsp] {
                for channel in [nil, 131_550_000] as [UInt32?] {
                    let connection = QuietACARSConnection()
                    let radio = ReceiverRadio(backend: QuietACARSBackend(devices: [rtl, rsp], receiverID: target.id, connection: connection), monitorAudio: false)
                    radio.discover()
                    for _ in 0..<200 where radio.snapshot().devices.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
                    let path = folder.appendingPathComponent(UUID().uuidString)
                    let session = RadioSession(radio: radio, preferences: ProfilePreferences(), pinDatabaseURL: path.appendingPathExtension("sqlite"), transmissionFolder: path.appendingPathExtension("clips"))
                    session.selectReceiver(desk.id)
                    let receiver = AviationDataReceiver()
                    var receivingUpdates = 0, messages = 0
                    var lastState: ExternalReceiverActivity.State?
                    let observation = session.externalReceiverTelemetry.$activities.sink { activities in
                        let state = activities[AviationDataMode.acars.name]?.state
                        if state == .receiving && lastState != .receiving { receivingUpdates += 1 }
                        lastState = state
                    }
                    receiver.start(.acars, folder: folder.path, session: session, receiverID: target.id, acarsChannel: channel) { messages += $0.count }
                    for _ in 0..<200 where session.externalReceiverActivity == nil { try await Task.sleep(for: .milliseconds(10)) }
                    precondition(session.externalReceiver(for: AviationDataMode.acars.name) == target)
                    precondition(session.externalReceiverActivity?.state == .starting && receivingUpdates == 0)
                    precondition(session.externalReceiverActivity?.frequencies == (channel.map { [$0] } ?? AviationDataMode.acarsChannels))
                    connection.lock.withLock { connection.emitSamples = true }
                    for _ in 0..<200 where receivingUpdates == 0 { try await Task.sleep(for: .milliseconds(10)) }
                    try await Task.sleep(for: .milliseconds(60))
                    for _ in 0..<200 where session.externalReceiverActivity?.signal == nil { try await Task.sleep(for: .milliseconds(10)) }
                    precondition(session.externalReceiverActivity?.signal?.bins.count == 512 && session.externalReceiverActivity?.signal?.sampleRate == AviationDataMode.acars.sampleRate)
                    if target == rtl { precondition(session.externalReceiverActivity?.gain?.rtlManualGain == 395) }
                    precondition(receivingUpdates == 1 && messages == 0, "Receiving depended on decoded output or was announced repeatedly")
                    precondition(connection.lock.withLock { connection.configuredFrequency } == (channel.map { $0 + 100_000 } ?? AviationDataMode.acars.frequency))
                    session.updateExternalReceiverActivity(.init(state: .failed, frequencies: [], detail: "Wrong owner"), for: "Another decoder")
                    precondition(session.externalReceiverActivity?.state == .receiving)
                    receiver.stop()
                    for _ in 0..<500 where receiver.active { try await Task.sleep(for: .milliseconds(10)) }
                    precondition(!receiver.active && session.externalReceiverActivity == nil && session.externalReceiverFrequency == nil)
                    precondition(connection.lock.withLock { connection.closed })
                    observation.cancel()
                }
            }
        }
        let failedConnection = QuietACARSConnection()
        failedConnection.failConfiguration = true
        let failedRadio = ReceiverRadio(backend: QuietACARSBackend(devices: [rtl], receiverID: rtl.id, connection: failedConnection), monitorAudio: false)
        failedRadio.discover()
        for _ in 0..<200 where failedRadio.snapshot().devices.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let failedSession = RadioSession(radio: failedRadio, preferences: ProfilePreferences(), pinDatabaseURL: folder.appendingPathComponent("failed.sqlite"), transmissionFolder: folder.appendingPathComponent("failed-clips"))
        let failedReceiver = AviationDataReceiver()
        var announcedFailureAsReceiving = false
        let failureObservation = failedSession.externalReceiverTelemetry.$activities.sink { activities in
            if activities[AviationDataMode.acars.name]?.state == .receiving { announcedFailureAsReceiving = true }
        }
        failedReceiver.start(.acars, folder: folder.path, session: failedSession, receiverID: rtl.id) { _ in }
        for _ in 0..<500 where failedReceiver.active { try await Task.sleep(for: .milliseconds(10)) }
        precondition(!failedReceiver.active && !announcedFailureAsReceiving && failedSession.externalReceiverActivity == nil)
        precondition(failedReceiver.status.contains("Simulated ACARS configuration failure"))
        failureObservation.cancel()
        print("PASS: ACARS Receiving from first synthetic IQ samples with zero messages, both SDR families/desk roles, single/main channel readouts, offset-center separation, owner isolation and stop cleanup")
    }

    private static func checkWeatherSensorReceptionStatus() {
        let heardAt = Date(timeIntervalSince1970: 1_700_000_000)
        let band = WeatherSensorBand.uhf433
        let expiration = heardAt.addingTimeInterval(600)
        func reading(source: WeatherSensorSource, at time: Date) -> WeatherSensorReading {
            let key = WeatherSensorReading.Key(band: band, source: source, model: "Test sensor", sensorID: "1", channel: nil)
            return WeatherSensorReading(key: key, time: time, values: [.temperature: 20], battery: nil)
        }
        var live = WeatherSensorSeries(reading(source: .live, at: heardAt))
        precondition(live.receptionStatus(listeningOn: band, at: expiration.addingTimeInterval(-1)) == .live)
        precondition(live.receptionStatus(listeningOn: band, at: expiration) == .stale)
        precondition(live.receptionStatus(listeningOn: nil, at: heardAt) == .stopped)
        precondition(live.receptionStatus(listeningOn: .uhf915, at: heardAt) == .stopped)
        live.add(reading(source: .live, at: expiration))
        precondition(live.receptionStatus(listeningOn: band, at: expiration) == .live)
        let imported = WeatherSensorSeries(reading(source: .imported, at: heardAt))
        let sample = WeatherSensorSeries(reading(source: .demo, at: heardAt))
        precondition(imported.receptionStatus(listeningOn: band, at: expiration) == .imported)
        precondition(sample.receptionStatus(listeningOn: nil, at: expiration) == .sample)
        print("PASS: Backyard Sensors statuses reflect listening, 10-minute expiry, and new packets")
    }

    @MainActor private static func checkGMRSAntennaSelection() async {
        let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "RSP2pro", family: .sdrplay)
        for usesSpare in [false, true] {
            let name = "gmrs-antenna-\(UUID())"
            let preferences = UserDefaults(suiteName: name)!
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(name).sqlite")
            defer {
                preferences.removePersistentDomain(forName: name)
                try? FileManager.default.removeItem(at: url)
            }
            let desk = FakeRadio()
            let spare = FakeRadio()
            let gmrsRadio = usesSpare ? spare : desk
            desk.devices = usesSpare ? [RadioDevice(id: 0, name: "RTL-SDR"), rsp] : [rsp]
            desk.running = false
            spare.running = false
            let session = RadioSession(radio: desk, preferences: preferences, pinDatabaseURL: url, backgroundRadio: spare)
            session.updateReceiverSelection(desk.devices)
            session.selectAntenna(.highZ)
            session.listen(1_000_000, mode: .broadcastAM)

            session.monitorActivity(.gmrs, antenna: .a)
            for _ in 0..<100 where session.activityWaterfalls.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
            precondition(session.assignedReceiver(for: .activity(.gmrs)) == rsp && gmrsRadio.startedAntenna == .a)
            await session.changePersonalRadioAntenna(.b, service: .gmrs, frequency: 462_562_500, receiver: rsp)
            for _ in 0..<100 where session.activityWaterfalls.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
            precondition(session.assignedReceiver == rsp && gmrsRadio.startedAntenna == .b)
            precondition(usesSpare ? desk.frequency == 1_000_000 : desk.mode == .gmrsFM)

            session.listenFromActivity(462_562_500, service: .gmrs)
            for _ in 0..<100 where gmrsRadio.frequency != 462_562_500 || !gmrsRadio.running {
                try? await Task.sleep(for: .milliseconds(10))
            }
            precondition(session.assignedReceiver(for: .channel("GMRS")) == rsp && gmrsRadio.startedAntenna == .b)
            await session.changePersonalRadioAntenna(.a, service: .gmrs, frequency: 462_562_500, receiver: rsp)
            for _ in 0..<100 where gmrsRadio.startedAntenna != .a { try? await Task.sleep(for: .milliseconds(10)) }
            precondition(gmrsRadio.frequency == 462_562_500 && gmrsRadio.startedAntenna == .a)
            session.listenOnChannel(462_587_500, mode: .gmrsFM, owner: "GMRS", antenna: .a)
            precondition(gmrsRadio.frequency == 462_587_500 && gmrsRadio.startedAntenna == .a)
            session.stopChannel(owner: "GMRS")
            for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
            precondition(!session.scanning && desk.running && desk.frequency == 1_000_000 && desk.startedAntenna == .highZ)

            if !usesSpare {
                desk.stop()
                session.selectAntenna(.a)
                session.monitorActivity(.gmrs, antenna: .a)
                for _ in 0..<100 where session.activityWaterfalls.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
                session.listenFromActivity(462_562_500, service: .gmrs)
                for _ in 0..<100 where desk.frequency != 462_562_500 || !desk.running {
                    try? await Task.sleep(for: .milliseconds(10))
                }
                await session.changePersonalRadioAntenna(.b, service: .gmrs, frequency: 462_562_500, receiver: rsp)
                for _ in 0..<100 where desk.startedAntenna != .b { try? await Task.sleep(for: .milliseconds(10)) }
                precondition(desk.running && desk.frequency == 462_562_500 && desk.startedAntenna == .b)
                session.stopChannel(owner: "GMRS")
                for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
                precondition(!desk.running)
            }

            let rtl = RadioDevice(id: 0, name: "RTL-SDR")
            desk.devices = [rtl, rsp]
            session.updateReceiverSelection(desk.devices)
            let leased = await session.releaseForExternalReceiver("Test decoder", receiverID: rtl.id)
            precondition(leased)
            precondition(session.receiverForChannel(462_562_500, mode: .gmrsFM, owner: "GMRS",
                                                   requestedID: rtl.id, antenna: .b) == nil)
            precondition(session.receiverForChannel(462_562_500, mode: .gmrsFM, owner: "GMRS",
                                                   requestedID: nil, antenna: .b) == rsp)
            session.listenOnChannel(462_562_500, mode: .gmrsFM, owner: "GMRS", antenna: .b)
            for _ in 0..<100 where gmrsRadio.frequency != 462_562_500 || !gmrsRadio.running {
                try? await Task.sleep(for: .milliseconds(10))
            }
            precondition(session.channelSnapshot(owner: "GMRS").tunedFrequency == 462_562_500)
            precondition(gmrsRadio.startedAntenna == .b && session.externalReceiverDevice == rtl)
            await session.changePersonalRadioAntenna(.a, service: .gmrs, frequency: 462_562_500, receiver: rsp)
            for _ in 0..<100 where gmrsRadio.startedAntenna != .a { try? await Task.sleep(for: .milliseconds(10)) }
            precondition(gmrsRadio.startedAntenna == .a && session.externalReceiverDevice == rtl)
            session.stopChannel(owner: "GMRS")
            for _ in 0..<100 where session.assignedReceiver(for: .channel("GMRS")) != nil {
                try? await Task.sleep(for: .milliseconds(10))
            }
            precondition(session.assignedReceiver(for: .channel("GMRS")) == nil && session.externalReceiverDevice == rtl)
            session.restoreAfterExternalReceiver()
        }
        print("PASS: GMRS switches SDRplay ports and can listen alongside another receiver activity")
    }

    @MainActor private static func checkBackgroundPinScan() async {
        let url = URL(fileURLWithPath: ".build/background-pins-\(UUID().uuidString).sqlite")
        let inbox = url.deletingPathExtension().appendingPathExtension("clips")
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: inbox)
        }
        let rtl = RadioDevice(id: 0, name: "RTL-SDR V4")
        let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "RSP2pro", family: .sdrplay)
        let listening = FakeRadio()
        listening.devices = [rtl, rsp]
        listening.running = false
        let scanner = FakeRadio()
        scanner.running = false
        scanner.fmStereoLocked = true
        let session = RadioSession(radio: listening, preferences: ProfilePreferences(), pinDatabaseURL: url,
                                   transmissionFolder: inbox, backgroundRadio: scanner)
        session.updateReceiverSelection(listening.devices)
        session.selectReceiver(rsp.id)
        precondition(session.receptionIssue(94_900_000, mode: .hdRadio) == nil)
        precondition(session.receptionIssue(162_000_000, mode: .ais) == nil)
        session.listen(94_900_000)
        let pin = PinnedStation(frequency: 99_100_000, mode: .broadcastFM, name: "Background FM")
        session.scanPins([pin], priority: [], threshold: 12, recordActivity: true)
        for _ in 0..<100 where session.pinScanHit == nil { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.backgroundScanReceiver == rtl && session.pinScanHit == pin.id && scanner.recordingEnabled)
        precondition(scanner.startedDevice == rtl.id && scanner.frequency == pin.frequency && scanner.muted)
        precondition(!session.listeningBusy && listening.startedDevice == rsp.id && listening.frequency == 94_900_000 && !listening.muted)
        session.listen(101_100_000)
        session.cancelScan()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(listening.running && listening.frequency == 101_100_000 && !scanner.running && !session.scanning)
        print("PASS: independent listening and recording scan receivers, retune and cancellation")

        session.startScan(threshold: 12, rdsSeconds: 0)
        for _ in 0..<100 where session.results.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.backgroundScanReceiver == rtl && session.results.first?.id == 88_100_000)
        precondition(listening.frequency == 101_100_000 && !listening.muted)
        session.cancelScan()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        session.startAMScan(threshold: 12, receiverID: rtl.id)
        for _ in 0..<100 where scanner.mode != .broadcastAM { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.backgroundScanReceiver == rtl && scanner.frequency == 540_000 && listening.frequency == 101_100_000)
        session.cancelScan()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }

        session.monitorActivity(.gmrs)
        for _ in 0..<100 where session.activityWaterfalls.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.backgroundScanReceiver == rtl && !session.activityWaterfalls.isEmpty)
        session.listenFromActivity(462_562_500, service: .gmrs)
        for _ in 0..<100 where session.channelReceiver(owner: "GMRS") == nil || !scanner.running {
            try? await Task.sleep(for: .milliseconds(10))
        }
        precondition(session.channelReceiver(owner: "GMRS") == rtl && scanner.frequency == 462_562_500 && !scanner.muted)
        session.listenOnChannel(462_587_500, mode: .gmrsFM, owner: "GMRS")
        precondition(scanner.frequency == 462_587_500 && listening.frequency == 101_100_000 && !listening.muted)
        session.stopChannel(owner: "GMRS")
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(!scanner.running && listening.running)

        session.startAISTracking()
        for _ in 0..<100 where !scanner.running { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(session.backgroundScanReceiver == rtl && scanner.mode == .ais && listening.mode == .broadcastFM)
        session.stopAISTracking()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        let helperStarted = await session.releaseForExternalReceiver("GOES Satellite Weather", frequency: 1_694_100_000)
        precondition(helperStarted && session.externalReceiverDevice == rtl && !session.listeningBusy && listening.running &&
                     session.externalReceiverFrequency == 1_694_100_000 && listening.frequency == 101_100_000)
        session.restoreAfterExternalReceiver()
        precondition(!session.scanning && session.externalReceiverFrequency == nil && listening.frequency == 101_100_000)

        let startedOnSpare = session.startFTListening(frequency: 14_074_000, receiverID: rtl.id, antenna: nil) { _, _ in }
        precondition(startedOnSpare)
        for _ in 0..<100 where !scanner.running { try? await Task.sleep(for: .milliseconds(10)) }
        session.receiverDeskClosed()
        precondition(!listening.running && scanner.running && session.activeBand == .ftDigital,
                     "Closing Receiver Desk must leave the spare service running")
        session.stopFTListening()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(!scanner.running && !listening.running)

        session.receiverDeskOpened()
        session.listen(101_100_000)
        let startedOnMain = session.startFTListening(frequency: 14_074_000, receiverID: rsp.id, antenna: nil) { _, _ in }
        precondition(startedOnMain && session.listeningBusy)
        for _ in 0..<100 where listening.frequency != 14_074_000 { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(listening.frequency == 14_074_000)
        session.receiverDeskClosed()
        precondition(listening.running && session.activeBand == .ftDigital,
                     "Closing Receiver Desk must leave a foreground service running")
        session.stopFTListening()
        for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
        precondition(!listening.running, "A finished service must not restart closed Receiver Desk playback")

        let wx1 = WeatherChannel.all[0]
        let weatherBand = ScanBand.noaaWeather(wx1.id)
        let sensors = WeatherSensorReceiver.receiverOwner
        for deskReceiver in [rtl, rsp] {
            session.selectReceiver(deskReceiver.id)
            let digital = deskReceiver == rtl ? listening : scanner
            let weather = deskReceiver == rsp ? listening : scanner
            precondition(session.startFTListening(frequency: 14_074_000, receiverID: rtl.id, antenna: nil) { _, _ in })
            precondition(session.receiverForDigitalReception(weatherBand, frequency: wx1.frequency, mode: .weather,
                                                             requestedID: nil, antenna: .b) == rsp)
            precondition(session.receiverForDigitalReception(weatherBand, frequency: wx1.frequency, mode: .weather,
                                                             requestedID: rtl.id, antenna: .b) == nil)
            precondition(session.startNOAAWeather(wx1, receiverID: nil, antenna: .b) { _, _ in })
            for _ in 0..<100 where !digital.running || !weather.running { try? await Task.sleep(for: .milliseconds(10)) }
            precondition(session.assignedReceiver(for: weatherBand) == rsp && weather.mode == .weather && weather.startedAntenna == .b)
            precondition(digital.mode == .amateurUSB && digital.frequency == 14_074_000)
            session.stopNOAAWeather(channelID: wx1.id)
            for _ in 0..<100 where session.noaaWeatherChannelID != nil { try? await Task.sleep(for: .milliseconds(10)) }
            precondition(!weather.running && digital.running && session.assignedReceiver(for: .ftDigital) == rtl)

            precondition(session.receiverForExternalReception(sensors, requestedID: nil) == rsp)
            precondition(session.receiverForExternalReception(sensors, requestedID: rtl.id) == nil)
            precondition(session.receiverForExternalReception("Another decoder", requestedID: rsp.id) == rsp)
            let sensorReception = await session.releaseForExternalReceiver(sensors, frequency: 433_920_000)
            precondition(sensorReception && session.externalReceiver(for: sensors) == rsp && digital.running)
            precondition(session.externalReceiverUsesListeningReceiver == (deskReceiver == rsp))
            session.stopFTListening()
            for _ in 0..<100 where session.assignedReceiver(for: .ftDigital) != nil {
                try? await Task.sleep(for: .milliseconds(10))
            }
            precondition(!digital.running && session.scanning && session.externalReceiver(for: sensors) == rsp)
            precondition(session.startFTListening(frequency: 14_074_000, receiverID: nil, antenna: nil) { _, _ in })
            for _ in 0..<100 where !digital.running { try? await Task.sleep(for: .milliseconds(10)) }
            session.restoreAfterExternalReceiver()
            precondition(digital.running && session.assignedReceiver(for: .ftDigital) == rtl)
            session.stopFTListening()
            for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }

            let aircraft = deskReceiver == rsp ? listening : scanner
            let noaa = deskReceiver == rtl ? listening : scanner
            for aircraftFirst in [true, false] {
                if aircraftFirst {
                    session.startAircraftTracking(receiverID: rsp.id, antenna: .b)
                    precondition(session.receiverForDigitalReception(weatherBand, frequency: wx1.frequency, mode: .weather,
                                                                     requestedID: rsp.id, antenna: .a) == nil)
                    precondition(session.startNOAAWeather(wx1, receiverID: rtl.id, antenna: .a) { _, _ in })
                } else {
                    precondition(session.startNOAAWeather(wx1, receiverID: rtl.id, antenna: .a) { _, _ in })
                    precondition(session.receiverForDigitalReception(.aircraft, frequency: AircraftSignalDecoder.frequency,
                                                                     mode: .adsb, requestedID: rtl.id, antenna: .b) == nil)
                    session.startAircraftTracking(antenna: .b)
                }
                for _ in 0..<100 where !aircraft.running || noaa.audioTapForEpochEpoch == nil {
                    try? await Task.sleep(for: .milliseconds(10))
                }
                precondition(session.assignedReceiver(for: .aircraft) == rsp && aircraft.startedDevice == rsp.id &&
                             aircraft.startedAntenna == .b && aircraft.mode == .adsb && aircraft.muted &&
                             session.snapshot(for: .aircraft).tunedFrequency == AircraftSignalDecoder.frequency)
                precondition(session.assignedReceiver(for: weatherBand) == rtl && noaa.startedDevice == rtl.id &&
                             noaa.mode == .weather && noaa.frequency == wx1.frequency && !noaa.muted &&
                             noaa.audioTapForEpochEpoch != nil)

                if deskReceiver == rtl {
                    session.stopAircraftTracking()
                    for _ in 0..<100 where session.assignedReceiver(for: .aircraft) != nil {
                        try? await Task.sleep(for: .milliseconds(10))
                    }
                    precondition(!aircraft.running && noaa.running && session.noaaWeatherChannelID == wx1.id)
                    session.stopNOAAWeather(channelID: wx1.id)
                } else {
                    session.stopNOAAWeather(channelID: wx1.id)
                    for _ in 0..<100 where session.noaaWeatherChannelID != nil { try? await Task.sleep(for: .milliseconds(10)) }
                    precondition(!noaa.running && aircraft.running && session.assignedReceiver(for: .aircraft) == rsp)
                    session.stopAircraftTracking()
                }
                for _ in 0..<100 where session.scanning { try? await Task.sleep(for: .milliseconds(10)) }
                precondition(!session.scanning && !aircraft.running && !noaa.running)
            }
        }
        print("PASS: Digital Modes on RTL-SDR leaves SDRplay and its antenna input available for NOAA WX1")
        print("PASS: Backyard Sensors and Digital Modes share separate receivers and stop independently")
        print("PASS: SDRplay aircraft tracking and RTL-SDR NOAA WX1 start in either order and stop independently")
        print("PASS: independent FM/AM scans, band monitor handoff, channel audio, native decoding, and helper leases")
    }

    @MainActor private static func checkLocationProfiles() throws {
        let database = URL(fileURLWithPath: ".build/profiles-\(UUID().uuidString).sqlite")
        let inbox = database.deletingPathExtension().appendingPathExtension("clips")
        defer {
            try? FileManager.default.removeItem(at: database)
            try? FileManager.default.removeItem(at: inbox)
        }
        var handle: OpaquePointer?
        precondition(sqlite3_open(database.path, &handle) == SQLITE_OK)
        precondition(sqlite3_exec(handle, """
            CREATE TABLE pinned_stations (position INTEGER PRIMARY KEY, frequency_hz INTEGER NOT NULL,
                mode TEXT NOT NULL, name TEXT NOT NULL, UNIQUE (frequency_hz, mode));
            INSERT INTO pinned_stations VALUES (3, 94900000, '\(ReceiverMode.broadcastFM.rawValue)', 'Home FM');
            INSERT INTO pinned_stations VALUES (7, 810000, '\(ReceiverMode.broadcastAM.rawValue)', 'Home AM');
            PRAGMA user_version = 1;
            """, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(handle)

        let preferences = ProfilePreferences()
        let session = RadioSession(radio: FakeRadio(), preferences: preferences, pinDatabaseURL: database, transmissionFolder: inbox)
        precondition(session.activeProfile?.name == "Default")
        precondition(session.pinnedStations.map(\.name) == ["Home FM", "Home AM"])
        let marietta = session.activeProfileID
        try session.renameProfile(marietta, to: "Marietta")
        try session.createProfile(name: " Baltimore ")
        precondition(session.activeProfile?.name == "Baltimore" && session.pinnedStations.isEmpty)
        let baltimore = session.activeProfileID
        do {
            try session.createProfile(name: "marietta")
            preconditionFailure("A duplicate profile name was accepted")
        } catch {
            precondition(session.activeProfileID == baltimore && session.locationProfiles.count == 2)
        }
        let pin = PinnedStation(frequency: 94_900_000, mode: .broadcastFM, name: "Baltimore FM")
        session.togglePin(pin)
        try session.editPin(pin.id, name: "Trip FM", frequencyMHz: "94.9", mode: .broadcastFM)
        session.selectProfile(marietta)
        precondition(session.pinnedStations.map(\.name) == ["Home FM", "Home AM"])
        session.selectProfile(baltimore)
        let reopened = RadioSession(radio: FakeRadio(), preferences: preferences, pinDatabaseURL: database, transmissionFolder: inbox)
        precondition(reopened.activeProfileID == baltimore && reopened.pinnedStations.map(\.name) == ["Trip FM"])
        try reopened.removePin(pin.id)
        precondition(reopened.pinnedStations.isEmpty)
        reopened.selectProfile(marietta)
        precondition(reopened.activeProfile?.name == "Marietta" && reopened.pinnedStations.map(\.name) == ["Home FM", "Home AM"])
        print("PASS: location profile migration, switching, independent pin edits, and relaunch")
    }

    @MainActor private static func checkRTLReindexAndScanRecovery() async throws {
        let folder = URL(fileURLWithPath: ".build/reindex-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let backend = ReindexingRTLBackend()
        let radio = ReceiverRadio(backend: backend, monitorAudio: false)
        let session = RadioSession(radio: radio, preferences: ProfilePreferences(),
                                   pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"),
                                   transmissionFolder: folder.appendingPathComponent("clips"))
        radio.discover()
        for _ in 0..<100 where radio.snapshot().devices.count != 2 { try await Task.sleep(for: .milliseconds(10)) }
        guard let receiver = radio.snapshot().devices.last, receiver.identity == "rtl:B" else {
            preconditionFailure("Test receiver missing")
        }
        session.updateReceiverSelection(radio.snapshot().devices)
        session.selectReceiver(receiver.id)
        session.listen(94_900_000)
        for _ in 0..<100 where radio.snapshot().spectrum.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        precondition(radio.snapshot().running && radio.snapshot().tunedFrequency == 94_900_000)

        backend.removeFirstDongle()
        radio.discover()
        for _ in 0..<100 where radio.snapshot().devices.count != 1 { try await Task.sleep(for: .milliseconds(10)) }
        let helperIndex = try session.rtlDeviceIndex(for: receiver)
        precondition(radio.snapshot().devices == [receiver] && session.receiverForService(nil) == receiver &&
                     helperIndex == 0, "Live dongle duplicated or opened with an obsolete USB index")

        let original = radio.snapshot()
        session.startCellularSweep(.low600, repeating: false, receiverID: receiver.id, antenna: .a)
        for _ in 0..<100 where session.scanning { try await Task.sleep(for: .milliseconds(10)) }
        precondition(session.cellularStatus == "Simulated transient tuner error")
        for _ in 0..<100 where radio.snapshot().tuneEpoch == original.tuneEpoch || radio.snapshot().spectrum.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        let restored = radio.snapshot()
        precondition(!session.scanning && restored.running && restored.tuneEpoch > original.tuneEpoch &&
                     !restored.spectrum.isEmpty && restored.tunedFrequency == 94_900_000 && restored.mode == .broadcastFM,
                     "Failed scan did not resume the prior station")
        radio.stop()
        await radio.waitUntilStopped()
        print("PASS: RTL USB reindexing, decoder index resolution, and failed-scan playback recovery")
    }

    private static func checkGPSFixLossAndLicenseEdges() {
        var gps = GPSSignalData()
        let start = Date()
        func sentence(_ body: String) -> String {
            "$" + body + String(format: "*%02X", body.utf8.reduce(UInt8(0), ^))
        }
        gps.ingestNMEA(sentence("GPGGA,123519,3748.246,N,12224.738,W,1,06,0.9,25.2,M,-30.2,M,,"), now: start)
        gps.ingestNMEA(sentence("GPGSA,A,3,03,06,10,14,22,29,,,,,,,1.4,0.9,1.1,1"), now: start)
        let sky = sentence("GPGSV,1,1,01,03,19,178,32")
        gps.ingestNMEA(sky, now: start)
        precondition(gps.satellites(now: start, live: true).first?.used == true)
        let expired = start.addingTimeInterval(20)
        gps.ingestNMEA(sky, now: expired)
        precondition(gps.currentFix(now: expired, live: true) == nil &&
                     gps.satellites(now: expired, live: true).first?.used == false)
        gps.ingestNMEA(sentence("GPGGA,123539,,,,,0,00,99.9,,,,,,"), now: expired)
        precondition(gps.satellites(now: expired, live: false).first?.used == false)

        let band = CellularBand.low850
        var bins = [Float](repeating: -95, count: Int(band.width / FullFMSpectrum.binWidth))
        bins[1_562] = -30 // 881.496 MHz, 4 kHz below the block
        bins[1_687] = -60 // 882.496 MHz, 4 kHz inside the upper edge
        let sweep = CellularSpectrum(band: band, bins: bins, duration: 1)
        precondition(sweep.peak(in: 881_500_000..<882_500_000) == -60,
                     "Cellular peak included the adjacent bin or skipped the last in-range bin")
        precondition(sweep.peak(in: 881_496_000..<881_504_000) == -30)
        precondition(sweep.peak(in: 894_000_000..<894_008_000) == nil)
        print("PASS: GPS used-satellite expiry and cellular license block boundaries")
    }

    @MainActor private static func activityFleet(in folder: URL, preferences: ProfilePreferences) -> DiscoveryFleet {
        DiscoveryFleet(root: folder, preferences: preferences,
                       journal: SignalJournalStore(folder: folder.appendingPathComponent("journal")))
    }

    private static func deskChannel(_ device: RadioDevice, _ frequency: UInt32, _ mode: ReceiverMode,
                                    setup: DiscoverySetup = DiscoverySetup()) -> ActivityHistoryChannel {
        ActivityHistoryChannel(frequency: frequency, mode: mode, source: .desk,
            receiverID: ActivityHistoryChannel.profiledReceiverID(device.discoveryKey, setup: setup),
            receiverName: device.discoveryLabel + " · " + setup.label)
    }

    @MainActor private static func checkActivityHistory() async throws {
        let primary = RadioDevice(id: 0, name: "Desk QA")
        let secondary = RadioDevice(id: 1, name: "Spare QA")
        let desk = FakeRadio(), spare = FakeRadio(), retained = FakeRadio()
        for engine in [desk, spare, retained] { engine.devices = [primary, secondary]; engine.running = false }
        let prefs = ProfilePreferences()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("activity-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let fleet = activityFleet(in: folder.appendingPathComponent("discovery"), preferences: prefs)
        let session = RadioSession(radio: desk, preferences: prefs, pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"),
            transmissionFolder: folder.appendingPathComponent("clips"), backgroundRadio: spare,
            independentRadioFactory: { _ in retained }, discoveryFleet: fleet)
        session.updateReceiverSelection(desk.devices)
        let log = session.channelActivity
        let now = Date.now.addingTimeInterval(-60), clock = ContinuousClock.now
        func sample(_ tick: Int) {
            session.sampleDeskActivity(at: now.addingTimeInterval(Double(tick) / 10),
                                       instant: clock.advanced(by: .milliseconds(100 * tick)))
        }
        func totals(_ device: RadioDevice, _ hz: UInt32, _ mode: ReceiverMode,
                    _ source: ActivityHistorySource) async throws -> ChannelActivityTotals {
            let channel = source == .desk ? deskChannel(device, hz, mode) :
                ActivityHistoryChannel(frequency: hz, mode: mode, source: source,
                receiverID: device.discoveryKey, receiverName: device.discoveryLabel)
            let period = DateInterval(start: now.addingTimeInterval(-7200), end: now.addingTimeInterval(3600))
            return try await log.read(channel, during: period).reduce(into: ChannelActivityTotals()) { $0.add($1.totals) }
        }
        func waitForStop() async throws {
            for _ in 0..<200 where session.scanning { try await Task.sleep(for: .milliseconds(10)) }
            precondition(!session.scanning)
            await log.drain()
        }
        let tone: UInt32 = 146_520_000
        session.listen(tone, mode: .amateurFM)
        let phone = UUID()
        _ = try session.acquirePhoneReceiver(primary, owner: phone)
        // One elevated FFT bin among 25 gives 13.2 then 14.2 dB over the noise floor.
        desk.signals = [tone]
        desk.signalLevel = -58
        sample(0)
        desk.signalLevel = -57
        sample(1)
        sample(2)
        desk.freezeFrame = true
        for _ in 0..<100 { sample(3) }
        desk.freezeFrame = false
        sample(8) // Do not credit the stale gap.
        desk.replaying = true
        sample(9)
        desk.replaying = false
        sample(10)
        prefs.set(ActivityHistoryPolicy.monitoringOnly.rawValue, forKey: ActivityHistoryPolicy.preferenceKey)
        sample(11)
        prefs.set(ActivityHistoryPolicy.automatic.rawValue, forKey: ActivityHistoryPolicy.preferenceKey)
        sample(12)
        session.listen(7_275_000, mode: .amateurLSB) // Regular tune does not change the epoch.
        desk.signalLevel = -40
        desk.signals = [7_274_000]
        sample(13)
        sample(14)
        await log.drain()
        let fm = try await totals(primary, tone, .amateurFM, .desk)
        let hf = try await totals(primary, 7_275_000, .amateurLSB, .desk)
        precondition(abs(fm.monitored - 0.2) < 0.001 && abs(fm.active - 0.1) < 0.001 &&
                     abs(hf.monitored - 0.1) < 0.001 && abs(hf.active - 0.1) < 0.001,
                     "Threshold, retune, stale frame, replay or shared-phone accounting changed")
        precondition(!desk.measuring && !desk.muted && !desk.recordingEnabled && desk.starts == 1 && desk.stops == 0)
        session.releasePhoneReceiver(owner: phone)
        session.listenOnChannel(462_562_500, mode: .gmrsFM, owner: "GMRS", receiverID: secondary.id)
        for _ in 0..<100 where !spare.running { try await Task.sleep(for: .milliseconds(10)) }
        sample(15)
        sample(16)
        session.stopChannel(owner: "GMRS")
        try await waitForStop()
        let gmrs = try await totals(secondary, 462_562_500, .gmrsFM, .desk)
        precondition(abs(gmrs.monitored - 0.1) < 0.001 && gmrs.active == 0)

        prefs.set(ActivityHistoryPolicy.monitoringOnly.rawValue, forKey: ActivityHistoryPolicy.preferenceKey)
        spare.signals = [27_185_000]
        session.monitorActivity(.cb, receiverID: secondary.id)
        for _ in 0..<100 where session.activityLevels.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        spare.signals = []
        for _ in 0..<100 where (session.activityWaterfalls.values.first?.count ?? 0) < 4 {
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition((session.activityLevels[27_185_000] ?? 0) >= ActivityBand.activeThreshold)
        session.stopActivity(.cb)
        try await waitForStop()
        let cb = try await totals(secondary, 27_185_000, .cbAM, .band)
        let entries = try await log.entries()
        precondition(cb.active > 0 && cb.monitored > cb.active && entries.filter { $0.channel.source == .band }.count == 40,
                     "Expected all unpinned CB channels and raw activity without the display hold")
        let pin = PinnedStation(frequency: tone, mode: .amateurFM, name: "Simulated")
        spare.signals = [tone]
        session.scanPins([pin], priority: [], threshold: 14, receiverID: secondary.id)
        for _ in 0..<100 where session.pinScanHit == nil { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(220))
        session.cancelScan()
        try await waitForStop()
        let scanned = try await totals(secondary, tone, .amateurFM, .pins)
        precondition(scanned.active > 0 && scanned.monitored == scanned.active)
        prefs.set(ActivityHistoryPolicy.off.rawValue, forKey: ActivityHistoryPolicy.preferenceKey)
        session.monitorActivity(.murs, receiverID: secondary.id)
        try await Task.sleep(for: .milliseconds(280))
        session.stopActivity(.murs)
        try await waitForStop()
        session.scanPins([pin], priority: [], threshold: 14, receiverID: secondary.id)
        try await Task.sleep(for: .milliseconds(280))
        session.cancelScan()
        try await waitForStop()
        let after = try await log.entries()
        let unchanged = try await totals(secondary, tone, .amateurFM, .pins)
        precondition(after.count == entries.count + 1 && scanned == unchanged && !spare.recordingEnabled &&
                     session.transmissionInbox.clips.isEmpty)
        prefs.set(ActivityHistoryPolicy.automatic.rawValue, forKey: ActivityHistoryPolicy.preferenceKey)
        precondition(session.selectDeskReceiver(secondary.id))
        session.listen(162_550_000, mode: .weather)
        sample(30)
        sample(31)
        await log.drain()
        let kept = try await totals(primary, 7_275_000, .amateurLSB, .desk)
        let selected = try await totals(secondary, 162_550_000, .weather, .desk)
        precondition(abs(kept.monitored - 0.4) < 0.001 && abs(selected.monitored - 0.1) < 0.001)
        print("PASS: automatic Desk, retained/phone-shared/channel playback, Monitor Band, collection policies and fresh RF intervals")
        try await checkDeskProfileActivity(in: folder)
        try await checkOverloadedFMActivity(in: folder)
    }

    @MainActor private static func checkDeskProfileActivity(in folder: URL) async throws {
        let a = RadioDevice(id: 0, name: "SDR A"), b = RadioDevice(id: 1, name: "SDR B")
        let home = DiscoverySetup(site: "Home", antenna: "Vertical")
        let away = DiscoverySetup(site: "Café | 2", antenna: "Loop")
        let prefs = ProfilePreferences()
        let saved = try JSONEncoder().encode(DiscoveryPreferences(setup: home, saved: [DiscoverySetup(), home, away]))
        for device in [a, b] { prefs.set(saved, forKey: DiscoveryPreferences.storageKey(for: device)) }
        let fleet = activityFleet(in: folder.appendingPathComponent("profiles"), preferences: prefs)
        let first = FakeRadio(), second = FakeRadio()
        let hz: UInt32 = 146_520_000
        for engine in [first, second] {
            engine.devices = [a, b]
            engine.running = false
            engine.signals = [hz]
        }
        let session = RadioSession(radio: first, preferences: prefs,
            pinDatabaseURL: folder.appendingPathComponent("profile-pins.sqlite"),
            transmissionFolder: folder.appendingPathComponent("profile-clips"),
            independentRadioFactory: { _ in second }, discoveryFleet: fleet)
        session.updateReceiverSelection(first.devices)
        session.listen(hz, mode: .amateurFM)
        precondition(session.selectDeskReceiver(b.id))
        session.listen(hz, mode: .amateurFM)
        let log = session.channelActivity
        let hour = Calendar.current.dateInterval(of: .hour, for: Date.now.addingTimeInterval(-7200))!
        let clock = ContinuousClock.now
        func sample(_ tick: Int) {
            session.sampleDeskActivity(at: hour.start.addingTimeInterval(900 + Double(tick) / 10),
                                       instant: clock.advanced(by: .milliseconds(100 * tick)))
        }
        let aHome = deskChannel(a, hz, .amateurFM, setup: home)
        let aAway = deskChannel(a, hz, .amateurFM, setup: away)
        let bHome = deskChannel(b, hz, .amateurFM, setup: home)
        sample(0)
        sample(1)
        precondition(log.liveDeskChannels == [aHome, bHome] && fleet.hunts.isEmpty &&
                     prefs.string(forKey: "DiscoveryOriginalReceiver") == nil,
                     "Reading saved setups must not create a hunt or claim the legacy watchlist")
        let hunt = fleet.hunt(for: a)
        first.freezeFrame = true
        hunt.use(away)
        sample(2)
        precondition(log.liveDeskChannels == [bHome])
        first.freezeFrame = false
        first.signals = []
        sample(3)
        precondition(log.liveDeskChannels == [bHome], "The previous profile’s frozen frame started an interval")
        sample(4)
        precondition(log.liveDeskChannels == [aAway, bHome])
        hunt.use(home)
        first.signals = [hz]
        sample(5)
        precondition(log.liveDeskChannels == [bHome])
        sample(6)
        // A round trip between polls still interrupts the original profile.
        hunt.use(away)
        hunt.use(home)
        sample(7)
        precondition(log.liveDeskChannels == [bHome])
        sample(8)
        precondition(log.liveDeskChannels == [aHome, bHome])
        await log.drain()
        let entries = try await log.entries()
        precondition(Set(entries.map(\.channel)) == [aHome, aAway, bHome] &&
                     entries.first { $0.channel == aAway }?.channel.setup == away && fleet.hunts.count == 1)
        for (channel, monitored, active) in [(aHome, 0.3, 0.3), (aAway, 0.1, 0.0), (bHome, 0.8, 0.8)] {
            let buckets = try await log.read(channel, during: hour)
            precondition(buckets.count == 1 && abs(buckets[0].totals.monitored - monitored) < 0.001 &&
                         abs(buckets[0].totals.active - active) < 0.001,
                         "A profile change bridged or misattributed activity on \(channel.receiverName)")
        }
        precondition(first.starts == 1 && second.starts == 1 && first.stops == 0 && second.stops == 0)
        print("PASS: saved Desk profiles, mid-hour changes, frozen frames and uninterrupted second SDR")
    }

    @MainActor private static func checkOverloadedFMActivity(in folder: URL) async throws {
        let device = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay QA", family: .sdrplay, identity: "rsp:mock")
        let channel = deskChannel(device, 94_900_000, .broadcastFM)
        func makeDesk(_ name: String) -> (FakeRadio, RadioSession) {
            let radio = FakeRadio()
            radio.devices = [device]
            radio.running = false
            radio.fmOverload = true
            let prefs = ProfilePreferences()
            let fleet = activityFleet(in: folder.appendingPathComponent(name), preferences: prefs)
            let session = RadioSession(radio: radio, preferences: prefs,
                pinDatabaseURL: folder.appendingPathComponent("\(name)-pins.sqlite"),
                transmissionFolder: folder.appendingPathComponent("\(name)-clips"),
                channelActivityURL: folder.appendingPathComponent("\(name)-history.sqlite"), discoveryFleet: fleet)
            session.updateReceiverSelection(radio.devices)
            session.listen(channel.frequency, mode: channel.mode)
            return (radio, session)
        }
        let (radio, session) = makeDesk("fm-frames")
        let start = Date.now.addingTimeInterval(-60), clock = ContinuousClock.now
        let period = DateInterval(start: start.addingTimeInterval(-7200), end: start.addingTimeInterval(3600))
        func sample(_ tick: Int) {
            session.sampleDeskActivity(at: start.addingTimeInterval(Double(tick) / 10),
                                       instant: clock.advanced(by: .milliseconds(100 * tick)))
        }
        func expect(_ seconds: Double, _ description: String) async throws {
            await session.channelActivity.drain()
            let totals = try await session.channelActivity.read(channel, during: period)
                .reduce(into: ChannelActivityTotals()) { $0.add($1.totals) }
            precondition(abs(totals.monitored - seconds) < 0.001 && abs(totals.active - seconds) < 0.001, description)
        }
        sample(0)
        sample(1)
        try await expect(0, "Overloaded RF power and a cached PI cannot establish coverage")
        radio.fmStereoLocked = true
        sample(2)
        sample(3)
        try await expect(0.1, "Stereo lock alone should establish activity during overload")
        precondition(session.channelActivity.liveDeskChannels == [channel])
        radio.fmStereoLocked = false
        sample(4)
        sample(5)
        radio.fmRDSReceiving = true
        radio.fmPI = nil
        sample(6)
        sample(7)
        try await expect(0.1, "Lost lock and RDS without a PI must break coverage")
        precondition(session.channelActivity.liveDeskChannels.isEmpty)
        radio.fmPI = 0x1234
        sample(8)
        sample(9)
        try await expect(0.2, "Current RDS with a PI should establish activity without stereo")
        radio.replaying = true
        sample(10)
        sample(11)
        radio.replaying = false
        sample(12)
        try await expect(0.2, "Replay must neither count nor bridge live intervals")
        precondition(session.channelActivity.liveDeskChannels.isEmpty)

        // Exercise real polling and the first automatic write without manually flushing it.
        let (live, automatic) = makeDesk("fm-poll")
        live.fmStereoLocked = true
        live.fmRDSReceiving = true
        automatic.startDeskActivityLogging()
        let log = automatic.channelActivity
        for _ in 0..<80 where log.revision == 0 { try await Task.sleep(for: .milliseconds(100)) }
        let entries = try await log.entries()
        precondition(log.revision > 0 && entries.count == 1 && entries.first?.channel == channel &&
                     entries.first?.lastActive != nil && !live.measuring && !live.recordingEnabled,
                     "Automatic Desk logging failed to publish live SDRplay 94.9 MHz activity")
        live.running = false
        await log.drain()
        print("PASS: overloaded SDRplay 94.9 MHz, stereo and current RDS lock, signal gaps, replay and automatic write")
    }

    @MainActor private static func checkChannelActivityStorage() async {
        let url = URL(fileURLWithPath: ".build/channel-activity-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let boundary = calendar.dateInterval(of: .hour, for: Date.now.addingTimeInterval(-86_400))!.start
        let period = DateInterval(start: boundary.addingTimeInterval(-3_600), duration: 7_200)
        let pin = PinnedStation.ID(frequency: 146_520_000, mode: .amateurFM)
        let otherMode = PinnedStation.ID(frequency: pin.frequency, mode: .broadcastFM)
        let log = ChannelActivityLog(url: url, preferences: ProfilePreferences())
        log.note(pin, period: DateInterval(start: boundary.addingTimeInterval(-0.2), duration: 0.4),
                 active: true, calendar: calendar)
        log.note(pin, period: DateInterval(start: boundary.addingTimeInterval(4), duration: 0.3),
                 active: false, calendar: calendar)
        log.note(otherMode, period: DateInterval(start: boundary, duration: 0.3),
                 active: true, calendar: calendar)
        await log.flush()
        let reopened = ChannelActivityLog(url: url, preferences: ProfilePreferences())
        let buckets = try! await reopened.read(pin, during: period)
        precondition(buckets.count == 2 && buckets[1].start == boundary,
                     "Stored activity did not split at the local hour boundary")
        precondition(abs(buckets[0].totals.active - 0.2) < 0.001)
        precondition(abs(buckets[1].totals.active - 0.2) < 0.001 &&
                     abs(buckets[1].totals.monitored - 0.5) < 0.001,
                     "Persisted coverage included a gap or another mode")

        var observation = ChannelActivityObservation()
        let instant = ContinuousClock.now
        precondition(observation.measure(frame: 1, active: true, time: boundary, instant: instant) == nil)
        precondition(observation.measure(frame: 1, active: true, time: boundary.addingTimeInterval(0.1),
                                         instant: instant.advanced(by: .milliseconds(100))) == nil)
        let valid = observation.measure(frame: 2, active: false, time: boundary.addingTimeInterval(0.2),
                                        instant: instant.advanced(by: .milliseconds(200)))
        precondition(valid?.1 == true && abs((valid?.0.duration ?? 0) - 0.2) < 0.001)
        precondition(observation.measure(frame: 3, active: true, time: boundary.addingTimeInterval(1),
                                         instant: instant.advanced(by: .seconds(1))) == nil,
                     "A receiver gap was counted as monitored time")
        print("PASS: pin scan activity without recording, durable hourly buckets, quiet coverage, stale-frame gaps")
    }

}
