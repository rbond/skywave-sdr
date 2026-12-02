import AppKit
import Darwin
import SwiftUI
@testable import SkywaveSDR

private final class MessageWire: SerialPacketTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var input: [[UInt8]] = []
    private var output: [[UInt8]] = []
    private var held = false
    private var blocked = false
    private var failed = false
    let gate = DispatchSemaphore(value: 0)
    let writable: Bool
    init(_ writable: Bool) { self.writable = writable }
    var frames: [[UInt8]] { lock.withLock { output } }
    var readBlocked: Bool { lock.withLock { blocked } }
    func inject(_ bytes: [UInt8]) { lock.withLock { input.append(bytes) } }
    func pause() { lock.withLock { held = true } }
    func resume() { lock.withLock { held = false }; gate.signal() }
    func failWrite() { lock.withLock { failed = true } }
    func read() throws -> [UInt8]? {
        usleep(2_000)
        if lock.withLock({ if held { blocked = true }; return held }) {
            gate.wait(); lock.withLock { blocked = false }
        }
        return lock.withLock { input.isEmpty ? nil : input.removeFirst() }
    }
    func write(_ bytes: [UInt8]) throws {
        precondition(writable)
        let fail = lock.withLock { output.append(failed ? Array(bytes.prefix(8)) : bytes); return failed }
        if fail { throw SerialPacketError.unavailable }
    }
    func close() {}
}

private final class MessageFactory: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [MessageWire] = []
    var wire: MessageWire { lock.withLock { values.last! } }
    func open(_ port: SerialPacketPort, _ baud: Int, _ writable: Bool) -> any SerialPacketTransport {
        precondition(baud == 115_200)
        let wire = MessageWire(writable); lock.withLock { values.append(wire) }; return wire
    }
}

