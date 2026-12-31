import AppKit
import Combine
import CoreAudio
import SwiftUI
@testable import SkywaveSDR

private final class AudioInput: KenwoodAudioInput, @unchecked Sendable {
    let lock = NSLock()
    var callback: (@Sendable ([Float]) -> Void)?
    var late: (@Sendable ([Float]) -> Void)?
    var starts = 0, stops = 0
    var fail = false
    func start(device: KenwoodAudioDevice, receive: @escaping @Sendable ([Float]) -> Void) throws {
        lock.withLock { starts += 1; callback = receive; late = receive }
        if fail { throw KenwoodControlError.message("Injected input failure") }
    }
    func emit(_ samples: [Float] = [Float](repeating: 0.1, count: 2048)) { lock.withLock { callback }?(samples) }
    func stop() { lock.withLock { stops += 1; callback = nil } }
}

private final class PhoneAudio: @unchecked Sendable {
    private let lock = NSLock()
    private var chunks: [RemoteAudioChunk] = []
    func receive(_ chunk: RemoteAudioChunk) { lock.withLock { chunks.append(chunk) } }
    var received: [RemoteAudioChunk] { lock.withLock { chunks } }
}

private final class Receiver: ScanRadio, @unchecked Sendable {
    var running = true
    var frequency: UInt32 = 94_900_000
    var mode = ReceiverMode.broadcastFM
    var writes = 0
    func discover() {}
    func start(device: UInt32, frequency: UInt32) { writes += 1 }
    func stop() { writes += 1 }
    func tune(_ frequency: UInt32) { writes += 1 }
    func tune(_ frequency: UInt32, mode: ReceiverMode?) { writes += 1 }
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int { writes += 1; return 0 }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) { (frequency, mode, 0, running) }
    func setMode(_ mode: ReceiverMode) { writes += 1 }
    func selectHDProgram(_ value: UInt32) { writes += 1 }
    func setScanMuted(_ value: Bool) { writes += 1 }
    func setForceMono(_ value: Bool) { writes += 1 }
    func setAudio(volume: Float, muted: Bool) { writes += 1 }
    func snapshot() -> RadioSnapshot { RadioSnapshot(status: "Receiving", running: true, tunedFrequency: frequency, mode: mode) }
}

@MainActor private final class Permission {
    var continuation: CheckedContinuation<Bool, Never>?
    func wait() async -> Bool { await withCheckedContinuation { continuation = $0 } }
}

@MainActor private func wait(_ condition: () -> Bool) async {
    for _ in 0..<200 { if condition() { return }; try? await Task.sleep(for: .milliseconds(10)) }
    preconditionFailure("Timed out waiting for D-STAR state")
}

@MainActor private func render<V: View>(_ view: V, name: String, width: CGFloat, height: CGFloat) async {
    let host = NSHostingView(rootView: view)
    host.appearance = NSAppearance(named: .darkAqua)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: .darkAqua); window.contentView = host
    window.orderFront(nil)
    try? await Task.sleep(for: .milliseconds(300))
    host.layoutSubtreeIfNeeded()
    precondition(host.bounds.width == width && host.bounds.height == height)
    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/dstar-listening/\(name).png"))
    window.contentView = nil; window.close()
}

private func inputIsRunning(_ uid: String) -> Bool {
    var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr else { return true }
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr else { return true }
    for id in ids {
        address.mSelector = kAudioDevicePropertyDeviceUID
        var value: CFString?; size = UInt32(MemoryLayout<CFString?>.size)
        let result = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0) }
        guard result == noErr, value as String? == uid else { continue }
        address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        var running: UInt32 = 1; size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &running) == noErr else { return true }
        return running != 0
    }
    return true
}

