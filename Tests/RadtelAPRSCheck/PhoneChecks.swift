import Foundation
@testable import SkywaveSDR

@MainActor private final class PhonePacketWire: RadioByteTransport {
    var onEvent: ((RadioByteEvent) -> Void)?
    var frames: [[UInt8]] = []
    var opens = 0
    var closes = 0
    var holdWrite = false
    var completion: ((Bool) -> Void)?
    func connect() { opens += 1; onEvent?(.opened) }
    func write(_ bytes: [UInt8], completion: @escaping (Bool) -> Void) {
        frames.append(bytes)
        if holdWrite { self.completion = completion } else { completion(true) }
    }
    func disconnect(completion: @escaping () -> Void) { closes += 1; completion() }
    func finishWrite(_ success: Bool) { let callback = completion; completion = nil; callback?(success) }
}

@MainActor func checkRadtelPhonePolicy() async throws -> Int {
    var checks = checkRadtelTrip()
    func check(_ condition: @autoclosure () -> Bool, _ label: String) { checks += 1; precondition(condition(), label) }
    func wait(_ label: String, _ condition: () -> Bool) async throws {
        for _ in 0..<800 { if condition() { return }; try await Task.sleep(for: .milliseconds(5)) }
        preconditionFailure("Phone packet policy timed out: \(label)")
    }
    let suite = "RadtelPhoneQA.\(UUID())", prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let hub = FerriteRadioHub(defaults: prefs)
    let endpoint = RadioEndpoint(id: "ble:\(UUID())", kind: .bluetoothLE, label: "Phone Radtel")
    let id = try hub.registry.identify(endpoint: endpoint, driver: .ferrite, identity: "8182838485868788898a8b8c", name: "Radtel", evidence: .reportedHardware)
    let wire = PhonePacketWire()
    var foreground = true
    let model = RadtelAPRS(radioID: id, hub: hub, preferences: prefs, makeBluetooth: { _ in wire },
        isForeground: { foreground }, requiresForegroundTransmit: true,
        messageRetryDelays: [.milliseconds(120), .milliseconds(120)], packetWriteInterval: .milliseconds(150))
    model.beaconDraft = .init(callsign: "N0USER-9", path: "", latitude: "33.5", longitude: "-84.5")
    let manager = RadtelAPRSManager(hub: hub, preferences: prefs, receiverFactory: { _ in model })
    check(manager.tripReceiver(defaults: prefs) == nil && manager.receivers.isEmpty, "A cold CarPlay launch cannot create a session")
    _ = manager.receiver(for: id)
    model.start(endpointID: endpoint.id, confirmsCableAndKISS: true, allowBeaconTransmit: true, allowMessageTransmit: true)
    try await wait("Open") { model.connected }
    check(wire.frames.isEmpty && model.requiresForegroundTransmit && model.beaconTransmitEnabled && model.messageTransmitEnabled && !model.automaticAcknowledgements, "Phone shares core KISS session with explicit TX permissions and no startup bytes")
    let position = try APRSOutboundPacket.beacon(from: "N0PEER-7", path: "", latitude: 33.4, longitude: -84.4, symbol: ">", comment: "Phone")
    wire.onEvent?(.bytes(KISSFrame.data(position.ax25)))
    check(model.packetCount == 1 && model.tools.history.stations["N0PEER-7"]?.position != nil, "Notification callback updates actual shared packet history synchronously without a polling tick")
    check(manager.tripReceiver(defaults: prefs) === model && model.tripRadio.trip(options: .init(), now: .now)?.pins.first?.id == "N0PEER-7",
          "Trip map reads the verified receiver and actual BLE packet")

    checks += try await checkTripSelection(manager: manager, defaults: prefs)

    // The phone's one-fix button imports provenance, not just coordinate text.
    // Keep this on the real Radtel BLE beacon path with synthetic GPS only.
    let phoneFix = try APRSPositionFix(source: .device, provider: "this-device", latitude: 34.125,
        longitude: -84.625, timestamp: .now, receivedAt: .now, accuracy: 8)
    model.cancelBeaconOperation(); model.navigation.importSnapshot(phoneFix)
    check(model.beaconDraft.latitude == phoneFix.latitudeText && model.beaconDraft.longitude == phoneFix.longitudeText
          && model.navigation.source == .device && !model.navigation.tracking && !model.navigation.armed && wire.frames.isEmpty,
          "One iPhone fix fills Radtel coordinates with source/age/accuracy, without tracking, arming or RF")
    model.reviewBeacon()
    let phonePacket = try model.beaconDraft.packet(messagingCapable: true)
    check(model.beaconPreview?.position == phoneFix && model.beaconPreview?.packet.ax25 == phonePacket.ax25
          && wire.frames.isEmpty, "One-shot review freezes the iPhone GPS position and exact packet without transmitting")
    model.reviewMovementSession()
    check(model.navigation.preview == nil && !model.navigation.armed, "One iPhone GPS snapshot cannot arm live movement beaconing")
    let stale = try APRSPositionFix(source: .device, provider: "this-device", latitude: phoneFix.latitude,
        longitude: phoneFix.longitude, timestamp: Date.now.addingTimeInterval(-121), receivedAt: .now, accuracy: 8)
    model.navigation.importSnapshot(stale); model.reviewBeacon()
    check(model.beaconPreview == nil && model.beaconBlocker != nil && wire.frames.isEmpty,
          "An unchanged iPhone position older than two minutes cannot be reviewed or sent")
    let inaccurate = try APRSPositionFix(source: .device, provider: "this-device", latitude: phoneFix.latitude,
        longitude: phoneFix.longitude, timestamp: .now, receivedAt: .now, accuracy: 1_001)
    model.navigation.importSnapshot(inaccurate); model.reviewBeacon()
    check(model.beaconPreview == nil && model.beaconBlocker != nil && wire.frames.isEmpty,
          "An iPhone fix worse than one kilometre cannot be reviewed or sent")
    model.navigation.importSnapshot(phoneFix)
    model.reviewBeacon(); let interruptedReview = model.beaconPreview!.id
    model.setAutomaticAcknowledgements(true)
    let message = try APRSOutboundPacket.message(from: "N0USER-9", to: "N0PEER-7", path: "", text: "Before background", identifier: "PHONE")
    let oldSender = model.messageSender()!
    foreground = false; model.setForeground(false)
    check(model.connected && model.active && !model.beaconTransmitEnabled && !model.messageTransmitEnabled && !model.automaticAcknowledgements, "Backgrounding keeps settled reception while revoking all phone RF permissions")
    check(model.tripRadio.trip(options: .init(), now: .now)?.pins.count == 1 && wire.opens == 1 && wire.frames.isEmpty,
          "Reading the map in the background uses the same connection without sending")
    check(model.beaconPreview == nil && model.messageSender() == nil, "Backgrounding invalidates reviewed beacon and message sender")
    model.setBeaconAccess(true); model.setMessageAccess(true); model.setAutomaticAcknowledgements(true)
    check(!model.beaconTransmitEnabled && !model.messageTransmitEnabled && !model.automaticAcknowledgements, "Background code cannot rearm phone transmit permissions")
    model.transmitBeacon(interruptedReview, confirmsRadioSettings: true)
    do { try await oldSender(message.ax25); preconditionFailure("Background sender accepted") } catch { checks += 1 }
    check(wire.frames.isEmpty, "No reviewed or stale sender can transmit in background")
    let incoming = try APRSOutboundPacket.message(from: "N0PEER-7", to: "N0USER-9", path: "", text: "While locked", identifier: "LOCK1")
    let framed = KISSFrame.data(incoming.ax25)
    wire.onEvent?(.bytes(Array(framed.prefix(9))))
    check(model.packetCount == 1, "Background fragmentation waits for complete KISS frame")
    wire.onEvent?(.bytes(Array(framed.dropFirst(9))))
    check(model.packetCount == 2 && model.inbox.records.first?.text == "While locked" && wire.frames.isEmpty, "Background BLE callback receives message immediately without sending an automatic ACK")
    let reopened = RadtelAPRS(radioID: id, hub: hub, preferences: prefs, isForeground: { true }, requiresForegroundTransmit: true)
    check(reopened.tools.history.recent.count == 2 && reopened.inbox.records.first?.text == "While locked" && !reopened.active, "Background packet/history persistence does not depend on a delayed task or restore a connection")
    foreground = true; model.setForeground(true)
    check(model.connected && !model.messageTransmitEnabled && !model.beaconTransmitEnabled && !model.automaticAcknowledgements, "Returning to foreground never rearms RF permissions")
    model.setBeaconAccess(true); model.reviewBeacon(); let frozen = model.beaconPreview!
    model.transmitBeacon(frozen.id, confirmsRadioSettings: true)
    try await wait("Reviewed phone beacon") { model.beaconHandoffs == 1 }
    check(wire.frames == [KISSFrame.data(frozen.packet.ax25)] && model.beaconResult?.contains("unconfirmed") == true, "Phone uses exact shared single-use beacon packet and transport-only receipt")
    model.setMessageAccess(true)
    let queued = try model.inbox.sendMessage(from: "N0USER-9", to: "N0PEER-7", path: "", text: "Queued before lock", send: model.messageSender()!)
    try await wait("Queued phone send") { model.messageSending }
    foreground = false; model.setForeground(false)
    check(model.connected && !model.messageSending && model.inbox.records.first { $0.id == queued }?.delivery == .cancelled, "Backgrounding cancels a paced queued frame and retries without disconnecting reception")
    try await Task.sleep(for: .milliseconds(200))
    check(wire.frames.count == 1 && model.active && wire.opens == 1, "No delayed RF, retry, reconnect or connection fallback follows background cancellation")
    foreground = true; model.setForeground(true); model.setMessageAccess(true); model.setAutomaticAcknowledgements(true)
    let toACK = try APRSOutboundPacket.message(from: "N0PEER-7", to: "N0USER-9", path: "", text: "Foreground ACK", identifier: "ACK01")
    wire.onEvent?(.bytes(KISSFrame.data(toACK.ax25)))
    try await wait("Foreground ACK") { model.acknowledgementHandoffs == 1 }
    check(model.packetCount == 3 && wire.frames.count == 2, "Explicitly re-enabled foreground auto ACK uses the shared engine")
    model.setAutomaticAcknowledgements(false)
    let sent = try model.inbox.sendMessage(from: "N0USER-9", to: "N0PEER-7", path: "", text: "Phone to Kenwood", send: model.messageSender()!)
    try await wait("Phone message") { model.messageHandoffs == 1 }
    let record = model.inbox.records.first { $0.id == sent }!
    let ack = try APRSOutboundPacket.acknowledgement(from: "N0PEER-7", to: "N0USER-9", path: "", identifier: record.identifier!)
    wire.onEvent?(.bytes(KISSFrame.data(ack.ax25)))
    check(model.inbox.records.first { $0.id == sent }?.delivery == .acknowledged, "Incoming notification matches peer ACK and cancels phone message retries immediately")
    await model.stopAndWait()
    check(!model.active && hub.registry.leases.isEmpty && wire.closes == 1, "Phone Stop closes Bluetooth and releases control/observation owners")
    check(manager.tripReceiver(defaults: prefs) == nil && model.tripRadio.trip(options: .init(), now: .now) == nil, "Stop retires the map")
    foreground = false; model.setForeground(false)
    model.start(endpointID: endpoint.id, confirmsCableAndKISS: true)
    check(!model.active && wire.opens == 1, "Phone cannot initiate a new connection while backgrounded")

    // A foreground write already in progress must close on backgrounding; no
    // retry is allowed if only part of the BLE frame may have been accepted.
    foreground = true; model.setForeground(true)
    model.start(endpointID: endpoint.id, confirmsCableAndKISS: true, allowMessageTransmit: true)
    try await wait("Second phone connection") { model.connected }
    check(model.tripRadio.trip(options: .init(), now: .now)?.pins.isEmpty == true, "Restart cannot reuse the previous trip's positions")
    wire.holdWrite = true
    _ = try model.inbox.sendMessage(from: "N0USER-9", to: "N0PEER-7", path: "", text: "Interrupted", send: model.messageSender()!)
    try await wait("In-progress write") { wire.completion != nil }
    foreground = false; model.setForeground(false)
    check(model.phase == .stopping && hub.registry.leases.count == 2, "Background interruption retains ownership during a started BLE write")
    wire.finishWrite(false); try await wait("Interrupted close") { !model.active }
    check(model.beaconRecoveryRequired && !model.inbox.hasPending && hub.registry.leases.isEmpty, "Failed interrupted phone write requires shared radio recovery and cannot retry")

    let startupWire = PhonePacketWire(), startup = RadtelBLEPacketConnection(transport: startupWire, writable: false)
    var ready = false, delivered: [[UInt8]] = []
    startup.consumeBytes = { bytes in guard ready else { return false }; delivered.append(bytes); return true }
    try await startup.open()
    startupWire.onEvent?(.bytes([1]))
    ready = true; startupWire.onEvent?(.bytes([2]))
    check(delivered.isEmpty, "New direct-delivery notifications cannot overtake queued startup bytes")
    _ = try startup.read(); startupWire.onEvent?(.bytes([3])); _ = try startup.read(); _ = try startup.read()
    check(delivered == [[1], [2], [3]], "Queued-to-direct transition preserves exact byte order without an async handoff gap")
    startupWire.onEvent?(.bytes([4]))
    check(delivered == [[1], [2], [3], [4]], "Settled reception resumes synchronous notification delivery")
    await startup.close()
    return checks
}
