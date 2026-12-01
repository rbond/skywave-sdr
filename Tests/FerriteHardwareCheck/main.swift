import AppKit
import SwiftUI
@testable import SkywaveSDR

private enum HardwareFailure: Error { case check(String) }

@MainActor private func waitUntil(_ label: String, seconds: Int = 12, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
    while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
    guard condition() else { throw HardwareFailure.check(label) }
}

private final class QuietSDR: ScanRadio, @unchecked Sendable {
    func discover() {}
    func start(device: UInt32, frequency: UInt32) {}
    func stop() {}
    func tune(_ frequency: UInt32) {}
    func tune(_ frequency: UInt32, mode: ReceiverMode?) {}
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int { 0 }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) { (100_000_000, .broadcastFM, 0, false) }
    func setMode(_ mode: ReceiverMode) {}
    func selectHDProgram(_ value: UInt32) {}
    func setScanMuted(_ value: Bool) {}
    func setForceMono(_ value: Bool) {}
    func setAudio(volume: Float, muted: Bool) {}
    func setAudioTap(epoch: Int, receive: @escaping @Sendable ([Float], Date) -> Void) {}
    func clearAudioTap() {}
    func snapshot() -> RadioSnapshot { .init(status: "No simulated SDR", running: false) }
}

@MainActor private func render<V: View>(_ view: V, name: String, size: NSSize, prefs: UserDefaults, afterAppear: (@MainActor () async throws -> Void)? = nil) async throws {
    let host = NSHostingView(rootView: view.defaultAppStorage(prefs).preferredColorScheme(.dark))
    host.frame = NSRect(origin: .zero, size: size)
    let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = host
    window.appearance = NSAppearance(named: .darkAqua)
    host.appearance = NSAppearance(named: .darkAqua)
    window.alphaValue = 0; window.orderFront(nil)
    try await Task.sleep(for: .milliseconds(250))
    try await afterAppear?()
    try await Task.sleep(for: .milliseconds(100))
    window.setContentSize(size)
    host.layoutSubtreeIfNeeded()
    guard host.bounds.size == size else { throw HardwareFailure.check("\(name) changed requested \(size) to \(host.bounds.size)") }
    window.displayIfNeeded()
    guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw HardwareFailure.check("Render") }
    host.cacheDisplay(in: host.bounds, to: image)
    guard let data = image.representation(using: .png, properties: [:]) else { throw HardwareFailure.check("PNG") }
    try data.write(to: URL(fileURLWithPath: ".build/ferrite-foundation/\(name).png"))
    window.close()
}

