import AppKit
import Darwin
import SwiftUI
@testable import SkywaveSDR

@MainActor private final class PacketBLE: RadioByteTransport {
    var onEvent: ((RadioByteEvent) -> Void)?
    var opened = 0
    var closed = 0
    var frames: [[UInt8]] = []
    var automaticOpen = true
    var holdWrite = false
    var holdClose = false
    var pendingWrite: ((Bool) -> Void)?
    var pendingClose: (() -> Void)?
    func connect() { opened += 1; if automaticOpen { onEvent?(.opened) } }
    func write(_ bytes: [UInt8], completion: @escaping (Bool) -> Void) {
        frames.append(bytes)
        if holdWrite { pendingWrite = completion } else { completion(true) }
    }
    func disconnect(completion: @escaping () -> Void) {
        closed += 1
        if holdClose { pendingClose = completion } else { completion() }
    }
    func finishWrite(_ success: Bool) { let callback = pendingWrite; pendingWrite = nil; callback?(success) }
    func finishClose() { let callback = pendingClose; pendingClose = nil; callback?() }
    func lose() { onEvent?(.closed); finishWrite(false) }
}

@MainActor private final class PacketBLEFactory {
    var channels: [PacketBLE] = []
    func make(_ endpoint: RadioEndpoint) -> any RadioByteTransport {
        precondition(endpoint.kind == .bluetoothLE)
        let value = PacketBLE(); channels.append(value); return value
    }
    var last: PacketBLE { channels.last! }
}

private final class ReadOnlySwitchUSB: SerialPacketTransport, @unchecked Sendable {
    func read() throws -> [UInt8]? { usleep(2_000); return nil }
    func write(_ bytes: [UInt8]) throws { preconditionFailure("Read-only transport switch attempted a write") }
    func close() {}
}