@MainActor func checkRadtelMessages() async throws -> Int {
    var checks = 0
    func check(_ condition: @autoclosure () -> Bool, _ label: String) { checks += 1; precondition(condition(), label) }
    func wait(_ label: String, _ condition: () -> Bool) async throws {
        for _ in 0..<800 { if condition() { return }; try await Task.sleep(for: .milliseconds(5)) }
        preconditionFailure("Message check timed out: \(label)")
    }
    let suite = "RadtelMessagesQA.\(UUID())", prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    prefs.set("N0OTHER", forKey: "aprsStationCallsign")
    let hub = FerriteRadioHub(defaults: prefs)
    let port = SerialPacketPort(id: "message-cable", name: "Simulated CH340", path: "/no-physical-radio", isKenwood: false, usbVendorID: 0x1A86)
    let endpoint = RadioEndpoint(id: "usb:\(port.id)", kind: .usbSerial, label: "Simulated cable")
    let identity = "5152535455565758595a5b5c"
    let id = try hub.registry.identify(endpoint: endpoint, driver: .ferrite, identity: identity, name: "Radtel", evidence: .reportedHardware)
    let factory = MessageFactory()
    var foreground = true
    let model = RadtelAPRS(radioID: id, hub: hub, preferences: prefs, discover: { [port] },
        connect: { factory.open($0, $1, $2) }, isForeground: { foreground },
        messageRetryDelays: [.milliseconds(150), .milliseconds(150), .milliseconds(150)],
        messageWriteLifetime: .milliseconds(300), packetWriteInterval: .milliseconds(5))
    model.beaconDraft = .init(callsign: "N0USER-9", path: "", latitude: "33.5", longitude: "-84.5")
    func incoming(_ from: String = "N0PEER-7", to: String = "N0USER-9", text: String = "Reply", number: String = "001") throws -> [UInt8] {
        KISSFrame.data(try APRSOutboundPacket.message(from: from, to: to, path: "", text: text, identifier: number).ax25)
    }
    func send(_ text: String = "Hello") throws -> UUID {
        try model.inbox.sendMessage(from: model.beaconDraft.callsign, to: "N0PEER-7", path: model.beaconDraft.path, text: text, send: model.messageSender()!)
    }
    func record(_ id: UUID) -> APRSMessageRecord { model.inbox.records.first { $0.id == id }! }
    func ack(_ identifier: String, from: String = "N0PEER-7", to: String = "N0USER-9", carriageReturn: Bool = false) throws -> [UInt8] {
        KISSFrame.data(try APRSOutboundPacket.acknowledgement(from: from, to: to, path: "", identifier: identifier).ax25 + (carriageReturn ? [13] : []))
    }
    model.start(endpointID: endpoint.id, confirmsCableAndKISS: true)
    try await wait("RX") { model.connected }
    model.setMessageAccess(true); model.setAutomaticAcknowledgements(true)
    check(!factory.wire.writable && model.messageSender() == nil && !model.automaticAcknowledgements, "Read-only descriptor cannot be upgraded to messages or ACKs")
    factory.wire.inject(try incoming())
    try await wait("RX message") { model.packetCount == 1 }
    check(factory.wire.frames.isEmpty && model.inbox.records.first?.delivery == .received, "RX-only receives a message without replying")
    await model.stopAndWait()
    model.start(endpointID: endpoint.id, confirmsCableAndKISS: true, allowBeaconTransmit: true)
    try await wait("Beacon-only") { model.connected }
    check(model.messageSender() == nil && !model.automaticAcknowledgements, "Beacon permission alone never enables messages")
    await model.stopAndWait()
    model.start(endpointID: endpoint.id, confirmsCableAndKISS: true, allowMessageTransmit: true)
    try await wait("Message connection") { model.connected }
    let wire = factory.wire
    check(wire.writable && model.messageSender() != nil && !model.automaticAcknowledgements && !model.beaconTransmitEnabled, "Messages have independent opt-in; ACKs and beacons remain off")
    let library = APRSMessageLibrary(preferences: prefs)
    let contact = try library.saveContact(name: "Kenwood", callsign: "N0PEER-7", favorite: true)
    let quick = try library.saveQuickMessage(title: "Radio test", text: "Radtel to Kenwood")
    let draft = try APRSMessageDraft(recipient: contact.callsign, text: quick.text)
    try await render(RadtelMessagesView(receiver: model, initialRecipient: draft.recipient, library: library), "messages-enabled", .init(width: 650, height: 860), prefs)
    check(wire.frames.isEmpty, "Contacts, quick-message selection and rendering send no packets")
    let first = try send(draft.text)
    try await wait("Initial message") { model.messageHandoffs == 1 }
    let expected = try APRSOutboundPacket.message(from: "N0USER-9", to: draft.recipient, path: "", text: draft.text, identifier: record(first).identifier!)
    check(wire.frames == [KISSFrame.data(expected.ax25)] && record(first).delivery == .waiting, "Exact draft, direct path and unique ID; USB handoff is not delivery")
    check(model.connectionHealth.peerReceipt == nil && model.connectionHealth.waitingMessages == 1,
          "Radtel health separates a transport handoff from peer delivery")
    for bytes in [try ack(record(first).identifier!, from: "N0BAD"), try ack(record(first).identifier!, to: "N0USER-8"), try ack("ZZZZZ")] { wire.inject(bytes) }
    try await wait("Unrelated ACKs parsed") { model.packetCount == 3 }
    check(record(first).delivery == .waiting, "Wrong peer, SSID and identifier cannot acknowledge")
    check(model.connectionHealth.peerReceipt == nil, "Unrelated ACK packets cannot confirm Radtel outgoing delivery")
    wire.inject(try ack(record(first).identifier!, carriageReturn: true))
    try await wait("Matched ACK") { record(first).delivery == .acknowledged }
    check(model.connectionHealth.peerReceipt?.identifier == record(first).identifier
          && model.connectionHealth.peerReceipt?.peer == "N0PEER-7", "Radtel health identifies the exact matched peer exchange")
    try await render(APRSConnectionHealthView { model.connectionHealth }, "connection-health-summary", .init(width: 650, height: 620), prefs)
    try await Task.sleep(for: .milliseconds(180))
    check(wire.frames.count == 1 && record(first).attempts == 1, "Peer ACK completes delivery and cancels retries")

    let timeout = try send("No acknowledgement")
    try await wait("Bounded retries") { record(timeout).delivery == .timedOut }
    check(record(timeout).attempts == 3 && wire.frames.count == 4, "Bounded attempts stop at the deadline")
    check(Set(wire.frames.suffix(3)).count == 1, "Retries preserve exact bytes and message identifier")
    let cancelled = try send("Cancel queued")
    model.inbox.cancel(cancelled)
    try await Task.sleep(for: .milliseconds(30))
    check(record(cancelled).delivery == .cancelled && wire.frames.count == 4, "Immediate cancel prevents first submission")

    let rejected = try send("Peer rejects")
    try await wait("Before rejection") { model.messageHandoffs == 5 }
    let rejection = try APRSOutboundPacket.acknowledgement(from: "N0PEER-7", to: "N0USER-9", path: "", identifier: record(rejected).identifier!)
    wire.inject(KISSFrame.data(Array(rejection.ax25.prefix(16)) + Array(rejection.body.replacingOccurrences(of: ":ack", with: ":rej").utf8)))
    try await wait("Peer rejection") { record(rejected).delivery == .rejected }
    check(record(rejected).attempts == 1, "Matched peer rejection also stops retries")

    let retryQueued = try send("ACK while retry queued")
    try await wait("First attempt before queued retry") { model.messageHandoffs == 6 }
    wire.pause(); try await wait("Hold retry") { wire.readBlocked }
    try await wait("Retry queued") { record(retryQueued).attempts == 2 && model.messageSending }
    let beforeACK = wire.frames.count
    let peerACK = try APRSOutboundPacket.acknowledgement(from: "N0PEER-7", to: "N0USER-9", path: "", identifier: record(retryQueued).identifier!)
    model.inbox.receive(APRSPacket(ax25: peerACK.ax25, time: .now)!, localCallsign: "N0USER-9", path: "", acknowledge: false, send: nil)
    try await wait("Cancel already queued retry") { !model.messageSending }
    wire.resume(); try await Task.sleep(for: .milliseconds(30))
    check(record(retryQueued).delivery == .acknowledged && wire.frames.count == beforeACK, "ACK received while retry waits cancels frame before USB bytes")

    let beforeIncoming = model.packetCount
    wire.inject(try incoming(number: "002"))
    try await wait("ACK opt-out") { model.packetCount == beforeIncoming + 1 }
    check(model.acknowledgementHandoffs == 0, "Messages on alone does not auto-ACK")
    model.setAutomaticAcknowledgements(true)
    wire.inject(try incoming(number: "003"))
    try await wait("Auto ACK") { model.acknowledgementHandoffs == 1 }
    let expectedACK = try ack("003", from: "N0USER-9", to: "N0PEER-7")
    check(wire.frames.last == expectedACK, "Auto ACK uses exact local radio callsign, peer and number")
    wire.inject(try incoming(number: "003"))
    wire.inject(try incoming(to: "N0USER-8", number: "004"))
    wire.inject(try incoming("N0USER-9", number: "005"))
    wire.inject(try incoming(text: "?Query", number: "006"))
    // Feed raw KISS packets for group, bulletin and unnumbered traffic.
    for payload in [":ALL      :Group{007", ":BLN1     :Bulletin{008", ":N0USER-9 :No number"] {
        let packet = try APRSOutboundPacket.message(from: "N0PEER-7", to: "N0USER-9", path: "", text: "Placeholder", identifier: "TMP")
        let raw = Array(packet.ax25.prefix(16)) + Array(payload.utf8)
        wire.inject(KISSFrame.data(raw))
    }
    try await Task.sleep(for: .milliseconds(100))
    check(model.acknowledgementHandoffs == 1, "Duplicate throttle, wrong SSID, self, queries, groups, bulletins and unnumbered frames do not ACK")
    let pending = try send("Keep retries")
    try await wait("Pending manual") { record(pending).attempts == 1 && !model.messageSending }
    model.setAutomaticAcknowledgements(false)
    check(record(pending).delivery == .waiting, "Disabling auto ACK does not cancel manual messages")
    model.inbox.cancel(pending)

    let oldSender = model.messageSender()!
    model.beaconDraft.path = "WIDE1-1"
    check(!model.automaticAcknowledgements && prefs.string(forKey: "aprsStationCallsign") == "N0OTHER", "Per-radio station/path changes leave Kenwood/global identity intact")
    do { try await oldSender(expected.ax25); preconditionFailure("Stale station sender accepted") } catch { checks += 1 }
    model.beaconDraft.path = ""
    model.setMessageAccess(false)
    do { try await oldSender(expected.ax25); preconditionFailure("Revoked sender accepted") } catch { checks += 1 }
    model.setMessageAccess(true)
    do { try await model.messageSender()!(try model.beaconDraft.packet().ax25); preconditionFailure("Beacon accepted by message sender") } catch { checks += 1 }

    // Stop and queue cancellation while the worker is held in a read.
    wire.pause(); try await wait("Held USB") { wire.readBlocked }
    let queued = try send("Stop before USB")
    try await wait("Queued write owns control") { model.messageSending }
    let beforeStop = wire.frames.count
    check(hub.registry.leases.count == 2, "Queued message holds shared physical-radio control")
    model.stop()
    check(record(queued).delivery == .cancelled && !model.messageSending && hub.registry.leases.count == 1, "Stop cancels queued send but holds USB lease through close")
    wire.resume(); await model.stopAndWait()
    check(wire.frames.count == beforeStop && hub.registry.leases.isEmpty, "Cancelled queued frame never writes; all ownership released")
    model.start(endpointID: endpoint.id, confirmsCableAndKISS: true, allowMessageTransmit: true)
    try await wait("Reopened") { model.connected }
    let expiredWire = factory.wire
    expiredWire.pause(); try await wait("Held expiry") { expiredWire.readBlocked }
    let expired = try send("Expire in queue")
    try await wait("Queue expires") { record(expired).delivery != .waiting }
    expiredWire.resume(); try await Task.sleep(for: .milliseconds(50))
    check(expiredWire.frames.isEmpty && !model.messageSending, "Expired write cannot leak out after worker resumes")
    foreground = false
    let background = try send("Background awake")
    try await wait("Background permitted") { model.messageHandoffs == 1 }
    check(record(background).delivery == .waiting, "Explicit message permission works while Mac app is backgrounded")
    model.inbox.cancel(background); foreground = true
    model.setBeaconAccess(true); model.reviewBeacon()
    check(model.beaconPreview?.packet.body.first == "=", "Beacon advertises messaging only while enabled")
    model.cancelBeaconReview()
    let recoveryWire = factory.wire; recoveryWire.failWrite()
    let failed = try send("Partial USB write")
    try await wait("Uncertain write closes") { !model.active }
    check(model.beaconRecoveryRequired && !model.messageTransmitEnabled && !model.automaticAcknowledgements && record(failed).delivery != .waiting, "Partial message write latches recovery, revokes TX and stops retries")
    check(recoveryWire.frames.count == 2 && recoveryWire.frames.last!.count == 8, "No retry of uncertain partial frame")
    let restored = RadtelAPRS(radioID: id, hub: hub, preferences: prefs, discover: { [port] })
    check(restored.beaconRecoveryRequired && !restored.messageTransmitEnabled && !restored.inbox.hasPending, "Relaunch preserves history/recovery but never rearms TX or retries")
    check(restored.connectionHealth.peerReceipt == nil && restored.connectionHealth.packetCount == 0,
          "Radtel restored history cannot confirm either reception or peer delivery")
    check(restored.beaconDraft.callsign == "N0USER-9" && restored.tools.localCallsign?() == "N0USER-9", "Radio-local station survives relaunch and drives notifications")
    model.acknowledgeBeaconRecovery()

    // Shared retry deadline cancels a sender that is still waiting, rather than
    // letting its queued frame survive beyond the overall retry window.
    let deadlineInbox = APRSMessageInbox(historyURL: nil, retryDelays: [.milliseconds(30)])
    var cancellationObserved = false
    let deadlineID = try deadlineInbox.sendMessage(from: "N0USER", to: "N0PEER", path: "", text: "Deadline") { _ in
        do { try await Task.sleep(for: .seconds(2)) } catch { cancellationObserved = Task.isCancelled; throw error }
    }
    try await wait("Shared hard deadline") { deadlineInbox.records.first?.delivery == .timedOut && cancellationObserved }
    check(deadlineInbox.records.first?.id == deadlineID && deadlineInbox.records.first?.attempts == 1, "Shared deadline cancels a blocked sender without another attempt")

    // Real production serial read/write over a native PTY, with a simulated
    // peer using the same message/ACK engine as Kenwood. No physical RF.
    let terminal = try PseudoTerminal()
    let nativeEndpoint = RadioEndpoint(id: "usb:\(terminal.port.id)", kind: .usbSerial, label: "PTY")
    let nativeID = try hub.registry.identify(endpoint: nativeEndpoint, driver: .ferrite, identity: "6162636465666768696a6b6c", name: "Native Radtel", evidence: .reportedHardware)
    let native = RadtelAPRS(radioID: nativeID, hub: hub, preferences: prefs, discover: { [port = terminal.port] in [port] }, isForeground: { true }, packetWriteInterval: .milliseconds(5))
    native.beaconDraft.callsign = "N0USER-9"; native.beaconDraft.path = ""
    native.start(endpointID: nativeEndpoint.id, confirmsCableAndKISS: true, allowMessageTransmit: true)
    try await wait("Native writable open") { native.connected }
    check(!terminal.hasOutput, "Native writable open itself sends no setup or RF bytes")
    let peer = APRSMessageInbox(historyURL: nil)
    let nativeMessage = try native.inbox.sendMessage(from: "N0USER-9", to: "N0PEER-7", path: "", text: "PTY round trip", send: native.messageSender()!)
    try await wait("Native write") { native.messageHandoffs == 1 }
    var bytes = [UInt8](repeating: 0, count: 1024)
    let count = Darwin.read(terminal.master, &bytes, bytes.count)
    check(count > 0, "Native descriptor emits one KISS message")
    var parser = APRSPacketInput(source: .kiss)
    let packets = parser.append(Array(bytes.prefix(count)), at: .now)
    check(packets.count == 1, "Native KISS output decodes as a single AX.25 message")
    peer.receive(packets[0], localCallsign: "N0PEER-7", path: "", acknowledge: true) { terminal.send(KISSFrame.data($0)) }
    try await wait("Native roundtrip ACK") { native.inbox.records.first { $0.id == nativeMessage }?.delivery == .acknowledged }
    check(peer.records.first?.text == "PTY round trip", "Kenwood-compatible peer receives message and returns matched ACK through production serial input")
    native.setAutomaticAcknowledgements(true)
    terminal.send(try incoming(number: "BACK1"))
    try await wait("Native return message ACK") { native.acknowledgementHandoffs == 1 }
    check(native.inbox.records.contains { $0.direction == .received && $0.text == "Reply" } && terminal.hasOutput, "Reverse message appears in Radtel inbox and produces one ACK")
    check(model.inbox.records.allSatisfy { $0.identifier != "BACK1" }, "Different physical radios keep separate conversations")
    await native.stopAndWait()
    check(hub.registry.leases.isEmpty, "Native two-way test releases descriptor/control leases")
    return checks
}
