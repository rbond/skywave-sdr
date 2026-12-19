import AppKit
import Foundation
@testable import SkywaveSDR

private final class RelayWire: SerialPacketTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var incoming: [[UInt8]] = []
    private var output: [[UInt8]] = []
    private var openCount = 0
    private var scans = 0
    var scanCount: Int { lock.withLock { scans } }
    private var attached = true
    func setCableAttached(_ value: Bool) { lock.withLock { attached = value } }
    func discover(_ port: SerialPacketPort) -> [SerialPacketPort] {
        lock.withLock { scans += 1; return attached ? [port] : [] }
    }
    var opens: Int { lock.withLock { openCount } }
    func open() { lock.withLock { openCount += 1 } }
    var frames: [[UInt8]] { lock.withLock { output } }
    func inject(_ bytes: [UInt8]) { lock.withLock { incoming.append(bytes) } }
    func read() throws -> [UInt8]? {
        usleep(2_000)
        return lock.withLock { incoming.isEmpty ? nil : incoming.removeFirst() }
    }
    func write(_ bytes: [UInt8]) throws { lock.withLock { output.append(bytes) } }
    func close() {}
}

@MainActor func checkRadtelRelay(macSession: RadioSession) async throws -> Int {
    var checks = 0
    func check(_ condition: @autoclosure () -> Bool, _ label: String) { checks += 1; precondition(condition(), label) }
    func wait(_ label: String, _ condition: () -> Bool) async throws {
        for _ in 0..<800 { if condition() { return }; try await Task.sleep(for: .milliseconds(5)) }
        preconditionFailure("Relay check timed out: \(label)")
    }
    func refused(_ label: String, _ action: () throws -> Void) {
        do { try action(); preconditionFailure(label) } catch { checks += 1 }
    }
    let suite = "RadtelRelayQA.\(UUID())", prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let hub = FerriteRadioHub(defaults: prefs)
    let port = SerialPacketPort(id: "relay-cable", name: "Simulated cable", path: "/no-physical-radio", isKenwood: false, usbVendorID: 0x1A86)
    let endpoint = RadioEndpoint(id: "usb:\(port.id)", kind: .usbSerial, label: "Simulated cable")
    // Fill the old wire limit with previous locations of an identical cable.
    // The current port and verified Bluetooth connection must still be offered.
    let identity = "6162636465666768696a6b6c"
    for index in 1...16 {
        let old = RadioEndpoint(id: "usb:old-\(index)", kind: .usbSerial, label: endpoint.label)
        try hub.registry.identify(endpoint: old, driver: .ferrite, identity: identity, name: "Radtel", evidence: .reportedHardware)
    }
    let id = try hub.registry.identify(endpoint: endpoint, driver: .ferrite, identity: identity, name: "Radtel", evidence: .reportedHardware)
    let bluetooth = RadioEndpoint(id: "ble:\(UUID().uuidString)", kind: .bluetoothLE, label: "Simulated Bluetooth")
    try hub.registry.identify(endpoint: bluetooth, driver: .ferrite, identity: identity, name: "Radtel", evidence: .reportedHardware)
    hub.prefer(endpoint, radioID: id)
    let wire = RelayWire()
    let receiver = RadtelAPRS(radioID: id, hub: hub, preferences: prefs, discover: { wire.discover(port) }, connect: { _, _, _ in wire.open(); return wire },
        isForeground: { true }, minimumBeaconInterval: 0, messageRetryDelays: [.seconds(30)], packetWriteInterval: .milliseconds(10))
    receiver.beaconDraft = .init(callsign: "N0USER-9", path: "", latitude: "", longitude: "")
    let manager = RadtelAPRSManager(hub: hub, preferences: prefs, receiverFactory: { _ in receiver })
    _ = manager.receiver(for: id)
    let relay = RadtelRemoteAPRS(manager: manager), owner = UUID(), other = UUID()
    for source in APRSInputSource.allCases {
        // Use exactly what @AppStorage's real enum picker persists, rather
        // than duplicating a routing implementation's string literal.
        prefs.set(source.rawValue, forKey: "aprsInputSource")
        check(relay.selected == (source == .radtel), "Real Mac APRS source picker routes only the selected Radtel source")
    }
    prefs.set(APRSInputSource.radtel.rawValue, forKey: "aprsInputSource"); prefs.set(id.uuidString, forKey: "radtelAPRSRadioID")
    let server = IPhoneRemoteServer(session: macSession, radtelRelay: relay)
    let before = wire.scanCount
    var state = relay.snapshot()
    check(wire.scanCount == before + 1, "The relay enumerates USB once for the entire inventory")
    let initial = state.radtel!.control!
    check(initial.visibleEndpoints(showSaved: false).map(\.id) == [endpoint.id, bluetooth.id] && initial.preferredEndpointID == endpoint.id,
          "Detected USB and verified Bluetooth appear before any saved ports")
    let all = initial.visibleEndpoints(showSaved: true)
    check(all.count == 16 && Set(all.map(\.label)).count == all.count && all.dropFirst(2).allSatisfy { $0.savedOnly == true && $0.blocker != nil && !$0.selectable },
          "Historical USB rows are distinct, blocked and bounded by the relay limit")
    let legacy = try JSONDecoder().decode(RemoteRadtelEndpoint.self, from: Data(#"{"id":"usb:legacy","label":"Cable","transport":"USB"}"#.utf8))
    check(legacy.savedOnly == nil && legacy.valid && legacy.selectable, "A previous Mac's endpoint decodes without the optional marker")
    var invalid = legacy
    invalid.savedOnly = true
    check(!invalid.valid && !invalid.selectable, "Saved USB requires a blocker for older clients")
    wire.setCableAttached(false)
    let unplugged = relay.snapshot().radtel!.control!
    check(unplugged.visibleEndpoints(showSaved: false).map(\.id) == [bluetooth.id] && unplugged.preferredEndpointID == nil,
          "Removing the preferred cable does not switch the review to Bluetooth")
    check(receiver.radio?.preferredEndpointID == endpoint.id && receiver.packetEndpoints.count == 18 && wire.opens == 0,
          "The relay preserves saved preferences and all USB locations without opening a connection")
    wire.setCableAttached(true)
    check(RemoteAPRSRelaySource.allCases == [.kenwood, .radtel, .aprsIS], "All APRS source options are independent of radio connection state")
    check(server.aprsSnapshot(source: .radtel, supportsRadtel: true).origin == "radtel" && !receiver.active && wire.opens == 0,
          "Stopped Radtel is available through the production server without opening an endpoint")
    prefs.set(APRSInputSource.kenwoodBluetooth.rawValue, forKey: "aprsInputSource")
    check(server.aprsSnapshot(source: .radtel, supportsRadtel: true).origin == "radtel", "Phone can explicitly view Radtel while Mac shows Kenwood")
    prefs.set(APRSInputSource.radtel.rawValue, forKey: "aprsInputSource")
    check(server.aprsSnapshot(source: .kenwood, supportsRadtel: true).origin != "radtel", "Another phone can view Kenwood while Mac shows Radtel")
    check(server.aprsSnapshot(source: .radtel, supportsRadtel: false).radtel == nil, "Older phones never receive an unsupported Radtel origin")
    check(relay.selected && state.valid && state.origin == "radtel" && !state.connected && wire.opens == 0, "Snapshot never opens a transport")
    prefs.set("kenwoodBluetooth", forKey: "aprsInputSource")
    receiver.start(endpointID: endpoint.id, confirmsCableAndKISS: true)
    try await wait("read only") { receiver.connected }
    wire.setCableAttached(false)
    state = relay.snapshot()
    check(state.radtel?.control?.visibleEndpoints(showSaved: false).first?.id == endpoint.id && receiver.connected && wire.opens == 1,
          "An active KISS session remains visible through a missing USB discovery result")
    wire.setCableAttached(true)
    check(relay.selected && state.radtel?.radioID == id, "Explicit Mac Start selects this radio for Through Mac, like Kenwood Connect")
    check(prefs.string(forKey: "aprsInputSource").flatMap(APRSInputSource.init(rawValue:)) == .radtel,
          "Mac Start saves a source the real APRS picker can decode")
    check(state.radtel?.setup.frequencyHz == nil && state.radtel?.setup.readAt == nil && state.packetConnection == nil, "Radtel relay never fabricates Kenwood/RF metadata")
    var draft = RemoteBeaconDraft(id: UUID(), latitude: 33.5, longitude: -84.5, symbol: "[", comment: "Phone", positionDescription: "Phone position", radtelContext: state.radtel!.context)
    refused("Cannot beacon through read-only descriptor") { _ = try relay.prepareBeacon(draft, owner: owner) }
    refused("Cannot message through read-only descriptor") { _ = try relay.prepareMessage(.init(id: UUID(), context: state.radtel!.context, recipient: "N0PEER-7", text: "Hello"), owner: owner) }
    await receiver.stopAndWait()
    receiver.start(endpointID: endpoint.id, confirmsCableAndKISS: true, allowBeaconTransmit: true, allowMessageTransmit: true)
    try await wait("writable") { receiver.connected }
    state = relay.snapshot(); draft.radtelContext = state.radtel!.context
    var choices: [UUID: RemoteAPRSRelaySource] = [owner: .radtel, other: .kenwood]
    relay.peerSelection = { choices[$0] }
    prefs.set(APRSInputSource.kenwoodBluetooth.rawValue, forKey: "aprsInputSource")
    state = relay.snapshot(); draft.radtelContext = state.radtel!.context
    check(!relay.selected && receiver.connected && wire.opens == 2, "Explicit phone choice leaves the Mac source and physical connection intact")
    refused("A phone viewing Kenwood cannot prepare a Radtel transmission") { _ = try relay.prepareBeacon(draft, owner: other) }
    let localDraft = receiver.beaconDraft
    let preview = try relay.prepareBeacon(draft, owner: owner)
    check(preview.valid && preview.tnc2.contains("N0USER-9>APRS") && receiver.beaconDraft == localDraft && receiver.beaconPreview == nil, "Phone position can be reviewed without a Mac coordinate or mutating the Mac draft/review")
    let stolen = await relay.sendBeacon(preview.token, owner: other)
    check(stolen.message.contains("Nothing was submitted") && wire.frames.isEmpty, "A second phone cannot consume the first phone's beacon")
    let result = await relay.sendBeacon(preview.token, owner: owner)
    check(result.message.contains("Beacon submitted") && wire.frames.count == 1 && receiver.beaconHandoffs == 1, "Single reviewed beacon uses the Mac's packet writer")
    _ = await relay.sendBeacon(preview.token, owner: owner)
    check(wire.frames.count == 1, "Duplicate beacon confirmation cannot resend")
    let stable = try relay.prepareBeacon(draft, owner: owner)
    prefs.set(APRSInputSource.radtel.rawValue, forKey: "aprsInputSource")
    relay.synchronize()
    check(relay.context == stable.radtelContext, "Mac panel changes preserve an explicitly selected phone radio's review context")
    choices[owner] = .kenwood; relay.forget(owner)
    _ = await relay.sendBeacon(stable.token, owner: owner)
    check(wire.frames.count == 1, "Changing the phone model consumes its previous radio review")
    choices[owner] = .radtel
    state = relay.snapshot(); draft.radtelContext = state.radtel!.context
    let old = try relay.prepareBeacon(draft, owner: owner)
    receiver.setBeaconAccess(false); receiver.setBeaconAccess(true)
    _ = await relay.sendBeacon(old.token, owner: owner)
    check(wire.frames.count == 1, "Beacon permission off/on invalidates phone review")
    state = relay.snapshot()
    let message = RemoteRadtelMessageDraft(id: UUID(), context: state.radtel!.context, recipient: "N0PEER-7", text: "Relay test")
    let messagePreview = try relay.prepareMessage(message, owner: owner)
    check(messagePreview.valid && messagePreview.station == "N0USER-9" && messagePreview.path.isEmpty, "Message review uses the exact Mac station and path")
    let noSend = relay.sendMessage(messagePreview.token, owner: other)
    check(noSend.message.contains("Review") && wire.frames.count == 1, "Peer-specific message approval")
    let accepted = relay.sendMessage(messagePreview.token, owner: owner)
    check(accepted.id == message.id && accepted.message.contains("queued"), "Reviewed message accepted once")
    try await wait("message frame") { wire.frames.count == 2 && receiver.messageHandoffs == 1 }
    let sent = receiver.inbox.records.first { $0.direction == .sent }!
    _ = relay.sendMessage(messagePreview.token, owner: owner)
    check(wire.frames.count == 2 && receiver.inbox.records.filter { $0.direction == .sent }.count == 1, "Duplicate message confirmation cannot create another retry task")
    wire.inject(KISSFrame.data(try APRSOutboundPacket.acknowledgement(from: "N0PEER-7", to: "N0USER-9", path: "", identifier: sent.identifier!).ax25))
    try await wait("matching ACK") { receiver.inbox.records.first { $0.id == sent.id }?.delivery == .acknowledged }
    state = relay.snapshot()
    check(state.valid && state.radtel?.messages.first { $0.id == sent.id }?.delivery == .acknowledged && state.connectionHealth?.peerReceipt != nil, "Exact peer ACK, delivery status and health reach phone snapshot")
    check(state.packets.count == 1 && state.packets.first?.message != nil, "Received message packet relays with metadata")
    let encoded = try SkywaveRemote.frame(.aprs(state))
    let decoded = try JSONDecoder().decode(RemoteMessage.self, from: encoded.dropFirst(4))
    if case .aprs(let copy) = decoded {
        check(copy.valid && copy.radtel?.context == state.radtel?.context && copy.radtel?.messages.count == state.radtel?.messages.count, "Wire round trip preserves Radtel context and inbox")
        check(copy.radtel?.control == state.radtel?.control && copy.radtel?.control?.endpoints.last?.savedOnly == true,
              "Saved USB availability survives the wire round trip")
    }
    else { preconditionFailure("Wrong relay frame") }
    let queuedPreview = try relay.prepareMessage(message, owner: owner)
    _ = relay.sendMessage(queuedPreview.token, owner: owner)
    let pending = receiver.inbox.records.first { $0.delivery == .waiting }!
    relay.forget(owner)
    check(receiver.inbox.records.first { $0.id == pending.id }?.delivery == .cancelled, "Leaving relay cancels only further phone-owned retries")
    state = relay.snapshot()
    let newMessage = RemoteRadtelMessageDraft(id: UUID(), context: state.radtel!.context, recipient: "N0PEER-7", text: "Stale")
    let stale = try relay.prepareMessage(newMessage, owner: owner)
    receiver.setMessageAccess(false); receiver.setMessageAccess(true)
    _ = relay.sendMessage(stale.token, owner: owner)
    check(!receiver.inbox.hasPending, "Message permission off/on invalidates review")
    let originalID = state.radtel!.context
    prefs.set(UUID().uuidString, forKey: "radtelAPRSRadioID")
    state = relay.snapshot()
    check(!state.connected && state.radtel?.radioID == nil && state.radtel?.context != originalID && wire.opens == 2, "Missing selected radio never falls through to another connected radio or reopens transport")
    refused("Old radio context cannot prepare a message") { _ = try relay.prepareMessage(newMessage, owner: owner) }
    prefs.set(id.uuidString, forKey: "radtelAPRSRadioID")
    state = relay.snapshot(); draft.radtelContext = state.radtel!.context
    let stopped = try relay.prepareBeacon(draft, owner: owner)
    await receiver.stopAndWait()
    _ = await relay.sendBeacon(stopped.token, owner: owner)
    check(!receiver.active && wire.opens == 2 && receiver.beaconHandoffs == 1, "Disconnect invalidates approval without reconnect or retransmit")
    prefs.set("radtel", forKey: "aprsInputSource")
    let repaired = RadtelAPRSManager(hub: hub, preferences: prefs)
    check(repaired.relaySelected && prefs.string(forKey: "aprsInputSource") == APRSInputSource.radtel.rawValue,
          "The initial relay's incorrect saved spelling migrates to the established picker value")
    prefs.set(APRSInputSource.kenwoodBluetooth.rawValue, forKey: "aprsInputSource")
    let kenwood = RadtelAPRSManager(hub: hub, preferences: prefs)
    check(!kenwood.relaySelected && prefs.string(forKey: "aprsInputSource") == APRSInputSource.kenwoodBluetooth.rawValue,
          "Migration preserves an explicitly selected Kenwood source")
    state = relay.snapshot()
    let control = state.radtel!.control!
    check(control.valid && control.canStart && !control.running && control.preferredEndpointID == endpoint.id,
          "Remote Start exposes the stopped radio's verified endpoint without opening it")
    func service(_ running: Bool, context: UUID, endpoint selected: String? = nil, confirmed: Bool = false, beacons: Bool = false, messages: Bool = false) -> RemoteRadtelServiceRequest {
        .init(id: UUID(), context: context, running: running, endpointID: selected, confirmsKISS: confirmed, allowBeacons: beacons, allowMessages: messages)
    }
    let startContext = state.radtel!.context
    wire.setCableAttached(false)
    refused("A stale review cannot open a USB endpoint disconnected since the last snapshot") {
        _ = try relay.setRunning(service(true, context: startContext, endpoint: endpoint.id, confirmed: true), owner: owner)
    }
    wire.setCableAttached(true)
    refused("Remote Start requires explicit handheld/KISS confirmation") {
        _ = try relay.setRunning(service(true, context: startContext, endpoint: endpoint.id), owner: owner)
    }
    refused("A phone cannot supply an arbitrary serial path") {
        _ = try relay.setRunning(service(true, context: startContext, endpoint: "/dev/arbitrary", confirmed: true), owner: owner)
    }
    refused("A phone viewing Kenwood cannot start Radtel") {
        _ = try relay.setRunning(service(true, context: startContext, endpoint: endpoint.id, confirmed: true), owner: other)
    }
    let linkOwner = try hub.registry.acquire(endpointID: endpoint.id, driver: .ferrite, access: .observation)
    refused("Remote Start never takes over a Link-owned endpoint") {
        _ = try relay.setRunning(service(true, context: startContext, endpoint: endpoint.id, confirmed: true), owner: owner)
    }
    hub.registry.release(linkOwner)
    check(wire.opens == 2 && wire.frames.count == 2, "Refused control requests open and write nothing")
    let request = service(true, context: startContext, endpoint: endpoint.id, confirmed: true)
    let opening = try relay.setRunning(request, owner: owner)
    try await wait("remote receive-only Start") { receiver.connected }
    check(opening.contains("Opening") && wire.opens == 3 && wire.frames.count == 2 && !receiver.beaconTransmitEnabled && !receiver.messageTransmitEnabled && !receiver.automaticAcknowledgements,
          "Remote Start opens one receive-only connection, with no RF/ACK or transmit rearm")
    check(prefs.string(forKey: "aprsInputSource") == APRSInputSource.kenwoodBluetooth.rawValue,
          "Phone Start preserves the Mac's displayed APRS source")
    refused("Duplicate Start cannot reopen the new connection") { _ = try relay.setRunning(request, owner: owner) }
    relay.forget(owner)
    check(receiver.connected, "The app-owned connection remains running when a phone leaves")
    state = relay.snapshot()
    check(state.radtel?.control?.running == true && state.radtel?.control?.canStop == true,
          "The phone observes actual running/Stop readiness")
    let stopping = try relay.setRunning(service(false, context: state.radtel!.context), owner: owner)
    try await wait("remote Stop releases transport") { !receiver.active }
    check(stopping.contains("Stopping") && wire.frames.count == 2, "Remote Stop closes shared reception without RF or radio setup writes")
    state = relay.snapshot()
    let txStart = service(true, context: state.radtel!.context, endpoint: endpoint.id, confirmed: true, beacons: true, messages: true)
    _ = try relay.setRunning(txStart, owner: owner)
    try await wait("reviewed TX-enabled connection") { receiver.connected }
    check(receiver.beaconTransmitEnabled && receiver.messageTransmitEnabled && !receiver.automaticAcknowledgements && wire.frames.count == 2,
          "Explicit Start permissions enable review paths but send no packets and leave automatic ACKs off")
    state = relay.snapshot()
    _ = try relay.setRunning(service(false, context: state.radtel!.context), owner: owner)
    try await wait("final remote Stop") { !receiver.active }
    prefs.set(true, forKey: "radtel.\(id.uuidString).beaconWriteRecovery.v1")
    let recoveryReceiver = RadtelAPRS(radioID: id, hub: hub, preferences: prefs, discover: { [port] }, connect: { _, _, _ in wire.open(); return wire }, isForeground: { true })
    let recoveryManager = RadtelAPRSManager(hub: hub, preferences: prefs, receiverFactory: { _ in recoveryReceiver })
    let recoveryRelay = RadtelRemoteAPRS(manager: recoveryManager)
    recoveryRelay.peerSelection = { _ in .radtel }
    var recoveryState = recoveryRelay.snapshot()
    check(recoveryState.radtel?.control?.canStart == true && recoveryState.radtel?.control?.transmitBlocker != nil,
          "Packet recovery blocks TX but exposes receive-only remote Start")
    refused("A phone cannot bypass uncertain-write recovery") {
        _ = try recoveryRelay.setRunning(service(true, context: recoveryState.radtel!.context, endpoint: endpoint.id, confirmed: true, messages: true), owner: owner)
    }
    _ = try recoveryRelay.setRunning(service(true, context: recoveryState.radtel!.context, endpoint: endpoint.id, confirmed: true), owner: owner)
    try await wait("receive during recovery") { recoveryReceiver.connected }
    check(recoveryReceiver.beaconRecoveryRequired && !recoveryReceiver.messageTransmitEnabled && !recoveryReceiver.beaconTransmitEnabled && wire.frames.count == 2,
          "Receive-only Start preserves recovery without sending packets")
    recoveryState = recoveryRelay.snapshot()
    _ = try recoveryRelay.setRunning(service(false, context: recoveryState.radtel!.context), owner: owner)
    try await wait("recovery receiver stopped") { !recoveryReceiver.active }
    return checks
}
