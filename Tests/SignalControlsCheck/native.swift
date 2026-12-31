import AppKit
import Foundation
import SwiftUI
@testable import SkywaveSDR

private final class SignalTestRadio: ScanRadio, @unchecked Sendable {
    var devices: [RadioDevice] = []
    var frequency: UInt32 = 7_100_000
    var mode = ReceiverMode.amateurUSB
    var running = false
    var deviceID: UInt32?
    var filters = ReceiverSignalSettings()
    var equalizer: PlaybackEqualizerControls?
    var squelch: [String: ReceiverSquelchSettings] = [:]
    var gains = ReceiverGainSettings()
    var bandwidths: [String: Int] = [:]
    func discover() {}
    func start(device: UInt32, frequency: UInt32) { deviceID = device; self.frequency = frequency; running = true }
    func stop() { running = false }
    func tune(_ value: UInt32) { frequency = value }
    func tune(_ value: UInt32, mode: ReceiverMode?) { frequency = value; if let mode { self.mode = mode } }
    func setMode(_ value: ReceiverMode) { mode = value }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) { (frequency, mode, 0, running) }
    func snapshot() -> RadioSnapshot {
        RadioSnapshot(devices: devices, status: "Receiving test samples", running: running, spectrum: [-80, -40, -80],
            tunedFrequency: frequency, mode: mode, deskGainDevice: deviceID, rtlTunerGains: deviceID == 0 ? [0, 125, 297, 496] : [], tunerBandwidthSupported: true)
    }
    func setSignalControls(_ value: ReceiverSignalSettings) { filters = value }
    func setPlaybackEqualizer(_ value: PlaybackEqualizerControls?) { equalizer = value }
    func setListeningSquelch(_ value: [String: ReceiverSquelchSettings]) { squelch = value }
    func setDeskControls(gain: ReceiverGainSettings, bandwidths: [String: Int]) { gains = gain; self.bandwidths = bandwidths }
    func scanTune(_ value: UInt32, mode: ReceiverMode) -> Int { tune(value, mode: mode); return 1 }
    func setScanMuted(_ value: Bool) {}
    func selectHDProgram(_ value: UInt32) {}
    func setForceMono(_ value: Bool) {}
    func setAudio(volume: Float, muted: Bool) {}
}

private final class SignalIQConnection: IQReceiverConnection, @unchecked Sendable {
    let lock = NSLock()
    var cancelled = false
    var reading = false
    var filterWrites: [(ReceiverHardwareFilters, Bool)] = []
    var captured: [Float] = []
    var relayed: [Float] = []
    var customRelayed: [Float] = []
    var sample = 0
    var gainUpdatesDuringRead: Bool { false }
    var tunerBandwidthSupported: Bool { true }
    func configure(frequency: UInt32, sampleRate: UInt32) throws {}
    func applyHardwareFilters(_ settings: ReceiverHardwareFilters) throws {
        lock.withLock { filterWrites.append((settings, reading)) }
    }
    func read(_ receive: @escaping (UnsafeMutablePointer<UInt8>, Int) -> Bool) throws {
        lock.withLock { reading = true }; defer { lock.withLock { reading = false } }
        while !lock.withLock({ cancelled }) {
            var bytes = [UInt8](repeating: 128, count: 65_536)
            for index in stride(from: 0, to: bytes.count, by: 2) {
                let amplitude = 0.45 * (1 + 0.35 * sin(2 * Double.pi * 1_200 * Double(sample) / 2_048_000))
                bytes[index] = UInt8(127.5 + amplitude * 128)
                sample += 1
            }
            if !bytes.withUnsafeMutableBufferPointer({ receive($0.baseAddress!, $0.count) }) { return }
            Thread.sleep(forTimeInterval: 0.001)
        }
    }
    func cancel() { lock.withLock { cancelled = true } }
    func close() {}
}
private struct SignalIQBackend: IQReceiverBackend {
    let connection: any IQReceiverConnection
    func discover() throws -> [RadioDevice] { [] }
    func open(device: UInt32, antenna: ReceiverAntenna) throws -> any IQReceiverConnection { connection }
}

/// One physical receiver. A weak local carrier should reach the decoder,
/// while the stronger distant station should appear only in the wide FFT.
private final class DeskListeningIQ: IQReceiverConnection, @unchecked Sendable {
    enum Failure: String { case configure, firstRead }
    let sdrplay: Bool
    let failure: Failure?
    let localHz: Double
    private let lock = NSLock()
    private var cancelled = false
    private var attempts: [UInt32] = []
    private var wideReads = 0
    private var filterWidth = 0
    private var relayRate: Int?
    private var wide = false // Accessed only on the acquisition queue.
    var tunerBandwidthSupported: Bool { true }
    var gainUpdatesDuringRead: Bool { sdrplay }
    var wideAttempts: [UInt32] { lock.withLock { attempts } }
    var wideReadCount: Int { lock.withLock { wideReads } }
    var appliedWidth: Int { lock.withLock { filterWidth } }
    var wideAudioRate: Int? { lock.withLock { relayRate } }

