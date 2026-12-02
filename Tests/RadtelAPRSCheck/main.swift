import AppKit
import Darwin
import SwiftUI
@testable import SkywaveSDR

private final class PacketWire: SerialPacketTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [[UInt8]] = []
    private var failing = false
    private var hold = false
    private var closing = false
    private var closed = false
    private var writes = 0
    let releaseClose = DispatchSemaphore(value: 0)
    var closeStarted: Bool { lock.withLock { closing } }
    var didClose: Bool { lock.withLock { closed } }
    var writeCount: Int { lock.withLock { writes } }
    func inject(_ bytes: [UInt8]) { lock.withLock { queue.append(bytes) } }
    func fail() { lock.withLock { failing = true } }
    func holdClosing() { lock.withLock { hold = true } }
    func read() throws -> [UInt8]? {
        usleep(2_000)
        return try lock.withLock {
            if failing { throw SerialPacketError.unavailable }
            return queue.isEmpty ? nil : queue.removeFirst()
        }
    }
    func write(_ bytes: [UInt8]) throws { lock.withLock { writes += 1 } }
    func close() {
        let wait = lock.withLock { closing = true; return hold }
        if wait { releaseClose.wait() }
        lock.withLock { closed = true }
    }
}

private final class Connector: @unchecked Sendable {
    let lock = NSLock()
    private var calls = 0
    let wire: PacketWire
    var count: Int { lock.withLock { calls } }
    init(_ wire: PacketWire) { self.wire = wire }
    func open(_ port: SerialPacketPort, _ baud: Int, _ writable: Bool) -> any SerialPacketTransport {
        precondition(baud == 115_200 && !writable && port.usbVendorID == 0x1A86)
        lock.withLock { calls += 1 }; return wire
    }
}

@MainActor private final class LinkProbe: RadioByteTransport {
    var onEvent: ((RadioByteEvent) -> Void)?
    var opens = 0
    var writes = 0
    func connect() { opens += 1; onEvent?(.opened) }
    func write(_ bytes: [UInt8], completion: @escaping (Bool) -> Void) { writes += 1; completion(true) }
    func disconnect(completion: @escaping () -> Void) { completion() }
}

final class PseudoTerminal {
    var master: Int32 = -1
    let port: SerialPacketPort
    init() throws {
        var slave: Int32 = -1
        var name = [CChar](repeating: 0, count: 256)
        precondition(openpty(&master, &slave, &name, nil, nil) == 0)
        Darwin.close(slave); _ = fcntl(master, F_SETFL, O_NONBLOCK)
        let path = String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        port = .init(id: "simulated-native-cable", name: "Simulated CH340", path: path, isKenwood: false, usbVendorID: 0x1A86)
    }
    func send(_ bytes: [UInt8]) {
        precondition(bytes.withUnsafeBytes { Darwin.write(master, $0.baseAddress, $0.count) } == bytes.count)
    }
    var hasOutput: Bool {
        var state = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
        return poll(&state, 1, 50) > 0 && state.revents & Int16(POLLIN) != 0
    }
    deinit { if master >= 0 { Darwin.close(master) } }
}

private func frame(_ body: String, source: String = "N0CAR", path: Bool = false, command: UInt8 = 0) -> [UInt8] {
    func address(_ call: String, flags: UInt8) -> [UInt8] {
        Array(call.padding(toLength: 6, withPad: " ", startingAt: 0).utf8).map { $0 << 1 } + [flags]
    }
    let ax25 = address("APRS", flags: 0x60) + address(source, flags: path ? 0x60 : 0x61)
        + (path ? address("WIDE1", flags: 0xE3) : []) + [3, 0xF0] + Array(body.utf8)
    return [0xC0] + ([command] + ax25).flatMap { byte -> [UInt8] in
        switch byte { case 0xC0: [0xDB, 0xDC]; case 0xDB: [0xDB, 0xDD]; default: [byte] }
    } + [0xC0]
}

@MainActor private func wait(_ label: String, _ condition: () -> Bool) async throws {
    for _ in 0..<800 { if condition() { return }; try await Task.sleep(for: .milliseconds(5)) }
    preconditionFailure("Timed out: \(label)")
}

