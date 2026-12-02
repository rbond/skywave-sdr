import AppKit
import SwiftUI
@testable import SkywaveSDR

private enum HardwareFailure: Error { case check(String) }

@MainActor private final class SquelchReadUSB: RadioByteTransport {
    var onEvent: ((RadioByteEvent) -> Void)?
    private let transport: FerriteUSBTransport
    private let allowsLevelTest: Bool
    init(_ port: SerialPacketPort, allowsLevelTest: Bool = false) {
        self.allowsLevelTest = allowsLevelTest
        transport = FerriteUSBTransport(port: port)
        transport.onEvent = { [weak self] in self?.onEvent?($0) }
    }
    func connect() { transport.connect() }
    func disconnect(completion: @escaping () -> Void) { transport.disconnect(completion:completion) }
    func write(_ bytes: [UInt8], completion: @escaping (Bool) -> Void) {
        var decoder = FerriteStreamDecoder()
        for frame in decoder.append(bytes) {
            switch frame.type {
            case 1,2,52: break
            case 22: precondition(frame.payload.count == 1 || (frame.payload.count == 2 && frame.payload[1] == 64))
            case 51: precondition(frame.payload == [0])
            case 50: precondition(frame.payload.isEmpty)
            case 48:
                precondition(frame.payload == [6,2] || frame.payload == [9,2] ||
                    (allowsLevelTest && (frame.payload == [129,1] || frame.payload == [129,255])),"Check cannot send any other key or adjustment")
            default: preconditionFailure("Read-only squelch check cannot tune, write records, adjust level or transmit")
            }
            print("SQUELCH READ request type=\(frame.type) sequence=\(frame.sequence)")
        }
        transport.write(bytes,completion:completion)
    }
}

@MainActor private final class TracedAudioUSB: RadioByteTransport {
    var onEvent: ((RadioByteEvent) -> Void)?
    private let transport: FerriteUSBTransport
    private var decoder = FerriteStreamDecoder()
    private var sawBytes = false
    init(_ port: SerialPacketPort) {
        transport = FerriteUSBTransport(port: port)
        transport.onEvent = { [weak self] event in
            guard let self else { return }
            if case .bytes(let bytes) = event {
                if !self.sawBytes { print("USB first bytes: \(bytes.count)"); self.sawBytes = true }
                for frame in self.decoder.append(bytes) where frame.type != 0x57 {
                    self.sawValidReply = true
                    print("USB REPLY type=\(frame.type) seq=\(frame.sequence) status=\(frame.payload.first.map(String.init) ?? "missing")")
                }
                if !bytes.isEmpty, !self.sawValidReply {
                    print("USB framing: bytes=\(bytes.count) delimiters=\(bytes.filter { $0 == 0 }.count) KISS-delimiters=\(bytes.filter { $0 == 192 }.count) rejected=\(self.decoder.rejected)")
                }
            }
            self.onEvent?(event)
        }
    }
    private var sawValidReply = false
    func connect() { transport.connect() }
    func disconnect(completion: @escaping () -> Void) { transport.disconnect(completion: completion) }
    func changeCableBaud(_ rate: Int, completion: @escaping (Bool) -> Void) {
        transport.changeCableBaud(rate) { success in print("USB host baud \(rate): \(success)"); completion(success) }
    }
    func write(_ bytes: [UInt8], completion: @escaping (Bool) -> Void) {
        var decoder = FerriteStreamDecoder()
        for frame in decoder.append(bytes) {
            precondition([1,2,52,32,86].contains(frame.type), "Audio hardware check cannot retune or transmit")
            print("USB REQUEST type=\(frame.type) seq=\(frame.sequence)")
        }
        transport.write(bytes, completion: completion)
    }
}

