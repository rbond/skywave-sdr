import Foundation

@MainActor private final class TuneDevice {
    var state = Fixtures.state
    var uid: [UInt8] = Array(1...12)
    var tone: UInt16 = 0
    func slot(_ n: Int) -> [UInt8] {
        let at = 16 + 29 * n, flags = state[at]
        return [UInt8(n), state[1] == n ? 1 : 0] + Array(state[(at + 1)...(at + 2)]) +
            Array(state[(at + 5)...(at + 10)]) + [UInt8(truncatingIfNeeded: tone), UInt8(tone >> 8), 0, 0, 0, 0, 0, 0,
                (flags & 16 != 0 ? 2 : 0) | (flags & 2 != 0 ? 4 : 0)]
    }
}

@MainActor private final class TuneBytes: RadioByteTransport {
    let device: TuneDevice
    var onEvent: ((RadioByteEvent) -> Void)?
    var frames: [FerriteFrame] = []
    var writes: [FerriteFrame] { frames.filter { $0.type == 0x16 && $0.payload.count > 1 } }
    var hook: ((FerriteFrame) -> Void)?
    var dropWriteReply = false
    var badAck = false
    var refuse = false
    var holdClose = false
    var closePending: (() -> Void)?
    init(_ device: TuneDevice) { self.device = device }
    func connect() { onEvent?(.opened) }
    func disconnect(completion: @escaping () -> Void) { if holdClose { closePending = completion } else { completion() } }
    func write(_ bytes: [UInt8], completion: @escaping (Bool) -> Void) {
        var decoder = FerriteStreamDecoder()
        let frame = decoder.append(bytes)[0]; frames.append(frame); completion(true)
        if frame.type != 22 || frame.payload.count == 1 {
            precondition(!bytes.contains(0xC0), "Discovery/read frames avoid KISS delimiters")
        }
        hook?(frame)
        let version: [UInt8] = [6] + Array("v0.9.8".utf8)
        var payload: [UInt8]
        switch frame.type {
        case 1: payload = [0, 1, 240, 1] + version + [1, 2, 1, 1, 0, 0, 0, 0]
        case 2: payload = [0] + version + [0, 0, 0, 0, 0, 0, 0, 0, 0, 1] + device.uid + [1, 1]
        case 52: payload = [0] + device.state
        case 22:
            let slot = Int(frame.payload[0]), at = 16 + slot * 29
            if frame.payload.count > 1 {
                precondition(frame.payload.count == 7 && frame.payload[1] == 0x23, "Only FREQ|MODE|VFO may be written")
                if refuse { payload = [9]; break }
                device.state[at] &= ~1
                device.state[at + 1] = 255; device.state[at + 2] = 255
                device.state.replaceSubrange((at + 5)...(at + 8), with: frame.payload[2...5])
                device.state[at + 9] = frame.payload[6]
                if dropWriteReply { return }
            }
            payload = [0] + device.slot(slot)
            if badAck, frame.payload.count > 1 { payload[5] ^= 1 }
        default: preconditionFailure("Unexpected command; no keys, PTT, records or APRS commands permitted")
        }
        onEvent?(.bytes(try! FerriteWire.encode(.init(type: frame.type | 128, sequence: frame.sequence, payload: payload))))
    }
}

@MainActor private final class TuneRig {
    let suite = "FerriteTuning.\(UUID())"
    let hub: FerriteRadioHub
    let device = TuneDevice()
    let usb: TuneBytes
    let ble: TuneBytes
    let usbEndpoint = RadioEndpoint(id: "usb:tune", kind: .usbSerial, label: "USB")
    let bleEndpoint = RadioEndpoint(id: "ble:tune", kind: .bluetoothLE, label: "Bluetooth")
    var session: FerriteRadioSession { hub.sessions[usbEndpoint.id]! }
    var second: FerriteRadioSession { hub.sessions[bleEndpoint.id]! }
    init() {
        hub = FerriteRadioHub(defaults: UserDefaults(suiteName: suite)!)
        usb = TuneBytes(device); ble = TuneBytes(device)
        hub.makeUSB = { [usb] _ in usb }; hub.makeBluetooth = { [ble] _ in ble }
        hub.updateCandidates([usbEndpoint], kind: .usbSerial); hub.updateCandidates([bleEndpoint], kind: .bluetoothLE)
        hub.connect(usbEndpoint); hub.connect(bleEndpoint)
    }
    func close() { hub.stopAll(); UserDefaults(suiteName: suite)!.removePersistentDomain(forName: suite) }
}