@MainActor private func liveUSB(session: RadioSession) async {
    let ports = SerialPacketPort.discover().filter(\.supportsKenwoodSetup)
    let devices = KenwoodAudioDevice.discover().filter { $0.sampleRate == 48_000 }
    guard ports.count == 1, devices.count == 1 else { print("LIVE BLOCKED: need exactly one TH-D74 serial identity and one 48 kHz Kenwood audio input"); return }
    let device = devices[0]
    guard !inputIsRunning(device.id) else { print("LIVE BLOCKED: the Kenwood audio input is already running or could not be checked"); return }
    let model = DStarListeningModel(monitorAudio: false)
    await model.start(session: session, portID: ports[0].id, audioID: device.id)
    var frames = 0
    var peak: Float = -120
    for _ in 0..<50 {
        guard model.active else { break }
        try? await Task.sleep(for: .milliseconds(200))
        let audio = session.kenwoodDigitalSignal.audio
        frames = max(frames, audio.frames); peak = max(peak, audio.level)
    }
    let detail = model.status
    model.stop()
    print("LIVE USB:", frames, "mono samples; peak RMS", peak, "dBFS;", detail)
    print("LIVE USB: no serial connection, radio commands, RF transmit, playback or recording; audio closed:", !inputIsRunning(device.id))
    precondition(session.kenwoodDigitalActivities.isEmpty && KenwoodUseMonitor.shared.uses.isEmpty)
}