    init(sdrplay: Bool, failure: Failure?, localHz: Double) {
        self.sdrplay = sdrplay
        self.failure = failure
        self.localHz = localHz
    }

    func configure(frequency: UInt32, sampleRate: UInt32) throws {
        precondition(sampleRate == 2_048_000 || sampleRate == 1_488_375)
        wide = false
    }
    func configureWideCapture(frequency: UInt32) throws -> IQSampleFormat {
        lock.withLock { attempts.append(frequency) }
        if failure == .configure { throw RadioError.message("Simulated wide capture rejection") }
        wide = true
        return sdrplay ? .signed16 : .unsigned8
    }
    func applyHardwareFilters(_ settings: ReceiverHardwareFilters) throws {
        lock.withLock { filterWidth = settings.bandwidth }
    }
    func recordRelay(_ samples: [Float], rate: Int) {
        if wide && !samples.isEmpty { lock.withLock { relayRate = rate } }
    }
    private func wideBlock() -> [UInt8] {
        let pairs = sdrplay ? 65_536 : 32_768
        let rate: Double = sdrplay ? 10_000_000 : 2_560_000
        // Integer cycles per block keep both tones continuous across callbacks.
        let local = (localHz * Double(pairs) / rate).rounded()
        let other = ((sdrplay ? 4_800_000.0 : 1_200_000.0) * Double(pairs) / rate).rounded()
        var iq = [Int16](repeating: 0, count: pairs * 2)
        for i in 0..<pairs {
            let phase = 2 * Double.pi * Double(i) / Double(pairs)
            iq[i * 2] = Int16(7_000 * cos(phase * local) + 19_000 * cos(phase * other))
            iq[i * 2 + 1] = Int16(7_000 * sin(phase * local) + 19_000 * sin(phase * other))
        }
        if sdrplay { return iq.withUnsafeBytes { Array($0) } }
        return iq.map { UInt8((Int($0) + 32_768) >> 8) }
    }
    func read(_ receive: @escaping (UnsafeMutablePointer<UInt8>, Int) -> Bool) throws {
        if wide {
            lock.withLock { wideReads += 1 }
            // The SDRplay API accepts configuration before Init runs in read().
            if failure == .firstRead {
                throw SDRplayFailure(code: 2, message: "Simulated SDRplay Init rejection")
            }
        }
        var bytes = wide ? wideBlock() : [UInt8](repeating: 128, count: 65_536)
        // Exercise both librtlsdr's requested transfer length and short callbacks.
        let alternate = wide && !sdrplay
        if alternate { bytes += bytes }
        var count = bytes.count
        while !lock.withLock({ cancelled }) {
            guard bytes.withUnsafeMutableBufferPointer({ receive($0.baseAddress!, count) }) else { return }
            if alternate { count = count == bytes.count ? bytes.count / 2 : bytes.count }
            Thread.sleep(forTimeInterval: 0.004)
        }
    }
    func cancel() { lock.withLock { cancelled = true } }
    func close() {}
}

private func listeningDial(_ mode: ReceiverMode) -> UInt32 {
    switch mode {
    case .broadcastFM, .hdRadio: 94_900_000
    case .broadcastAM: 1_600_000
    case .shortwaveAM: 9_580_000
    case .publicSafetyWideFM: 154_280_000
    case .publicSafetyFM: 155_475_000
    case .railroadFM: 160_230_000
    case .marineFM: 156_800_000
    case .gmrsFM: 462_550_000
    case .frsFM: 462_562_500
    case .mursFM: 151_820_000
    case .cbAM: 27_185_000
    case .aviationAM: 122_800_000
    case .aviationHF: 8_864_000
    case .amateurFM: 146_520_000
    case .amateurUSB: 14_200_000
    case .amateurLSB: 7_200_000
    case .amateurAM: 3_885_000
    case .weather: 162_550_000
    case .ais, .adsb: preconditionFailure("Service-only mode")
    }
}