@MainActor func checkFerriteTuning() async throws -> Int {
    var count = 0
    func check(_ condition: @autoclosure () -> Bool, _ message: String) { count += 1; precondition(condition(), message) }
    func reject(_ message: String, _ work: () async throws -> Void) async {
        do { try await work(); preconditionFailure(message) } catch { count += 1 }
    }
    let input = try FerriteTuneInput(slot: 0, mhz: "145.520000", mode: .nfm)
    check(input.frequency10Hz == 14_552_000 && input.slotPayload == [0, 0x23, 192, 11, 222, 0, 1], "Independent exact tuning wire fixture")
    for value in ["", "nan", "1e2", "-145", "145,520", "145.520001", "17.99999", "630.00001", "755.99999", "1300.00001"] {
        await reject("Bad frequency \(value)") { _ = try FerriteTuneInput(slot: 0, mhz: value, mode: .fm) }
    }
    for value in ["18", "630", "756", "1300", "145.00001"] {
        _ = try FerriteTuneInput(slot: 2, mhz: value, mode: .nam); count += 1
    }
    do {
        let rig = TuneRig(); defer { rig.close() }
        let untouched = Array(rig.device.state[45...102])
        let review = try await rig.session.prepareTuning(input)
        check(rig.usb.writes.isEmpty && review.before.channel == 0, "Review reads a memory slot but does not write")
        check(Array(rig.usb.frames.suffix(3)).map(\.type) == [2, 52, 22], "Review refreshes identity, live state and full slot")
        try await rig.session.applyTuning(review)
        check(rig.usb.writes.count == 1 && rig.usb.writes[0].payload == input.slotPayload, "Apply emits exactly one constrained write")
        check(Array(rig.device.state[45...102]) == untouched && rig.device.state[1] == 2, "Other slots and active slot remain unchanged")
        check(rig.session.state?.slots[0].frequencyHz == 145_520_000 && rig.session.state?.slots[0].source == "VFO", "Independent state readback confirms frequency and VFO")
        check(Array(rig.usb.frames.suffix(3)).map(\.type) == [2, 52, 22], "Success requires independent readback, not just ACK")
        check(rig.second.phase == .live && rig.hub.registry.leases.count == 2, "Other endpoint observation remains alive; operation ownership released")
        await reject("Consumed review cannot replay") { try await rig.session.applyTuning(review) }
        check(rig.usb.writes.count == 1, "No duplicate send after consumed review")
    }
    for bit: UInt8 in [2, 16, 32, 128] {
        let rig = TuneRig(); defer { rig.close() }
        rig.device.state[16] |= bit
        await reject("Scan/APRS/broadcast/off slot blocked") { _ = try await rig.session.prepareTuning(input) }
        check(rig.usb.writes.isEmpty, "Blocked slots never write")
    }
    for bit: UInt8 in [1, 4] {
        let rig = TuneRig(); defer { rig.close() }; rig.device.state[2] |= bit
        await reject("TX/lock blocked") { _ = try await rig.session.prepareTuning(input) }
        check(rig.usb.writes.isEmpty, "TX/lock never writes")
    }
    do {
        let rig = TuneRig(); defer { rig.close() }
        let c = try FerriteTuneInput(slot: 2, mhz: "144.390", mode: .fm)
        await reject("APRS slot C blocked") { _ = try await rig.session.prepareTuning(c) }
        rig.device.state[74] &= ~16
        let review = try await rig.session.prepareTuning(c); try await rig.session.applyTuning(review)
        check(rig.usb.writes.first?.payload.first == 2, "Free slot C is tunable without changing active slot")
    }
    for drift in 0..<4 {
        let rig = TuneRig(); defer { rig.close() }
        let review = try await rig.session.prepareTuning(input)
        switch drift {
        case 0: rig.device.tone = 100
        case 1: rig.device.state[21] ^= 1
        case 2: rig.device.state[1] = 0
        default: rig.session.invalidateTuning()
        }
        await reject("Changed state/tones/context invalidates review") { try await rig.session.applyTuning(review) }
        check(rig.usb.writes.isEmpty, "Preflight drift never writes")
    }
    do {
        let rig = TuneRig(); defer { rig.close() }
        let review = try await rig.session.prepareTuning(input)
        rig.device.uid = Array(2...13)
        await reject("Moved cable radio cannot receive reviewed tuning") { try await rig.session.applyTuning(review) }
        check(rig.usb.writes.isEmpty && rig.session.phase == .failed, "Identity mismatch closes before write")
    }
    do {
        let rig = TuneRig(); defer { rig.close() }
        let review = try await rig.session.prepareTuning(input)
        let parent = rig.hub.registry.leases.first { $0.endpointID == rig.bleEndpoint.id }!.id
        let other = try rig.hub.registry.acquireFerriteControl(parentID: parent, expectedRadioID: review.radioID)
        await reject("Two endpoint writers must serialize") { try await rig.session.applyTuning(review) }
        check(rig.usb.writes.isEmpty, "Concurrent control owner prevents write")
        rig.hub.registry.release(other)
    }
    for failure in 0..<3 {
        let rig = TuneRig(); defer { rig.close() }
        let review = try await rig.session.prepareTuning(input)
        if failure == 0 { rig.usb.refuse = true }
        if failure == 1 { rig.usb.badAck = true }
        if failure == 2 {
            rig.usb.hook = { frame in
                if frame.type == 22 && frame.payload.count > 1 {
                    rig.device.state[50] ^= 1 // unrelated slot changed during write
                }
            }
        }
        await reject("Refused/mismatched ACK or collateral drift cannot report success") { try await rig.session.applyTuning(review) }
        await reject("Failed apply still consumes review") { try await rig.session.applyTuning(review) }
        check(rig.usb.writes.count == 1, "Uncertain/refused operation never retries or rolls back")
        rig.usb.hook = nil
    }
    do {
        let wire = TuneBytes(TuneDevice())
        let endpoint = RadioEndpoint(id: "usb:expire", kind: .usbSerial, label: "USB")
        let session = FerriteRadioSession(endpoint: endpoint, transport: wire, reviewLifetime: -1)
        let radio = UUID(); session.tuningRadioID = { radio }
        session.acquireTuningControl = { _ in preconditionFailure("Expired review must never acquire control") }
        session.start()
        let review = try await session.prepareTuning(input)
        await reject("Expired review cannot apply") { try await session.applyTuning(review) }
        check(wire.writes.isEmpty, "Expired review sends no write")
        session.stop()
    }
    do {
        let rig = TuneRig(); defer { rig.close() }
        let review = try await rig.session.prepareTuning(input)
        await reject("Review from another endpoint cannot apply") { try await rig.second.applyTuning(review) }
        rig.session.tuning.cancelReview()
        await reject("Input edits cancel session grant") { try await rig.session.applyTuning(review) }
        check(rig.usb.writes.isEmpty && rig.ble.writes.isEmpty, "Mismatched endpoint and cancelled review send nothing")
    }
    do {
        let rig = TuneRig(); defer { rig.close() }
        rig.session.tuning.prepare(input)
        while rig.session.tuning.busy { await Task.yield() }
        check(rig.session.tuning.review != nil && rig.usb.writes.isEmpty, "Shared UI model prepares a read-only review")
        let review = rig.session.tuning.review!
        rig.session.tuning.apply(review); rig.session.tuning.apply(review)
        while rig.session.tuning.busy { await Task.yield() }
        check(rig.session.tuning.result?.hasPrefix("Verified") == true && rig.usb.writes.count == 1, "Double UI Apply emits one write and displays verified readback")
    }
    do {
        let rig = TuneRig(); defer { rig.close() }
        let first = try await rig.session.prepareTuning(input)
        let second = try await rig.second.prepareTuning(try FerriteTuneInput(slot: 1, mhz: "443.500", mode: .fm))
        let a = Task { () -> Bool in do { try await rig.session.applyTuning(first); return true } catch { return false } }
        let b = Task { () -> Bool in do { try await rig.second.applyTuning(second); return true } catch { return false } }
        let aa = await a.value, bb = await b.value
        check(aa != bb && rig.usb.writes.count + rig.ble.writes.count == 1, "Simultaneous USB/BLE Apply grants exactly one physical-radio writer")
    }
    do {
        let wire = TuneBytes(TuneDevice()), endpoint = RadioEndpoint(id: "usb:timeout", kind: .usbSerial, label: "USB")
        let session = FerriteRadioSession(endpoint: endpoint, transport: wire, requestTimeout: .milliseconds(25))
        let radio = UUID(); session.tuningRadioID = { radio }
        var released = false
        session.acquireTuningControl = { _ in UUID() }; session.releaseTuningControl = { _ in released = true }
        session.start()
        let review = try await session.prepareTuning(input)
        wire.dropWriteReply = true
        await reject("Write ACK timeout is unverified") { try await session.applyTuning(review) }
        check(session.phase == .failed && wire.writes.count == 1 && released, "Timeout closes transport and releases ownership without replay")
    }
    do {
        let rig = TuneRig(); defer { rig.close() }
        let review = try await rig.session.prepareTuning(input)
        rig.usb.hook = { frame in if frame.type == 22 && frame.payload.count == 1 { rig.session.invalidateTuning() } }
        await reject("Background/dismiss during preflight cancels write") { try await rig.session.applyTuning(review) }
        check(rig.usb.writes.isEmpty, "Invalidation after final read still prevents send")
        rig.usb.hook = nil
    }
    do {
        let rig = TuneRig(); defer { rig.close() }
        let review = try await rig.session.prepareTuning(input)
        rig.usb.dropWriteReply = true; rig.usb.holdClose = true
        let applying = Task { try await rig.session.applyTuning(review) }
        while rig.usb.writes.isEmpty { await Task.yield() }
        rig.session.stop()
        await reject("Stop during write reports uncertainty") { try await applying.value }
        check(rig.session.phase == .stopping && rig.hub.registry.leases.contains { $0.access == .control }, "Uncertain send retains ownership through actual close")
        rig.usb.closePending?()
        check(rig.hub.registry.leases.count == 1 && rig.second.phase == .live, "Actual close releases only stopped connection and its control")
        check(rig.usb.writes.count == 1, "Lost ACK never causes an automatic retry")
    }
    print("Ferrite reviewed tuning: \(count) checks passed")
    return count
}
