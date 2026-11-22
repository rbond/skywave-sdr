import Foundation

private final class RecoveryRadio: ScanRadio, @unchecked Sendable {
    var devices: [RadioDevice] = []
    var frequency: UInt32 = 94_900_000
    var mode = ReceiverMode.broadcastFM
    var running = false
    var epoch = 0, frame = 0, starts = 0, stops = 0
    var antenna = ReceiverAntenna.a
    var gain: ReceiverGainSettings?
    var deviceID: UInt32?
    var tapEpoch: Int?
    var failure: SDRplayFailure?
    var startFailures: [SDRplayFailure] = []
    var frozen = false, samples = true, closing = false
    func discover() {}
    func start(device: UInt32, frequency: UInt32) {
        precondition(!closing, "Reopened the device before its acquisition queue closed")
        starts += 1; deviceID = device; self.frequency = frequency; frozen = false
        failure = startFailures.isEmpty ? nil : startFailures.removeFirst()
        running = failure == nil
    }
    func stop() { stops += 1; running = false; closing = true }
    func waitUntilStopped() async { try? await Task.sleep(for: .milliseconds(5)); closing = false }
    func tune(_ frequency: UInt32) { self.frequency = frequency }
    func tune(_ frequency: UInt32, mode: ReceiverMode?) { self.frequency = frequency; if let mode { self.mode = mode } }
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int { tune(frequency, mode: mode); epoch += 1; return epoch }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) { (frequency, mode, 0, running) }
    func setMode(_ mode: ReceiverMode) { self.mode = mode }
    func selectHDProgram(_ value: UInt32) {}
    func setScanMuted(_ value: Bool) {}
    func setForceMono(_ value: Bool) {}
    func setAudio(volume: Float, muted: Bool) {}
    func setAntenna(_ value: ReceiverAntenna) { antenna = value }
    func setServiceGain(_ value: ReceiverGainSettings?) { gain = value }
    func setAudioTap(epoch: Int, receive: @escaping @Sendable ([Float], Date) -> Void) { tapEpoch = epoch }
    func clearAudioTap() { tapEpoch = nil }
    func fail() { failure = SDRplayFailure(code: -5, message: "Test SDRplay sample timeout"); running = false }
    func snapshot() -> RadioSnapshot {
        if !frozen { frame += 1 }
        return RadioSnapshot(devices: devices, status: failure?.message ?? (running ? "Receiving" : "Stopped"),
            running: running, streamFailure: failure, spectrum: running && samples ? [-80, -35, -80] : [],
            frame: frame, tunedFrequency: frequency, tuneEpoch: epoch, mode: mode, deskGainDevice: deviceID,
            receiverGain: gain, receiverAntenna: antenna)
    }
}

@MainActor enum SDRplayRecoveryChecks {
    static let rtl = RadioDevice(id: 0, name: "RTL peer", family: .rtlSDR)
    static let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay recovery test", family: .sdrplay)
    static let fast = SDRplayRecoveryPolicy(delays: [.milliseconds(60), .milliseconds(60), .milliseconds(60)],
                                          pollInterval: .milliseconds(10), sampleTimeout: 0.15)

    static func wait(file: StaticString = #fileID, line: UInt = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        preconditionFailure("Recovery state did not arrive", file: file, line: line)
    }

    static func run() async throws {
        for selected in [rtl, rsp] {
            for external in [false, true] { try await independence(selected: selected, external: external) }
        }
        try await failuresAndCancellation()
        try resetAudio()
        for code: Int32 in [-5, -6, -9, 7, 14] {
            do { try SDRplayReceiver.check(code, action: "read samples"); preconditionFailure("Failure accepted") }
            catch {
                precondition((error as? SDRplayFailure)?.canReconnect == true && (error as NSError).code == Int(code))
            }
        }
        for code: Int32 in [-1, -2, -3, -8, 2, 24] {
            do { try SDRplayReceiver.check(code, action: "open"); preconditionFailure("Failure accepted") }
            catch { precondition((error as? SDRplayFailure)?.canReconnect == false) }
        }
        print("PASS: SDRplay numeric failure codes distinguish recoverable stream/service failures from permanent setup/version errors")
    }

