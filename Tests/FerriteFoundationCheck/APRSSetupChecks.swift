import Foundation

@MainActor private final class APRSDevice {
    var record: [UInt8] = {
        var b = [UInt8](repeating: 0, count: 129)
        b[0] = 206; b[1] = 112; b[3] = 0; b[4] = 2; b[7] = 7
        b[24] = 16; b[25] = 3; b[27] = 30; b[28] = 1
        b.replaceSubrange(29..<38, with: Array("Untouched".utf8)); b[73] = 42; b[128] = 4
        return b
    }()
    var state = Fixtures.state
    var mode = "Off"
    var port = "Bluetooth"
    var cable = "Link"
    var uid: [UInt8] = Array(1...12)
    var firmware = "v0.9.8"
    var commandsSupported = true
    var gpsRecord: [UInt8] = [0,0,3,0,135,211,86,20,79,210,121,205,2,0]
    var frequency: String {
        let value = UInt16(record[0]) | UInt16(record[1]) << 8
        return String(format: "%.3f", value == 0 ? 144.390 : Double(value) / 200)
    }
    var live: [UInt8] {
        var value = state
        if mode == "KISS" {
            value[74] |= 16
            let raw = UInt16(record[0]) | UInt16(record[1]) << 8
            let f = raw == 0 ? UInt32(14_439_000) : UInt32(raw) * 500
            for i in 0..<4 { value[79+i] = UInt8(truncatingIfNeeded: f >> (i*8)) }
            value[83] = 0; value[84] = record[3]
        } else { value[74] &= ~16 }
        return value
    }
}

@MainActor private final class APRSBytes: RadioByteTransport {
    var onEvent: ((RadioByteEvent) -> Void)?
    let device: APRSDevice
    var frames: [FerriteFrame] = []
    var dropWriteReply = false
    var wrongReadback = false
    var failSecondCommand = false
    var holdClose = false
    var closePending: (() -> Void)?
    var hook: ((FerriteFrame) -> Void)?
    var changes: [FerriteFrame] { frames.filter { $0.type == 17 || ($0.type == 49 && String(decoding: $0.payload, as: UTF8.self).hasPrefix("set ")) } }
    init(_ device: APRSDevice) { self.device = device }
    func connect() { onEvent?(.opened) }
    func disconnect(completion: @escaping () -> Void) { if holdClose { closePending = completion } else { completion() } }
    func write(_ bytes: [UInt8], completion: @escaping (Bool) -> Void) {
        var decoder = FerriteStreamDecoder(); let frame = decoder.append(bytes)[0]
        frames.append(frame); completion(true); hook?(frame)
        let version = [UInt8(device.firmware.utf8.count)] + Array(device.firmware.utf8)
        var payload: [UInt8]
        switch frame.type {
        case 1: payload = [0, 1, 240, 1] + version + [1, device.commandsSupported ? 4 : 0, 1, 1, 0, 0, 0, 0]
        case 2: payload = [0] + version + [0,0,0,0,0,0,0,0,6] + Array("N0CALL".utf8) + [1] + device.uid + [1,1]
        case 52: payload = [0] + device.live
        case 16:
            if frame.payload == [14,0,0,0,0,14] { payload = [0,14,0] + device.gpsRecord; break }
            precondition(frame.payload.count == 6 && frame.payload[0...2] == [5,0,0] && frame.payload[5] == 200, "Only bounded APRS record reads, never whole-radio settings")
            let offset = Int(frame.payload[3]) | Int(frame.payload[4]) << 8
            var record = device.record
            if wrongReadback, !changes.isEmpty { record[7] ^= 1 }
            payload = [0, UInt8(record.count), 0] + record.dropFirst(offset).prefix(200)
        case 17:
            precondition(frame.payload.count == 136 && Array(frame.payload.prefix(7)) == [5,0,0,0,0,129,0], "One atomic dedicated APRS record write only")
            device.record = Array(frame.payload.dropFirst(7)); payload = [0]
            if device.record[0] == 206 && device.record[1] == 112 { device.record[0] = 0; device.record[1] = 0 }
            if dropWriteReply { return }
        case 49:
            let line = String(decoding: frame.payload, as: UTF8.self)
            if failSecondCommand, line == "set 0 5 3 KISS" { payload = [9]; break }
            let text: String
            switch line {
            case "get 0 5 3": text = "0 5 3 APRS mode: \(device.mode)\n"
            case "get 0 5 8": text = "0 5 8 KISS port: \(device.port)\n"
            case "get 0 9 2 3": text = "0 9 2 3 Cable port: \(device.cable)\n"
            case "get 0 5 4": text = "0 5 4 APRS frequency: \(device.frequency) (not the default)\n"
            case "set 0 5 3 Off": device.mode = "Off"; text = "0 5 3 APRS mode: Off\n"
            case "set 0 5 3 KISS": device.mode = "KISS"; text = "0 5 3 APRS mode: KISS\n"
            case "set 0 5 8 Cable": device.port = "Cable"; text = "0 5 8 KISS port: Cable\n"
            case "set 0 5 8 Bluetooth": device.port = "Bluetooth"; text = "0 5 8 KISS port: Bluetooth\n"
            case "set 0 9 2 3 Link": device.cable = "Link"; text = "0 9 2 3 Cable port: Link\n"
            default: preconditionFailure("Arbitrary terminal/key/packet command escaped the setup whitelist: \(line)")
            }
            payload = [0, 0] + Array(text.utf8)
            if dropWriteReply, line.hasPrefix("set ") { return }
        default: preconditionFailure("Unexpected radio command; no KEY, BEACON, KISS exit, settings image or PTT permitted")
        }
        onEvent?(.bytes(try! FerriteWire.encode(.init(type: frame.type | 128, sequence: frame.sequence, payload: payload))))
    }
}