/// Only protocol metadata is printed: no payload, PIN, coordinates or identity.
@MainActor private final class TracedBLE: RadioByteTransport {
    var onEvent: ((RadioByteEvent) -> Void)?
    private let transport: FerriteBLETransport
    private var decoder = FerriteStreamDecoder()
    init(_ endpoint: RadioEndpoint) {
        transport = FerriteBLETransport(identifier: String(endpoint.id.dropFirst(4)))
        transport.onEvent = { [weak self] event in
            guard let self else { return }
            if case .bytes(let bytes) = event {
                for frame in self.decoder.append(bytes) {
                    print("BLE REPLY type=\(frame.type) seq=\(frame.sequence) status=\(frame.payload.first.map(String.init) ?? "missing") bytes=\(frame.payload.count)")
                }
            }
            self.onEvent?(event)
        }
    }
    func connect() { transport.connect() }
    func disconnect(completion: @escaping () -> Void) { transport.disconnect(completion: completion) }
    func write(_ bytes: [UInt8], completion: @escaping (Bool) -> Void) {
        var wire = FerriteStreamDecoder()
        for frame in wire.append(bytes) {
            precondition([1,2,52].contains(frame.type), "Read-only BLE diagnostic cannot send settings, authentication or RF")
            print("BLE REQUEST type=\(frame.type) seq=\(frame.sequence) bytes=\(frame.payload.count)")
        }
        transport.write(bytes, completion: completion)
    }
}

@MainActor private func checkBluetoothOnly(_ hub: FerriteRadioHub) async throws {
    hub.makeBluetooth = { TracedBLE($0) }
    hub.scanBluetooth()
    try await waitUntil("BLE scan", seconds: 18) { !hub.bluetooth.scanning }
    let candidates = hub.candidates.filter { $0.kind == .bluetoothLE }
    guard candidates.count == 1, let endpoint = candidates.first else { throw HardwareFailure.check("Need exactly one BLE serial candidate; found \(candidates.count). Nothing opened.") }
    hub.connect(endpoint)
    try await waitUntil("BLE handshake", seconds: 15) { [.live,.failed,.pin].contains(hub.sessions[endpoint.id]?.phase ?? .stopped) }
    guard let session = hub.sessions[endpoint.id] else { throw HardwareFailure.check("No BLE session") }
    print("BLE RESULT phase=\(session.phase.rawValue) issue=\(session.failure.map { String(describing: $0) } ?? "none") rejected=\(session.rejectedFrames)")
    if session.phase == .live {
        print("BLE PASS: compatible firmware, identity verified and three live slots. No settings, authentication or RF sent.")
    }
    hub.stop(endpoint.id)
    try await waitUntil("BLE close") { !session.active }
}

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
    var supportsCommands = true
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
        case 1: payload = [0, 1, 240, 1] + version + [1, supportsCommands ? 6 : 2, 1, 1, 0, 0, 0, 0]
        case 2: payload = [0] + version + [0, 0, 0, 0, 0, 0, 0, 0, 0, 1] + Array(1...12) + [1, 1]
        case 52: payload = [0] + state
        case 22: payload = [0, 0, 0, 0, 0, 56, 248, 221, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        case 16:
            precondition(frame.payload == [5,0,0,0,0,200], "Only a dedicated APRS read is allowed in a layout check")
            var record = [UInt8](repeating: 0, count: 129)
            record[0] = 206; record[1] = 112; record[4] = 2; record[7] = 7; record[27] = 30; record[28] = 1
            payload = [0,129,0] + record
        case 49:
            precondition(supportsCommands, "User firmware cannot receive a line command")
            let value: String
            switch String(decoding: frame.payload, as: UTF8.self) {
            case "get 0 5 3": value = "0 5 3 APRS mode: Off"
            case "get 0 5 8": value = "0 5 8 KISS port: Bluetooth"
            case "get 0 9 2 3": value = "0 9 2 3 Cable port: Link"
            case "get 0 5 4": value = "0 5 4 APRS frequency: 144.390"
            default: preconditionFailure("A layout check must never change routing/settings")
            }
            payload = [0,0] + Array((value + "\n").utf8)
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
    try await render(FerriteAPRSSetupView(hub: hub, radioID: radioID), name: "aprs-setup-read", size: .init(width: 690, height: 780), prefs: prefs, afterAppear: {
        connection.aprsSetup.read()
        try await waitUntil("APRS setup read") { !connection.aprsSetup.busy }
        guard connection.aprsSetup.snapshot != nil else { throw HardwareFailure.check(connection.aprsSetup.result ?? "Missing APRS snapshot") }
    })
    try await render(FerriteAPRSSetupView(hub: hub, radioID: radioID), name: "aprs-setup-review", size: .init(width: 690, height: 780), prefs: prefs, afterAppear: {
        connection.aprsSetup.prepare(.settings(try FerriteAPRSInput(mhz: "144.800", power: 1)))
        try await waitUntil("APRS setup review") { !connection.aprsSetup.busy }
        guard connection.aprsSetup.review != nil else { throw HardwareFailure.check(connection.aprsSetup.result ?? "Missing APRS review") }
    })
    connection.aprsSetup.prepare(.settings(try FerriteAPRSInput(mhz: "144.800", power: 1)))
    try await waitUntil("Frozen APRS preview") { !connection.aprsSetup.busy }
    guard let aprsReview = connection.aprsSetup.review else { throw HardwareFailure.check("Missing frozen APRS preview") }
    try await render(FerriteAPRSReviewView(model: connection.aprsSetup, review: aprsReview), name: "aprs-setup-frozen-review", size: .init(width: 550, height: 650), prefs: prefs)
    connection.aprsSetup.cancelReview()
    hub.stopAll()
    wire.supportsCommands = false; hub.connect(endpoint)
    guard let basicSession = hub.sessions[endpoint.id], basicSession.phase == .live else { throw HardwareFailure.check("User firmware handshake") }
    try await render(FerriteAPRSSetupView(hub: hub, radioID: radioID), name: "aprs-setup-user-firmware", size: .init(width: 690, height: 780), prefs: prefs, afterAppear: {
        basicSession.aprsSetup.read()
        try await waitUntil("User firmware record read") { !basicSession.aprsSetup.busy }
        guard basicSession.aprsSetup.recordReadback != nil, basicSession.aprsSetup.snapshot == nil else { throw HardwareFailure.check("Basic APRS read must not guess routing") }
    })
    guard basicSession.phase == .live, hub.registry.leases.count == 1 else { throw HardwareFailure.check("Rendering changed connection ownership") }
    print("PASS: production Radtel card, reviewed tuner and compact/wide Desk bounds; simulated reads only, no physical radio opened.")
}