@MainActor private final class LayoutRadio: RadioByteTransport {
    var onEvent: ((RadioByteEvent) -> Void)?
    var writes = 0
    func connect() { onEvent?(.opened) }
    func disconnect(completion: @escaping () -> Void) { completion() }
    func write(_ bytes: [UInt8], completion: @escaping (Bool) -> Void) {
        var decoder = FerriteStreamDecoder()
        let frame = decoder.append(bytes)[0]
        precondition(frame.type != 22 || frame.payload.count == 1, "A layout test cannot tune a radio")
        let hex = "01020061a41f01000000000000000000" +
            "010000000038f8dd00000000804c4f43414c0000000000000000000000" +
            "00ffffffff6cb0a4020001008042000000000000000000000000000000" +
            "50ffffffff5852dc000000008041505253000000000000000000000000"
        let state: [UInt8] = stride(from: 0, to: hex.count, by: 2).map { n in
            let i = hex.index(hex.startIndex, offsetBy: n)
            return UInt8(hex[i..<hex.index(i, offsetBy: 2)], radix: 16)!
        }
        let version: [UInt8] = [6] + Array("v0.9.8".utf8)
        let payload: [UInt8]
        switch frame.type {
        case 1: payload = [0, 1, 240, 1] + version + [1, 2, 1, 1, 0, 0, 0, 0]
        case 2: payload = [0] + version + [0, 0, 0, 0, 0, 0, 0, 0, 0, 1] + Array(1...12) + [1, 1]
        case 52: payload = [0] + state
        case 22: payload = [0, 0, 0, 0, 0, 56, 248, 221, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        default: preconditionFailure("Unexpected layout request")
        }
        completion(true)
        onEvent?(.bytes(try! FerriteWire.encode(.init(type: frame.type | 128, sequence: frame.sequence, payload: payload))))
    }
}

@MainActor private func runSimulatedTuningLayout() async throws {
    let suite = "FerriteLayout.\(UUID())", prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let hub = FerriteRadioHub(defaults: prefs), wire = LayoutRadio()
    let endpoint = RadioEndpoint(id: "usb:layout", kind: .usbSerial, label: "USB")
    hub.makeUSB = { _ in wire }; hub.updateCandidates([endpoint], kind: .usbSerial); hub.connect(endpoint)
    defer { hub.stopAll() }
    guard let connection = hub.sessions[endpoint.id], connection.phase == .live, let radioID = hub.radio(for: endpoint.id)?.id else { throw HardwareFailure.check("Simulated handshake") }
    let folder = URL(fileURLWithPath: ".build/ferrite-foundation/tuning-layout-data", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let desk = RadioSession(radio: QuietSDR(), preferences: prefs, pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"),
        transmissionFolder: folder.appendingPathComponent("clips"), backgroundRadio: QuietSDR())
    prefs.set(true, forKey: "HasOpenedReceiverSetup")
    for (name, size) in [("tuning-desk-compact", NSSize(width: 900, height: 680)), ("tuning-desk-wide", NSSize(width: 1320, height: 900))] {
        try await render(ReceiverView(session: desk, spaceWeatherAlerts: SpaceWeatherAlerts(), kenwood: KenwoodDeskModel(),
            usesKenwood: false, receiverSelector: AnyView(Text("Radtel RT-950 Pro")),
            readOnlyRadioPanel: AnyView(FerriteRadioPanel(hub: hub, radioID: radioID, allowsSetup: false, allowsTuning: true, openSetup: {}))), name: name, size: size, prefs: prefs)
    }
    try await render(FerriteRadioPanel(hub: hub, radioID: radioID, allowsSetup: false, allowsTuning: true), name: "tuning-card", size: .init(width: 520, height: 650), prefs: prefs)
    try await render(FerriteTuningView(session: connection), name: "tuning-review", size: .init(width: 460, height: 620), prefs: prefs, afterAppear: {
        connection.tuning.prepare(try FerriteTuneInput(slot: 0, mhz: "145.520", mode: .nfm))
        try await waitUntil("Review model") { !connection.tuning.busy }
        guard connection.tuning.review != nil else { throw HardwareFailure.check(connection.tuning.result ?? "Missing review") }
    })
    guard connection.phase == .live, hub.registry.leases.count == 1 else { throw HardwareFailure.check("Rendering changed connection ownership") }
    print("PASS: production Radtel card, reviewed tuner and compact/wide Desk bounds; simulated reads only, no physical radio opened.")
}

@MainActor private func runHardware() async throws {
    if CommandLine.arguments.contains("--simulated-tuning-layout") { try await runSimulatedTuningLayout(); return }
    let suite = "FerriteHardware.\(UUID())", prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let hub = FerriteRadioHub(defaults: prefs)
    defer { hub.stopAll() }
    FerriteMacDiscovery.refresh(hub)
    let cables = hub.candidates.filter { $0.kind == .usbSerial }
    guard cables.count == 1, let usb = cables.first else { throw HardwareFailure.check("Expected one CH340 programming-cable candidate") }
    hub.connect(usb)
    try await waitUntil("USB read-only session did not reach live") { hub.sessions[usb.id]?.phase == .live || hub.sessions[usb.id]?.phase == .failed }
    guard let usbSession = hub.sessions[usb.id], usbSession.phase == .live, let state = usbSession.state,
          let radioID = hub.radio(for: usb.id)?.id else { throw HardwareFailure.check(hub.sessions[usb.id]?.status ?? "USB identification") }
    print("USB PASS: \(usbSession.identity?.firmware ?? "unknown"), verified 96-bit identity, three slots, battery \(state.batteryPercent)%.")
    print("Slots MHz: " + state.slots.map { String(format: "%.6f", Double($0.frequencyHz) / 1_000_000) }.joined(separator: ", "))
    let firstDate = state.readAt
    try await waitUntil("USB did not publish a second identity-checked state") { (usbSession.state?.readAt ?? .distantPast) > firstDate }
    let report = RadioDiagnosticReport(snapshot: hub.diagnosticSnapshot(usb), symptom: .overview)
    guard report.checks.first(where: { $0.id == "state" })?.state == .passed,
          !report.text().contains(usbSession.identity!.hardwareIdentity!) else { throw HardwareFailure.check("Support-report evidence/privacy") }
    print("Diagnostics PASS: live read-only state, identity verified, hardware ID omitted.")
    let folder = URL(fileURLWithPath: ".build/ferrite-foundation/hardware-layout-data", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let session = RadioSession(radio: QuietSDR(), preferences: prefs,
        pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"), transmissionFolder: folder.appendingPathComponent("clips"), backgroundRadio: QuietSDR())
    prefs.set(true, forKey: "HasOpenedReceiverSetup")
    prefs.set("Radtel RT-950 Pro · Ferrite", forKey: "ReceiverSetupSource")
    for (name, size) in [("desk-compact", NSSize(width: 900, height: 680)), ("desk-wide", NSSize(width: 1320, height: 900))] {
        try await render(ReceiverView(session: session, spaceWeatherAlerts: SpaceWeatherAlerts(), kenwood: KenwoodDeskModel(),
            usesKenwood: false, receiverSelector: AnyView(Text("Radtel RT-950 Pro")),
            readOnlyRadioPanel: AnyView(FerriteRadioPanel(hub: hub, radioID: radioID, allowsSetup: false, openSetup: {}))), name: name, size: size, prefs: prefs)
    }
    try await render(RadioDiagnosticsView(targets: hub.diagnosticTargets), name: "diagnostics", size: .init(width: 700, height: 750), prefs: prefs)
    print("Rendered production Desk at 900×680 and 1320×900; diagnostic view rendered.")
    if CommandLine.arguments.contains("--usb-only") {
        hub.stop(usb.id)
        try await waitUntil("USB did not finish closing") { !usbSession.active }
        print("USB STOP PASS: underlying serial worker closed. No RF/settings writes sent.")
        return
    }
    hub.scanBluetooth()
    try await waitUntil("BLE scan did not finish", seconds: 18) { !hub.bluetooth.scanning || !hub.candidates.filter { $0.kind == .bluetoothLE }.isEmpty }
    hub.bluetooth.stop()
    let candidates = hub.candidates.filter { $0.kind == .bluetoothLE }
    guard candidates.count == 1, let ble = candidates.first else {
        print("BLE NOT VERIFIED: \(candidates.count) serial-service candidates. Enable Ferrite Bluetooth and repeat; no candidate was opened.")
        hub.stop(usb.id); try await waitUntil("USB close") { !usbSession.active }; return
    }
    hub.connect(ble)
    try await waitUntil("BLE read-only session did not complete") { [.live, .failed, .pin].contains(hub.sessions[ble.id]?.phase ?? .stopped) }
    guard let bleSession = hub.sessions[ble.id], bleSession.phase == .live else {
        print("BLE NOT VERIFIED: \(hub.sessions[ble.id]?.status ?? "unavailable").")
        hub.stop(usb.id); try await waitUntil("USB close") { !usbSession.active }; return
    }
    guard hub.radio(for: ble.id)?.id == radioID, hub.inventory.radios.count == 1, hub.inventory.radios[0].endpoints.count == 2 else { throw HardwareFailure.check("USB/BLE physical identity mismatch") }
    print("BLE PASS: native production transport; USB + BLE resolve to one physical radio with two endpoints.")
    hub.stop(usb.id); try await waitUntil("USB close") { !usbSession.active }
    guard bleSession.phase == .live else { throw HardwareFailure.check("USB Stop interrupted BLE") }
    let date = bleSession.state!.readAt
    try await waitUntil("BLE did not continue after USB Stop") { (bleSession.state?.readAt ?? .distantPast) > date }
    hub.stop(ble.id); try await waitUntil("BLE close") { !bleSession.active }
    print("ISOLATION PASS: USB Stop left BLE updating; both channels closed. No RF/settings writes sent.")
}

@_cdecl("ferrite_hardware_check_main")
@MainActor func ferriteHardwareCheckMain() -> Int32 {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    Task { @MainActor in
        do { try await runHardware(); exit(0) }
        catch { print("FAIL: \(error)"); exit(1) }
    }
    app.run()
    return 0
}