@_cdecl("dstar_listening_check_main")
func dstarListeningCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false
        Task { @MainActor in
            let folder = URL(fileURLWithPath: ".build/dstar-listening/fixtures")
            try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let prefs = UserDefaults(suiteName: "DStarQA-\(UUID())")!
            let radio = Receiver(), spare = Receiver()
            let session = RadioSession(radio: radio, preferences: prefs, pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"),
                                       transmissionFolder: folder.appendingPathComponent("clips"), backgroundRadio: spare)
            if CommandLine.arguments.contains("--live-usb") {
                await liveUSB(session: session); finished = true; return
            }
            let port = SerialPacketPort(id: "dstar-qa", name: "TH-D74 QA", path: "/dev/never-opened", isKenwood: true)
            let device = KenwoodAudioDevice(id: "dstar-audio", name: "ADC stream IN", sampleRate: 48_000)
            let input = AudioInput()
            let model = DStarListeningModel(discover: { [port] }, devices: { [device] }, makeInput: { input }, permission: { true }, monitorAudio: false)
            let writes = (radio.writes, spare.writes)
            let router = IPhoneReceiverRouter(session: session, findPorts: { [port] }, findAudio: { [device] },
                makeKenwood: { preconditionFailure("Phone attempted to acquire a D-STAR owner") })
            let occupied = UUID()
            precondition(KenwoodUseMonitor.shared.begin(id: occupied, portID: port.id, owner: .kiss))
            await model.start(session: session, portID: port.id, audioID: device.id)
            precondition(model.phase == .failed && input.starts == 0 && model.status.contains("KISS"))
            KenwoodUseMonitor.shared.end(occupied)
            await model.start(session: session, portID: port.id, audioID: device.id)
            precondition(model.phase == .waiting && !session.kenwoodDigitalActivities[0].receiving)
            precondition(session.kenwoodDigitalActivities[0].phase == "Waiting for USB audio")
            precondition(router.choices().first { $0.kind == "kenwood" }?.available == false)
            precondition(router.choices().first { $0.kind == "kenwood" }?.detail.contains("D-STAR") == true)
            precondition(!KenwoodUseMonitor.shared.begin(id: UUID(), portID: port.id, owner: .receiverDesk))
            input.emit()
            await wait { model.phase == .listening }
            let activity = session.kenwoodDigitalActivities[0]
            precondition(activity.frequency == nil && activity.modulation == nil && activity.listeningBand == nil && activity.phase == "Listening")
            let deskActivity = KenwoodDeskActivity.current(portID: port.id, digital: session.kenwoodDigitalActivities, aprs: nil, uses: KenwoodUseMonitor.shared.uses)!
            precondition(deskActivity.windowID == "dstar-listening" && deskActivity.listeningBand == nil && deskActivity.connected)
            let phoneKey = "dstar:\(port.id)", phone = UUID(), sink = PhoneAudio()
            precondition(!router.choices().contains { $0.kind == "kenwood-dstar" }, "Legacy client was offered a new source")
            precondition(router.choices(includeDStar: true).first { $0.id == phoneKey }?.available == true)
            precondition(router.issue(phoneKey) == nil && router.dstarStatus(phoneKey)?.valid == true)
            precondition(router.receiving(phoneKey) && router.snapshot(phoneKey).tunedFrequency == 0)
            precondition(router.modes(phoneKey).isEmpty && !router.isKenwood(phoneKey) && router.listeningBand(phoneKey) == nil)
            try! router.listen(phoneKey, owner: phone)
            do { try await router.tune(phoneKey, owner: phone, frequency: 145_670_000, mode: "DV"); preconditionFailure("Phone retuned D-STAR") }
            catch {}
            router.stop(phoneKey); router.release(phone)
            precondition(model.active && input.starts == 1 && KenwoodUseMonitor.shared.uses.count == 1)
            let firstRemoteSession = model.remoteStatus.sessionID
            model.volume = 0; model.muted = true; model.replay(true)
            model.playbackEqualizer.apply(.speech)
            model.setRemoteDelivery { sink.receive($0) }
            input.emit([0.25, -0.25, 0, 0.5])
            await wait { !sink.received.isEmpty }
            let samples = try! sink.received[0].stereoSamples()
            precondition(sink.received[0].sampleRate == 48_000 && samples.count == 8)
            precondition(abs(samples[0] - 0.25) < 0.0001 && abs(samples[2] + 0.25) < 0.0001 && abs(samples[6] - 0.5) < 0.0001,
                         "Mac mute, volume, EQ or replay changed live phone audio")
            router.updateAudio([:])
            let pausedCount = sink.received.count
            input.emit(); try? await Task.sleep(for: .milliseconds(100))
            precondition(sink.received.count == pausedCount && model.active && input.starts == 1)
            var statusUpdates = 0
            let observation = model.objectWillChange.sink { statusUpdates += 1 }
            for _ in 0..<4 { input.emit(); try? await Task.sleep(for: .milliseconds(220)) }
            precondition(statusUpdates == 0, "Audio samples republished stable connection controls")
            model.volume = 0; model.muted = true
            input.emit(); try? await Task.sleep(for: .milliseconds(220))
            precondition(session.kenwoodDigitalSignal.audio.level > -30, "Mute changed captured USB audio")
            observation.cancel()
            // The production signal publisher must also deliver replay-only changes.
            var replay = session.kenwoodDigitalSignal.audio
            replay.replaying = true; replay.replaySeconds = 20
            session.kenwoodDigitalSignal.update(id: activity.id, audioID: device.id, audio: replay)
            precondition(session.kenwoodDigitalSignal.audio.replaying)
            KenwoodUseMonitor.shared.stop(activity.id)
            precondition(!model.active && input.stops == 1 && session.kenwoodDigitalActivities.isEmpty && session.kenwoodDigitalSignal.activityID == nil)
            input.late?([0.3, 0.4]); try? await Task.sleep(for: .milliseconds(220))
            precondition(session.kenwoodDigitalSignal.activityID == nil && KenwoodUseMonitor.shared.use(for: port.id) == nil)
            precondition(router.choices().first { $0.kind == "kenwood" }?.available == true)
            precondition(router.dstarStatus(phoneKey)?.sessionID == nil && router.issue(phoneKey) != nil)
            await model.start(session: session, portID: port.id, audioID: device.id)
            precondition(model.remoteStatus.sessionID != firstRemoteSession)
            input.emit(); try? await Task.sleep(for: .milliseconds(100))
            precondition(sink.received.count == pausedCount, "An old phone delivery resumed on a new Mac session")
            model.stop()
            print("PASS: capability-gated D-STAR source, shared single input/lease, phone tune/Stop refusal, live PCM independent of Mac mute/volume/EQ/replay, pause/disconnect preserves Mac listening, new session invalidates old delivery; no fabricated frequency or phone spectrum")

            let permission = Permission(), pendingInput = AudioInput()
            let pending = DStarListeningModel(discover: { [port] }, devices: { [device] }, makeInput: { pendingInput }, permission: { await permission.wait() }, monitorAudio: false)
            let start = Task { await pending.start(session: session, portID: port.id, audioID: device.id) }
            await wait { permission.continuation != nil }
            pending.stop(); permission.continuation?.resume(returning: true); await start.value
            precondition(!pending.active && pendingInput.starts == 0 && KenwoodUseMonitor.shared.use(for: port.id) == nil)
            let denied = DStarListeningModel(discover: { [port] }, devices: { [device] }, permission: { false }, monitorAudio: false)
            await denied.start(session: session, portID: port.id, audioID: device.id)
            precondition(denied.phase == .failed && denied.status.contains("Microphone") && session.kenwoodDigitalActivities.isEmpty)
            let broken = AudioInput(); broken.fail = true
            let failure = DStarListeningModel(discover: { [port] }, devices: { [device] }, makeInput: { broken }, permission: { true }, monitorAudio: false)
            await failure.start(session: session, portID: port.id, audioID: device.id)
            precondition(failure.phase == .failed && broken.stops == 1 && session.kenwoodDigitalActivities.isEmpty)
            let silent = AudioInput()
            let stalled = DStarListeningModel(discover: { [port] }, devices: { [device] }, makeInput: { silent }, permission: { true }, monitorAudio: false,
                                              initialTimeout: .milliseconds(100), sampleTimeout: .milliseconds(100))
            await stalled.start(session: session, portID: port.id, audioID: device.id)
            await wait { stalled.phase == .failed }
            precondition(silent.stops == 1 && stalled.status.contains("samples"))
            await stalled.start(session: session, portID: port.id, audioID: device.id)
            silent.emit(); await wait { stalled.phase == .listening }
            await wait { stalled.phase == .failed }
            precondition(silent.stops == 2 && session.kenwoodDigitalSignal.activityID == nil)
            let controlRadio = TestKenwoodTransport()
            let controlPrefs = UserDefaults(suiteName: "DStarControlStop-\(UUID())")!
            let controls = DStarReceiveControls(preferences: controlPrefs, discover: { [port] }, connect: { _ in controlRadio })
            let controlled = DStarListeningModel(discover: { [port] }, devices: { [device] }, makeInput: { input }, permission: { true }, monitorAudio: false, controls: controls)
            controlled.receiveControl(.read, portID: port.id)
            await wait { !controls.busy }
            let beforeControl = controls.snapshot!
            await controlled.start(session: session, portID: port.id, audioID: device.id)
            input.emit(); await wait { controlled.phase == .listening }
            precondition(session.kenwoodDigitalActivities[0].tuningReadAt != nil && session.kenwoodDigitalActivities[0].radioModeLabel == "FM")
            controlRadio.stall.insert("MD 0,1")
            controlled.receiveControl(.tuneDV(.a, 145_670_000), portID: port.id)
            await wait { controlRadio.lock.withLock { controlRadio.commands.contains("MD 0,1") } }
            controlled.stop()
            precondition(controlled.phase == .stopping && KenwoodUseMonitor.shared.use(for: port.id) != nil)
            await wait { !controlled.active }
            precondition(!controls.busy && controlRadio.closed && KenwoodUseMonitor.shared.use(for: port.id) == nil)
            let recovered = try! await controlRadio.session().dstarReceive(.read)
            precondition(recovered == beforeControl && session.kenwoodDigitalActivities.isEmpty)
            precondition(radio.writes == writes.0 && spare.writes == writes.1 && radio.running && spare.running)
            print("PASS: exclusive USB ownership, phone blocker/release, honest status/unknown or timestamped tuning, stable publishers, mute isolation, Stop/late callbacks, permission cancellation/denial, input errors, startup/active sample loss, audio Stop retains ownership until receive-control cancellation/recovery closes serial; both SDRs untouched")

            if CommandLine.arguments.contains("--render") {
                await render(DStarListeningView(session: session), name: "window-default", width: 760, height: 820)
                await render(DStarListeningView(session: session), name: "window-minimum", width: 600, height: 500)
                await model.start(session: session, portID: port.id, audioID: device.id)
                input.emit(); await wait { model.phase == .listening }
                let desk = KenwoodDeskModel(discover: { [] }, permission: { preconditionFailure("Rendering opened a radio") })
                await render(ReceiverView(session: session, spaceWeatherAlerts: SpaceWeatherAlerts(), kenwood: desk, usesKenwood: true, receiverSelector: AnyView(Text("Kenwood TH-D74"))),
                             name: "desk-dstar", width: 1320, height: 940)
                model.stop()
                precondition(radio.frequency == 94_900_000 && spare.frequency == 94_900_000 && radio.running && spare.running)
                print("PASS: production D-STAR window at default/minimum sizes and Receiver Desk activity render")
            }
            finished = true
        }
        while !finished { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02)) }
    }
    return 0
}
