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

@MainActor private func capture(_ label: String, window: NSWindow, prefs: UserDefaults) async throws {
    guard let host = window.contentView else { throw SpectrumCheckError.stalled("Missing Desk") }
    let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    for (name, width, height, layout, appearance, dock) in [
        ("wide", 1320, 900, ReceiverDeskLayout.studio, StudioAppearance.dark, StudioDock.right),
        ("compact", 900, 680, .studio, .light, .automatic),
        ("bottom", 1100, 800, .studio, .dark, .bottom),
        ("classic", 1320, 940, .classic, .dark, .automatic)
    ] {
        prefs.set(layout.rawValue, forKey: ReceiverDeskLayout.preferenceKey)
        prefs.set(appearance.rawValue, forKey: StudioAppearance.preferenceKey)
        prefs.set(dock.rawValue, forKey: StudioDock.preferenceKey)
        prefs.set(true, forKey: StudioPreference.controls)
        window.appearance = NSAppearance(named: appearance == .light ? .aqua : .darkAqua)
        let size = NSSize(width: width, height: height)
        window.setContentSize(size)
        try await Task.sleep(for: .milliseconds(240))
        host.layoutSubtreeIfNeeded()
        guard host.bounds.size == size, let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            throw SpectrumCheckError.stalled("\(label) \(name) expected \(size), got \(host.bounds.size)")
        }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]) else {
            throw SpectrumCheckError.stalled("Missing bitmap data")
        }
        try png.write(to: output.appendingPathComponent("kenwood-\(label)-\(name).png"))
    }
}

private func checkPacketWindow() throws {
    let now = Date(), radio = UUID()
    func packet(_ age: Double, id: UUID?, input: APRSReceiveSource.Kind = .kenwoodBluetooth) -> APRSPacket {
        APRSPacket(source: "N0CALL-1", destination: "APRS", path: [], body: ">Review",
                   time: now.addingTimeInterval(-age))!.received(on: .init(kind: input, radioID: id))
    }
    let retained = [packet(0, id: radio), packet(45, id: radio), packet(599, id: radio), packet(600, id: radio),
                    packet(-2, id: radio), packet(5, id: UUID()), packet(3, id: nil), packet(12, id: radio, input: .kenwoodUSB)]
    let window = StudioKenwoodPacketWindow(retained: retained, radioID: radio, now: now)
    guard window.recent.count == 3, window.stations == 1, window.counts.count == 40, window.counts.reduce(0, +) == 3,
          window.counts.first == 1, window.counts.last == 1 else {
        throw SpectrumCheckError.stalled("Packet activity mixed inputs, physical radios or time windows")
    }
}

@MainActor private func checkSpectrumRefresh() async throws {
    try checkPacketWindow()
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("KenwoodSpectrum-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let suite = "KenwoodSpectrum-\(UUID())", prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: folder) }
    let port = SerialPacketPort(id: "spectrum-qa", name: "Simulated TH-D74", path: "/dev/qa-only", isKenwood: true)
    let device = KenwoodAudioDevice(id: "spectrum-audio-qa", name: "Simulated USB AF", sampleRate: 48_000)
    let transport = TestKenwoodTransport(), input = FakeDeskAudio()
    let model = KenwoodDeskModel(discover: { [port] }, audioDevices: { [device] }, connect: { _, _ in transport },
        audioInput: { input }, permission: { true }, monitorAudio: false)
    let radio = PacketRadio()
    radio.usesAdapterStatus = false
    let link = BBLinkAPRSSession(transport: radio, preferences: prefs, startTimers: false,
                                 setupSettle: .zero, setupTimeout: .milliseconds(100))
    let service = MacKenwoodBluetoothAPRS(link: link, preferences: prefs, observesSleep: false)
    let session = RadioSession(radio: SpectrumSDR(), preferences: prefs,
        pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"), transmissionFolder: folder.appendingPathComponent("clips"),
        backgroundRadio: SpectrumSDR(), kenwoodBluetoothAPRS: service)
    prefs.set(true, forKey: "HasOpenedReceiverSetup")
    prefs.set(0, forKey: "KenwoodDeskListeningBand")
    prefs.set(port.id, forKey: "KenwoodDeskPort"); prefs.set(device.id, forKey: "KenwoodDeskAudio")
    await model.start(portID: port.id, audioID: device.id, listeningBand: .a)
    for _ in 0..<1000 where !model.listening { try await Task.sleep(for: .milliseconds(5)) }
    guard model.listening else { throw SpectrumCheckError.stalled("Simulated Kenwood did not start") }
    let view = ReceiverView(session: session, spaceWeatherAlerts: SpaceWeatherAlerts(), kenwood: model,
        usesKenwood: true, receiverSelector: AnyView(Text("Kenwood TH-D74")))
        .environment(\.kenwoodDeskInventory, .init(ports: [port], audioDevices: [device])).defaultAppStorage(prefs)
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
    churn.cancel()
    observation.cancel()
    input.emit((0..<2048).map { sin(2 * .pi * 3000 * Float($0) / 48_000) * 0.3 })
    try await capture("usb", window: window, prefs: prefs)
    let continuous = model.listening && model.listeningBand == .a
        && input.lock.withLock { input.started && !input.stopped && input.deviceID == device.id }
        && transport.lock.withLock { !transport.closed && transport.frequencies[0] == 144_390_000 }
    await model.stopAndWait()
    let report = "\(activeUpdates) audio/FFT publications in ~3 s, \(silentUpdates) silent publications in ~0.6 s"
    FileHandle.standardOutput.write(Data((report + "\n").utf8))
    guard continuous, activeUpdates >= 15, silentUpdates >= 3, finalLevel == -120 else {
        throw SpectrumCheckError.stalled(report)
    }
    print("PASS: Kenwood Desk keeps USB audio and control open through layout changes and 20 ms SDR updates, including silent audio")

    service.scan()
    service.connect(BBLinkDevice(id: radio.id, name: "TH-D74 QA"), allowTransmit: false)
    defer { service.stop() }
    for _ in 0..<200 where !link.radioConnected { try await Task.sleep(for: .milliseconds(10)) }
    guard link.radioConnected else { throw SpectrumCheckError.stalled("Simulated Bluetooth radio did not connect") }
    await link.packetSetup.read()
    for index in 1...5 {
        let packet = try APRSOutboundPacket.beacon(from: "N0RX-\(index)", path: "", latitude: 39.7,
            longitude: -105, symbol: "[", comment: "Simulated reception")
        radio.onEvent?(.bytes(KISSFrame.data(packet.ax25)))
    }
    let commands = radio.commands
    let bluetoothID = link.activitySessionID
    try await capture("aprs", window: window, prefs: prefs)
    window.contentView = nil; window.close()
    try await Task.sleep(for: .milliseconds(100))
    let traffic = StudioKenwoodPacketWindow(retained: link.history.recent, radioID: link.physicalRadioID, now: .now)
    guard service.active, link.radioConnected, link.activitySessionID == bluetoothID, link.packetSettings != nil,
          traffic.recent.count == 5, traffic.stations == 5, radio.commands == commands, radio.dataPackets == 0 else {
        throw SpectrumCheckError.stalled("Bluetooth session, packet history or command stream changed during presentation")
    }
    print("PASS: USB and APRS compact, wide, bottom and Classic captures. Bluetooth retained its connection through Desk closure with no additional commands.")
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
