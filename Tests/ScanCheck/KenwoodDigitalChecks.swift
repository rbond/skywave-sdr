import Foundation
import AVFoundation
import Darwin
import Combine

private final class DigitalSamples: @unchecked Sendable {
    let lock = NSLock()
    var stereo: [Float] = []
    var recordings: [WSPRRecording] = []
    var weatherEvents: [SAMEDecoder.Event] = []
    func append(_ samples: [Float]) { lock.withLock { stereo += samples } }
    func weather(_ events: [SAMEDecoder.Event]) { lock.withLock { weatherEvents += events } }
    func record(_ recording: WSPRRecording) { lock.withLock { recordings.append(recording) } }
}

@MainActor enum KenwoodDigitalChecks {
    static let port = SerialPacketPort(id: "digital-test", name: "TH-D74", path: "/dev/test", isKenwood: true)
    static let device = KenwoodAudioDevice(id: "kenwood-test", name: "ADC stream IN", sampleRate: 48_000)

    static func wait(_ condition: () -> Bool) async throws {
        for _ in 0..<1500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        preconditionFailure("Timed out waiting for digital receiver")
    }

    static func model(_ radio: TestKenwoodTransport, _ audio: FakeDeskAudio) -> KenwoodDeskModel {
        let port = Self.port, device = Self.device
        return KenwoodDeskModel(discover: { [port] }, audioDevices: { [device] }, connect: { _, _ in radio },
                         audioInput: { audio }, permission: { true }, monitorAudio: false)
    }