@MainActor func render<V: View>(_ view: V, _ name: String, _ size: NSSize, _ prefs: UserDefaults) async throws {
    let host = NSHostingView(rootView: view.defaultAppStorage(prefs).preferredColorScheme(.dark))
    host.frame = .init(origin: .zero, size: size)
    let window = NSWindow(contentRect: host.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false; window.contentView = host; window.alphaValue = 0
    window.appearance = NSAppearance(named: .darkAqua); window.orderFront(nil)
    try await Task.sleep(for: .milliseconds(250))
    window.setContentSize(size); host.layoutSubtreeIfNeeded()
    precondition(host.bounds.size == size, "\(name): changed layout bounds")
    window.displayIfNeeded()
    let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds)!
    host.cacheDisplay(in: host.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: ".build/radtel-aprs/\(name).png"))
    window.close()
}

@_cdecl("radtel_aprs_check_main") func radtelAPRSCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false
        Task { @MainActor in
            do {
                var checks = 0
                func check(_ result: @autoclosure () -> Bool, _ label: String) { checks += 1; precondition(result(), label) }
                let suite = "RadtelAPRSQA.\(UUID())", prefs = UserDefaults(suiteName: suite)!
                defer { prefs.removePersistentDomain(forName: suite) }
                prefs.set(true, forKey: "HasOpenedReceiverSetup"); prefs.set("N0USER", forKey: "aprsStationCallsign")
                let hub = FerriteRadioHub(defaults: prefs)
                let port = SerialPacketPort(id: "simulated-cable", name: "Simulated CH340", path: "/no-physical-device", isKenwood: false, usbVendorID: 0x1A86)
                let endpoint = RadioEndpoint(id: "usb:\(port.id)", kind: .usbSerial, label: "Simulated cable")
                let identity = "0102030405060708090a0b0c"
                let id = try hub.registry.identify(endpoint: endpoint, driver: .ferrite, identity: identity,
                    name: "Radtel RT-950 Pro", firmware: "v0.9.8", evidence: .reportedHardware)
                hub.updateCandidates([endpoint], kind: .usbSerial)
                let legacySuite = "RadtelAPRSQALegacy.\(UUID())", legacyPrefs = UserDefaults(suiteName: legacySuite)!
                defer { legacyPrefs.removePersistentDomain(forName: legacySuite) }
                var legacyJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(hub.inventory)) as! [String: Any]
                var legacyRadios = legacyJSON["radios"] as! [[String: Any]]
                legacyRadios[0].removeValue(forKey: "evidence"); legacyJSON["radios"] = legacyRadios
                legacyPrefs.set(try JSONSerialization.data(withJSONObject: legacyJSON), forKey: "PhysicalRadioInventory.v1")
                let legacyHub = FerriteRadioHub(defaults: legacyPrefs)
                let legacyReceiver = RadtelAPRS(radioID: id, hub: legacyHub, preferences: legacyPrefs, discover: { [port] })
                check(legacyHub.radios.first?.evidence == nil && legacyReceiver.startBlocker(endpointID: endpoint.id) == nil,
                    "Earlier Link-verified inventory works without the optional evidence field")
                var invalid = legacyHub.radios[0]
                invalid.hardwareIdentity = String(repeating: "0", count: 24)
                check(!invalid.hasFerriteHardwareIdentity, "Zero hardware identity is not legacy proof")
                invalid = legacyHub.radios[0]; invalid.endpoints = [.init(id: endpoint.id, kind: .usbSerial, label: "Radtel")]
                check(!invalid.hasFerriteHardwareIdentity, "A cable name without a reported matching key is not proof")
                let upgradedID = try legacyHub.registry.identify(endpoint: endpoint, driver: .ferrite, identity: identity,
                    name: "Radtel RT-950 Pro", evidence: .reportedHardware)
                check(upgradedID == id && legacyHub.radios.first?.evidence == .reportedHardware,
                    "A fresh INFO read promotes evidence while preserving the saved radio UUID")
                let wire = PacketWire(), connector = Connector(wire)
                let linkProbe = LinkProbe()
                hub.makeUSB = { _ in linkProbe }
                let receiver = RadtelAPRS(radioID: id, hub: hub, preferences: prefs, discover: { [port] }, connect: { connector.open($0, $1, $2) })
                let setup = receiver.packetSetupSummary
                check(setup.frequencyHz == nil && setup.modem == nil && setup.readAt == nil && setup.stationText == "N0USER",
                      "Radtel KISS summary exposes the app station but cannot invent radio RF settings")
                let manager = RadtelAPRSManager(hub: hub, preferences: prefs, receiverFactory: { _ in receiver })
                check(manager.receiver(for: id) === receiver, "Manager shares one receiver")
                receiver.start(endpointID: endpoint.id, confirmsCableAndKISS: false)
                check(!receiver.active && connector.count == 0, "Manual KISS/cable confirmation required")
                let owner = try hub.registry.acquire(endpointID: endpoint.id, driver: .ferrite, access: .observation)
                receiver.start(endpointID: endpoint.id, confirmsCableAndKISS: true)
                check(!receiver.active && connector.count == 0, "USB Link owner cannot be interrupted")
                hub.registry.release(owner)
                receiver.start(endpointID: endpoint.id, confirmsCableAndKISS: true)
                try await wait("KISS opened") { receiver.connected }
                check(connector.count == 1 && hub.packetActivities[endpoint.id]?.connected == true, "Owns and reports USB")
                wire.inject([0xC0, 1, 2, 3, 0xC0])
                try await wait("Invalid serial bytes") { receiver.byteCount > 0 }
                let quiet = RadioDiagnosticReport(snapshot: hub.diagnosticSnapshot(endpoint), symptom: .packets)
                check(quiet.checks.first { $0.id == "packets" }?.state == .waiting && receiver.packetCount == 0, "Serial bytes alone do not prove valid packets")
                hub.connect(endpoint)
                check(hub.sessions[endpoint.id] == nil, "Connect & Read cannot probe KISS endpoint")
                hub.connectUSBLinkAfterModeChange(endpoint)
                check(linkProbe.opens == 0 && linkProbe.writes == 0 && hub.usbKISSSelected(endpoint), "Return-to-Link cannot override an active APRS owner")
                let ble = RadioEndpoint(id: "ble:simulated", kind: .bluetoothLE, label: "Simulated BLE")
                _ = try hub.registry.identify(endpoint: ble, driver: .ferrite, identity: identity,
                    name: "Radtel RT-950 Pro", evidence: .reportedHardware)
                let bleLease = try hub.registry.acquire(endpointID: ble.id, driver: .ferrite, access: .observation)
                check(hub.registry.leases.count == 2, "Independent BLE observation allowed")
                let position = frame("!3939.38N/10459.00W>USB station", path: true)
                for split in 0...position.count {
                    var parser = APRSPacketInput(source: .radtel)
                    let decoded = parser.append(Array(position.prefix(split)), at: .now) + parser.append(Array(position.dropFirst(split)), at: .now)
                    check(decoded.count == 1 && decoded[0].path == ["WIDE1-1*"] && decoded[0].position != nil, "Fragmented AX.25 path and coordinates")
                }
                var parser = APRSPacketInput(source: .radtel)
                check(parser.append(frame("bad", command: 1) + frame("wrong port", command: 0x10) + [0xC0, 0, 0xDB, 1, 0xC0], at: .now).isEmpty, "Reject control, unsupported port and broken escape")
                check(parser.append([0xC0, 0] + Array(repeating: 1, count: 4096) + [0xC0] + position, at: .now).count == 1, "Oversize frame resynchronizes")
                for byte in position { wire.inject([byte]) }
                wire.inject(frame(":N0USER   :USB hello{001"))
                wire.inject(frame("T#001,001,002,003,004,005,10101010"))
                wire.inject(frame(":BLN1     :USB bulletin"))
                try await wait("Four packets") { receiver.packetCount == 4 }
                check(receiver.tools.history.recent.count == 4 && receiver.inbox.records.contains { $0.text == "USB hello" }, "History and receive-only messages")
                let data = APRSDataSnapshot(packets: receiver.tools.history.recent)
                check(data.telemetry.count == 1 && data.bulletins.count == 1, "Existing telemetry and bulletins decode actual packets")
                let report = RadioDiagnosticReport(snapshot: hub.diagnosticSnapshot(endpoint), symptom: .packets)
                check(report.checks.first { $0.id == "packets" }?.state == .passed, "Fresh valid packet evidence")
                check(report.checks.first { $0.id == "identity" }?.state == .unknown && report.checks.first { $0.id == "state" }?.state == .unavailable, "KISS never claims current identity/state")
                check(!report.text().contains(identity) && !report.text().contains("USB hello") && !report.text().contains(port.path), "Private identity, path and payload excluded")
                receiver.tools.toggleFavorite("N0CAR"); receiver.tools.flushHistory()
                let restored = RadtelAPRS(radioID: id, hub: hub, preferences: prefs, discover: { [port] }, connect: { connector.open($0, $1, $2) })
                check(restored.tools.history.recent.count == 4 && restored.tools.favorites.contains("N0CAR") && restored.packetCount == 0, "Per-radio archive is not live evidence")
                let otherEndpoint = RadioEndpoint(id: "usb:other", kind: .usbSerial, label: "Other simulated cable")
                let otherID = try hub.registry.identify(endpoint: otherEndpoint, driver: .ferrite, identity: "1112131415161718191a1b1c",
                    name: "Other Radtel", evidence: .reportedHardware)
                let other = RadtelAPRS(radioID: otherID, hub: hub, preferences: prefs, discover: { [port] }, connect: { connector.open($0, $1, $2) })
                check(other.tools.history.recent.isEmpty && other.inbox.records.isEmpty && other.tools.favorites.isEmpty, "Physical radios have separate archives/inboxes/favorites")
                check(other.startBlocker(endpointID: endpoint.id) != nil, "A different radio cannot use this cached cable association")
                let route = APRSMessageRoute()
                route.open("N0CAR", origin: .radtel, radioID: id)
                check(route.origin == .radtel && route.radioID == id, "Notification routes include physical radio")

                let folder = URL(fileURLWithPath: ".build/radtel-aprs/layout-data")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let session = RadioSession(radio: QuietSDR(), preferences: prefs, pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"), transmissionFolder: folder.appendingPathComponent("clips"), backgroundRadio: QuietSDR())
                for size in [NSSize(width: 900, height: 680), NSSize(width: 1320, height: 900)] {
                    try await render(ReceiverView(session: session, spaceWeatherAlerts: SpaceWeatherAlerts(), kenwood: KenwoodDeskModel(), usesKenwood: false,
                        receiverSelector: AnyView(Text("Radtel RT-950 Pro")), readOnlyRadioPanel: AnyView(RadtelDeskPanel(hub: hub, radioID: id, aprs: manager)),
                        radioStatusBar: AnyView(RadtelDeskStatusBar(radioID: id, hub: hub, aprs: manager)), radtelAPRS: manager),
                        "desk-\(Int(size.width))", size, prefs)
                }
                try await render(RadtelAPRSContent(session: session, receiver: receiver), "map", .init(width: 1000, height: 650), prefs)
                try await render(FerriteRadioPanel(hub: hub, refreshUSB: {}, openAPRS: { _ in }), "setup-kiss-active", .init(width: 690, height: 720), prefs)
                try await render(APRSLocalToolsView(session: session, source: .radtel, panel: .messages, radtel: receiver), "messages", .init(width: 720, height: 700), prefs)
                check(wire.writeCount == 0 && receiver.connected, "Rendering and tools never write or stop reception")
                wire.holdClosing(); receiver.stop()
                try await wait("Close began") { wire.closeStarted }
                wire.inject(position)
                check(receiver.phase == .stopping && hub.registry.blocker(endpointID: endpoint.id, driver: .ferrite, access: .observation) != nil, "Lease held through underlying close")
                check(receiver.packetCount == 4 && !receiver.tools.isReceiving, "Late bytes cannot update stopped session")
                wire.releaseClose.signal(); await receiver.stopAndWait()
                check(wire.didClose && !receiver.active && hub.packetActivities[endpoint.id] == nil, "Close releases packet owner")
                check(hub.registry.leases.count == 1 && hub.registry.leases[0].id == bleLease, "BLE observation unaffected by USB stop")
                check(hub.usbKISSSelected(endpoint), "Stopping reception retains a last-selected KISS hint")
                let reopenedHub = FerriteRadioHub(defaults: prefs)
                check(reopenedHub.usbKISSSelected(endpoint) && reopenedHub.packetActivities.isEmpty, "Reopened setup distinguishes saved mode selection from active ownership")
                hub.connect(endpoint)
                check(linkProbe.opens == 0, "Ordinary Connect & Read cannot probe last-selected KISS after Stop")
                try await render(FerriteRadioPanel(hub: hub, refreshUSB: {}, openAPRS: { _ in }), "setup-kiss-stopped", .init(width: 690, height: 720), prefs)
                hub.connectUSBLinkAfterModeChange(endpoint)
                check(linkProbe.opens == 1 && linkProbe.writes == 1 && hub.usbKISSSelected(endpoint), "Explicit return attempts only Link and retains hint pending valid INFO")
                hub.stop(endpoint.id)
                hub.registry.release(bleLease)

                let broken = PacketWire(), brokenConnector = Connector(broken)
                let failed = RadtelAPRS(radioID: id, hub: hub, preferences: prefs, discover: { [port] }, connect: { brokenConnector.open($0, $1, $2) })
                failed.start(endpointID: endpoint.id, confirmsCableAndKISS: true)
                try await wait("Failure receiver opened") { failed.connected }
                broken.fail(); try await wait("Failure closed") { !failed.active }
                try await Task.sleep(for: .milliseconds(100))
                check(failed.phase == .attention && broken.didClose && brokenConnector.count == 1 && hub.registry.leases.isEmpty, "Disconnect closes and never auto-reconnects")
                check(broken.writeCount == 0 && wire.writeCount == 0, "No setup, ACK, data or PTT writes")

                let terminal = try PseudoTerminal(), nativeEndpoint = RadioEndpoint(id: "usb:\(terminal.port.id)", kind: .usbSerial, label: "Native PTY cable")
                let nativeID = try hub.registry.identify(endpoint: nativeEndpoint, driver: .ferrite, identity: "2122232425262728292a2b2c",
                    name: "Native simulated Radtel", evidence: .reportedHardware)
                let native = RadtelAPRS(radioID: nativeID, hub: hub, preferences: prefs, discover: { [port = terminal.port] in [port] })
                native.start(endpointID: nativeEndpoint.id, confirmsCableAndKISS: true)
                try await wait("Native transport open") { native.connected }
                terminal.send(position + frame(":N0USER   :native message{002"))
                try await wait("Native packets") { native.packetCount == 2 }
                check(!terminal.hasOutput, "Real receive-only serial driver emits no bytes, including automatic ACKs")
                await native.stopAndWait()
                check(hub.registry.leases.isEmpty, "Native descriptor closed before ownership release")
                _ = try hub.registry.identify(endpoint: endpoint, driver: .ferrite, identity: "3132333435363738393a3b3c",
                    name: "Different radio on the moved cable", evidence: .reportedHardware)
                check(!hub.usbKISSSelected(endpoint), "A moved cable does not transfer its old radio’s KISS hint to another radio")
                checks += try await checkReviewedRadtelBeacons()
                checks += try await checkRadtelMessages()
                checks += try await checkRadtelBluetooth()
                checks += try await checkRadtelPhonePolicy()
                checks += try await checkRadtelRelay(macSession: session)
                print("PASS: \(checks) Radtel USB/Bluetooth APRS checks; two-way messages/ACKs/retries, reviewed beacons, native PTY read/write isolation, identity/ownership, BLE disconnects/coexistence, archives, tools, diagnostics and compact/wide Desk layouts. No physical radio opened or RF transmitted.")
                finished = true
            } catch { preconditionFailure("Radtel APRS check failed: \(error)") }
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return 0
    }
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
    func snapshot() -> RadioSnapshot { .init(status: "Simulated SDR", running: false) }
}
