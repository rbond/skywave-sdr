import AppKit
import Foundation
@testable import SkywaveSDR

private final class DigitalTestRadio: ScanRadio, @unchecked Sendable {
    var devices: [RadioDevice] = []
    var frequency: UInt32 = 94_900_000
    var mode = ReceiverMode.broadcastFM
    var running = false
    var deviceID: UInt32?
    var epoch = 0
    var frame = 0
    var audioEpoch: Int?
    func discover() {}
    func start(device: UInt32, frequency: UInt32) { deviceID = device; self.frequency = frequency; running = true }
    func stop() { running = false }
    func tune(_ frequency: UInt32) { self.frequency = frequency }
    func tune(_ frequency: UInt32, mode: ReceiverMode?) { self.frequency = frequency; if let mode { self.mode = mode } }
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int { tune(frequency, mode: mode); epoch += 1; return epoch }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) { (frequency, mode, 0, running) }
    func setMode(_ mode: ReceiverMode) { self.mode = mode }
    func selectHDProgram(_ value: UInt32) {}
    func setScanMuted(_ value: Bool) {}
    func setForceMono(_ value: Bool) {}
    func setAudio(volume: Float, muted: Bool) {}
    private var audioTap: (@Sendable ([Float], Date) -> Void)?
    func setAudioTap(epoch: Int, receive: @escaping @Sendable ([Float], Date) -> Void) { audioEpoch = epoch; audioTap = receive }
    func emit(_ samples: [Int16], period: Double) {
        let start = 1_800_000_000.0
        audioTap?([Float](repeating: 0, count: 9_600), Date(timeIntervalSince1970: start))
        let count = Int(period * 12_000)
        for offset in stride(from: 0, to: count, by: 1_200) {
            var stereo: [Float] = []; stereo.reserveCapacity(9_600)
            for index in offset..<min(count, offset + 1_200) {
                let value = index < samples.count ? Float(samples[index]) / 32_768 : 0
                for _ in 0..<4 { stereo.append(value); stereo.append(value) }
            }
            audioTap?(stereo, Date(timeIntervalSince1970: start + Double(min(count, offset + 1_200)) / 12_000))
        }
    }
    func clearAudioTap() { audioEpoch = nil; audioTap = nil }
    func snapshot() -> RadioSnapshot {
        frame += 1
        return RadioSnapshot(devices: devices, status: running ? "Receiving" : "Stopped", running: running,
                             spectrum: running ? [-60, -40, -60] : [], frame: frame,
                             tunedFrequency: frequency, tuneEpoch: epoch, mode: mode, deskGainDevice: deviceID)
    }
}

private actor DecodeGate {
    var continuation: CheckedContinuation<Void, Never>?
    var calls = 0
    func run(_ recording: WSPRRecording, _ settings: FTDecodeSettings, _ frequency: UInt32) async -> Result<[FTDecode], Error> {
        calls += 1
        if calls == 1 { await withCheckedContinuation { continuation = $0 } }
        return .success([FTDecode(time: recording.start, mode: settings.mode, frequency: frequency, snr: -12,
            audioOffset: 1_500, timingOffset: 0.2, message: "CQ K1ABC FN31",
            details: .init(kind: .cq, station: "K1ABC", locator: "FN31"))])
    }
    func release() { continuation?.resume(); continuation = nil }
}