    static func run() async throws {
        checkAudio()
        try await checkWeatherAudio()
        let folder = URL(fileURLWithPath: ".build/kenwood-digital-check-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let suite = "KenwoodDigitalTests-\(UUID().uuidString)"
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let rtl = RadioDevice(id: 0, name: "RTL-SDR", family: .rtlSDR)
        let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "RSP2pro", family: .sdrplay)
        var checked = 0
        for owner in [KenwoodDigitalOwner.digitalModes, .wspr, .noaaWeather, .aviationWeather, .hfAviation, .ais] {
            for deskDevice in [rtl, rsp] {
                for usbFirst in [false, true] {
                    let desk = FakeRadio(), spare = FakeRadio()
                    desk.devices = [rtl, rsp]; spare.devices = desk.devices
                    desk.running = false; spare.running = false
                    let base = folder.appendingPathComponent(UUID().uuidString)
                    let session = RadioSession(radio: desk, preferences: prefs, pinDatabaseURL: base.appendingPathExtension("sqlite"),
                                               transmissionFolder: base.appendingPathExtension("clips"), backgroundRadio: spare)
                    session.selectReceiver(deskDevice.id)
                    let radio = TestKenwoodTransport(); radio.mode = 2
                    let audio = FakeDeskAudio(), samples = DigitalSamples()
                    let input = KenwoodDigitalInput(model: model(radio, audio))
                    let frequency: UInt32 = owner == .hfAviation ? 8_864_000 : owner == .ais ? 161_975_000 : owner == .aviationWeather ? 128_125_000 : owner == .noaaWeather ? 162_550_000 : owner == .wspr ? 14_095_600 : 14_074_000
                    let mode = owner == .hfAviation ? "Gander Radio 8864 kHz" : owner == .ais ? "AIS A" : owner == .aviationWeather ? "KRYY ATIS" : owner == .noaaWeather ? "WX1" : owner == .wspr ? "WSPR" : "FT8"
                    let modulation: KenwoodReceiveMode = owner == .ais ? .fm : owner == .aviationWeather ? .am : owner == .noaaWeather ? .nfm : .usb
                    func startUSB() {
                        input.start(session: session, owner: owner, mode: mode, frequency: frequency,
                                    portID: port.id, audioID: device.id, receiveMode: modulation, output: owner == .ais ? .detect : .af) { values, _ in samples.append(values) }
                        precondition(session.kenwoodDigitalActivities.first?.phase == "Starting")
                        precondition(session.kenwoodDigitalActivities.first?.frequency == nil)
                    }
                    if usbFirst { startUSB() }
                    let sdrBand: ScanBand = owner == .wspr ? .ftDigital : .wspr
                    if owner == .wspr {
                        precondition(session.startFTListening(frequency: 14_074_000, receiverID: rsp.id, antenna: .b) { _, _ in })
                    } else {
                        precondition(session.startWSPRListening(frequency: 14_095_600, receiverID: rsp.id, antenna: .b) { _, _ in })
                    }
                    session.startAircraftTracking(receiverID: rtl.id, antenna: .a)
                    if !usbFirst { startUSB() }
                    try await wait { input.receiving && desk.running && spare.running }
                    let activity = session.kenwoodDigitalActivities.first!
                    precondition(activity.phase == "Receiving" && activity.frequency == frequency && activity.mode == mode && activity.portID == port.id)
                    precondition(activity.owner.windowID == (owner == .hfAviation ? "hf-aviation" : owner == .ais ? "ais-map" : owner == .aviationWeather ? "aviation-wx" : owner == .noaaWeather ? "noaa-wx" : owner == .wspr ? "wspr" : "ft-activity"))
                    precondition(activity.modulation == modulation && radio.modulations[1] == modulation.rawValue)
                    precondition(activity.output == (owner == .ais ? .detect : .af) && radio.ifOutput == (owner == .ais ? 2 : 0))
                    precondition(KenwoodUseMonitor.shared.use(for: port.id)?.owner == (owner == .hfAviation ? .hfAviation : owner == .ais ? .ais : owner == .aviationWeather ? .aviationWeather : owner == .noaaWeather ? .noaaWeather : owner == .wspr ? .wspr : .digitalModes))
                    precondition(session.kenwoodDigitalSignal.activityID == activity.id && session.kenwoodDigitalSignal.audio.frames > 0 && !session.kenwoodDigitalSignal.audio.spectrum.isEmpty)
                    // A failed second run must not clear the successful run's shared display.
                    session.kenwoodDigitalSignal.clear(UUID())
                    precondition(session.kenwoodDigitalSignal.activityID == activity.id)
                    precondition(audio.deviceID == device.id && !samples.lock.withLock { samples.stereo.isEmpty })
                    if checked == 0 {
                        // New audio must update the live preview without republishing
                        // unchanged connection state to the entire owning window.
                        try await Task.sleep(for: .milliseconds(250))
                        var connectionUpdates = 0, previewUpdates = 0
                        let connectionObservation = input.objectWillChange.sink { connectionUpdates += 1 }
                        let previewObservation = session.kenwoodDigitalSignal.objectWillChange.sink { previewUpdates += 1 }
                        let framesBefore = session.kenwoodDigitalSignal.audio.frames
                        for _ in 0..<6 {
                            audio.emit([Float](repeating: 0.1, count: 2048))
                            try await Task.sleep(for: .milliseconds(220))
                        }
                        precondition(connectionUpdates == 0, "Steady Kenwood reception needlessly invalidated its owning window")
                        precondition(previewUpdates > 0 && session.kenwoodDigitalSignal.audio.frames > framesBefore,
                                     "Deduplicating connection status froze the live audio preview")
                        connectionObservation.cancel(); previewObservation.cancel()
                        print("PASS: continuous Kenwood audio updates the shared spectrum without republishing unchanged connection state")
                    }
                    precondition(session.receiverActivities.count == 2 && session.assignedReceiver(for: sdrBand) == rsp && session.assignedReceiver(for: .aircraft) == rtl)
                    let deskEpoch = desk.epoch, spareEpoch = spare.epoch
                    func checkSDRs() {
                        precondition(desk.running && spare.running && desk.epoch == deskEpoch && spare.epoch == spareEpoch)
                        precondition(session.assignedReceiver(for: sdrBand) == rsp && session.assignedReceiver(for: .aircraft) == rtl)
                    }
                    if usbFirst {
                        input.stop()
                        try await wait { session.kenwoodDigitalActivities.first?.phase == "Stopping" || !input.active }
                        await input.stopAndWait()
                        precondition(!input.active && !input.receiving && input.frequency == nil && session.kenwoodDigitalActivities.isEmpty)
                        precondition(radio.mode == 2 && radio.frequencies[1] == 433_000_000 && radio.closed && audio.stopped)
                        checkSDRs()
                    }
                    if sdrBand == .wspr { session.stopWSPRListening() } else { session.stopFTListening() }
                    try await wait { session.assignedReceiver(for: sdrBand) == nil }
                    precondition(session.assignedReceiver(for: .aircraft) == rtl)
                    session.stopAircraftTracking()
                    try await wait { !session.scanning }
                    if !usbFirst {
                        precondition(input.active && session.kenwoodDigitalActivities.first?.phase == "Receiving")
                        await input.stopAndWait()
                    }
                    precondition(session.kenwoodDigitalSignal.activityID == nil && session.kenwoodDigitalSignal.audio.frames == 0 && KenwoodUseMonitor.shared.use(for: port.id) == nil)
                    checked += 1
                    if checked == 1 { try await checkFailures(session) }
                }
            }
        }
        print("PASS: \(checked) Kenwood Digital Modes/WSPR/NOAA/Aviation WX/HF Aviation/AIS Detect + SDRplay + RTL aircraft combinations, both desk/start/stop orders, verified status/frequency/window identity, cleanup and independent SDR release")
    }