@MainActor private func runHardware() async throws {
    if CommandLine.arguments.contains("--simulated-tuning-layout") { try await runSimulatedTuningLayout(); return }
    let suite = "FerriteHardware.\(UUID())", prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let hub = FerriteRadioHub(defaults: prefs)
    defer { hub.stopAll() }
    if CommandLine.arguments.contains("--bluetooth-only") { try await checkBluetoothOnly(hub); return }
    FerriteMacDiscovery.refresh(hub)
    if CommandLine.arguments.contains("--squelch-read") || CommandLine.arguments.contains("--squelch-test") {
        let ports = SerialPacketPort.discover()
        hub.makeUSB = { endpoint in
            guard let port = ports.first(where: { "usb:\($0.id)" == endpoint.id }) else { return nil }
            return SquelchReadUSB(port, allowsLevelTest:CommandLine.arguments.contains("--squelch-test"))
        }
    }
    if CommandLine.arguments.contains("--cable-audio") {
        let ports = SerialPacketPort.discover()
        hub.makeUSB = { endpoint in
            guard let port = ports.first(where: { "usb:\($0.id)" == endpoint.id }) else { return nil }
            return TracedAudioUSB(port)
        }
    }
    let cables = hub.candidates.filter { $0.kind == .usbSerial }
    guard cables.count == 1, let usb = cables.first else { throw HardwareFailure.check("Expected one CH340 programming-cable candidate") }
    hub.connect(usb)
    try await waitUntil("USB read-only session did not reach live") { hub.sessions[usb.id]?.phase == .live || hub.sessions[usb.id]?.phase == .failed }
    guard let usbSession = hub.sessions[usb.id], usbSession.phase == .live, let state = usbSession.state,
          let radioID = hub.radio(for: usb.id)?.id else { throw HardwareFailure.check(hub.sessions[usb.id]?.status ?? "USB identification") }
    print("USB PASS: \(usbSession.identity?.firmware ?? "unknown"), verified 96-bit identity, three slots, battery \(state.batteryPercent)%.")
    if CommandLine.arguments.contains("--squelch-read") || CommandLine.arguments.contains("--squelch-test") {
        guard let slot = state.slots.first(where: { $0.channel == 65535 && $0.flags & 0xB3 == 0 && FerriteReceiveMode(rawValue:$0.mode) != nil }) else { throw HardwareFailure.check("No free VFO band for squelch read") }
        let reading = try await usbSession.readSquelch(slot:slot.id)
        print("SQUELCH READ PASS: band \(reading.input.slotLabel), level \(reading.level); Quick/Squelch read and returned to Home. Identity, tuning, mode and active band verified unchanged. No level adjustment, recording, audio or RF.")
        if CommandLine.arguments.contains("--squelch-test") {
            let original = reading.level, testLevel = original == 9 ? 8 : original+1
            print("SQUELCH REVIEW: band \(reading.input.slotLabel), \(original) -> \(testLevel), then a fresh read/review to restore \(original); no RF.")
            try await usbSession.applySquelch(.init(reading:reading,level:testLevel))
            let changed = try await usbSession.readSquelch(slot:slot.id)
            guard changed.level == testLevel else { throw HardwareFailure.check("Adjusted squelch level not independently read back") }
            print("SQUELCH APPLY PASS: independently read level \(testLevel); original active band restored.")
            // This is the second, planned test change, only after the first was
            // verified. An uncertain first write throws; it is never rolled back.
            try await usbSession.applySquelch(.init(reading:changed,level:original))
            let restored = try await usbSession.readSquelch(slot:slot.id)
            guard restored.level == original, restored.fingerprint == reading.fingerprint else { throw HardwareFailure.check("Original squelch and active band restoration not independently verified") }
            print("SQUELCH RESTORE PASS: independently read original level \(original); original active band/tuning verified and Home restored. No RF, audio or recording.")
        }
        hub.stop(usb.id); try await waitUntil("Squelch USB close") { !usbSession.active }
        return
    }
    if CommandLine.arguments.contains("--cable-audio") {
        let audio = RadtelCableAudio(radioID: radioID, hub: hub, monitor: false)
        audio.start()
        try await waitUntil("USB cable audio negotiation", seconds: 15) { !audio.starting }
        guard audio.active, usbSession.cableAudioActive, usbSession.cableBaud == 230_400 else { throw HardwareFailure.check(audio.status) }
        print("AUDIO NEGOTIATION PASS: native USB descriptor, 230400 baud, standard 12 kHz mono mu-law; no playback, recording, RF or tuning writes.")
        try await Task.sleep(for: .seconds(8))
        print("AUDIO OBSERVATION: \(audio.sampleFrames) samples / \(audio.blocks) blocks, \(audio.missingSequences) missing sequence numbers, \(audio.rejectedSequences) duplicate/out-of-order frames, keep-alive/data observed \(audio.lastFrameAt != nil).")
        await audio.stopAndWait()
        guard usbSession.phase == .live, usbSession.cableBaud == 115_200, !usbSession.cableAudioActive else { throw HardwareFailure.check("USB rate/audio restoration was not verified") }
        print("AUDIO STOP PASS: AUDIO off, USB restored/proved at 115200 and identity/live state verified on the same descriptor.")
        hub.stop(usb.id); try await waitUntil("Audio USB close") { !usbSession.active }
        print("AUDIO CLOSE PASS: USB closed; no Bluetooth connection was opened or changed.")
        return
    }
    if CommandLine.arguments.contains("--read-aprs-record") {
        usbSession.aprsSetup.read()
        try await waitUntil("APRS record read did not finish", seconds: 20) { !usbSession.aprsSetup.busy }
        guard let basic = usbSession.aprsSetup.recordReadback else { throw HardwareFailure.check(usbSession.aprsSetup.result ?? "APRS record unavailable") }
        let commands = usbSession.hello?.supportsLineCommands == true
        guard commands || usbSession.aprsSetup.snapshot == nil else { throw HardwareFailure.check("Basic read fabricated command routing") }
        print("APRS RECORD PASS: \(basic.record.bytes.count) bytes; line commands \(commands ? "advertised" : "absent"); read complete; no settings/routing changes or RF sent.")
        hub.stop(usb.id)
        try await waitUntil("APRS read USB close") { !usbSession.active }
        print("APRS USB STOP PASS: descriptor closed; Bluetooth was not opened or changed.")
        return
    }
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