@MainActor private final class APRSRig {
    let suite = "FerriteAPRSSetupQA.\(UUID())"
    let device = APRSDevice()
    let hub: FerriteRadioHub
    let usb: APRSBytes
    let ble: APRSBytes
    let usbEndpoint = RadioEndpoint(id: "usb:aprs-setup", kind: .usbSerial, label: "USB")
    let bleEndpoint = RadioEndpoint(id: "ble:aprs-setup", kind: .bluetoothLE, label: "BLE")
    var session: FerriteRadioSession { hub.sessions[usbEndpoint.id]! }
    var second: FerriteRadioSession { hub.sessions[bleEndpoint.id]! }
    var radioID: UUID { hub.radio(for: usbEndpoint.id)!.id }
    init(commandsSupported: Bool = true) {
        hub = FerriteRadioHub(defaults: UserDefaults(suiteName: suite)!); hub.aprsQuietPeriod = .zero
        usb = APRSBytes(device); ble = APRSBytes(device)
        device.commandsSupported = commandsSupported
        hub.makeUSB = { [usb] _ in usb }; hub.makeBluetooth = { [ble] _ in ble }
        hub.updateCandidates([usbEndpoint], kind: .usbSerial); hub.updateCandidates([bleEndpoint], kind: .bluetoothLE)
        hub.connect(usbEndpoint); hub.connect(bleEndpoint)
    }
    func close() { hub.stopAll(); usb.closePending?(); ble.closePending?(); UserDefaults(suiteName: suite)!.removePersistentDomain(forName: suite) }
}

