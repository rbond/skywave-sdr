import AppKit
import Darwin
import SwiftUI
@testable import SkywaveSDR

@MainActor private final class BeaconPosition: APRSDevicePositionTracking {
    var update: (@MainActor (Result<APRSPositionFix,Error>) -> Void)?
    func start(_ update: @escaping @MainActor (Result<APRSPositionFix,Error>) -> Void) { self.update = update }
    func stop() { update = nil }
}

private final class BeaconWire: SerialPacketTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [[UInt8]] = []
    private var pause = false
    private var blocked = false
    private var failWrites = false
    private var holdWrite = false
    private var writing = false
    let writable: Bool
    let gate = DispatchSemaphore(value: 0)
    let writeGate = DispatchSemaphore(value: 0)
    init(writable: Bool) { self.writable = writable }
    var written: [[UInt8]] { lock.withLock { frames } }
    var readBlocked: Bool { lock.withLock { blocked } }
    var writeStarted: Bool { lock.withLock { writing } }
    func pauseWrite() { lock.withLock { holdWrite = true } }
    func resumeWrite() { writeGate.signal() }
    func pauseRead() { lock.withLock { pause = true } }
    func resumeRead() { lock.withLock { pause = false }; gate.signal() }
    func failNextWrite() { lock.withLock { failWrites = true } }
    func read() throws -> [UInt8]? {
        usleep(2_000)
        let wait = lock.withLock { if pause { blocked = true }; return pause }
        if wait { gate.wait(); lock.withLock { blocked = false } }
        return nil
    }
    func write(_ bytes: [UInt8]) throws {
        precondition(writable, "A read-only connection reached write")
        let wait = lock.withLock { writing = true; return holdWrite }
        if wait { writeGate.wait() }
        let failed = lock.withLock { frames.append(failWrites ? Array(bytes.prefix(8)) : bytes); return failWrites }
        if failed { throw SerialPacketError.unavailable }
    }
    func close() {}
}

private final class BeaconFactory: @unchecked Sendable {
    private let lock = NSLock()
    private var opened: [BeaconWire] = []
    var wires: [BeaconWire] { lock.withLock { opened } }
    func connect(_ port: SerialPacketPort, _ baud: Int, _ writable: Bool) -> any SerialPacketTransport {
        precondition(baud == 115_200)
        let wire = BeaconWire(writable: writable); lock.withLock { opened.append(wire) }; return wire
    }
}

