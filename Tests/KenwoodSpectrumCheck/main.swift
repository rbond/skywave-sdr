import AppKit
import Combine
import SwiftUI
@testable import SkywaveSDR

/// The real ReceiverView refreshes this SDR snapshot every 50 ms, plus faster
/// session notifications, while Kenwood must publish audio/plots every 100 ms.
private final class SpectrumSDR: ScanRadio, @unchecked Sendable {
    var devices: [RadioDevice] = [.init(id: 0, name: "RTL-SDR spectrum QA", family: .rtlSDR)]
    private var frame = 0
    func discover() {}
    func start(device: UInt32, frequency: UInt32) {}
    func stop() {}
    func tune(_ frequency: UInt32) {}
    func tune(_ frequency: UInt32, mode: ReceiverMode?) {}
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int { 0 }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) { (94_900_000, .broadcastFM, 0, true) }
    func setMode(_ mode: ReceiverMode) {}
    func selectHDProgram(_ value: UInt32) {}
    func setScanMuted(_ value: Bool) {}
    func setForceMono(_ value: Bool) {}
    func setAudio(volume: Float, muted: Bool) {}
    func setAudioTap(epoch: Int, receive: @escaping @Sendable ([Float], Date) -> Void) {}
    func clearAudioTap() {}
    func snapshot() -> RadioSnapshot {
        frame += 1
        return RadioSnapshot(devices: devices, status: "Receiving", running: true,
            spectrum: [-90, -40, -90], frame: frame, tunedFrequency: 94_900_000, mode: .broadcastFM)
    }
}

private enum SpectrumCheckError: Error { case stalled(String) }

@MainActor private func checkSpectrumRefresh() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("KenwoodSpectrum-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let suite = "KenwoodSpectrum-\(UUID())", prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: folder) }
    let port = SerialPacketPort(id: "spectrum-qa", name: "Simulated TH-D74", path: "/dev/qa-only", isKenwood: true)
    let device = KenwoodAudioDevice(id: "spectrum-audio-qa", name: "Simulated USB AF", sampleRate: 48_000)
    let transport = TestKenwoodTransport(), input = FakeDeskAudio()
    let model = KenwoodDeskModel(discover: { [port] }, audioDevices: { [device] }, connect: { _, _ in transport },
        audioInput: { input }, permission: { true }, monitorAudio: false)
    let session = RadioSession(radio: SpectrumSDR(), preferences: prefs,
        pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"), transmissionFolder: folder.appendingPathComponent("clips"),
        backgroundRadio: SpectrumSDR())
    prefs.set(true, forKey: "HasOpenedReceiverSetup")
    prefs.set(0, forKey: "KenwoodDeskListeningBand")
    prefs.set(port.id, forKey: "KenwoodDeskPort"); prefs.set(device.id, forKey: "KenwoodDeskAudio")
    await model.start(portID: port.id, audioID: device.id, listeningBand: .a)
    for _ in 0..<1000 where !model.listening { try await Task.sleep(for: .milliseconds(5)) }
    guard model.listening else { throw SpectrumCheckError.stalled("Simulated Kenwood did not start") }
    let view = ReceiverView(session: session, spaceWeatherAlerts: SpaceWeatherAlerts(), kenwood: model,
        usesKenwood: true, receiverSelector: AnyView(Text("Kenwood spectrum QA"))).defaultAppStorage(prefs)
    let host = NSHostingView(rootView: view)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 940),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = host
    host.layoutSubtreeIfNeeded()
    var updates = 0, previousFrames = 0
    let observation = model.$audioState.sink { audio in
        if audio.frames > previousFrames && !audio.spectrum.isEmpty { updates += 1; previousFrames = audio.frames }
    }
    let pump = Task.detached {
        for tick in 0..<150 {
            let frequency: Float = tick < 75 ? 1_000 : 3_000
            input.emit((0..<2048).map { sin(2 * .pi * frequency * Float($0) / 48000) * 0.3 })
            try await Task.sleep(for: .milliseconds(20))
        }
    }
    let churn = Task { @MainActor in
        for tick in 0..<190 {
            if tick.isMultiple(of: 20) {
                let layout: ReceiverDeskLayout = tick.isMultiple(of: 40) ? .studio : .classic
                prefs.set(layout.rawValue, forKey: ReceiverDeskLayout.preferenceKey)
            }
            session.objectWillChange.send()
            try await Task.sleep(for: .milliseconds(20))
        }
    }
    try await pump.value
    let activeUpdates = updates
    // Silent USB frames must still advance the plots after squelch closes.
    for _ in 0..<30 { input.emit([Float](repeating: 0, count: 2048)); try await Task.sleep(for: .milliseconds(20)) }
    let silentUpdates = updates - activeUpdates
    let finalLevel = model.audioState.level
    let continuous = model.listening && model.listeningBand == .a
        && input.lock.withLock { input.started && !input.stopped && input.deviceID == device.id }
        && transport.lock.withLock { !transport.closed }
    churn.cancel()
    window.contentView = nil; window.close()
    observation.cancel()
    await model.stopAndWait()
    let report = "\(activeUpdates) audio/FFT publications in ~3 s, \(silentUpdates) silent publications in ~0.6 s"
    FileHandle.standardOutput.write(Data((report + "\n").utf8))
    guard continuous, activeUpdates >= 15, silentUpdates >= 3, finalLevel == -120 else {
        throw SpectrumCheckError.stalled(report)
    }
    print("PASS: Kenwood Desk keeps USB audio and control open through layout changes and 20 ms SDR updates, including silent audio")
}

@_cdecl("kenwood_spectrum_check_main")
func kenwoodSpectrumCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false, result: Int32 = 0
        Task { @MainActor in
            do { try await checkSpectrumRefresh() }
            catch { print("FAIL:", error); result = 1 }
            finished = true
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return result
    }
}