@MainActor func checkFerriteAPRSSetup() async throws -> Int {
    var count = 0
    func check(_ value: @autoclosure () -> Bool, _ message: String) { count += 1; precondition(value(), message) }
    func rejects(_ label: String, _ work: () async throws -> Void) async {
        do { try await work(); preconditionFailure(label) } catch { count += 1 }
    }
    let input = try FerriteAPRSInput(mhz: "144.800", power: 1)
    check(input.frequency5kHz == 28_960 && input.frequencyText == "144.800", "Exact frequency units: APRS record uses 5 kHz, not Link slot's 10 Hz")
    for bad in ["", "nan", "144.391", "144.390001", "63.995", "300.005", "1e2", "145,5"] {
        await rejects("Invalid APRS frequency accepted: \(bad)") { _ = try FerriteAPRSInput(mhz: bad, power: 0) }
    }
    await rejects("Invalid power accepted") { _ = try FerriteAPRSInput(mhz: "144.390", power: 3) }
    let record = try FerriteAPRSRecord(APRSDevice().record)
    check(record.frequencyHz == 144_390_000 && record.path == "WIDE1-1,WIDE2-1" && record.comment == "Untouched", "Independent APRS record fixture decoding")
    for length in [0, 23, 26, 71, 126, 130, 512] { await rejects("Unknown schema accepted") { _ = try FerriteAPRSRecord([UInt8](repeating: 0, count: length)) } }
    for (offset, value): (Int, UInt8) in [(2,18),(3,3),(4,6),(5,0x80),(6,2),(7,16),(24,7),(25,6),(26,10),(27,9),(28,3),(69,5),(70,8),(71,2),(72,0x80),(127,4),(128,5)] {
        var invalid = record.bytes; invalid[offset] = value
        await rejects("Out-of-range APRS field accepted") { _ = try FerriteAPRSRecord(invalid) }
    }
    for reply: [UInt8] in [[1]+Array("0 5 3 Mode: Off\n".utf8), [0]+Array("0 5 8 Mode: Off\n".utf8), [0]+Array("0 5 3 Mode: Off\nInjected\n".utf8)] {
        await rejects("Unbounded/mismatched terminal reply accepted") { _ = try FerriteAPRSCommand.get(.mode).value(reply) }
    }
    do {
        let rig = APRSRig(); defer { rig.close() }
        let snapshot = try await rig.session.readAPRSSettings()
        check(snapshot.identity.callsign == "N0CALL" && snapshot.mode == .off && snapshot.port == .bluetooth && snapshot.cable == .link && snapshot.frequencyHz == 144_390_000, "Read exact current callsign/routing/config from one verified Link owner")
        check(rig.usb.changes.isEmpty && rig.ble.changes.isEmpty && rig.hub.registry.leases.count == 2, "Read and snapshot never write settings, key radio, change ownership or disturb other Link")
        let before = rig.device.record, beforeAB = Array(rig.device.live[16..<74])
        let review = try await rig.session.prepareAPRSSetup(.settings(input))
        check(rig.usb.changes.isEmpty, "Review refreshes settings without writing")
        let after = try await rig.session.applyAPRSSetup(review)
        check(rig.usb.changes.count == 1 && rig.usb.changes[0].type == 17, "Focused apply emits exactly one dedicated APRS record write")
        check(after.frequencyHz == 144_800_000 && after.record.power == 1, "Apply requires independent frequency/power readback")
        check(before.indices.filter { before[$0] != rig.device.record[$0] }.allSatisfy { [0,1,3].contains($0) }, "Every unrelated APRS byte is preserved")
        check(Array(rig.device.live[16..<74]) == beforeAB && rig.second.phase == .live && rig.hub.registry.leases.count == 2, "A/B slots, other Link and lease state preserved")
        await rejects("Consumed setup review replayed") { _ = try await rig.session.applyAPRSSetup(review) }
        check(rig.usb.changes.count == 1, "No duplicate write on replay")
    }
    do {
        let rig = APRSRig(); defer { rig.close() }
        rig.device.mode = "KISS"; rig.device.port = "Bluetooth"
        rig.second.stop()
        await rejects("RF setting change while KISS still selected") { _ = try await rig.session.prepareAPRSSetup(.settings(input)) }
        await rejects("Control Link switched itself into KISS") { _ = try await rig.session.prepareAPRSSetup(.handoff(.usbKISS)) }
        let read = try await rig.session.readAPRSSettings()
        check(read.mode == .kiss && rig.hub.kissSelected(rig.bleEndpoint) && !rig.hub.kissSelected(rig.usbEndpoint), "Read through other Link updates truthful per-port KISS hints")
        let review = try await rig.session.prepareAPRSSetup(.handoff(.bluetoothLink))
        let after = try await rig.session.applyAPRSSetup(review)
        check(after.mode == .off && rig.usb.changes.map { String(decoding: $0.payload, as: UTF8.self) } == ["set 0 5 3 Off"], "USB Link disables Bluetooth KISS with one exact whitelisted command")
        check(!rig.hub.kissSelected(rig.bleEndpoint) && rig.session.phase == .live && rig.usb.frames.allSatisfy { $0.type != 0x30 }, "Fresh routing readback frees the target hint without KEY events or losing control Link")
        rig.hub.connect(rig.bleEndpoint)
        rig.device.cable = "Auto"
        await rejects("Target Link owner routed into KISS") { _ = try await rig.second.prepareAPRSSetup(.handoff(.usbKISS)) }
        check(rig.ble.changes.isEmpty, "Target endpoint must close before KISS handoff")
        rig.session.stop()
        let usb = try await rig.second.prepareAPRSSetup(.handoff(.usbKISS))
        let on = try await rig.second.applyAPRSSetup(usb)
        check(on.kissPort == .cable && rig.ble.changes.map { String(decoding: $0.payload, as: UTF8.self) } == ["set 0 5 8 Cable", "set 0 5 3 KISS"], "BLE Link sets USB KISS in ordered commands and verifies C frequency/ownership")
        let off = try await rig.second.prepareAPRSSetup(.handoff(.usbLink))
        let restored = try await rig.second.applyAPRSSetup(off)
        check(restored.mode == .off && restored.cable == .link, "Return USB to Link disables KISS and explicitly selects Link rather than Auto")
        check(Array(rig.ble.changes.suffix(2)).map { String(decoding: $0.payload, as: UTF8.self) } == ["set 0 5 3 Off", "set 0 9 2 3 Link"], "USB return uses only exact Off/Link commands")
    }
    for mode in ["Tracker","On","Pager"] {
        let rig = APRSRig(); defer { rig.close() }; rig.device.mode = mode
        await rejects("Native mode silently changed") { _ = try await rig.session.prepareAPRSSetup(.handoff(.bluetoothKISS)) }
        check(rig.usb.changes.isEmpty, "Native APRS/Tracker/Pager is never enabled or silently disabled")
    }
    do {
        let rig = APRSRig(); defer { rig.close() }; rig.device.record[2] = 5
        rig.second.stop()
        await rejects("Leaving KISS could arm native schedule") { _ = try await rig.session.prepareAPRSSetup(.handoff(.bluetoothKISS)) }
        let disable = try FerriteAPRSInput(mhz: "144.390", power: 0, disableNativeBeacons: true)
        let review = try await rig.session.prepareAPRSSetup(.settings(disable))
        _ = try await rig.session.applyAPRSSetup(review)
        check(rig.device.record[2] == 0 && rig.usb.changes.count == 1, "Explicit reviewed disable disarms native automatic beacons without touching routing")
    }
    do {
        let rig = APRSRig(); defer { rig.close() }
        let review = try await rig.session.prepareAPRSSetup(.settings(input))
        rig.device.record[7] = 9
        await rejects("External setting edit ignored") { _ = try await rig.session.applyAPRSSetup(review) }
        check(rig.usb.changes.isEmpty, "Fresh full baseline prevents overwriting a concurrent SSID/comment/path edit")
    }
    do {
        let rig = APRSRig(); defer { rig.close() }
        let review = try await rig.session.prepareAPRSSetup(.settings(input))
        rig.device.uid = Array(2...13)
        await rejects("Changed radio UID accepted") { _ = try await rig.session.applyAPRSSetup(review) }
        check(rig.usb.changes.isEmpty, "Moved/changed radio never reaches write entry point")
    }
    do {
        let rig = APRSRig(); defer { rig.close() }
        let review = try await rig.session.prepareAPRSSetup(.settings(input))
        rig.hub.setPacketActivity(.init(connected: true, stopping: false, packetCount: 0, status: "RX"), endpointID: rig.bleEndpoint.id)
        await rejects("Packet owner bypassed") { _ = try await rig.session.applyAPRSSetup(review) }
        check(rig.usb.changes.isEmpty, "Packet ownership rechecked at apply, not just review")
        rig.hub.aprsQuietPeriod = .milliseconds(30); rig.hub.setPacketActivity(nil, endpointID: rig.bleEndpoint.id)
        check(rig.hub.aprsWriteBlocker(radioID: rig.radioID) != nil, "Closed packet receiver requires bounded queue-settle window")
        try await Task.sleep(for: .milliseconds(35))
        check(rig.hub.aprsWriteBlocker(radioID: rig.radioID) == nil, "Settle window ends without opening another connection")
    }
    do {
        let rig = APRSRig(); defer { rig.close() }
        let review = try await rig.session.prepareAPRSSetup(.settings(input))
        rig.usb.wrongReadback = true
        await rejects("Write ACK mistaken for successful setup") { _ = try await rig.session.applyAPRSSetup(review) }
        check(rig.usb.changes.count == 1, "Bad independent readback never causes retry or automatic rollback")
    }
    do {
        let rig = APRSRig(); defer { rig.close() }; rig.device.port = "Cable"
        rig.second.stop()
        let review = try await rig.session.prepareAPRSSetup(.handoff(.bluetoothKISS))
        rig.usb.failSecondCommand = true
        await rejects("Partial handoff claimed success") { _ = try await rig.session.applyAPRSSetup(review) }
        check(rig.device.port == "Bluetooth" && rig.device.mode == "Off" && rig.usb.changes.count == 2, "Partial handoff leaves explicit uncertainty, never compensating/replaying commands")
    }
    do {
        let rig = APRSRig(); defer { rig.close() }
        let review = try await rig.session.prepareAPRSSetup(.settings(input))
        let parent = rig.hub.registry.leases.first { $0.endpointID == rig.bleEndpoint.id }!.id
        let other = try rig.hub.registry.acquireFerriteControl(parentID: parent, expectedRadioID: review.radioID)
        await rejects("Other endpoint control owner bypassed") { _ = try await rig.session.applyAPRSSetup(review) }
        check(rig.usb.changes.isEmpty, "Tuning and APRS setup share physical-radio control exclusion")
        rig.hub.registry.release(other)
    }
    do {
        let rig = APRSRig(); defer { rig.close() }
        let review = try await rig.session.prepareAPRSSetup(.settings(input))
        await rejects("Review accepted by different endpoint") { _ = try await rig.second.applyAPRSSetup(review) }
        rig.hub.cancelTuningReviews()
        await rejects("Background-invalidated review accepted") { _ = try await rig.session.applyAPRSSetup(review) }
        check(rig.usb.changes.isEmpty && rig.ble.changes.isEmpty, "Background and endpoint mismatch cannot send commands")
    }
    do {
        let rig = APRSRig(); defer { rig.close() }
        rig.session.aprsSetup.prepare(.settings(input))
        while rig.session.aprsSetup.busy { await Task.yield() }
        let review = rig.session.aprsSetup.review!
        rig.session.aprsSetup.apply(review); rig.session.aprsSetup.apply(review)
        while rig.session.aprsSetup.busy { await Task.yield() }
        check(rig.session.aprsSetup.result?.hasPrefix("Verified") == true && rig.usb.changes.count == 1, "Shared Mac/phone controller double Apply emits one verified write")
    }
    for failure in 0..<4 {
        let device = APRSDevice(), wire = APRSBytes(device)
        if failure == 0 { device.commandsSupported = false }
        if failure == 1 { device.firmware = "v0.9.9" }
        let endpoint = RadioEndpoint(id: "usb:bounded-setup", kind: .usbSerial, label: "USB")
        let session = FerriteRadioSession(endpoint: endpoint, transport: wire, requestTimeout: .milliseconds(30), reviewLifetime: failure == 2 ? -1 : 60)
        let id = UUID(); var released = false
        session.tuningRadioID = { id }; session.acquireTuningControl = { _ in UUID() }; session.releaseTuningControl = { _ in released = true }
        session.start(); defer { session.stop() }
        if failure < 2 {
            await rejects("Missing capabilities or unreviewed firmware allowed a write") { _ = try await session.prepareAPRSSetup(.settings(input)) }
            check(wire.changes.isEmpty, "Unsupported capability/firmware is read-only")
        } else {
            let review = try await session.prepareAPRSSetup(.settings(input))
            if failure == 3 { wire.dropWriteReply = true }
            await rejects("Expiry/lost reply claimed success") { _ = try await session.applyAPRSSetup(review) }
            check(wire.changes.count == (failure == 2 ? 0 : 1), "Expired reviews never write; missing ACK never retries")
            if failure == 3 { check(session.phase == .failed && released, "Lost ACK timeout closes and releases after transport closure") }
        }
    }
    do {
        let rig = APRSRig(); defer { rig.close() }
        let review = try await rig.session.prepareAPRSSetup(.settings(input))
        rig.usb.dropWriteReply = true; rig.usb.holdClose = true
        let applying = Task { try await rig.session.applyAPRSSetup(review) }
        while rig.usb.changes.isEmpty { await Task.yield() }
        rig.session.stop()
        await rejects("Stop during setup mistaken for failure before write") { _ = try await applying.value }
        check(rig.session.phase == .stopping && rig.hub.registry.leases.contains { $0.access == .control }, "Uncertain write retains control through delayed transport close")
        rig.usb.closePending?()
        check(rig.hub.registry.leases.count == 1 && rig.second.phase == .live && rig.usb.changes.count == 1, "Confirmed close releases only affected endpoint; other Link stays live without replay")
    }
    do {
        let rig = APRSRig(); defer { rig.close() }; rig.second.stop()
        let review = try await rig.session.prepareAPRSSetup(.handoff(.bluetoothKISS))
        var blocked = false
        rig.usb.hook = { frame in
            if frame.type == 49 && String(decoding: frame.payload, as: UTF8.self).hasPrefix("set ") {
                do { _ = try rig.hub.registry.acquire(endpointID: rig.bleEndpoint.id, driver: .ferrite, access: .observation) }
                catch { blocked = true }
                rig.hub.connect(rig.bleEndpoint)
            }
        }
        let after = try await rig.session.applyAPRSSetup(review)
        check(blocked && rig.second.phase == .stopped && after.kissPort == .bluetooth, "Routing reservation blocks new Link/packet observers throughout switching")
        check(rig.hub.registry.leases.count == 1, "Successful readback releases routing child but retains control Link observation")
        rig.usb.hook = nil
    }
    do {
        let rig = APRSRig(); defer { rig.close() }; rig.second.stop()
        let review = try await rig.session.prepareAPRSSetup(.handoff(.bluetoothKISS))
        rig.usb.dropWriteReply = true; rig.usb.holdClose = true
        let applying = Task { try await rig.session.applyAPRSSetup(review) }
        while rig.usb.changes.isEmpty { await Task.yield() }
        rig.session.stop()
        await rejects("Stopped routing command claimed verified") { _ = try await applying.value }
        check(rig.hub.registry.blocker(endpointID: rig.bleEndpoint.id, driver: .ferrite, access: .observation) != nil, "Uncertain handoff reserves target through actual control transport closure")
        rig.usb.closePending?()
        check(rig.hub.registry.leases.isEmpty && rig.usb.changes.count == 1, "Confirmed close releases routing reservation with no replay")
    }
    do {
        let rig = APRSRig(); defer { rig.close() }
        let input = try FerriteAPRSInput(mhz: "144.390", power: 2)
        let review = try await rig.session.prepareAPRSSetup(.settings(input))
        let after = try await rig.session.applyAPRSSetup(review)
        check(after.record.frequency5kHz == 0 && after.frequencyHz == 144_390_000 && after.record.power == 2, "Region-default frequency normalization is verified by independent resolved frequency")
        await rejects("Canonical default treated as a changed RF setting") { _ = try await rig.session.prepareAPRSSetup(.settings(input)) }
        check(rig.usb.changes.count == 1, "No rewrite solely to replace canonical zero with explicit regional frequency")
    }
    do {
        let rig = APRSRig(commandsSupported: false); defer { rig.close() }
        rig.second.stop(); rig.device.mode = "KISS"; rig.device.port = "Bluetooth"
        rig.session.aprsSetup.read()
        while rig.session.aprsSetup.busy { await Task.yield() }
        let basic = rig.session.aprsSetup.recordReadback
        check(basic?.identity.callsign == "N0CALL" && basic?.record.frequencyHz == 144_390_000 && basic?.record.ssid == 7, "User firmware without CMD reads dedicated APRS fields through the retained USB Link")
        check((basic?.state.slots[2].flags ?? 0) & 16 != 0, "Basic read retains separately labeled radio-reported APRS slot state")
        check(rig.session.aprsSetup.snapshot == nil && rig.session.aprsSetup.review == nil, "Record-only read cannot fabricate routing or expose a writable setup grant")
        check(rig.session.aprsSetup.result?.hasPrefix("APRS record read successfully") == true, "Record-only firmware gets a successful-read result and actionable capability guidance")
        check(!rig.usb.frames.contains { $0.type == 49 || $0.type == 17 } && rig.usb.changes.isEmpty, "User firmware fallback emits no CMD, WRITE or terminal probe")
        check(!rig.hub.kissSelected(rig.bleEndpoint), "Basic record read never promotes guessed routing into persisted KISS evidence")
        rig.session.aprsSetup.prepare(.settings(input))
        while rig.session.aprsSetup.busy { await Task.yield() }
        check(rig.session.aprsSetup.review == nil && rig.usb.changes.isEmpty, "Record-only read does not bypass the command capability gate for writes")
        rig.device.record[0] = 0; rig.device.record[1] = 0
        let region = try await rig.session.readAPRSRecordSettings()
        check(region.record.frequencyHz == nil && region.state.slots[2].frequencyHz == 144_390_000, "Canonical region default stays unresolved in the record, separate from live C frequency")
        rig.usb.hook = { frame in if frame.type == 52 { rig.device.record[7] ^= 1 } }
        await rejects("Record-only read mixed fields across a front-panel change") { _ = try await rig.session.readAPRSRecordSettings() }
        rig.usb.hook = nil
        rig.device.uid = Array(2...13)
        await rejects("Record-only read accepted changed radio identity") { _ = try await rig.session.readAPRSRecordSettings() }
        check(rig.usb.changes.isEmpty, "All failed basic reads remain read-only")
    }
    do {
        let rig = APRSRig(commandsSupported: false); defer { rig.close() }
        rig.device.state[6] = 2
        let date = Date.now
        let fix = try await rig.session.readBeaconGPS(for: rig.radioID, at: date)
        check(fix?.source == .radio && abs((fix?.latitude ?? 0)-34.1234567) < 0.0000001, "Native radio GPS latitude and provenance use the binary RADIO record, without CMD")
        check(abs((fix?.longitude ?? 0) + 84.7654321) < 0.0000001 && fix?.timestamp == date.addingTimeInterval(-2), "Signed longitude and source-reported fix age are preserved")
        check(fix?.accuracy == nil && rig.usb.changes.isEmpty && !rig.usb.frames.contains { $0.type == 49 }, "No invented GPS accuracy, terminal probe, routing or settings write")
        for kind: UInt8 in [0,1,4] {
            rig.device.gpsRecord[2] = kind
            let absent = try await rig.session.readBeaconGPS(for: rig.radioID)
            check(absent == nil, "Fixed, absent and phone-injected positions are not native radio GPS")
        }
        rig.device.gpsRecord[2] = 3; rig.device.gpsRecord[12] = 31
        let stale = try await rig.session.readBeaconGPS(for: rig.radioID)
        check(stale == nil, "Stale native radio GPS not published")
        rig.device.gpsRecord[12] = 0; rig.device.state[6] = 1
        let searching = try await rig.session.readBeaconGPS(for: rig.radioID)
        check(searching == nil, "Searching STATE cannot assert a current GPS fix")
        await rejects("Wrong physical radio GPS read accepted") { _ = try await rig.session.readBeaconGPS(for: UUID()) }
        check(rig.usb.changes.isEmpty, "Every GPS read remains read-only")
    }
    print("Ferrite APRS setup: \(count) checks passed; constrained settings/routing, simulated Link only, no physical radio or RF.")
    return count
}