@MainActor private func checkWideListening(_ device: RadioDevice, mode: ReceiverMode, failure: DeskListeningIQ.Failure? = nil) async throws {
    let rsp = device.family == .sdrplay
    let rate: UInt32 = rsp ? 10_000_000 : 2_560_000
    let fm = mode == .broadcastFM || mode == .hdRadio
    let binCount = fm ? 1_024 : (rsp ? 16_384 : 8_192)
    let first = listeningDial(mode)
    let offset: UInt32 = fm || mode == .aviationAM || mode == .weather ? 0 : 128_000
    // Put a tone 1 kHz from the dial in the selected sideband. The raw
    // oscillator is above the dial in most narrow listening modes.
    let localHz = fm ? 80_000 : (mode == .amateurLSB ? -1_000 : 1_000) - Int(offset)
    let source = DeskListeningIQ(sdrplay: rsp, failure: failure, localHz: Double(localHz))
    let receiver = ReceiverRadio(backend: SignalIQBackend(connection: source), monitorAudio: false)
    defer { receiver.stop() }
    func wait(_ label: String, until ready: (RadioSnapshot) -> Bool) async throws -> RadioSnapshot {
        let end = ContinuousClock.now + .seconds(8)
        while true {
            let frame = receiver.snapshot()
            if ready(frame) { return frame }
            guard frame.running, ContinuousClock.now < end else {
                throw RadioError.message("\(device.name) \(mode.rawValue) \(label) failed. \(frame.status) \(frame.wideCaptureError ?? "")")
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    func hasFrame(_ frame: RadioSnapshot, at dial: UInt32, wide: Bool) -> Bool {
        frame.receiving && frame.tunedFrequency == dial && frame.mode == mode
            && frame.inputRate == (mode == .hdRadio ? 1_488_375 : 2_048_000) && frame.tunerOffset == offset
            && frame.spectrum.count == 256 && frame.wideCaptureRate == (wide ? rate : 0)
            && frame.wideSpectrum.count == (wide ? binCount : 0)
    }
    receiver.setRemoteAudioTap { samples, rate in source.recordRelay(samples, rate: rate) }
    receiver.setMode(mode)
    receiver.start(device: device.id, frequency: first)
    _ = try await wait("standard capture") { hasFrame($0, at: first, wide: false) }
    precondition(source.wideAttempts.isEmpty)
    receiver.setWideCaptureEnabled(true)
    if let failure {
        let failed = try await wait("fallback") { hasFrame($0, at: first, wide: false) && $0.wideCaptureError != nil }
        _ = try await wait("continued narrow reception") { $0.frame > failed.frame && hasFrame($0, at: first, wide: false) }
        precondition(source.wideAttempts == [first + offset], "Failed wide capture must not loop")
        precondition(source.wideReadCount == (failure == .firstRead ? 1 : 0))
        print("PASS: \(device.name) \(mode.rawValue) continues tuned reception after wide capture fails at \(failure.rawValue)")
    } else {
        let frame = try await wait("wide capture") { hasFrame($0, at: first, wide: true) }
        precondition(frame.wideCaptureError == nil)
        let bins = frame.wideSpectrum
        let strongest = bins.indices.max { bins[$0] < bins[$1] }!
        let binWidth = Double(rate) / Double(bins.count)
        let otherHz = Double(strongest - bins.count / 2) * binWidth
        precondition(abs(otherHz - (rsp ? 4_800_000 : 1_200_000)) <= binWidth)
        precondition(source.wideAttempts == [first + offset], "Capture center must include the tuner offset")
        let narrow = fm ? frame.spectrum : frame.activitySpectrum
        precondition(narrow.count == (fm ? 256 : 8192))
        let local = narrow.indices.max { narrow[$0] < narrow[$1] }!
        let localWidth = Double(frame.inputRate) / Double(narrow.count)
        let measuredHz = Double(local - narrow.count / 2) * localWidth
        precondition(abs(measuredHz - Double(localHz)) <= localWidth && narrow[local] > -30,
            "The distant station must not alias into the narrow decoder")
        if mode != .hdRadio {
            precondition(source.wideAudioRate == 48_000, "Wide capture must keep delivering audio to the iPhone relay")
        }
        var next = first
        if fm {
            let viewport = WaterfallViewport(frequency: first, offset: offset, rate: rate, mode: mode, bins: bins.count, zoom: 1)!
            let x = (Double(strongest) + 0.5) / Double(bins.count)
            next = viewport.station(at: x, bins: bins, mode: mode, tuned: first, step: mode.defaultDeskStep, wide: true)!
            precondition(next == (rsp ? 99_700_000 : 96_100_000), "The wide FFT should expose the upper station")
        } else if mode == .amateurUSB { next += 2_500 }
        if next != first {
            receiver.tune(next, mode: mode)
            _ = try await wait("retune") { hasFrame($0, at: next, wide: true) }
            precondition(source.wideAttempts == [first + offset, next + offset])
        }
        if mode == .broadcastFM || mode == .amateurUSB {
            var settings = ReceiverSignalSettings()
            settings.hardware.bandwidth = 600_000
            receiver.setSignalControls(settings)
            _ = try await wait("manual IF") {
                hasFrame($0, at: next, wide: false) && $0.wideCaptureError != nil && source.appliedWidth == 600_000
            }
            receiver.setSignalControls(ReceiverSignalSettings())
            _ = try await wait("automatic IF") {
                hasFrame($0, at: next, wide: true) && $0.wideCaptureError == nil && source.appliedWidth == 0
            }
            receiver.setScanMuted(true)
            receiver.suspendDeskControls(true)
            let epoch = receiver.scanTune(first, mode: mode)
            _ = try await wait("scan isolation") { hasFrame($0, at: first, wide: false) && $0.tuneEpoch == epoch }
            _ = receiver.scanTune(next, mode: mode)
            receiver.setScanMuted(false)
            receiver.suspendDeskControls(false)
            _ = try await wait("scan restoration") { hasFrame($0, at: next, wide: true) }
        }
        receiver.setWideCaptureEnabled(false)
        _ = try await wait("standard capture restored") { hasFrame($0, at: next, wide: false) && $0.wideCaptureError == nil }
        print("PASS: \(device.name) \(mode.rawValue) wide capture, tuned FFT, narrow decoder isolation and standard capture")
    }
    receiver.stop()
    _ = try await wait("shutdown") { !$0.running }
}

private final class AircraftIQ: IQReceiverBackend, IQReceiverConnection, @unchecked Sendable {
    let rsp: RadioDevice
    let lock = NSLock()
    var opened = 0, configured = 0, reads = 0
    var cancelled = false, closed = false, failNextGain = false
    var overloaded = false
    var hardwareOverload: Bool? { lock.withLock { overloaded } }
    var gains: [ReceiverGainSettings] = []

    init(_ rsp: RadioDevice) { self.rsp = rsp }
    func discover() throws -> [RadioDevice] { [rsp] }
    func open(device: UInt32, antenna: ReceiverAntenna) throws -> any IQReceiverConnection {
        precondition(device == rsp.id && antenna == .b)
        lock.withLock { opened += 1 }
        return self
    }
    func configure(frequency: UInt32, sampleRate: UInt32) throws { preconditionFailure("Unexpected listening retune") }
    func configureAircraft(frequency: UInt32, sampleRate: UInt32) throws -> IQSampleFormat {
        precondition(frequency == 1_090_000_000 && sampleRate == 2_000_000)
        lock.withLock { configured += 1 }
        return .signed16
    }
    func applyDeskGain(_ settings: ReceiverGainSettings) throws {
        try lock.withLock {
            if failNextGain {
                failNextGain = false
                throw RadioError.message("Simulated gain failure")
            }
            gains.append(settings)
        }
    }
    func read(_ receive: @escaping (UnsafeMutablePointer<UInt8>, Int) -> Bool) throws {
        lock.withLock { reads += 1 }
        // Repeat the KLM1023 identification frame from AircraftCheck in native
        // signed 16-bit I/Q. Each two-sample bit carries one pulse on I.
        let frame: [UInt8] = [0x8D, 0x48, 0x40, 0xD6, 0x20, 0x2C, 0xC3, 0x71, 0xC3, 0x2C, 0xE0, 0x57, 0x60, 0x98]
        var bytes = [UInt8](repeating: 0, count: 65_536)
        func pulse(_ index: Int) { bytes[index * 4] = 0xBC; bytes[index * 4 + 1] = 0x02 }
        for index in [0, 2, 7, 9] { pulse(index) }
        for bit in 0..<(frame.count * 8) {
            let one = frame[bit / 8] & (0x80 >> (bit % 8)) != 0
            pulse(16 + bit * 2 + (one ? 0 : 1))
        }
        while !lock.withLock({ cancelled }) {
            if !bytes.withUnsafeMutableBufferPointer({ receive($0.baseAddress!, $0.count) }) { return }
            Thread.sleep(forTimeInterval: 0.008)
        }
    }
    func cancel() { lock.withLock { cancelled = true } }
    func close() { lock.withLock { closed = true } }
}

@_cdecl("signal_controls_native_main")
func signalControlsNativeMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching(); NSApp.appearance = NSAppearance(named: .aqua)
        var result: Int32 = 1
        var finished = false
        Task { @MainActor in
            defer { finished = true }
            do {
                let folder = URL(fileURLWithPath: ".build/signal-controls/native")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let suite = "SignalControls-\(UUID())"
                let preferences = UserDefaults(suiteName: suite)!
                defer { preferences.removePersistentDomain(forName: suite) }
                let rtl = RadioDevice(id: 0, name: "RTL-SDR Test", identity: "signal-rtl")
                let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay RSP2pro", family: .sdrplay, identity: "signal-rsp")
                let radio = SignalTestRadio(); radio.devices = [rtl, rsp]
                var engines: [SignalTestRadio] = []
                let session = RadioSession(radio: radio, preferences: preferences,
                    pinDatabaseURL: folder.appendingPathComponent("pins-\(UUID()).sqlite"), transmissionFolder: folder,
                    independentRadioFactory: { _ in let engine = SignalTestRadio(); engine.devices = [rtl, rsp]; engines.append(engine); return engine })
                session.updateReceiverSelection([rtl, rsp]); session.selectReceiver(rtl.id)
                let rtlEQ = session.playbackEqualizer(for: rtl)
                rtlEQ.apply(.music)
                precondition(radio.equalizer === rtlEQ.controls)
                session.selectReceiver(rsp.id)
                let rspEQ = session.playbackEqualizer(for: rsp)
                precondition(!rspEQ.settings.enabled && radio.equalizer === rspEQ.controls)
                rspEQ.apply(.speech)
                session.selectReceiver(rtl.id)
                precondition(session.playbackEqualizer(for: rtl) === rtlEQ && radio.equalizer === rtlEQ.controls)
                precondition(rtlEQ.settings.preset == .music)
                var first = ReceiverSignalSettings(); first.audio.highPass = 300; first.audio.lowPass = 3_200
                session.setDeskSignalSettings(first)
                precondition(radio.filters == first)
                let phone = try session.acquirePhoneReceiver(rsp, owner: UUID())
                precondition((phone.radio as! SignalTestRadio).equalizer === rspEQ.controls)
                phone.radio.tune(7_200_000, mode: .amateurUSB); phone.radio.start(device: rsp.id, frequency: 7_200_000)
                var second = ReceiverSignalSettings(); second.audio.noiseReduction = .medium; second.hardware.broadcastNotch = true
                session.setSignalSettings(second, for: rsp)
                precondition(radio.filters == first && (phone.radio as! SignalTestRadio).filters == second,
                    "Updating the phone receiver changed another receiver's filters")
                let router = IPhoneReceiverRouter(session: session, findPorts: { [] }, findAudio: { [] })
                let key = IPhoneReceiverRouter.key(rsp)
                var request = router.signalControls(key)!
                precondition(request.valid && request.settings == second && request.hardwareBandwidths == [300_000, 600_000, 1_536_000])
                precondition(request.squelch == ReceiverSquelchSettings(), "Analog squelch must start off")
                let adaptive = ReceiverSquelchSettings(mode: .adaptive, threshold: 10, margin: 7)
                request.squelch = adaptive
                request.settings.audio.manualNotch = true; request.settings.audio.notchFrequency = 1_250
                try router.setSignalControls(request, key: key)
                precondition((phone.radio as! SignalTestRadio).filters == request.settings && radio.filters == first)
                precondition(router.signalControls(key)?.squelch == adaptive)
                precondition((phone.radio as! SignalTestRadio).squelch[ReceiverMode.amateurUSB.rawValue] == adaptive
                    && radio.squelch.isEmpty && session.squelchSettings(for: rtl, mode: .amateurUSB) == ReceiverSquelchSettings(),
                    "Remote squelch must target the selected receiver")
                var rejected = false
                do { try router.setSignalControls(request, key: IPhoneReceiverRouter.key(rtl)) } catch { rejected = true }
                precondition(rejected, "Stale receiver controls must be rejected")
                var stale = request; stale.frequency += 100
                rejected = false; do { try router.setSignalControls(stale, key: key) } catch { rejected = true }
                precondition(rejected, "Stale tuning controls must be rejected")
                var invalid = request; invalid.channelMinimum = 5_000; invalid.channelMaximum = 100
                precondition(!invalid.valid, "Invalid remote slider ranges must be rejected")
                var narrow = request; narrow.settings.hardware.bandwidth = 200_000
                rejected = false; do { try router.setSignalControls(narrow, key: key) } catch { rejected = true }
                precondition(rejected, "Offset-incompatible hardware filters must be rejected")
                precondition(request.gain?.settings == ReceiverGainSettings() && request.gain?.maximumLNA == 8)
                request.gain?.settings.rspLNA = 3
                request.gain?.settings.rspAutomaticIF = false
                request.gain?.settings.rspIFReduction = 48
                try router.setSignalControls(request, key: key)
                let requestedRSPGain = request.gain!.settings
                precondition((phone.radio as! SignalTestRadio).gains == requestedRSPGain && radio.gains == ReceiverGainSettings(),
                    "Phone LNA/IF changes must target the selected physical receiver")
                precondition(session.signalSettings(for: rsp) == request.settings, "Gain changes must preserve listening filters")
                var legacyRequest = request; legacyRequest.gain = nil; legacyRequest.settings.audio.lowPass = 3_200
                legacyRequest.squelch = nil
                try router.setSignalControls(legacyRequest, key: key)
                precondition(session.gainSettings(for: rsp) == requestedRSPGain, "Build-34 filter commands must preserve existing gains")
                request = router.signalControls(key)!
                precondition(request.squelch == adaptive, "Older phones must leave Mac squelch alone")
                var badLNA = request; badLNA.gain?.maximumLNA = 8; badLNA.gain?.settings.rspLNA = 8
                phone.radio.tune(500_000_000, mode: .amateurFM)
                precondition(router.signalControls(key)?.squelch == ReceiverSquelchSettings(), "Each mode needs its own squelch")
                badLNA.mode = ReceiverMode.amateurFM.rawValue; badLNA.frequency = 500_000_000
                rejected = false; do { try router.setSignalControls(badLNA, key: key) } catch { rejected = true }
                precondition(rejected, "The server must use the actual frequency/input LNA limit, not phone metadata")
                phone.radio.tune(7_200_000, mode: .amateurUSB)
                radio.start(device: rtl.id, frequency: 7_100_000)
                let rtlKey = IPhoneReceiverRouter.key(rtl)
                var rtlRequest = router.signalControls(rtlKey)!
                precondition(rtlRequest.gain?.rtlTunerGains == [0, 125, 297, 496])
                rtlRequest.gain?.settings.rtlManualGain = 297
                try router.setSignalControls(rtlRequest, key: rtlKey)
                precondition(radio.gains.rtlManualGain == 297 && (phone.radio as! SignalTestRadio).gains == requestedRSPGain,
                    "RTL tuner gain must remain isolated from SDRplay gain")
                var badRTL = rtlRequest; badRTL.gain?.rtlTunerGains.append(123); badRTL.gain?.settings.rtlManualGain = 123
                rejected = false; do { try router.setSignalControls(badRTL, key: rtlKey) } catch { rejected = true }
                precondition(rejected, "A phone must not invent RTL tuner gain steps")
                rtlRequest.gain?.settings.rtlManualGain = nil
                try router.setSignalControls(rtlRequest, key: rtlKey)
                precondition(radio.gains.rtlManualGain == nil, "Automatic RTL tuner gain must be selectable")
                phone.radio.tune(99_500_000, mode: .hdRadio)
                var hdRequest = router.signalControls(key)!
                precondition(hdRequest.squelch == nil, "HD Radio must not advertise squelch")
                var hdSquelch = hdRequest
                hdSquelch.squelch = adaptive
                rejected = false; do { try router.setSignalControls(hdSquelch, key: key) } catch { rejected = true }
                precondition(rejected, "A phone must not enable squelch for a decoder mode")
                hdRequest.gain?.settings.rspAutomaticIF = true
                try router.setSignalControls(hdRequest, key: key)
                precondition((phone.radio as! SignalTestRadio).gains.rspAutomaticIF, "HD Radio must retain adjustable receiver gain")
                var hdFilter = hdRequest; hdFilter.settings.audio.highPass = 500
                rejected = false; do { try router.setSignalControls(hdFilter, key: key) } catch { rejected = true }
                precondition(rejected, "HD gain support must not enable unsupported decoder filters")
                phone.radio.tune(7_200_000, mode: .amateurUSB)
                request = router.signalControls(key)!
                precondition(request.squelch == adaptive, "Returning to USB must restore the receiver's squelch")
                precondition(rtlEQ.settings.preset == .music && rspEQ.settings.preset == .speech)
                print("PASS: independent Mac playback EQ across receiver changes, shared audio and remote filter edits")
                print("PASS: remote RTL tuner gain, SDRplay LNA/manual/automatic IF, receiver isolation, hardware-derived limits, HD gain and build-34 compatibility")
                let encoded = try SkywaveRemote.frame(.setSignalControls(request))
                let decoded = try JSONDecoder().decode(RemoteMessage.self, from: encoded.dropFirst(4))
                guard case .setSignalControls(let copy) = decoded else { fatalError("Signal command roundtrip") }
                precondition(copy == request)
                let saved = try JSONDecoder().decode(ReceiverDeskSettings.self, from: preferences.data(forKey: "ReceiverDeskSignalSettings")!)
                precondition(saved.signalByReceiver[rtl.identity] == first && saved.signalByReceiver[rsp.identity] == request.settings)
                precondition(saved.squelchByReceiver[rsp.identity]?[ReceiverMode.amateurUSB.rawValue] == adaptive)
                print("PASS: phone squelch routing, receiver and mode isolation, legacy commands, persistence and HD exclusion")

                // Verify the production acquisition path, including driver writes after read drains.
                let iq = SignalIQConnection()
                let receiver = ReceiverRadio(backend: SignalIQBackend(connection: iq), monitorAudio: false)
                var cleanup = ReceiverSignalSettings()
                cleanup.audio.manualNotch = true; cleanup.audio.notchFrequency = 1_200
                cleanup.audio.blanker = true; cleanup.hardware.bandwidth = 300_000
                receiver.setSignalControls(cleanup); receiver.setMode(.aviationAM)
                receiver.setAudioTap(epoch: 0) { samples, _ in iq.lock.withLock { iq.captured += samples } }
                receiver.setRemoteAudioTap { samples, _ in
                    iq.lock.withLock {
                        iq.relayed += samples
                        if iq.filterWrites.last?.0.bandwidth == 300_000 { iq.customRelayed += samples }
                    }
                }
                receiver.start(device: 0, frequency: 122_800_000)
                @MainActor func waitFor(_ predicate: () -> Bool) async throws {
                    let deadline = Date().addingTimeInterval(10)
                    while !predicate() {
                        guard Date() < deadline else { throw NSError(domain: "Acquisition check timed out", code: 1) }
                        try await Task.sleep(for: .milliseconds(10))
                    }
                }
                try await waitFor { iq.lock.withLock { iq.captured.count >= 24_000 } }
                precondition(iq.lock.withLock {
                    let count = min(iq.captured.count, iq.relayed.count)
                    return count > 0 && iq.captured.prefix(count) == iq.relayed.prefix(count)
                }, "Decoder taps must receive the same unprocessed audio as bypassed playback")
                precondition(iq.lock.withLock { iq.filterWrites.allSatisfy { $0.0 == ReceiverHardwareFilters() && !$0.1 } },
                    "Decoder capture must bypass listening hardware overrides and never write during a driver callback")
                receiver.clearAudioTap()
                try await waitFor { iq.lock.withLock { iq.customRelayed.count >= 24_000 } }
                receiver.stop(); await receiver.waitUntilStopped()
                precondition(iq.lock.withLock { iq.filterWrites.contains { $0.0.bandwidth == 300_000 } && iq.filterWrites.allSatisfy { !$0.1 } },
                    "Live tuner filtering must drain asynchronous USB reading before control transfers")
                let (rawAudio, processedAudio) = iq.lock.withLock { (Array(iq.captured.suffix(12_000)), Array(iq.customRelayed.suffix(12_000))) }
                let rawEnergy = rawAudio.reduce(0.0) { $0 + Double($1 * $1) }
                let processedEnergy = processedAudio.reduce(0.0) { $0 + Double($1 * $1) }
                precondition(rawEnergy > 0.01 && processedEnergy < rawEnergy * 0.1, "The selected notch must affect actual remote listening after decoder capture ends")
                print("PASS: actual acquisition bypasses cleanup for decoder taps, applies listening notch before remote relay and drains USB reads for live hardware updates")

                let hdAvailable = (try? HDDecoder()) != nil
                if !hdAvailable { print("SKIP: wide HD input checks require the Mac build's libskywavehd.dylib") }
                for device in [rsp, rtl] {
                    for mode in ReceiverMode.allCases where mode != .adsb && mode != .ais {
                        if mode == .hdRadio && !hdAvailable { continue }
                        try await checkWideListening(device, mode: mode)
                    }
                    try await checkWideListening(device, mode: .broadcastFM, failure: .configure)
                    try await checkWideListening(device, mode: .amateurLSB, failure: .configure)
                }
                try await checkWideListening(rsp, mode: .broadcastFM, failure: .firstRead)

                let aircraftIQ = AircraftIQ(rsp)
                let aircraftRadio = ReceiverRadio(backend: aircraftIQ, monitorAudio: false)
                let aircraftSession = RadioSession(radio: aircraftRadio, preferences: preferences,
                    pinDatabaseURL: folder.appendingPathComponent("aircraft-\(UUID()).sqlite"), transmissionFolder: folder)
                aircraftRadio.discover()
                try await waitFor { aircraftRadio.snapshot().devices == [rsp] }
                aircraftSession.updateReceiverSelection([rsp])
                aircraftSession.selectReceiver(rsp.id)
                aircraftSession.startAircraftTracking(receiverID: rsp.id, antenna: .b)
                try await waitFor { !aircraftRadio.snapshot().spectrum.isEmpty }
                let initial = aircraftRadio.snapshot()
                precondition(!initial.rfOverload && initial.aircraft.first?.callsign == "KLM1023")
                aircraftIQ.lock.withLock { aircraftIQ.overloaded = true }
                let manual = ReceiverGainSettings(rspLNA: 3, rspAutomaticIF: false, rspIFReduction: 45)
                aircraftSession.setAircraftGain(manual, for: rsp)
                try await waitFor { aircraftRadio.snapshot().receiverGain == manual && aircraftRadio.snapshot().rfOverload }
                precondition(aircraftIQ.lock.withLock { aircraftIQ.gains.last == manual })
                aircraftIQ.lock.withLock { aircraftIQ.failNextGain = true; aircraftIQ.overloaded = false }
                var rejectedGain = manual
                rejectedGain.rspIFReduction += 1
                aircraftSession.setAircraftGain(rejectedGain, for: rsp)
                try await waitFor { aircraftRadio.snapshot().gainError == "Simulated gain failure" }
                let failedFrame = aircraftRadio.snapshot().frame
                try await waitFor { aircraftRadio.snapshot().frame > failedFrame && !aircraftRadio.snapshot().rfOverload }
                let afterRejection = aircraftRadio.snapshot().aircraftMessages
                precondition(afterRejection > initial.aircraftMessages)
                aircraftSession.setAircraftGain(ReceiverGainSettings(), for: rsp)
                try await waitFor { aircraftRadio.snapshot().receiverGain == ReceiverGainSettings() }
                let resetFrame = aircraftRadio.snapshot().frame
                try await waitFor { aircraftRadio.snapshot().frame > resetFrame }
                let live = aircraftRadio.snapshot()
                precondition(live.aircraftMessages > afterRejection && live.aircraft.first?.callsign == "KLM1023")
                precondition(live.running && live.mode == .adsb && live.tunedFrequency == 1_090_000_000
                    && live.tuneEpoch == initial.tuneEpoch && live.gainError == nil && aircraftSession.scanning)
                precondition(aircraftIQ.lock.withLock {
                    aircraftIQ.gains.last == ReceiverGainSettings() && aircraftIQ.opened == 1 && aircraftIQ.configured == 1
                        && aircraftIQ.reads == 1 && !aircraftIQ.cancelled && !aircraftIQ.closed
                }, "Live SDRplay gain must preserve a single uninterrupted ADS-B read")
                aircraftSession.stopAircraftTracking()
                try await waitFor { !aircraftSession.scanning && !aircraftRadio.snapshot().running }
                print("PASS: live SDRplay LNA, manual IF, overload, failed update and reset preserve one stream and increasing ADS-B message counts")

                // Render the production pane at its actual narrow desk width.
                radio.stop()
                session.selectReceiver(rsp.id)
                precondition(session.listeningReceiver?.id == rsp.id)
                let host = NSHostingView(rootView: ReceiverDeskControlsView(session: session, state: phone.radio.snapshot(),
                    mode: .amateurUSB, frequency: 7_200_000, docked: false)
                    .environment(\.colorScheme, .light).background(Color.white))
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 255, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false; window.contentView = host
                try? await Task.sleep(for: .milliseconds(250)); host.layoutSubtreeIfNeeded()
                @MainActor func render(_ name: String) throws {
                    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
                    host.cacheDisplay(in: host.bounds, to: bitmap)
                    try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
                }
                try render("pane-top.png")
                @MainActor func scrolls(_ view: NSView) -> [NSScrollView] {
                    (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrolls)
                }
                let scrolling = scrolls(host)
                precondition(!scrolling.isEmpty, "Signal Controls must expose a native scroll view")
                if let scroll = scrolling.first, let document = scroll.documentView {
                    precondition(document.bounds.height > scroll.contentView.bounds.height, "New controls must extend below the pane")
                    document.scroll(NSPoint(x: 0, y: document.isFlipped ? document.bounds.height : 0))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
                try? await Task.sleep(for: .milliseconds(200)); host.layoutSubtreeIfNeeded(); try render("pane-bottom.png")
                let help = NSHostingView(rootView: SignalControlsHelpView().environment(\.colorScheme, .light).background(Color.white))
                window.setContentSize(NSSize(width: 640, height: 680)); window.contentView = help
                try? await Task.sleep(for: .milliseconds(200)); help.layoutSubtreeIfNeeded()
                let helpImage = help.bitmapImageRepForCachingDisplay(in: help.bounds)!
                help.cacheDisplay(in: help.bounds, to: helpImage)
                try helpImage.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent("help.png"))
                let squelchHost = NSHostingView(rootView: VStack(alignment: .leading, spacing: 16) {
                    ForEach(ReceiverSquelchSettings.Mode.allCases, id: \.self) { mode in
                        ListeningSquelchControls(settings: .constant(ReceiverSquelchSettings(mode: mode)))
                    }
                }.frame(width: 210).padding(12).environment(\.colorScheme, .light).background(Color.white))
                window.setContentSize(NSSize(width: 234, height: 470)); window.contentView = squelchHost
                try? await Task.sleep(for: .milliseconds(150)); squelchHost.layoutSubtreeIfNeeded()
                let squelchImage = squelchHost.bitmapImageRepForCachingDisplay(in: squelchHost.bounds)!
                squelchHost.cacheDisplay(in: squelchHost.bounds, to: squelchImage)
                try squelchImage.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent("squelch.png"))
                for rspGain in [true, false] {
                    var demo = ReceiverGainSettings(rtlManualGain: 297, rspLNA: 3, rspAutomaticIF: false, rspIFReduction: 48)
                    let binding = Binding(get: { demo }, set: { demo = $0 })
                    let gainHost = NSHostingView(rootView: ScrollView {
                        ReceiverGainControlView(settings: binding, sdrplay: rspGain,
                            maximumLNA: 8, rtlTunerGains: [0, 125, 297, 496]).padding()
                    }.frame(width: 360, height: 420).environment(\.colorScheme, .light).background(Color.white))
                    window.setContentSize(NSSize(width: 360, height: 420)); window.contentView = gainHost
                    try? await Task.sleep(for: .milliseconds(150)); gainHost.layoutSubtreeIfNeeded()
                    let image = gainHost.bitmapImageRepForCachingDisplay(in: gainHost.bounds)!
                    gainHost.cacheDisplay(in: gainHost.bounds, to: image)
                    try image.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(rspGain ? "phone-rsp-gain.png" : "phone-rtl-gain.png"))
                }
                window.close()
                print("PASS: per-receiver persistence and phone isolation, routed filter commands, stale receiver/tune rejection, constrained hardware bandwidth, protocol roundtrip and scrollable production pane/help renders")
                result = 0
            } catch { print("FAIL: \(error)") }
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        return result
    }
}
