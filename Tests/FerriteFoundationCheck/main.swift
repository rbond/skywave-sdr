import Foundation

@MainActor final class FakeRadioBytes: RadioByteTransport {
    var onEvent: ((RadioByteEvent) -> Void)?
    var requests: [FerriteFrame] = []
    var closePending: (() -> Void)?
    var holdClose = false
    var autoReply = true
    var needsPIN = false
    var uid: [UInt8] = Array(1...12)
    var extraReply: FerriteFrame?
    var damagedState = false
    func connect() { onEvent?(.opened) }
    func disconnect(completion: @escaping () -> Void) { if holdClose { closePending = completion } else { completion() } }
    func write(_ bytes: [UInt8], completion: @escaping (Bool) -> Void) {
        var decoder = FerriteStreamDecoder()
        guard let frame = decoder.append(bytes).first else { completion(false); return }
        requests.append(frame); completion(true)
        guard autoReply else { return }
        let version = [UInt8(6)] + Array("v0.9.8".utf8)
        let payload: [UInt8]
        switch frame.type {
        case 1: payload = [0, 1, 240, needsPIN ? 0 : 1] + version + [1, 2, 1, 1, 0, 0, 0, 0]
        case 2: payload = [0] + version + [0, 0, 0, 0, 0, 0, 0, 0, 0, 1] + uid + [1, 1]
        case 4: payload = [Array("1234".utf8) == frame.payload ? 0 : 4]
        case 52: payload = [0] + (damagedState ? [1, 2] : Fixtures.state)
        default: fatalError("A write/TX/terminal request escaped the read-only API")
        }
        if let extraReply { onEvent?(.bytes(try! FerriteWire.encode(extraReply))) }
        onEvent?(.bytes(try! FerriteWire.encode(.init(type: frame.type | 128, sequence: frame.sequence, payload: payload))))
    }
}

enum Fixtures {
    // Independent wire fixture: schema 1, slot C active, 97%, 8.10 V,
    // GPS searching. Three 29-byte slots include MHz values read on hardware.
    static let state: [UInt8] = {
        let hex = "01020061a41f01000000000000000000" +
            "010000000038f8dd00000000804c4f43414c0000000000000000000000" +
            "00ffffffff6cb0a4020001008042000000000000000000000000000000" +
            "50ffffffff5852dc000000008041505253000000000000000000000000"
        return stride(from: 0, to: hex.count, by: 2).map { index in
            let start = hex.index(hex.startIndex, offsetBy: index)
            return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
        }
    }()
}