@MainActor func checkReviewedRadtelBeacons() async throws -> Int {
    var checks = 0
    func check(_ condition: @autoclosure () -> Bool, _ label: String) { checks += 1; precondition(condition(), label) }
    func wait(_ label: String, _ condition: () -> Bool) async throws {
        for _ in 0..<800 { if condition() { return }; try await Task.sleep(for: .milliseconds(5)) }
        preconditionFailure("Beacon check timed out: \(label)")
    }
    let suite = "RadtelBeaconsQA.\(UUID())", prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let hub = FerriteRadioHub(defaults: prefs)
    let port = SerialPacketPort(id: "beacon-simulated-cable", name: "Simulated CH340", path: "/no-physical-radio", isKenwood: false, usbVendorID: 0x1A86)
    let endpoint = RadioEndpoint(id: "usb:\(port.id)", kind: .usbSerial, label: "Simulated cable")
    let identity = "4142434445464748494a4b4c"
    let radioID = try hub.registry.identify(endpoint: endpoint, driver: .ferrite, identity: identity, name: "Radtel RT-950 Pro", evidence: .reportedHardware)
    let factory = BeaconFactory()
    var time = Date.now, foreground = true
    let model = RadtelAPRS(radioID: radioID, hub: hub, preferences: prefs, discover: { [port] },
        connect: { factory.connect($0, $1, $2) }, now: { time }, isForeground: { foreground })
    let draft = APRSBeaconDraft(callsign: "N0USER-9", path: "WIDE1-1,WIDE2-1", latitude: "33.5", longitude: "-84.5", symbol: ">", comment: "Reviewed USB")
    model.beaconDraft = draft
    let reopenedDraft = RadtelAPRS(radioID: radioID, hub: hub, preferences: prefs,
        discover: { [port] }, connect: { factory.connect($0, $1, $2) }, isForeground: { true })
    check(reopenedDraft.beaconDraft == draft,
          "Radtel reopening retains the radio's selected icon, comment and manual coordinates")
    check(reopenedDraft.navigation.source == .manual && reopenedDraft.navigation.fix == nil
          && !reopenedDraft.navigation.tracking && !reopenedDraft.navigation.armed
          && !reopenedDraft.beaconTransmitEnabled && reopenedDraft.beaconPreview == nil && !reopenedDraft.active,
          "Saved beacon fields never restore a GPS fix, transmit permission, connection or reviewed arm")
    let separateDraft = RadtelAPRS(radioID: UUID(), hub: hub, preferences: prefs,
        discover: { [port] }, connect: { factory.connect($0, $1, $2) }, isForeground: { true })
    check(separateDraft.beaconDraft.latitude.isEmpty && separateDraft.beaconDraft.longitude.isEmpty
          && separateDraft.beaconDraft.symbol == "-" && separateDraft.beaconDraft.comment.isEmpty,
          "Different physical Radtels retain independent beacon choices")
    reopenedDraft.navigation.select(.device)
    reopenedDraft.beaconDraft.latitude = "44.25"; reopenedDraft.beaconDraft.longitude = "-72.25"
    reopenedDraft.beaconDraft.symbol = "["; reopenedDraft.beaconDraft.comment = "Last selected icon"
    let afterDevicePosition = RadtelAPRS(radioID: radioID, hub: hub, preferences: prefs,
        discover: { [port] }, connect: { factory.connect($0, $1, $2) }, isForeground: { true })
    check(afterDevicePosition.beaconDraft.latitude == draft.latitude && afterDevicePosition.beaconDraft.longitude == draft.longitude,
          "Live position updates do not overwrite the last entered manual coordinates")
    check(afterDevicePosition.beaconDraft.symbol == "[" && afterDevicePosition.beaconDraft.comment == "Last selected icon",
          "The latest icon and comment persist independently of the selected position source")
    let legacyRadio = UUID(), legacyPrefix = "radtel.\(legacyRadio.uuidString)"
    prefs.set("12.5", forKey: legacyPrefix + ".manualBeacon.latitude")
    prefs.set("-33.5", forKey: legacyPrefix + ".manualBeacon.longitude")
    let legacyDraft = RadtelAPRS(radioID: legacyRadio, hub: hub, preferences: prefs,
        discover: { [port] }, connect: { factory.connect($0, $1, $2) }, isForeground: { true })
    check(legacyDraft.beaconDraft.latitude == "12.5" && legacyDraft.beaconDraft.longitude == "-33.5"
          && legacyDraft.beaconDraft.symbol == "-" && legacyDraft.beaconDraft.comment.isEmpty,
          "Existing coordinate-only preferences remain compatible with the default radio icon")
    model.beaconDraft = draft
    let expected = try draft.packet()
    check(APRSInputSource.radtel.activityPanels.contains(.beacon) && APRSInputSource.radtel.supportsTransmission,
          "Radtel exposes beacon and message UI while permission is gated by the session")
    check(expected.body.hasPrefix("!3330.00N/08430.00W>"), "Beacon-only Radtel does not advertise two-way message capability")
    check(expected.path.map(\.text) == ["WIDE1-1", "WIDE2-1"], "Reviewed path preserved")
    let existing = try APRSOutboundPacket.beacon(from: "N0USER", path: "", latitude: 0, longitude: 0, symbol: "-", comment: "")
    check(existing.body.first == "=", "Existing Kenwood/iPhone beacon defaults are compatible")
    for invalid in ["nan", "inf", "91", "-91", ""] {
        var value = draft; value.latitude = invalid
        check(value.problem != nil, "Invalid latitude is rejected")
    }
    var value = draft; value.longitude = "181"; check(value.problem != nil, "Longitude bounds")
    value = draft; value.comment = String(repeating: "x", count: 44); check(value.problem != nil, "Comment bound")
    value.comment = "non-ASCII é"; check(value.problem != nil, "ASCII comment")
    value = draft; value.path = "WIDE1-X"; check(value.problem != nil, "Invalid path")
    value = draft; value.symbol = "?"; check(value.problem != nil, "Supported symbols only")
    value = draft; value.callsign = ""; check(value.problem != nil, "Station identity required")

    model.start(endpointID: endpoint.id, confirmsCableAndKISS: true)
    try await wait("Receive-only connection") { model.connected }
    model.setBeaconAccess(true); model.reviewBeacon()
    check(!model.beaconTransmitEnabled && model.beaconPreview == nil && factory.wires[0].written.isEmpty && !factory.wires[0].writable, "Read-only descriptor cannot be upgraded or submit a beacon")
    await model.stopAndWait()
    model.start(endpointID: endpoint.id, confirmsCableAndKISS: true, allowBeaconTransmit: true)
    try await wait("Writable connection") { model.connected }
    let wire = factory.wires.last!
    check(wire.writable && model.beaconTransmitEnabled, "Transmit requires explicit per-connection writable opt-in")
    model.reviewBeacon(); let changed = model.beaconPreview!.id
    model.beaconDraft.comment = "Changed"
    check(model.beaconPreview == nil, "Editing draft invalidates review")
    model.transmitBeacon(changed, confirmsRadioSettings: true)
    check(wire.written.isEmpty, "An invalidated review cannot send")
    model.beaconDraft = draft
    model.reviewBeacon(); model.transmitBeacon(model.beaconPreview!.id, confirmsRadioSettings: false)
    check(wire.written.isEmpty && model.beaconPreview == nil, "Radio/position confirmation required; grant consumed on refusal")
    model.reviewBeacon(); time.addTimeInterval(61)
    model.transmitBeacon(model.beaconPreview!.id, confirmsRadioSettings: true)
    check(wire.written.isEmpty, "Expired review cannot write")

    // A control operation on the same radio's BLE endpoint blocks RF submission.
    let ble = RadioEndpoint(id: "ble:beacon-simulated", kind: .bluetoothLE, label: "Simulated BLE")
    _ = try hub.registry.identify(endpoint: ble, driver: .ferrite, identity: identity, name: "Radtel", evidence: .reportedHardware)
    let observer = try hub.registry.acquire(endpointID: ble.id, driver: .ferrite, access: .observation)
    let control = try hub.registry.acquireFerriteControl(parentID: observer, expectedRadioID: radioID)
    model.reviewBeacon(); model.transmitBeacon(model.beaconPreview!.id, confirmsRadioSettings: true)
    check(!model.beaconSending && wire.written.isEmpty, "Per-radio control reservation prevents overlapping mutation/transmit")
    hub.registry.release(control); hub.registry.release(observer)

    model.reviewBeacon(); let reviewed = model.beaconPreview!
    model.transmitBeacon(reviewed.id, confirmsRadioSettings: true)
    model.transmitBeacon(reviewed.id, confirmsRadioSettings: true)
    try await wait("One submission") { model.beaconHandoffs == 1 }
    check(wire.written == [KISSFrame.data(expected.ax25)] && model.beaconPreview == nil, "Exactly the frozen reviewed AX.25 packet, single KISS port-0 data frame, no replay")
    check(model.tools.packetCount == 0 && model.inbox.records.isEmpty, "Outgoing submission is not injected into received station/message history")
    check(model.beaconResult?.contains("unconfirmed") == true, "USB handoff never claims RF delivery")
    check(model.sentBeaconHistory.records.count == 1 && model.sentBeaconHistory.records[0].status == .submitted
          && model.sentBeaconHistory.records[0].tnc2 == expected.tnc2
          && model.sentBeaconHistory.records[0].route?.via.radioID == radioID,
          "Radtel history retains the actual frozen TNC handoff and its physical radio route")
    model.reviewBeacon(); model.transmitBeacon(model.beaconPreview!.id, confirmsRadioSettings: true)
    check(wire.written.count == 1, "Beacon attempts are rate-limited without retries")

    time.addTimeInterval(11); wire.pauseRead()
    try await wait("Worker held before queued write") { wire.readBlocked }
    model.reviewBeacon(); model.transmitBeacon(model.beaconPreview!.id, confirmsRadioSettings: true)
    check(model.beaconSending && hub.registry.leases.count == 2, "Queued beacon holds the radio's control reservation")
    check(model.sentBeaconHistory.records.first?.status == .submitting && !model.sentBeaconHistory.canClear,
          "Queued Radtel history stays pending while its authoritative worker owns the attempt")
    let interrupted = RadtelAPRS(radioID: radioID, hub: hub, preferences: prefs, discover: { [port] }, isForeground: { true })
    check(interrupted.beaconRecoveryRequired && !interrupted.beaconTransmitEnabled, "In-flight recovery state is saved before any write and never rearms on relaunch")
    model.setBeaconAccess(false); wire.resumeRead()
    try await Task.sleep(for: .milliseconds(30))
    check(wire.written.count == 1 && !model.beaconSending && hub.registry.leases.count == 1, "Disabling transmit cancels queued frame and releases control before any write")
    check(model.sentBeaconHistory.records.first?.status == .cancelled && model.sentBeaconHistory.canClear,
          "Proven pre-write Radtel cancellation is recorded separately from submission uncertainty")

    model.setBeaconAccess(true); time.addTimeInterval(11); wire.pauseRead()
    try await wait("Foreground gate") { wire.readBlocked }
    model.reviewBeacon(); model.transmitBeacon(model.beaconPreview!.id, confirmsRadioSettings: true)
    foreground = false; wire.resumeRead()
    try await wait("Foreground cancellation") { !model.beaconSending }
    check(wire.written.count == 1, "Queued work cannot send after leaving the foreground")
    check(model.sentBeaconHistory.records.first?.status == .cancelled,
          "Foreground-gated queued work cannot become a submitted history record")
    model.reviewBeacon(); check(model.beaconPreview == nil, "Background review is blocked")
    foreground = true

    time.addTimeInterval(11); wire.pauseRead()
    try await wait("Stop queued write") { wire.readBlocked }
    model.reviewBeacon(); model.transmitBeacon(model.beaconPreview!.id, confirmsRadioSettings: true)
    model.stop()
    check(!model.beaconSending && hub.registry.leases.count == 1 && wire.written.count == 1, "Stop cancels queued RF while retaining the USB owner through close")
    wire.resumeRead(); await model.stopAndWait()
    check(hub.registry.leases.isEmpty && !model.beaconRecoveryRequired, "Cancelled-before-write Stop closes cleanly without uncertain-write recovery")
    check(model.sentBeaconHistory.records.first?.status == .cancelled && model.sentBeaconHistory.canClear,
          "Stopping a queued Radtel write completes its history before releasing the source")
    model.start(endpointID: endpoint.id, confirmsCableAndKISS: true, allowBeaconTransmit: true)
    try await wait("Restart after queued cancellation") { model.connected }

    time.addTimeInterval(11); model.reviewBeacon(); let oldConnectionReview = model.beaconPreview!.id
    await model.stopAndWait()
    model.start(endpointID: endpoint.id, confirmsCableAndKISS: true, allowBeaconTransmit: true)
    try await wait("New session") { model.connected }
    let newWire = factory.wires.last!
    model.transmitBeacon(oldConnectionReview, confirmsRadioSettings: true)
    check(newWire.written.isEmpty && model.beaconPreview == nil, "A review cannot survive reconnect")

    // Failed writes may leave partial KISS data on the radio: latch recovery,
    // close, never retry, and keep the latch across application relaunch.
    newWire.failNextWrite(); model.reviewBeacon(); model.transmitBeacon(model.beaconPreview!.id, confirmsRadioSettings: true)
    try await wait("Failed write closed") { !model.active }
    check(model.beaconRecoveryRequired && !model.beaconTransmitEnabled && newWire.written.count == 1 && hub.registry.leases.isEmpty, "Partial/uncertain submission closes and never retries or leaks ownership")
    check(model.sentBeaconHistory.records.first?.status == .uncertain,
          "A partial Radtel serial write is retained as uncertain, never successful or silently discarded")
    let restored = RadtelAPRS(radioID: radioID, hub: hub, preferences: prefs, discover: { [port] }, connect: { factory.connect($0, $1, $2) }, isForeground: { true })
    check(restored.beaconRecoveryRequired && !restored.beaconTransmitEnabled, "Relaunch does not rearm and preserves uncertain-write recovery")
    check(restored.sentBeaconHistory.records.first?.status == .uncertain && restored.sentBeaconHistory.canClear,
          "Relaunch restores the physical radio's outgoing history without retrying its uncertain attempt")
    let openedBeforeRecovery = factory.wires.count
    model.start(endpointID: endpoint.id, confirmsCableAndKISS: true, allowBeaconTransmit: true)
    check(factory.wires.count == openedBeforeRecovery && !model.active, "Recovery blocks another writable session")
    model.acknowledgeBeaconRecovery()
    check(!model.beaconRecoveryRequired && !model.beaconTransmitEnabled, "Explicit stopped-radio recovery acknowledgement does not arm TX")

    // Expiry is checked again at write time, including monotonic time.
    let short = RadtelAPRS(radioID: radioID, hub: hub, preferences: prefs, discover: { [port] },
        connect: { factory.connect($0, $1, $2) }, now: { time }, isForeground: { true }, reviewLifetime: 0.03)
    short.beaconDraft = draft
    short.start(endpointID: endpoint.id, confirmsCableAndKISS: true, allowBeaconTransmit: true)
    try await wait("Short review connection") { short.connected }
    let shortWire = factory.wires.last!; shortWire.pauseRead()
    try await wait("Expiry queue") { shortWire.readBlocked }
    short.reviewBeacon(); short.transmitBeacon(short.beaconPreview!.id, confirmsRadioSettings: true)
    try await Task.sleep(for: .milliseconds(50)); shortWire.resumeRead()
    try await wait("Expired queued grant") { !short.beaconSending }
    check(shortWire.written.isEmpty && !short.beaconRecoveryRequired && hub.registry.leases.count == 1, "Monotonic queue expiry causes no write and releases control")
    await short.stopAndWait()

    let inProgress = RadtelAPRS(radioID: radioID, hub: hub, preferences: prefs, discover: { [port] },
        connect: { factory.connect($0, $1, $2) }, isForeground: { true })
    inProgress.beaconDraft = draft
    inProgress.start(endpointID: endpoint.id, confirmsCableAndKISS: true, allowBeaconTransmit: true)
    try await wait("In-progress connection") { inProgress.connected }
    let writingWire = factory.wires.last!; writingWire.pauseWrite()
    inProgress.reviewBeacon(); inProgress.transmitBeacon(inProgress.beaconPreview!.id, confirmsRadioSettings: true)
    try await wait("Write began") { writingWire.writeStarted }
    inProgress.stop()
    check(inProgress.beaconSending && hub.registry.leases.count == 2, "Stop cannot release a control lease while a serial write is already in progress")
    writingWire.resumeWrite(); await inProgress.stopAndWait()
    check(writingWire.written.count == 1 && inProgress.beaconHandoffs == 1 && hub.registry.leases.isEmpty,
          "Already-started submission is reported honestly, never repeated, and releases ownership after completion")
    check(inProgress.sentBeaconHistory.records.first?.status == .submitted,
          "A proven completed host write retains its handoff even when Stop was requested during that write")

    // Reviewed movement sessions use the same physical writer/recovery path.
    func livePosition() throws -> APRSPositionFix {
        try .init(source: .device, provider: "synthetic-device", latitude: 34.25, longitude: -84.25,
                  timestamp: time, receivedAt: time, accuracy: 5, speed: 20, course: 90)
    }
    for mode in 0..<3 {
        let moving = RadtelAPRS(radioID: radioID, hub: hub, preferences: prefs,
            usbProvider: RadtelUSBPacketConnection.provider(discover: { [port] }, connect: { factory.connect($0,$1,$2) }),
            now: { time }, isForeground: { foreground }, requiresForegroundTransmit: true)
        moving.beaconDraft = draft
        moving.start(endpointID: endpoint.id, confirmsCableAndKISS: true, allowBeaconTransmit: true)
        try await wait("Movement connection") { moving.connected }
        let movingWire = factory.wires.last!, position = BeaconPosition()
        moving.navigation.deviceProvider = position; moving.navigation.select(.device); moving.navigation.startTracking()
        let fix = try livePosition(); position.update?(.success(fix))
        moving.reviewMovementSession()
        check(moving.navigation.preview != nil && movingWire.written.isEmpty, "Movement review is read-only and binds a live source/connection")
        if mode == 0 {
            try await render(RadtelBeaconView(receiver: moving), "movement-beacon-page", .init(width: 700,height:720), prefs)
            moving.navigation.startTracking(); position.update?(.success(fix)); moving.reviewMovementSession()
            let review = moving.navigation.preview!
            try await render(APRSMovementReviewView(navigation: moving.navigation, review: review), "movement-review", .init(width: 560,height:650), prefs)
            check(movingWire.written.isEmpty, "Rendering an automatic RF authorization never arms it")
            moving.navigation.arm(review.id,confirmed:true)
            try await wait("Movement one-frame submission") { moving.beaconHandoffs == 1 }
            let packet = try APRSBeaconTemplate(callsign:draft.callsign,path:draft.path,symbol:draft.symbol,comment:draft.comment,messaging:false).packet(at:fix)
            check(movingWire.written == [KISSFrame.data(packet.ax25)] && moving.navigation.submitted == 1, "Movement sends exactly the current fix through the proven writer; no command frames")
            check(moving.beaconBlocker != nil, "Separate manual review cannot overlap an armed movement session")
            moving.beaconDraft.comment = "Changed after arm"
            check(!moving.navigation.armed, "Editing approved beacon fields invalidates the RF session")
        } else if mode == 1 {
            movingWire.pauseRead(); try await wait("Movement worker held") { movingWire.readBlocked }
            moving.navigation.arm(moving.navigation.preview!.id,confirmed:true)
            try await wait("Movement queued") { moving.beaconSending }
            check(hub.registry.leases.count == 2, "Movement queued frame retains the physical-radio control reservation")
            moving.setForeground(false)
            try await wait("Movement cancelled by background") { !moving.beaconSending }
            movingWire.resumeRead()
            check(!moving.navigation.armed && !moving.navigation.tracking && movingWire.written.isEmpty, "iPhone background cancels queued movement RF and location, without rearming")
        } else {
            movingWire.failNextWrite(); moving.navigation.arm(moving.navigation.preview!.id,confirmed:true)
            try await wait("Uncertain movement write closed") { !moving.active }
            check(moving.beaconRecoveryRequired && !moving.navigation.armed && movingWire.written.count == 1,
                  "Uncertain movement writes use persisted radio recovery and never retry")
            moving.acknowledgeBeaconRecovery()
        }
        await moving.stopAndWait()
        check(hub.registry.leases.isEmpty, "Movement lifecycle releases all ownership only after close")
        time.addTimeInterval(11); foreground = true
    }

    // The Kenwood/generic USB position sender checks freshness/cancellation at
    // the actual worker boundary too; a stale queued position is not RF data.
    for cancelled in [false,true] {
        let wire = BeaconWire(writable:true)
        let serial = APRSSerialInput(discover:{ [port] },connect:{ _,_,_ in wire })
        serial.refreshPorts(); serial.start(portID:port.id,source:.kiss,baud:115_200,allowTransmit:true) { _ in }
        try await wait("Position USB connected") { serial.isConnected }
        wire.pauseRead(); try await wait("Position USB queue held") { wire.readBlocked }
        let date = Date.now
        let fix = try APRSPositionFix(source:.device,provider:"synthetic-device",latitude:34,longitude:-84,
            timestamp:date.addingTimeInterval(cancelled ? 0 : -29.98),receivedAt:date,accuracy:5)
        let packet = try APRSBeaconTemplate(callsign:"N0USER",path:"",symbol:">",comment:"Queued position",messaging:false).packet(at:fix)
        let sender = serial.positionBeaconSender()!
        let queued = Task { () -> Bool in do { try await sender(packet,fix,30); return true } catch { return false } }
        try await Task.sleep(for:.milliseconds(50))
        if cancelled { queued.cancel() }
        wire.resumeRead()
        let sent = await queued.value
        check(!sent && wire.written.isEmpty && serial.isConnected,
              cancelled ? "Cancelling queued GPS beacon prevents USB output without closing reception" : "GPS age expiry in the USB queue prevents output without closing reception")
        await serial.stopAndWait()
    }

    // Exercise the real writable USB serial implementation against a PTY.
    let terminal = try PseudoTerminal()
    let nativeEndpoint = RadioEndpoint(id: "usb:\(terminal.port.id)", kind: .usbSerial, label: "PTY")
    let nativeID = try hub.registry.identify(endpoint: nativeEndpoint, driver: .ferrite, identity: "5152535455565758595a5b5c", name: "Native PTY Radtel", evidence: .reportedHardware)
    let native = RadtelAPRS(radioID: nativeID, hub: hub, preferences: prefs, discover: { [port = terminal.port] in [port] }, isForeground: { true })
    native.beaconDraft = draft
    native.start(endpointID: nativeEndpoint.id, confirmsCableAndKISS: true, allowBeaconTransmit: true)
    try await wait("Native writable USB") { native.connected }
    native.reviewBeacon(); let nativePreview = native.beaconPreview!
    try await render(RadtelBeaconReviewView(receiver: native, preview: nativePreview), "beacon-review", .init(width: 568, height: 580), prefs)
    check(!terminal.hasOutput, "Rendering the review performs no submission")
    native.transmitBeacon(nativePreview.id, confirmsRadioSettings: true)
    try await wait("Native reviewed handoff") { native.beaconHandoffs == 1 }
    var received: [UInt8] = []
    let target = KISSFrame.data(expected.ax25)
    for _ in 0..<200 {
        var bytes = [UInt8](repeating: 0, count: 1024)
        let n = Darwin.read(terminal.master, &bytes, bytes.count)
        if n > 0 { received += bytes.prefix(n) }
        if received.count >= target.count { break }
        try await Task.sleep(for: .milliseconds(5))
    }
    check(received == target && !terminal.hasOutput, "Real serial driver emits exactly one reviewed KISS frame and no command/startup/extra packets")
    await native.stopAndWait()
    check(hub.registry.leases.isEmpty, "All beacon ownership closes cleanly")
    print("Reviewed Radtel USB beacons: \(checks) checks passed; fake transports and native PTY only, no physical radio or RF.")
    return checks
}