@MainActor private func wait(_ label: String, timeout: Double = 20, _ condition: () -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        precondition(Date() < deadline, "Timed out: \(label)")
        try? await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor private func runChecks() async throws {
    let rtl = RadioDevice(id: 0, name: "RTL-SDR", identity: "digital-rtl")
    let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "RSP2pro", family: .sdrplay, identity: "digital-rsp")
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("DigitalRemote-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let suite = "DigitalRemote-\(UUID())"
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    let main = DigitalTestRadio(), spare = DigitalTestRadio()
    main.devices = [rtl, rsp]; spare.devices = main.devices
    let journal = SignalJournalStore(folder: folder.appendingPathComponent("Journal"))
    let fleet = DiscoveryFleet(root: folder, preferences: preferences, journal: journal)
    let session = RadioSession(radio: main, preferences: preferences, pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"),
        transmissionFolder: folder.appendingPathComponent("clips"), backgroundRadio: spare, discoveryFleet: fleet)
    session.updateReceiverSelection(main.devices); session.selectReceiver(rtl.id)
    let phone = UUID(), other = UUID(), gate = DecodeGate()
    let service = DigitalReceptionService(session: session, decode: { recording, settings, frequency, _ in
        await gate.run(recording, settings, frequency)
    })
    session.digitalReception = service
    let jt9 = URL(fileURLWithPath: ".build/tools/wsjt-x/wsjtx.app/Contents/MacOS/jt9").standardizedFileURL
    let wsprd = URL(fileURLWithPath: ".build/tools/wsjt-x/wsprd-arm64/wsprd").standardizedFileURL
    precondition(FileManager.default.isExecutableFile(atPath: jt9.path) && FileManager.default.isExecutableFile(atPath: wsprd.path))
    UserDefaults.standard.setVolatileDomain(["FTDecoderPath": jt9.path, "WSPRDecoderPath": wsprd.path], forName: UserDefaults.argumentDomain)
    let route = try session.acquirePhoneReceiver(rtl, owner: phone)
    route.radio.tune(94_900_000, mode: .broadcastFM); route.radio.start(device: rtl.id, frequency: 94_900_000)
    session.updateUSBAPRSActivity(.init(receiverName: "TH-D74", source: .kiss, isConnected: true, status: "Receiving", packetCount: 7))
    let start = RemoteDigitalRequest(id: UUID(), receiverID: IPhoneReceiverRouter.key(rsp), mode: .ft8, frequency: 14_074_000)
    precondition(!service.training.enabled)
    service.training.enabled = true // A phone start must never inherit a local opt-in.
    try service.startRemote(start, owner: phone)
    precondition(!service.locallyStarted)
    await wait("receiving slot") { session.ftReceptionPhase == .receiving && spare.audioEpoch != nil }
    precondition(main.frequency == 94_900_000 && main.running && spare.frequency == 14_074_000)
    precondition(session.usbAPRSActivity?.packetCount == 7)
    precondition(!service.canControl(other) && service.canControl(phone))
    do { try service.startRemote(start, owner: other); preconditionFailure("A second phone replaced the digital session") } catch {}
    spare.emit([], period: 15)
    await wait("decode in flight") { service.decoding }
    precondition(service.remoteSpectrum()?.valid == true)
    let old = service.runID
    service.forget(other); precondition(service.runID == old)
    service.stop()
    await wait("receiver released") { !session.receiverActivities.contains(.ftDigital) }
    let next = RemoteDigitalRequest(id: UUID(), receiverID: IPhoneReceiverRouter.key(rsp), mode: .ft4, frequency: 14_080_000)
    try service.startRemote(next, owner: phone)
    await wait("new slot") { session.ftReceptionPhase == .receiving && spare.audioEpoch != nil }
    await gate.release()
    try? await Task.sleep(for: .milliseconds(50))
    precondition(service.messages.isEmpty && service.runID != old, "Old-band decoder result leaked into a new session")
    spare.emit([], period: 7.5)
    await wait("new decode") { !service.messages.isEmpty }
    let state = service.remoteState(for: phone)
    precondition(state.valid && state.decodes.first?.grid == "FN31" && state.decodes.first?.latitude != nil)
    precondition(state.decodes.first?.frequency == 14_080_000 && state.decodes.first?.mode == "FT4")
    service.forget(phone)
    await wait("owner disconnect") { !session.receiverActivities.contains(.ftDigital) }
    precondition(!service.running && main.running && main.frequency == 94_900_000)
    // An occupied Mac receiver must never be stopped by phone Auto selection.
    session.releasePhoneReceiver(owner: phone)
    session.radio.stop()
    session.selectReceiver(rsp.id); session.receiverDeskOpened(); session.listen(100_000_000, mode: .broadcastFM)
    do { try service.startRemote(start, owner: phone); preconditionFailure("Phone stole Mac audio") } catch {}
    precondition(session.radio.settings().frequency == 100_000_000 && session.radio.snapshot().running)
    session.radio.stop()
    let before = try await journal.training.list()
    precondition(before.samples.isEmpty)
    // Actual bundled WSJT-X decoders, fed upstream example WAV audio through
    // the real UTC capture/spectrum/service pipeline; no physical radio opens.
    for (mode, name) in [(RemoteDigitalMode.ft8, "FT8/210703_133430.wav"), (.ft4, "FT4/000000_000002.wav"), (.wspr, "WSPR/150426_0918.wav")] {
        let real = DigitalReceptionService(session: session); session.digitalReception = real
        real.training.enabled = true
        let settings = FTDecodeSettings(mode: FTDigitalMode(rawValue: mode.rawValue)!, period: mode.period,
            submode: "A", audioCenter: 1_500, tolerance: 500)
        try real.start(settings: settings, frequency: mode.defaultFrequency, receiverID: rsp.id, antenna: .a,
            executable: mode == .wspr ? wsprd : jt9)
        await wait("real \(mode) receiver") { session.ftReceptionPhase == .receiving && main.audioEpoch != nil }
        let samples = try readPCM(URL(fileURLWithPath: ".build/tools/wsjt-x/source/samples/" + name))
        main.emit(samples, period: mode == .wspr ? 114 : mode.period)
        await wait("real \(mode) decoder", timeout: 60) { !real.messages.isEmpty || !real.running }
        precondition(!real.messages.isEmpty, "\(mode.rawValue) decoder produced no examples: \(real.status)")
        precondition(real.remoteState(for: phone).valid)
        await wait("decoder training") { real.training.saved == 1 || real.training.issue != nil }
        precondition(real.training.issue == nil, real.training.issue ?? "")
        let dataset = try await journal.training.assess()
        let item = dataset.items.first { $0.sample.label == mode.rawValue }!
        precondition(item.eligible && item.sample.isDecoderConfirmed && !item.audio && !item.iq)
        precondition(item.sample.entry.receiver == rsp.discoveryLabel)
        precondition(item.sample.decoderValidation?.dial == mode.defaultFrequency)
        precondition(item.sample.decoderValidation?.start == real.messages.first?.time)
        precondition(item.sample.decoderValidation?.mode == mode.rawValue)
        let packet = try dataset.package(only: [item.id])
        precondition(packet.examples.first?.confirmedByDecoder == mode.rawValue)
        let metadata = String(decoding: try JSONEncoder().encode(item.sample), as: UTF8.self)
        precondition(!real.messages.contains { metadata.contains($0.message) })
        var corrected = item.sample
        corrected.label = "Carrier"
        corrected.notes = "Reviewer correction"
        try await journal.training.review(corrected)
        let archive = try await journal.training.list()
        let saved = archive.samples.first { $0.id == item.id }!
        precondition(!saved.isDecoderConfirmed && saved.label == "Carrier" && saved.decoderValidation == item.sample.decoderValidation)
        precondition(saved.notes == corrected.notes)
        print("PASS: isolated decoder waterfall, profile, provenance, private export and manual correction")
        print("PASS: real \(mode.rawValue) decoder through shared UTC capture: \(real.messages.count) messages")
        session.stopFTListening()
        await wait("real service stopped") { !session.receiverActivities.contains(.ftDigital) }
        precondition(!real.running, "Receiver Desk Stop left a headless session behind")
    }
    if ProcessInfo.processInfo.environment["SKYWAVE_DIGITAL_BAND"] == "1" {
        try await verifyBand(jt9: jt9)
    }
    print("PASS: RTL phone + SDRplay Digital + Kenwood APRS isolation, ownership, stale-result rejection, decoded grid mapping, direct Stop and real decoder fixtures")
}

private func readPCM(_ url: URL) throws -> [Int16] {
    let data = try Data(contentsOf: url)
    var offset = 12
    while offset + 8 <= data.count {
        let size = Int(data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset + 4, as: UInt32.self)) })
        guard size <= data.count - offset - 8 else { break }
        if data[offset..<offset + 4].elementsEqual("data".utf8) {
            return stride(from: offset + 8, to: offset + 8 + size, by: 2).map { index in
                data.withUnsafeBytes { Int16(littleEndian: $0.loadUnaligned(fromByteOffset: index, as: Int16.self)) }
            }
        }
        offset += 8 + size + size % 2
    }
    throw RadioError.message("Invalid fixture WAV")
}