    static func independence(selected: RadioDevice, external: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("SDRplayRecovery-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let main = RecoveryRadio(), spare = RecoveryRadio()
        main.devices = [rtl, rsp]; spare.devices = main.devices
        let session = RadioSession(radio: main, preferences: UserDefaults(suiteName: "Recovery-\(UUID())")!,
            pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"), transmissionFolder: folder.appendingPathComponent("clips"),
            backgroundRadio: spare, sdrplayRecovery: fast)
        session.selectReceiver(selected.id)
        let target = selected == rsp ? main : spare, peer = selected == rsp ? spare : main
        var gain = ReceiverGainSettings(); gain.rspLNA = 3; gain.rspAutomaticIF = false; gain.rspIFReduction = 44
        session.setFTGain(gain, for: rsp)
        if external {
            let released = await session.releaseForExternalReceiver("Aircraft Data Inbox", receiverID: rtl.id, frequency: 137_025_000)
            precondition(released)
            session.updateExternalReceiverActivity(.init(state: .receiving, frequencies: [137_025_000], detail: "Peer receiving"), for: "Aircraft Data Inbox")
        } else {
            session.startAircraftTracking(receiverID: rtl.id, antenna: .a)
            try await wait { peer.running }
        }
        let peerStarts = peer.starts, peerStops = peer.stops, peerEpoch = peer.epoch
        let resets = ResetCount()
        precondition(session.startFTListening(frequency: 14_074_000, receiverID: rsp.id, antenna: .b,
                    onAudioReset: { resets.increment() }) { _, _ in })
        try await wait { session.ftReceptionPhase == .receiving }
        for attempt in 1...3 {
            target.fail()
            try await wait { session.ftReceptionPhase == .reconnecting }
            precondition(session.assignedReceiver(for: .ftDigital) == rsp && session.ftReceiverStatus.contains("\(attempt)/3"))
            precondition(session.snapshot(for: .ftDigital).spectrum.isEmpty)
            precondition(session.receiverForDigitalReception(.aprs, frequency: APRSDecoder.frequency, mode: .amateurFM,
                         requestedID: rsp.id, antenna: .b) == nil, "Recovery released the reserved SDRplay")
            // The pinned device remains the target even if discovery temporarily omits it.
            main.devices = [rtl]
            try await wait { session.ftReceptionPhase == .receiving && target.starts == attempt + 1 }
            precondition(target.deviceID == rsp.id && target.frequency == 14_074_000 && target.mode == .amateurUSB)
            precondition(target.antenna == .b && target.gain == gain && target.tapEpoch == target.epoch && resets.value == attempt)
            precondition(peer.starts == peerStarts && peer.stops == peerStops && peer.epoch == peerEpoch)
            if external { precondition(session.externalReservation(for: "Aircraft Data Inbox")?.activity?.state == .receiving) }
            else { precondition(peer.running && session.assignedReceiver(for: .aircraft) == rtl) }
        }
        target.fail()
        try await wait { !session.receiverActivities.contains(.ftDigital) }
        precondition(target.starts == 4 && session.ftReceptionPhase == .failed && session.ftReceiverStatus.contains("3 reconnect attempts"))
        precondition(peer.starts == peerStarts && peer.stops == peerStops && peer.epoch == peerEpoch)
        main.devices = [rtl, rsp]
        precondition(session.startFTListening(frequency: 14_074_000, receiverID: rsp.id, antenna: .b) { _, _ in })
        try await wait { session.ftReceptionPhase == .receiving && target.starts == 5 }
        session.stopFTListening()
        try await wait { !session.receiverActivities.contains(.ftDigital) }
        if external { session.restoreAfterExternalReceiver("Aircraft Data Inbox") }
        else { session.stopAircraftTracking() }
        print("PASS: three total SDRplay retries retain device/frequency/antenna/gain and fresh tap, keep reservation during inventory loss, stop after exhaustion, and preserve \(external ? "external aircraft inbox" : "native RTL aircraft") for \(selected.family) desk assignment")
    }

    static func failuresAndCancellation() async throws {
        for kind in ["startup", "stalled", "no-samples", "permanent", "cancel", "rtl", "exhausted-desk"] {
            let main = RecoveryRadio(), spare = RecoveryRadio()
            main.devices = [rtl, rsp]; spare.devices = main.devices
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("RecoveryCase-\(UUID())")
            defer { try? FileManager.default.removeItem(at: folder) }
            var policy = fast
            if kind == "cancel" { policy.delays = [.seconds(1)] }
            let session = RadioSession(radio: main, preferences: UserDefaults(suiteName: "Recovery-\(UUID())")!,
                pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"), transmissionFolder: folder.appendingPathComponent("clips"),
                backgroundRadio: spare, sdrplayRecovery: policy)
            let device = kind == "rtl" ? rtl : rsp
            session.selectReceiver(device.id)
            if kind == "exhausted-desk" { main.running = true }
            if kind == "startup" { main.startFailures = [.init(code: -4, message: "Unavailable"), .init(code: 14, message: "Service timeout")] }
            if kind == "permanent" { main.startFailures = [.init(code: 24, message: "Wrong driver version")] }
            if kind == "no-samples" { main.samples = false }
            precondition(session.startFTListening(frequency: 14_074_000, receiverID: device.id, antenna: .a) { _, _ in })
            if kind == "permanent" || kind == "no-samples" {
                try await wait { !session.receiverActivities.contains(.ftDigital) }
                precondition(session.ftReceptionPhase == .failed && main.starts == (kind == "permanent" ? 1 : 4))
                continue
            }
            try await wait { session.ftReceptionPhase == .receiving }
            if kind == "exhausted-desk" {
                main.startFailures = Array(repeating: SDRplayFailure(code: -5, message: "USB timeout"), count: 3)
                main.fail()
                try await wait { !session.receiverActivities.contains(.ftDigital) }
                precondition(main.starts == 3 && !main.running && session.ftReceptionPhase == .failed,
                             "Restoring previous desk playback reopened the failed SDRplay beyond the retry limit")
                continue
            }
            if kind == "startup" { precondition(main.starts == 3) }
            else if kind == "stalled" { main.frozen = true }
            else { main.fail() }
            if kind == "stalled" { try await wait { main.starts == 2 && session.ftReceptionPhase == .receiving } }
            if kind == "rtl" {
                try await wait { !session.receiverActivities.contains(.ftDigital) }
                precondition(main.starts == 1 && session.ftReceptionPhase == .failed)
            } else {
                if kind == "cancel" { try await wait { session.ftReceptionPhase == .reconnecting } }
                session.stopFTListening()
                try await wait { !session.receiverActivities.contains(.ftDigital) }
                let starts = main.starts
                try await Task.sleep(for: .milliseconds(90))
                precondition(session.ftReceptionPhase == .stopped && main.starts == starts)
            }
        }
        print("PASS: startup and fresh-frame recovery, bounded no-sample failure, permanent-error gating, Stop during backoff, manual cancellation, and unchanged RTL failure behavior")
    }

    static func resetAudio() throws {
        let frames = RecordingList()
        let capture = WSPRCapture(slotSeconds: 1, captureSeconds: 0.8, clockTolerance: 0.25) { frames.append($0) }
        for step in 1...6 { capture.append(Array(repeating: 0.1, count: 24_000), endingAt: Date(timeIntervalSince1970: 1000 + Double(step) * 0.25)) }
        capture.reset()
        for step in 7...12 { capture.append(Array(repeating: 0.8, count: 24_000), endingAt: Date(timeIntervalSince1970: 1000 + Double(step) * 0.25)) }
        precondition(frames.recordings.count == 1 && frames.recordings[0].start == Date(timeIntervalSince1970: 1002))
        precondition(frames.recordings[0].samples.allSatisfy { $0 > 25_000 }, "Interrupted capture was mixed with reconnected audio")
        let spectrum = FTAudioSpectrum()!
        spectrum.append(Array(repeating: 0.1, count: 9_600), endingAt: .now)
        spectrum.reset()
        spectrum.append(Array(repeating: 0.8, count: 9_600), endingAt: .now)
        precondition(spectrum.drain().isEmpty)
        spectrum.append(Array(repeating: 0.8, count: 9_600), endingAt: .now)
        precondition(spectrum.drain().count == 1)
        let continuity = FTStreamContinuity(), old = continuity.current
        continuity.reset()
        precondition(!continuity.contains(old) && continuity.contains(continuity.current))
        print("PASS: interrupted UTC slot, FFT partial row and pending frames are discarded; old stream decode tokens are rejected")
    }
}

private final class ResetCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}
private final class RecordingList: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [WSPRRecording] = []
    var recordings: [WSPRRecording] { lock.withLock { entries } }
    func append(_ recording: WSPRRecording) { lock.withLock { entries.append(recording) } }
}