@main struct FerriteFoundationCheck {
    @MainActor static func main() async throws {
        _ = try await checkFerriteTuning()
        _ = try await checkFerriteSquelch()
        _ = try await checkFerriteAPRSSetup()
        var count = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) {
            count += 1; precondition(value(), message)
        }
        func rejects(_ action: () throws -> Void, _ message: String) {
            do { try action(); preconditionFailure(message) } catch { count += 1 }
        }
        check(FerriteWire.crc(Array("123456789".utf8)) == 0x29B1, "Published CCITT-FALSE check value")
        for length in [0, 1, 17, 103, 240] {
            let frame = FerriteFrame(type: 0xB4, sequence: 255, payload: (0..<length).map { UInt8(truncatingIfNeeded: $0) })
            let encoded = try FerriteWire.encode(frame)
            for split in 0...encoded.count {
                var decoder = FerriteStreamDecoder()
                let output = decoder.append(Array(encoded.prefix(split))) + decoder.append(Array(encoded.dropFirst(split)))
                check(output == [frame], "Arbitrary USB/BLE fragments preserve exactly one frame")
            }
            var damaged = encoded; damaged[damaged.count / 2] ^= 1
            var decoder = FerriteStreamDecoder()
            check(decoder.append(damaged).isEmpty, "Corruption never produces a valid reply")
        }
        var decoder = FerriteStreamDecoder()
        _ = decoder.append(Array(repeating: 17, count: 9000) + [0])
        check(decoder.rejected == 1, "Oversized input is bounded and discarded until delimiter")
        let valid = try FerriteWire.encode(.init(type: 129, sequence: 1, payload: [0]))
        check(decoder.append(valid).count == 1, "A valid frame recovers after oversized input")
        rejects({ _ = try FerriteWire.encode(.init(type: 1, sequence: 0, payload: Array(repeating: 0, count: 241))) }, "Oversized outbound frame")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let state = try FerriteLiveState(Fixtures.state, at: now)
        check(state.activeSlot == 2 && state.batteryPercent == 97 && state.batteryMillivolts == 8100, "Hardware-schema header offsets")
        check(state.slots.map(\.frequencyHz) == [145_470_000, 443_475_000, 144_390_000], "Independent little-endian slot frequency offsets")
        check(state.slots[0].source == "Channel 1" && state.slots[2].source == "APRS", "VFO/channel/APRS semantics")
        check(state.slots[0].signalDBm == nil, "No-signal sentinel is not plotted as a measurement")
        check(state.isFresh(at: now.addingTimeInterval(11)) && !state.isFresh(at: now.addingTimeInterval(12)) && !state.isFresh(at: now.addingTimeInterval(-1)), "Stale and future timestamps are never live")
        rejects({ _ = try FerriteLiveState(Array(Fixtures.state.dropLast())) }, "Truncated state")
        var unknown = Fixtures.state; unknown[0] = 2
        rejects({ _ = try FerriteLiveState(unknown) }, "Unknown state schema")
        let usb = RadioEndpoint(id: "usb:cable-one", kind: .usbSerial, label: "USB")
        let ble = RadioEndpoint(id: "ble:one", kind: .bluetoothLE, label: "walkie-talkie")
        let info = FerriteIdentity(firmware: "v0.9.8", uid: Array(1...12))
        var inventory = PhysicalRadioInventory()
        let firstID = try inventory.associate(endpoint: usb, info: info)
        let secondID = try inventory.associate(endpoint: ble, info: info)
        check(firstID == secondID && inventory.radios.count == 1 && inventory.radios[0].endpoints.count == 2, "USB and BLE verified IDs merge into one physical record")
        let differentID = try inventory.associate(endpoint: usb, info: .init(firmware: "v0.9.8", uid: Array(2...13)))
        check(differentID != firstID && inventory.radios.count == 2 && inventory.radios[0].endpoints.map(\.id) == [ble.id], "Same-model radios remain distinct and moving a cable rebinds only that endpoint")
        let saved = inventory
        rejects({ _ = try inventory.associate(endpoint: usb, info: .init(firmware: "v0.9.8", uid: Array(repeating: 0, count: 12))) }, "Zero identity cannot merge")
        check(inventory == saved, "Rejected identity leaves inventory unchanged")
        let restored = try JSONDecoder().decode(PhysicalRadioInventory.self, from: JSONEncoder().encode(inventory))
        check(restored == inventory, "Stable local radio IDs survive persistence")
        let transport = FakeRadioBytes()
        let session = FerriteRadioSession(endpoint: usb, transport: transport)
        session.start()
        check(session.phase == .live && session.identity?.hardwareIdentity == info.hardwareIdentity, "Production handshake reaches live after verified INFO")
        check(transport.requests.map(\.type) == [1, 2, 52], "Only read-only handshake and state commands sent")
        let lateEvent = transport.onEvent
        transport.holdClose = true
        session.stop()
        check(session.phase == .stopping && session.active, "Ownership stays held until transport close")
        lateEvent?(.opened)
        check(transport.requests.count == 3, "Late callbacks after Stop cannot reopen or send")
        transport.closePending?()
        check(session.phase == .stopped && !session.active, "Completed close releases only this session")
        let auth = FakeRadioBytes(); auth.needsPIN = true
        let locked = FerriteRadioSession(endpoint: ble, transport: auth)
        locked.start(); check(locked.phase == .pin && auth.requests.count == 1, "PIN gate precedes INFO")
        locked.authenticate("abcd"); check(auth.requests.count == 1, "Malformed PIN never sent")
        locked.authenticate("9999"); check(locked.phase == .pin && auth.requests.count == 2 && locked.failure == .authentication, "Refused PIN is never retried")
        locked.authenticate("1234"); check(locked.phase == .live, "Explicit correct PIN resumes read-only identification")
        locked.stop()
        let wrong = FakeRadioBytes(); wrong.damagedState = true
        let bad = FerriteRadioSession(endpoint: usb, transport: wrong)
        bad.start(); check(bad.phase == .failed && bad.state == nil, "Malformed state stops rather than fabricating values")
        let waiting = FakeRadioBytes(); waiting.autoReply = false
        let pending = FerriteRadioSession(endpoint: usb, transport: waiting)
        pending.start()
        let request = waiting.requests[0]
        waiting.onEvent?(.bytes(try FerriteWire.encode(.init(type: 129, sequence: request.sequence &+ 1, payload: [0]))))
        check(pending.phase == .identifying && waiting.requests.count == 1, "Wrong sequence cannot satisfy request")
        pending.stop()
        let silent = FakeRadioBytes(); silent.autoReply = false
        let timed = FerriteRadioSession(endpoint: usb, transport: silent, requestTimeout: .milliseconds(10))
        timed.start(); try await Task.sleep(for: .milliseconds(40))
        check(timed.phase == .failed && timed.failure == .timeout && silent.requests.count == 1, "Timeout closes without blind retry or TX")
        let moving = FakeRadioBytes()
        let monitored = FerriteRadioSession(endpoint: usb, transport: moving, pollInterval: .milliseconds(10))
        monitored.start(); moving.uid = Array(2...13)
        try await Task.sleep(for: .milliseconds(40))
        check(monitored.phase == .failed && monitored.failure == .identity, "Moving an attached cable to another unit invalidates the current session")
        let suite = "FerriteFoundation.\(UUID())", prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let hub = FerriteRadioHub(defaults: prefs)
        let firstTransport = FakeRadioBytes(), secondTransport = FakeRadioBytes()
        hub.makeUSB = { _ in firstTransport }; hub.makeBluetooth = { _ in secondTransport }
        hub.updateCandidates([usb], kind: .usbSerial); hub.updateCandidates([ble], kind: .bluetoothLE)
        hub.connect(usb); hub.connect(ble)
        check(hub.inventory.radios.count == 1 && hub.inventory.radios[0].endpoints.count == 2, "Production hub shares verified physical identity across concurrent read-only endpoints")
        let firstSession = hub.sessions[usb.id]
        hub.connect(usb)
        check(firstSession === hub.sessions[usb.id], "Second view cannot duplicate an active endpoint session")
        let spare = RadioEndpoint(id: "usb:previous-location", kind: .usbSerial, label: usb.label)
        let endpoints = [spare, usb, ble, usb]
        let initial = hub.connectionChoices(endpoints)
        check(initial.map(\.id) == [usb.id, ble.id, spare.id] && initial.map(\.savedOnly) == [false, false, true],
              "List each detected port once, before saved USB history")
        check(Set(initial.map(\.title)).count == 3 && initial.last?.title.contains("Disconnected") == true,
              "Identically named cables get distinct labels and disconnected status")
        hub.updateCandidates([], kind: .usbSerial)
        check(hub.connectionChoices(endpoints) == initial, "A missing discovery record must not hide active Link controls")
        hub.stop(usb.id)
        check(hub.connectionChoices(endpoints).filter { !$0.savedOnly }.map(\.id) == [ble.id],
              "Once Link closes, leave only Bluetooth when both cables are absent")
        check(hub.diagnosticTargets.first { $0.id == "ferrite:\(usb.id)" }?.savedOnly == true,
              "Keep unplugged diagnostic history behind Show saved connections")
        check(hub.sessions[usb.id]?.phase == .stopped && hub.sessions[ble.id]?.phase == .live, "Stopping one endpoint leaves the other radio session active")
        hub.setPacketActivity(.init(connected: true, stopping: false, packetCount: 2, lastDataAt: now, lastPacketAt: now, status: "USB KISS"), endpointID: usb.id)
        check(hub.connectionChoices(endpoints).first?.id == usb.id && hub.diagnosticTargets.first?.savedOnly == false,
              "Keep an active KISS receiver visible until it finishes closing")
        let requestsBeforeKISS = firstTransport.requests.count
        hub.connect(usb); hub.connectUSBLinkAfterModeChange(usb)
        check(firstTransport.requests.count == requestsBeforeKISS && hub.usbKISSSelected(usb), "Active KISS ownership blocks normal and confirmed Link reads without sending bytes")
        hub.setPacketActivity(nil, endpointID: usb.id)
        let savedKISS = FerriteRadioHub(defaults: prefs)
        check(savedKISS.usbKISSSelected(usb) && savedKISS.sessions.isEmpty && !savedKISS.usbKISSSelected(ble), "KISS selection survives relaunch as a USB-only hint without auto-connecting")
        check(savedKISS.connectionChoices(endpoints).filter { !$0.savedOnly }.map(\.id) == [ble.id],
              "A saved KISS hint is not evidence of a live cable, and BLE does not require a new scan")
        hub.updateCandidates([spare, usb], kind: .usbSerial)
        let both = hub.connectionChoices(endpoints)
        check(both.allSatisfy { !$0.savedOnly } && both.prefix(2).allSatisfy { $0.title.contains("Detected") }
              && both[0].title != both[1].title, "Two detected ports with identical names remain distinguishable")
        hub.updateCandidates([usb], kind: .usbSerial)
        hub.connect(usb)
        check(firstTransport.requests.count == requestsBeforeKISS, "Stopped KISS receiver does not imply the handheld returned to Link")
        hub.connectUSBLinkAfterModeChange(usb)
        check(hub.sessions[usb.id]?.phase == .live && !hub.usbKISSSelected(usb), "Explicit return to Link clears KISS hint only after verified INFO")
        check(hub.sessions[ble.id]?.phase == .live, "USB mode guidance and return-to-Link leave Bluetooth session running")
        hub.stopAll()
        let reopened = FerriteRadioHub(defaults: prefs)
        check(reopened.inventory == hub.inventory && reopened.sessions.isEmpty, "Reopening restores identity metadata without reconnecting")
        prefs.set(Data("invalid".utf8), forKey: "PhysicalRadioInventory.v1")
        let corrupt = FerriteRadioHub(defaults: prefs)
        corrupt.updateCandidates([usb], kind: .usbSerial); corrupt.makeUSB = { _ in FakeRadioBytes() }; corrupt.connect(usb)
        check(corrupt.inventoryProblem && corrupt.sessions.isEmpty && prefs.data(forKey: "PhysicalRadioInventory.v1") == Data("invalid".utf8), "Corrupt inventory is preserved and cannot authorize a connection")
        var snapshot = RadioDiagnosticSnapshot(connection: .ferriteBluetooth)
        snapshot.connected = true
        snapshot.ferrite = .init(firmware: "SECRET-7", identityVerified: true, stateAt: now)
        let report = RadioDiagnosticReport(snapshot: snapshot, symptom: .settings, at: now)
        check(!report.text().contains("SECRET-7") && !report.text().contains("TN ") && !report.text().contains("Menu 983"), "Reports exclude untrusted firmware strings and Kenwood-specific recovery")
        check(report.checks.first { $0.id == "state" }?.state == .passed, "Fresh read-only state is distinguished from RF reception")
        snapshot.connected = false
        check(RadioDiagnosticReport(snapshot: snapshot, symptom: .overview, at: now).checks.first { $0.id == "state" }?.state == .waiting, "Disconnected cached state never passes as live")
        print("Ferrite foundation: \(count) checks passed; no hardware opened or RF transmitted.")
    }
}