private final class BandSlot: @unchecked Sendable {
    private let lock = NSLock()
    private var value: WSPRRecording?
    var recording: WSPRRecording? { lock.withLock { value } }
    func submit(_ channel: DigitalMonitorChannel, _ rec: WSPRRecording) {
        if channel.mode == .ft8 { lock.withLock { value = rec } }
    }
}

private func verifyBand(jt9: URL) async throws {
    // Place the upstream FT8 example at a -76 kHz offset in the
    // 2.048 MS/s stream of an ordinary 40 m band survey. Do not open a radio.
    let source = try readPCM(URL(fileURLWithPath: ".build/tools/wsjt-x/source/samples/FT8/210703_133430.wav"))
    let amplitude = 80.0 / Double(source.max()!)
    let channels = DigitalMonitorChannel.channels(lower: 7_000_000, upper: 7_300_000, center: 7_150_000)
    let output = BandSlot()
    let tap = DigitalMonitorTap(channels: channels) { output.submit($0, $1) }
    let time = Date(timeIntervalSince1970: 1_800_000_000)
    let size = 65_536
    tap.append([UInt8](repeating: 128, count: size * 2), endingAt: time)
    let start = ContinuousClock.now
    let table = (0..<512).map { Double($0) * 2 * Double.pi * (-76_000.0) / 2_048_000 }
    let real = table.map(cos), imag = table.map(sin)
    // 32 ms blocks, one full 15-second UTC slot and a little headroom.
    for block in 0..<470 {
        var bytes = [UInt8](repeating: 128, count: size * 2)
        for i in 0..<size {
            let frame = (block * size + i) * 3 / 512
            if frame >= source.count { break }
            let value = Double(source[frame]) * amplitude
            bytes[i * 2] = UInt8(clamping: Int(128 + real[i % 512] * value))
            bytes[i * 2 + 1] = UInt8(clamping: Int(128 + imag[i % 512] * value))
        }
        try await Task.sleep(until: start + .milliseconds(32 * (block + 1)), clock: .continuous)
        tap.append(bytes, endingAt: time.addingTimeInterval(0.032 * Double(block + 1)))
    }
    try await Task.sleep(for: .seconds(1))
    tap.stop()
    guard let rec = output.recording else { throw RadioError.message("No complete slot") }
    let config = FTDecodeSettings(mode: .ft8, period: 15, submode: "A", audioCenter: 1500, tolerance: 500)
    let results = try await DigitalReceptionService.decodeSlot(rec, config, 7_074_000, jt9).get()
    guard let selected = DecoderExample.select(rec, decoded: results, mode: .ft8, dial: 7_074_000) else {
        throw RadioError.message("No eligible crop from \(results.count) decodes")
    }
    print("PASS: Three parallel band subchannels, \(results.count) FT8 messages and a clean crop at \(selected.crop.centerHz) Hz")
}
@_cdecl("digital_remote_check_main")
func digitalRemoteCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        var done = false
        Task { @MainActor in
            do { try await runChecks() }
            catch { preconditionFailure("Digital reception check failed: \(error)") }
            done = true
        }
        while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return 0
    }
}