@MainActor func checkRadtelBluetooth() async throws -> Int {
    var checks = 0
    func check(_ condition: @autoclosure () -> Bool, _ label: String) { checks += 1; precondition(condition(), label) }
    func wait(_ label: String, _ condition: () -> Bool) async throws {
        for _ in 0..<800 { if condition() { return }; try await Task.sleep(for: .milliseconds(5)) }
        preconditionFailure("Bluetooth check timed out: \(label)")
    }
    let suite = "RadtelBluetoothQA.\(UUID())", prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let hub = FerriteRadioHub(defaults: prefs)
    let identity = "7172737475767778797a7b7c"
    let ble = RadioEndpoint(id: "ble:\(UUID())", kind: .bluetoothLE, label: "Verified BLE")
    let id = try hub.registry.identify(endpoint: ble, driver: .ferrite, identity: identity, name: "Radtel", evidence: .reportedHardware)
    let cable = SerialPacketPort(id: "bt-qa-cable", name: "CH340", path: "/no-physical-radio", isKenwood: false, usbVendorID: 0x1A86)
    let usb = RadioEndpoint(id: "usb:\(cable.id)", kind: .usbSerial, label: "Verified cable")
    let usbID = try hub.registry.identify(endpoint: usb, driver: .ferrite, identity: identity, name: "Radtel", evidence: .reportedHardware)
    hub.updateCandidates([ble], kind: .bluetoothLE)
    hub.updateCandidates([usb], kind: .usbSerial)
    let factory = PacketBLEFactory()
    let model = RadtelAPRS(radioID: id, hub: hub, preferences: prefs, discover: { [cable] },
        connect: { _, _, writable in precondition(!writable); return ReadOnlySwitchUSB() },
        makeBluetooth: { factory.make($0) }, isForeground: { true },
        messageRetryDelays: [.milliseconds(160), .milliseconds(160)], packetWriteInterval: .milliseconds(10))
    model.beaconDraft = .init(callsign: "N0USER-9", path: "", latitude: "33.5", longitude: "-84.5", comment: "BLE beacon")
    check(usbID == id && model.packetEndpoints.count == 2, "USB and Bluetooth remain one physical radio with two connection options")
    check(APRSInputSource(rawValue: "radtelUSB") == .radtel && APRSInputSource.radtel.supportsTransmission, "Saved USB source preference migrates to combined Radtel tools without reset")
    model.start(endpointID: "ble:\(UUID())", confirmsCableAndKISS: true)
    check(factory.channels.isEmpty && !model.active, "An unverified BLE candidate cannot open KISS")
    let bleOwner = try hub.registry.acquire(endpointID: ble.id, driver: .ferrite, access: .observation)
    model.start(endpointID: ble.id, confirmsCableAndKISS: true)
    check(factory.channels.isEmpty && !model.active, "Existing Bluetooth Link owner prevents a second packet connection")
    hub.registry.release(bleOwner)
    model.start(endpointID: ble.id, confirmsCableAndKISS: false)
    check(factory.channels.isEmpty, "Manual radio and KISS-port confirmation required")

    // The other transport's state session stays independent.
    var usbOwner = try hub.registry.acquire(endpointID: usb.id, driver: .ferrite, access: .observation)
    model.start(endpointID: ble.id, confirmsCableAndKISS: true)
    try await wait("Bluetooth open") { model.connected }
    let receiveWire = factory.last
    check(model.usesBluetooth && model.transportLabel == "Bluetooth" && receiveWire.frames.isEmpty, "Read-only BLE opens notifications with no Link, PIN, mode or keepalive writes")
    check(hub.packetActivities[ble.id]?.connected == true && hub.packetActivities[usb.id] == nil && hub.kissSelected(ble), "KISS activity and saved mode hint are attached to Bluetooth endpoint only")
    model.setBeaconAccess(true); model.setMessageAccess(true); model.setAutomaticAcknowledgements(true)
    check(!model.beaconWriteCapable && !model.beaconTransmitEnabled && model.messageSender() == nil && !model.automaticAcknowledgements, "Read-only BLE cannot be upgraded to transmit")
    let position = try APRSOutboundPacket.beacon(from: "N0PEER-7", path: "WIDE1-1", latitude: 33.4, longitude: -84.4, symbol: ">", comment: "BT receive")
    let frame = KISSFrame.data(position.ax25)
    receiveWire.onEvent?(.bytes(Array(frame.prefix(8))))
    try await Task.sleep(for: .milliseconds(30))
    check(model.packetCount == 0, "Fragmented BLE notification is held until a complete KISS frame")
    receiveWire.onEvent?(.bytes(Array(frame.dropFirst(8))))
    try await wait("BLE position") { model.packetCount == 1 }
    check(model.tools.history.stations["N0PEER-7"]?.position != nil && receiveWire.frames.isEmpty, "BLE AX.25 uses existing map/history with no RF writes")
    check(model.tools.history.recent.first?.receivedVia == .init(kind: .radtelBluetooth, radioID: id)
          && model.tools.history.stations["N0PEER-7"]?.lastRFHeardAt != nil,
          "Production BLE receive boundary records physical-radio provenance and RF freshness")
    let message = try APRSOutboundPacket.message(from: "N0PEER-7", to: "N0USER-9", path: "", text: "Bluetooth message", identifier: "BT001")
    receiveWire.onEvent?(.bytes(KISSFrame.data(message.ax25)))
    try await wait("BLE message") { model.packetCount == 2 }
    check(model.inbox.records.first?.text == "Bluetooth message" && receiveWire.frames.isEmpty, "Receive-only BLE receives messages without ACK")
    receiveWire.onEvent?(.bytes([0xC0, 0x10] + position.ax25 + [0xC0]))
    try await Task.sleep(for: .milliseconds(30))
    check(model.packetCount == 2, "Unsupported KISS port is rejected over BLE as over USB")
    let snapshot = hub.diagnosticSnapshot(ble)
    let report = RadioDiagnosticReport(snapshot: snapshot, symptom: .packets)
    check(snapshot.connection == .ferriteBluetooth && snapshot.activity == .packets && snapshot.packetCount == 2, "Diagnostics capture Bluetooth packet owner rather than stale Link state")
    check(report.checks.contains { $0.id == "ownership" && $0.state == .passed } && report.checks.contains { $0.id == "identity" && $0.state == .unknown }, "Diagnostics distinguish actual ownership from historical identity")
    check(!report.checks.contains { $0.detail.contains("USB KISS APRS session holds") }, "Bluetooth diagnostics are not labelled as USB")
    let second = RadtelAPRS(radioID: id, hub: hub, preferences: prefs, discover: { [cable] })
    hub.registry.release(usbOwner)
    check(second.startBlocker(endpointID: usb.id)?.contains("already has an APRS") == true, "A second packet session on a free endpoint is blocked for the same radio")
    usbOwner = try hub.registry.acquire(endpointID: usb.id, driver: .ferrite, access: .observation)
    try await render(RadtelAPRSContent(session: RadioSession(radio: EmptyBluetoothSDR(), preferences: prefs), receiver: model), "bluetooth-map", .init(width: 1050, height: 760), prefs)
    try await render(RadtelBeaconView(receiver: model), "bluetooth-beacon", .init(width: 320, height: 720), prefs)
    try await render(FerriteRadioPanel(hub: hub, refreshUSB: {}, openAPRS: { _ in }), "bluetooth-setup-owned", .init(width: 690, height: 760), prefs)
    try await render(RadtelAPRSHealthView(receiver: model), "bluetooth-health", .init(width: 700, height: 740), prefs)
    check(receiveWire.frames.isEmpty && receiveWire.opened == 1, "Viewing map, tools, setup and diagnostics adds no connections or writes")

    // Remote loss immediately cancels permissions, retains the endpoint until
    // actual close, ignores old callbacks and never reconnects/falls back.
    receiveWire.holdClose = true
    let staleEvent = receiveWire.onEvent
    receiveWire.lose()
    try await wait("Disconnect closing") { receiveWire.pendingClose != nil }
    check(model.phase == .stopping && model.active && !model.connected && !model.tools.isReceiving, "Disconnect is explicit while OS closure is pending")
    check(hub.registry.leases.count == 2 && hub.packetActivities[ble.id]?.stopping == true, "Ownership remains held through Bluetooth close confirmation")
    staleEvent?(.bytes(frame)); staleEvent?(.opened)
    model.start(endpointID: usb.id, confirmsCableAndKISS: true)
    try await Task.sleep(for: .milliseconds(30))
    check(model.packetCount == 2 && factory.channels.count == 1, "Late notifications cannot update history, reopen or trigger USB fallback")
    receiveWire.finishClose(); try await wait("Loss closed") { !model.active }
    check(model.phase == .attention && hub.packetActivities[ble.id] == nil && hub.registry.leases.map(\.id) == [usbOwner], "Confirmed Bluetooth close releases only its owner; independent USB remains")
    hub.registry.release(usbOwner)
    check(hub.kissSelected(ble) && FerriteRadioHub(defaults: prefs).kissSelected(ble), "Stopped Bluetooth KISS hint persists across app launch")
    var linkOpens = 0
    hub.makeBluetooth = { _ in linkOpens += 1; return PacketBLE() }
    hub.connect(ble)
    check(linkOpens == 0, "Ordinary Connect & Read cannot probe a last-selected Bluetooth KISS endpoint")
    hub.connectLinkAfterModeChange(ble)
    check(linkOpens == 1 && hub.kissSelected(ble), "Explicit return-to-Link permits one normal read but keeps hint until verified INFO")
    hub.stop(ble.id)

    model.start(endpointID: ble.id, confirmsCableAndKISS: true, allowBeaconTransmit: true, allowMessageTransmit: true)
    try await wait("BLE TX open") { model.connected }
    let wire = factory.last
    check(factory.channels.count == 2 && wire.frames.isEmpty && model.messageSender() != nil && !model.automaticAcknowledgements, "Manual restart opens a new BLE connection; TX opt-ins are separate and no startup frame is sent")
    model.reviewBeacon(); let review = model.beaconPreview!
    model.transmitBeacon(review.id, confirmsRadioSettings: true)
    try await wait("BLE beacon") { model.beaconHandoffs == 1 }
    check(wire.frames == [KISSFrame.data(review.packet.ax25)] && model.beaconResult?.contains("Bluetooth") == true && model.beaconResult?.contains("unconfirmed") == true, "Reviewed BLE beacon uses frozen exact bytes and honest transport-only result")
    let sent = try model.inbox.sendMessage(from: "N0USER-9", to: "N0PEER-7", path: "", text: "Radtel BLE to Kenwood", send: model.messageSender()!)
    try await wait("BLE outgoing message") { model.messageHandoffs == 1 }
    let sentRecord = model.inbox.records.first { $0.id == sent }!
    let peerACK = try APRSOutboundPacket.acknowledgement(from: "N0PEER-7", to: "N0USER-9", path: "", identifier: sentRecord.identifier!)
    wire.onEvent?(.bytes(KISSFrame.data(peerACK.ax25)))
    try await wait("BLE peer ACK") { model.inbox.records.first { $0.id == sent }?.delivery == .acknowledged }
    check(wire.frames.count == 2, "Matching ACK received over BLE cancels shared retry engine")
    model.setAutomaticAcknowledgements(true)
    wire.onEvent?(.bytes(KISSFrame.data(message.ax25)))
    try await wait("BLE automatic ACK") { model.acknowledgementHandoffs == 1 }
    let response = try APRSOutboundPacket.acknowledgement(from: "N0USER-9", to: "N0PEER-7", path: "", identifier: "BT001")
    check(wire.frames.last == KISSFrame.data(response.ax25), "Opt-in BLE ACK uses shared validated exact address/ID")
    let txSnapshot = hub.diagnosticSnapshot(ble)
    check(txSnapshot.messageTransmitEnabled == true && txSnapshot.automaticAcknowledgements && txSnapshot.messageHandoffs == 1 && txSnapshot.acknowledgementHandoffs == 1, "Bluetooth diagnostics expose actual packet TX permissions and handoffs")
    let staleSender = model.messageSender()!
    await model.stopAndWait()
    check(!model.messageTransmitEnabled && !model.automaticAcknowledgements && !model.beaconTransmitEnabled && hub.registry.leases.isEmpty, "Stop revokes all transmit permissions and releases BLE owner")

    // USB and BLE share the same storage and model; a transport switch cannot
    // replay a review, sender, retry or received history as new traffic.
    model.start(endpointID: ble.id, confirmsCableAndKISS: true, allowMessageTransmit: true)
    try await wait("Reconnect context") { model.connected }
    do { try await staleSender(message.ax25); preconditionFailure("Stale BLE sender accepted") } catch { checks += 1 }
    check(model.beaconPreview == nil && !model.automaticAcknowledgements && model.tools.history.stations["N0PEER-7"] != nil, "Reconnect keeps history without old transmit grants")
    let failing = factory.last
    failing.holdWrite = true; failing.holdClose = true
    let uncertain = try model.inbox.sendMessage(from: "N0USER-9", to: "N0PEER-7", path: "", text: "Interrupted BLE write", send: model.messageSender()!)
    try await wait("BLE write held") { failing.pendingWrite != nil }
    check(hub.registry.leases.count == 2, "Physical radio control remains reserved during an asynchronous BLE write")
    failing.lose()
    try await wait("Failed write closing") { failing.pendingClose != nil }
    check(model.beaconRecoveryRequired && !model.messageTransmitEnabled && !model.inbox.hasPending, "Lost BLE during write latches common recovery and cancels retry/ACK work immediately")
    check(model.inbox.records.first { $0.id == uncertain }?.delivery != .waiting && failing.frames.count == 1, "Uncertain BLE write is never retried")
    failing.finishClose(); try await wait("Failed BLE closed") { !model.active }
    model.start(endpointID: ble.id, confirmsCableAndKISS: true, allowMessageTransmit: true)
    check(!model.active && factory.channels.count == 3, "Recovery prevents silently rearming on the next connection")
    model.acknowledgeBeaconRecovery()
    model.start(endpointID: ble.id, confirmsCableAndKISS: true)
    try await wait("Read-only restart after recovery") { model.connected }
    check(!model.messageTransmitEnabled && !model.beaconTransmitEnabled && !model.automaticAcknowledgements, "Recovery acknowledgement alone never enables transmit")
    await model.stopAndWait()

    model.start(endpointID: usb.id, confirmsCableAndKISS: true)
    try await wait("Switch to USB") { model.connected }
    check(!model.usesBluetooth && model.packetCount == 0 && model.tools.history.stations["N0PEER-7"] != nil && model.inbox.records.contains { $0.id == sent }, "Actual transport switch preserves physical-radio history/conversations and resets live counters")
    check(model.beaconPreview == nil && !model.messageTransmitEnabled && !model.automaticAcknowledgements, "Transport switch does not replay or rearm transmit grants")
    await model.stopAndWait()

    model.start(endpointID: ble.id, confirmsCableAndKISS: true, allowBeaconTransmit: true)
    try await wait("Stop during BLE write opened") { model.connected }
    let stopping = factory.last; stopping.holdWrite = true; stopping.holdClose = true
    model.reviewBeacon(); model.transmitBeacon(model.beaconPreview!.id, confirmsRadioSettings: true)
    try await wait("Stop during BLE write") { stopping.pendingWrite != nil }
    model.stop()
    check(model.phase == .stopping && hub.registry.leases.count == 2 && !model.beaconTransmitEnabled, "Stop revokes access but retains control/endpoint during an already-started asynchronous BLE write")
    stopping.finishWrite(true)
    try await wait("Stop waits for OS close") { stopping.pendingClose != nil }
    check(hub.registry.leases.count == 1 && model.beaconHandoffs == 1 && stopping.frames.count == 1, "Finished BLE write releases only control; endpoint remains reserved through close")
    stopping.finishClose(); await model.stopAndWait()
    check(hub.registry.leases.isEmpty && !model.beaconRecoveryRequired && !model.active, "Confirmed Stop finishes cleanly without replay or a false uncertain-write latch")

    // Opening cancellation, buffer bounds and stale events at the adapter edge.
    let delayed = PacketBLE(); delayed.automaticOpen = false; delayed.holdClose = true
    let connection = RadtelBLEPacketConnection(transport: delayed, writable: false, openTimeout: .milliseconds(60))
    do { try await connection.open(); preconditionFailure("Missing open did not time out") } catch { checks += 1 }
    let close = Task { await connection.close() }
    try await wait("Timeout close") { delayed.pendingClose != nil }
    delayed.onEvent?(.opened); delayed.finishClose(); await close.value
    check(delayed.frames.isEmpty && delayed.closed == 1, "Open timeout closes without a Link probe or other writes")
    let flood = PacketBLE(), bounded = RadtelBLEPacketConnection(transport: flood, writable: false)
    try await bounded.open()
    flood.onEvent?(.bytes([UInt8](repeating: 1, count: 65_537)))
    do { _ = try bounded.read(); preconditionFailure("Overflow was not rejected") } catch { checks += 1 }
    await bounded.close()
    check(flood.frames.isEmpty, "BLE notification overflow closes instead of allocating an unbounded queue")
    let readOnly = PacketBLE(), readOnlyConnection = RadtelBLEPacketConnection(transport: readOnly, writable: false)
    try await readOnlyConnection.open()
    do { try await readOnlyConnection.write(frame); preconditionFailure("Read-only BLE writer accepted data") } catch { checks += 1 }
    await readOnlyConnection.close()
    check(readOnly.frames.isEmpty, "Read-only enforcement exists below the packet model too")
    // Native CoreBluetooth transport's already-closed path must complete every
    // close callback without constructing a central manager or touching a radio.
    let nativeClosed = FerriteBLETransport(identifier: "invalid", waitsForConfirmedClose: true, maximumWriteBytes: 1_100)
    var failedOpen = false, closeCallbacks = 0
    nativeClosed.onEvent = { if case .closed = $0 { failedOpen = true } }
    nativeClosed.connect()
    nativeClosed.disconnect { closeCallbacks += 1 }
    nativeClosed.disconnect { closeCallbacks += 1 }
    nativeClosed.connect()
    check(failedOpen && closeCallbacks == 2, "Native invalid/already-closed BLE transport closes immediately and cannot reopen")
    return checks
}

private final class EmptyBluetoothSDR: ScanRadio, @unchecked Sendable {
    func discover() {}
    func start(device: UInt32, frequency: UInt32) {}
    func stop() {}
    func tune(_ frequency: UInt32) {}
    func tune(_ frequency: UInt32, mode: ReceiverMode?) {}
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int { 0 }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) { (144_390_000, .broadcastFM, 0, false) }
    func setMode(_ mode: ReceiverMode) {}
    func selectHDProgram(_ value: UInt32) {}
    func setScanMuted(_ value: Bool) {}
    func setForceMono(_ value: Bool) {}
    func setAudio(volume: Float, muted: Bool) {}
    func setAudioTap(epoch: Int, receive: @escaping @Sendable ([Float], Date) -> Void) {}
    func clearAudioTap() {}
    func snapshot() -> RadioSnapshot { .init(status: "Simulated SDR", running: false) }
}