    static func checkWeatherAudio() async throws {
        let folder = URL(fileURLWithPath: ".build/kenwood-weather-audio-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let capture = WeatherRadioCapture(), decoder = SAMEDecoder(), results = DigitalSamples()
        try capture.start(channel: WeatherChannel.all[0], in: folder)
        let bridge = KenwoodDigitalAudioBridge { stereo, _ in
            capture.append(stereo)
            results.weather(decoder.ingest(stereo))
        }
        let header = "ZCZC-WXR-RWT-013067+0015-3231200-KATL/NWS-"
        precondition(SAMEHeader(header) != nil)
        var mono: [Float] = [], phase = 0.0
        for text in [header, header, header, "NNNN", "NNNN", "NNNN"] {
            let bytes = Array(repeating: UInt8(0xAB), count: 16) + Array(text.utf8)
            var bit = 0
            for byte in bytes {
                for index in 0..<8 {
                    let count = Int((Double(bit + 1) * 2304 / 25).rounded()) - Int((Double(bit) * 2304 / 25).rounded())
                    let tone = byte & (1 << index) != 0 ? 2083.333333333 : 1562.5
                    for _ in 0..<count {
                        mono.append(Float(sin(phase)) * 0.35)
                        phase += 2 * .pi * tone / 48_000
                    }
                    bit += 1
                }
            }
            mono += Array(repeating: 0, count: 48_000)
        }
        for start in stride(from: 0, to: mono.count, by: 2048) {
            bridge.append(Array(mono[start..<min(mono.count, start + 2048)]), endingAt: .now)
        }
        bridge.stop()
        let saved = try await capture.finish()
        let wav = try AVAudioFile(forReading: saved.recording.url)
        precondition(wav.length == mono.count && wav.fileFormat.sampleRate == 48_000 && wav.fileFormat.channelCount == 1)
        precondition(results.lock.withLock { results.weatherEvents } == [.alert(SAMEHeader(header)!), .end])
        print("PASS: Kenwood AF bridge preserves NOAA SAME alert/end bursts and complete 48 kHz mono WAV recordings")
    }

    static func checkFailures(_ session: RadioSession) async throws {
        let port = Self.port, device = Self.device
        let radio = TestKenwoodTransport(), audio = FakeDeskAudio()
        let input = KenwoodDigitalInput(model: model(radio, audio))
        input.start(session: session, owner: .digitalModes, mode: "FT8", frequency: 1_296_174_000,
                    portID: port.id, audioID: device.id) { _, _ in }
        precondition(!input.active && radio.commands.isEmpty && session.kenwoodDigitalActivities.isEmpty)
        audio.deliverInitialSamples = false
        input.start(session: session, owner: .digitalModes, mode: "FT8", frequency: 14_074_000,
                    portID: port.id, audioID: device.id) { _, _ in }
        try await wait { audio.lock.withLock { audio.started } }
        try await Task.sleep(for: .milliseconds(250))
        precondition(!input.receiving && session.kenwoodDigitalActivities.first?.phase == "Starting")
        audio.emit([Float](repeating: 0, count: 2048))
        try await wait { input.receiving }
        radio.lock.withLock { radio.frequencies[1] = 14_075_000 }
        try await wait { !input.active }
        precondition(input.status.contains("tuning changed") && session.kenwoodDigitalActivities.isEmpty && radio.closed)
        let brokenRadio = TestKenwoodTransport(), brokenAudio = FakeDeskAudio()
        brokenAudio.shouldFail = true
        let broken = KenwoodDigitalInput(model: model(brokenRadio, brokenAudio))
        broken.start(session: session, owner: .wspr, mode: "WSPR", frequency: 14_095_600,
                     portID: port.id, audioID: device.id) { _, _ in }
        try await wait { !broken.active }
        precondition(broken.status.contains("Test audio unavailable") && brokenRadio.closed && brokenRadio.frequencies[1] == 433_000_000 && session.kenwoodDigitalActivities.isEmpty)
        let busyModel = KenwoodDeskModel(discover: { [port] }, audioDevices: { [device] },
            connect: { _, _ in throw SerialPacketError.system(operation: "Port busy", code: EBUSY) }, permission: { true }, monitorAudio: false)
        let busy = KenwoodDigitalInput(model: busyModel)
        busy.start(session: session, owner: .wspr, mode: "WSPR", frequency: 14_095_600,
                   portID: port.id, audioID: device.id) { _, _ in }
        try await wait { !busy.active }
        precondition(busy.status.contains("other Kenwood session") && session.kenwoodDigitalActivities.isEmpty)
        for initialAudio in [false, true] {
            let stalledRadio = TestKenwoodTransport(), stalledAudio = FakeDeskAudio()
            stalledAudio.deliverInitialSamples = initialAudio
            let stalled = KenwoodDigitalInput(model: model(stalledRadio, stalledAudio))
            stalled.start(session: session, owner: .wspr, mode: "WSPR", frequency: 14_095_600,
                          portID: port.id, audioID: device.id) { _, _ in }
            if initialAudio { try await wait { stalled.receiving } }
            try await wait { !stalled.active }
            precondition(stalled.status.contains("stopped delivering samples") && stalledRadio.closed &&
                         stalledRadio.frequencies[1] == 433_000_000 && session.kenwoodDigitalActivities.isEmpty)
        }
        let gpsRadio = TestKenwoodTransport(); gpsRadio.gpsSentence = TestKenwoodTransport.currentGPSReports
        let gnss = GPSSignalReceiver()
        gnss.startKenwood(portID: port.id, discover: { [port] }, connect: { _, _ in gpsRadio })
        try await wait { KenwoodUseMonitor.shared.use(for: port.id)?.phase == .connected }
        precondition(KenwoodUseMonitor.shared.use(for: port.id)?.owner == .gnss)
        gnss.stop()
        precondition(KenwoodUseMonitor.shared.use(for: port.id)?.phase == .stopping)
        try await wait { !gnss.busy }
        precondition(KenwoodUseMonitor.shared.use(for: port.id) == nil && gpsRadio.closed)
        print("PASS: GNSS current-owner status and restoration cleanup")
        print("PASS: no-sample startup, audio stall, quiet audio, manual retune, busy port and failed audio input; failed sessions clear their banners and restore tuning")
    }

    static func checkHelperFixtures() async throws {
        let args = Array(CommandLine.arguments.dropFirst(2))
        precondition(args.count == 4, "Expected FT8 WAV, WSPR WAV, jt9 and wsprd paths")
        func pcm(_ path: String) throws -> [Int16] {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            func uint32(_ index: Int) -> UInt32 { data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: index, as: UInt32.self)) } }
            var offset = 12
            while offset + 8 <= data.count {
                let count = Int(uint32(offset + 4)), start = offset + 8
                precondition(start + count <= data.count)
                if data[offset..<offset+4].elementsEqual("data".utf8) {
                    return stride(from: start, to: start + count, by: 2).map { index in
                        data.withUnsafeBytes { Int16(littleEndian: $0.loadUnaligned(fromByteOffset: index, as: Int16.self)) }
                    }
                }
                offset = start + count + count % 2
            }
            preconditionFailure("No PCM payload")
        }
        func throughUSB(_ pcm: [Int16], period: Double, seconds: Double) -> WSPRRecording {
            let values = DigitalSamples()
            let capture = WSPRCapture(slotSeconds: period, captureSeconds: seconds, clockTolerance: 0.25) { values.record($0) }
            let bridge = KenwoodDigitalAudioBridge { capture.append($0, endingAt: $1) }
            let lead = Int(period * 48_000), end = lead + Int(seconds * 48_000)
            for position in stride(from: 0, through: end, by: 2048) {
                let mono: [Float] = (0..<2048).map { frame in
                    let relative = position + frame - lead
                    guard relative >= 0, relative / 4 < pcm.count else { return 0 }
                    let index = relative / 4, fraction = Float(relative % 4) / 4
                    let a = Float(pcm[index]), b = Float(pcm[min(index + 1, pcm.count - 1)])
                    return (a + (b - a) * fraction) / 32_767
                }
                bridge.append(mono, endingAt: Date(timeIntervalSince1970: Double(position + 2048) / 48_000))
            }
            precondition(values.recordings.count == 1)
            return values.recordings[0]
        }
        let ftPCM = try pcm(args[0]), wsprPCM = try pcm(args[1])
        let ftDecoder = FTDecoder(executable: URL(fileURLWithPath: args[2]))
        let settings = FTDecodeSettings(mode: .ft8, period: 15, submode: "A", audioCenter: 1500, tolerance: 20)
        let baseline = try ftDecoder.decode(.init(start: Date(timeIntervalSince1970: 15), samples: ftPCM), settings: settings, frequency: 14_074_000)
        let filtered = try ftDecoder.decode(throughUSB(ftPCM, period: 15, seconds: 15), settings: settings, frequency: 14_074_000)
        let expected = Set(baseline.map(\.message)), actual = Set(filtered.map(\.message))
        precondition(!expected.isEmpty && actual.intersection(expected).count >= max(1, expected.count / 2))
        let wsprDecoder = try WSPRDecoder(executable: URL(fileURLWithPath: args[3]))
        let recording = throughUSB(wsprPCM, period: 120, seconds: 114)
        let spots: [WSPRSpot] = try await withCheckedThrowingContinuation { continuation in
            wsprDecoder.submit(recording, frequency: 14_095_600, source: .live) { continuation.resume(with: $0) }
        }
        precondition(!spots.isEmpty)
        print("PASS: WSJT-X samples through 48 kHz mono USB simulation, AF filter, stereo capture and actual decoders: \(filtered.count) FT8 decodes (\(baseline.count) direct), \(spots.count) WSPR decodes")
    }

    static func checkAudio() {
        func rms(_ frequency: Float) -> Double {
            let values = DigitalSamples(), bridge = KenwoodDigitalAudioBridge { samples, _ in values.append(samples) }
            bridge.append((0..<48_000).map { 0.5 * sin(2 * .pi * frequency * Float($0) / 48_000) }, endingAt: .now)
            let samples = values.stereo
            precondition(samples.count == 96_000 && stride(from: 0, to: samples.count, by: 2).allSatisfy { samples[$0] == samples[$0 + 1] })
            bridge.stop(); bridge.append([1, .nan, .infinity], endingAt: .now)
            precondition(values.stereo.count == samples.count)
            let settled = samples.dropFirst(4_000)
            return sqrt(settled.reduce(0) { $0 + Double($1 * $1) } / Double(settled.count))
        }
        let pass = rms(1_000), stop = rms(8_000)
        precondition(pass > 0.34 && stop < 0.006, "USB AF anti-alias filter did not reject out-of-band audio")
        for (period, captureSeconds) in [(15.0, 15.0), (120.0, 114.0)] {
            let recordings = DigitalSamples()
            let capture = WSPRCapture(slotSeconds: period, captureSeconds: captureSeconds, clockTolerance: 0.25) { recordings.record($0) }
            let bridge = KenwoodDigitalAudioBridge { capture.append($0, endingAt: $1) }
            let chunks = Int((period + captureSeconds + 1) * 48_000) / 2048
            var position = 48_000
            for _ in 0..<chunks {
                let mono = (0..<2048).map { 0.3 * sin(2 * Float.pi * 1_000 * Float(position + $0) / 48_000) }
                position += mono.count
                bridge.append(mono, endingAt: Date(timeIntervalSince1970: Double(position) / 48_000))
            }
            precondition(recordings.recordings.count == 1 && recordings.recordings[0].samples.count == Int(captureSeconds * 12_000))
            precondition(recordings.recordings[0].start.timeIntervalSince1970 == period, "Partial UTC slot was decoded")
        }
        let raw = DigitalSamples(), unfiltered = KenwoodDigitalAudioBridge(rawMono: true) { samples, _ in raw.append(samples) }
        let rawSamples: [Float] = [0.2, -0.5, 0.8, -0.4, 0.7]
        unfiltered.append(rawSamples, endingAt: .now)
        precondition(raw.stereo == rawSamples, "Detect data was voice-filtered or expanded to stereo")
        unfiltered.stop(); unfiltered.append(rawSamples, endingAt: .now)
        precondition(raw.stereo == rawSamples)
        let finite = DigitalSamples(), bridge = KenwoodDigitalAudioBridge { samples, _ in finite.append(samples) }
        bridge.append([.nan, .infinity, -.infinity, 2, -2], endingAt: .now)
        precondition(finite.stereo.count == 10 && finite.stereo.allSatisfy { $0.isFinite && abs($0) <= 1 })
        print("PASS: mono/stereo conversion, finite sanitization, AF anti-alias response, stopped callback gate, complete FT8/WSPR UTC slots and 12 kHz PCM")
    }
}
