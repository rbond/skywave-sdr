import Foundation

@MainActor final class BBPosition: APRSDevicePositionTracking {
    var update: (@MainActor (Result<APRSPositionFix,Error>) -> Void)?
    func start(_ update: @escaping @MainActor (Result<APRSPositionFix,Error>) -> Void) { self.update = update }
    func stop() { update = nil }
}

@MainActor
final class FakeBBLink: BBLinkTransport {
    var onEvent: ((BBLinkTransportEvent) -> Void)?
    var writes: [[UInt8]] = []
    var connections = 0
    var disconnects = 0
    var holdData = false
    var holdDisconnect = false
    var pending: ((Result<Void, Error>) -> Void)?
    var disconnected: (() -> Void)?
    func scan() { onEvent?(.devices([device])) }
    let device = BBLinkDevice(id: UUID(), name: "B.B. Link test")
    func connect(_ id: UUID) { connections += 1 }
    func setForeground(_ foreground: Bool) {}
    func disconnect(completion: @escaping () -> Void) {
        disconnects += 1
        if holdDisconnect { disconnected = completion } else { completion() }
    }
    func write(_ bytes: [UInt8], completion: @escaping (Result<Void, Error>) -> Void) {
        writes.append(bytes)
        if holdData, bytes[1] == 0 { pending = completion }
        else { completion(.success(())) }
    }
    var dataWrites: [[UInt8]] { writes.filter { $0[1] == 0 } }
    func open() { onEvent?(.opened(device.name)) }
    func radio(_ connected: Bool, address: [UInt8] = [1, 2, 3, 4, 5, 6]) {
        onEvent?(.bytes(frame(command: 0x06, payload: [0xF1, connected ? 1 : 0] + address + Array("TH-D74".utf8))))
    }
    func receive(_ packet: APRSOutboundPacket) { onEvent?(.bytes(KISSFrame.data(packet.ax25))) }
}

func frame(command: UInt8, payload: [UInt8]) -> [UInt8] {
    [0xC0] + ([command] + payload).flatMap { byte -> [UInt8] in
        switch byte { case 0xC0: [0xDB, 0xDC]; case 0xDB: [0xDB, 0xDD]; default: [byte] }
    } + [0xC0]
}

@main
struct BBLinkCheck {
    @MainActor static func main() async throws {
        var assertions = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            assertions += 1
            precondition(condition(), message)
        }
        let payload: [UInt8] = [0xC0, 0xDB, 0x0D, 0x0A, 0xFF]
        let encoded = frame(command: 0, payload: payload)
        for cut in 0...encoded.count {
            var decoder = KISSStreamDecoder()
            let decoded = decoder.append(Array(encoded.prefix(cut))) + decoder.append(Array(encoded.dropFirst(cut)))
            check(decoded == [.init(command: 0, payload: payload)], "Every notification split must preserve escaped KISS bytes")
        }
        var decoder = KISSStreamDecoder()
        check(decoder.append([1, 2, 3] + encoded + encoded).count == 2, "Ignore startup garbage; decode combined notifications")
        check(decoder.append([0xC0, 0, 0xDB, 0, 0xC0]).isEmpty, "Reject invalid escapes")
        check(decoder.append([0xC0, 0, 0xDB, 0xC0]).isEmpty, "Reject unterminated escapes")
        check(decoder.append([0xC0, 0] + Array(repeating: 1, count: 2_049) + [0xC0]).isEmpty, "Bound incoming frames")
        check(decoder.append(encoded).count == 1, "Recover after malformed/oversized frame")

        let suite = "BBLinkCheck.\(UUID())"
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        var date = Date(timeIntervalSince1970: 1_800_000_000)
        let transport = FakeBBLink()
        let model = BBLinkAPRSSession(transport: transport, preferences: prefs, startTimers: false, now: { date })
        model.scan()
        check(model.devices.count == 1 && transport.connections == 0, "Scanning must not connect automatically")
        model.connect(transport.device, allowTransmit: true)
        check(!model.running && transport.connections == 0, "Invalid transmit station blocks connection")
        model.connect(transport.device, allowTransmit: false)
        transport.open()
        check(model.adapterConnected && !model.radioConnected, "BLE connection alone is not a radio link")
        check(transport.writes == [BBLinkProtocol.query(0xF1)], "Startup sends adapter telemetry only")
        transport.onEvent?(.bytes(frame(command: 6, payload: [0xF1, 1])))
        check(!model.radioConnected, "Truncated radio status is not accepted")
        transport.radio(true, address: [0, 0, 0, 0, 0, 0])
        check(!model.radioConnected, "A missing paired address cannot confirm a radio connection")
        transport.radio(true)
        check(model.radioConnected && model.preview == nil && transport.dataWrites.isEmpty, "Receive-only startup sends no RF data")
        check(model.connectionHealth.adapterRadioConnected == true && model.connectionHealth.adapterRadioReportedAt == date
              && model.connectionHealth.rows(at: date)[1].tone == .good,
              "Health reports the adapter-to-radio hop independently from the phone-to-adapter connection")
        let healthWrites = transport.writes.count
        check(model.connectionHealth.rows(at: date.addingTimeInterval(7))[1].tone == .neutral && transport.writes.count == healthWrites,
              "Old adapter status becomes unconfirmed without a health probe or RF write")
        let beacon = try APRSOutboundPacket.beacon(from: "N0CALL-1", path: "", latitude: 40, longitude: -75, symbol: "[", comment: "test")
        for byte in KISSFrame.data(beacon.ax25) { transport.onEvent?(.bytes([byte])) }
        check(model.packetCount == 1 && model.history.stations["N0CALL-1"]?.position?.latitude == 40, "Fragmented AX.25 creates station")
        transport.receive(APRSOutboundPacket(source: try APRSAddress("N0CALL-1"), path: [], body: ">status"))
        check(model.history.stations["N0CALL-1"]?.position?.latitude == 40, "Status retains previous position")
        let message = try APRSOutboundPacket.message(from: "N0CALL-1", to: "N0CALL-2", path: "", text: "hello", identifier: "1")
        transport.receive(message)
        check(model.history.recent.contains { APRSMessage.parse($0)?.text == "hello" }, "Received APRS messages use shared parser")
        check(transport.dataWrites.isEmpty, "Reception never sends an automatic ACK")
        model.review(latitude: 40, longitude: -75, symbol: "[", comment: "")
        check(model.preview == nil, "Receive-only cannot prepare a transmission")
        model.stop()
        check(!model.running && model.packetCount == 3, "Stop preserves history and ends reception")
        transport.receive(beacon)
        check(model.packetCount == 3, "Late notifications from stopped connection are ignored")

        model.callsign = "N0CALL-2"; model.path = "WIDE1-1"
        func startTX() {
            model.connect(transport.device, allowTransmit: true); transport.open(); transport.radio(true)
        }
        func review() { model.review(latitude: 40, longitude: -75, symbol: "[", comment: "") }
        startTX()
        check(model.packetCount == 3 && model.history.recent.count == 3, "New connection preserves saved history")
        model.review(latitude: .nan, longitude: -75, symbol: "[", comment: "")
        check(model.preview == nil, "Invalid coordinates cannot be reviewed")
        review()
        let exact = try APRSOutboundPacket.beacon(from: "N0CALL-2", path: "WIDE1-1", latitude: 40, longitude: -75, symbol: "[", comment: "")
        check(model.preview?.packet.tnc2 == exact.tnc2 && transport.dataWrites.isEmpty, "Review freezes exact callsign, path and position without sending")
        check(model.sentBeaconHistory.records.isEmpty, "Radio reception and beacon review create no outgoing history")
        model.transmit(); model.transmit()
        check(transport.dataWrites == [KISSFrame.data(exact.ax25)] && model.preview == nil, "Confirmation sends exactly one packet")
        check(model.result?.contains("unconfirmed") == true, "BLE submission never claims RF delivery")
        check(model.sentBeaconHistory.records.count == 1 && model.sentBeaconHistory.records[0].status == .submitted
              && model.sentBeaconHistory.records[0].tnc2 == exact.tnc2,
              "Bluetooth history records the actual frozen host handoff without adding a reception")
        review(); model.transmit()
        check(transport.dataWrites.count == 1, "Rapid second attempt is blocked")
        date += 11; transport.radio(true); review()
        model.callsign = "N0CALL-3"
        check(model.preview == nil, "Station edits cancel the old review")
        review(); date += 61; model.transmit()
        check(transport.dataWrites.count == 1 && model.preview == nil, "Expired review cannot transmit")
        transport.radio(true); review(); transport.radio(false)
        check(!model.radioConnected && !model.transmitEnabled && model.preview == nil, "Loss of radio cancels approval and transmit permission")
        transport.radio(true); review()
        check(model.preview == nil && !model.transmitEnabled, "Radio reconnection does not reenable transmission")
        model.stop(); startTX(); review()
        transport.radio(true, address: [6, 5, 4, 3, 2, 1])
        check(!model.running && model.preview == nil, "Changed paired radio requires an explicit new connection")
        startTX(); review(); date += 7; model.checkRadio()
        check(!model.running && model.preview == nil, "Stale adapter telemetry stops the connection")

        startTX(); review(); transport.holdData = true
        model.transmit()
        let lateCompletion = transport.pending; transport.pending = nil
        check(model.sending, "Await completion of flow-controlled Bluetooth submission")
        let interruptedHistory = model.sentBeaconHistory
        check(interruptedHistory.records.first?.status == .submitting && !interruptedHistory.canClear,
              "Flow-controlled Bluetooth history stays pending until its writer settles")
        transport.holdDisconnect = true
        model.stop(reason: "Backgrounded")
        check(interruptedHistory.records.first?.status == .uncertain && interruptedHistory.canClear,
              "Interrupted Bluetooth submission remains uncertain and does not strand pending history")
        check(model.result?.contains("partly or fully") == true, "Interrupted submissions report uncertainty")
        let connections = transport.connections
        model.connect(transport.device, allowTransmit: true)
        check(model.stopping && transport.connections == connections, "Wait for physical disconnect before reconnecting")
        transport.holdDisconnect = false; transport.disconnected?(); transport.disconnected = nil
        model.connect(transport.device, allowTransmit: false); transport.open(); transport.radio(true)
        lateCompletion?(.success(()))
        check(interruptedHistory.records.first?.status == .uncertain,
              "A late old-connection Bluetooth completion cannot erase known submission uncertainty")
        check(!model.sending && !model.transmitEnabled && model.result == nil, "Late completion cannot affect the new session")
        check(transport.dataWrites.count == 2, "Background/stop/reconnect never retries a packet")
        model.stop()
        transport.holdData = false
        startTX(); review()
        let beforeFailure = transport.dataWrites.count
        transport.onEvent?(.closed("Bluetooth permission revoked"))
        model.transmit()
        check(!model.running && model.preview == nil && transport.dataWrites.count == beforeFailure, "Bluetooth loss cancels reviewed transmission")
        startTX(); review(); model.path = "WIDE2-2"
        check(model.preview == nil, "Path edits also cancel the review")
        review(); date += 7; model.transmit()
        check(transport.dataWrites.count == beforeFailure, "Stale status blocks transmit even before the timer runs")
        model.stop(); date += 11; startTX(); transport.holdData = true; review(); model.transmit()
        let failCompletion = transport.pending; transport.pending = nil
        let attempted = transport.dataWrites.count
        failCompletion?(.failure(APRSOperationError.invalid("Simulated write failure")))
        model.transmit()
        check(!model.sending && model.preview == nil && model.result?.contains("No automatic retry") == true, "Failed send consumes its approval")
        check(transport.dataWrites.count == attempted, "Failed submission does not repeat")
        model.stop(); startTX(); transport.holdData = true; date += 11; transport.radio(true); review(); model.transmit()
        check(model.sending, "Begin another flow-controlled submission")
        transport.radio(false)
        check(!model.running && !model.sending && model.preview == nil, "Radio disconnect aborts queued fragments")
        transport.pending?(.success(())); transport.pending = nil
        check(!model.running && !model.sending, "Completion after radio loss cannot restart the service")
        model.stop(); startTX()
        model.clearSavedHistory()
        for _ in 0..<505 { transport.receive(beacon) }
        check(model.history.recent.count == 400 && model.packetCount == 505, "Bound direct packet history")
        model.stop()
        transport.holdData = false
        startTX(); review()
        model.clearSavedHistory()
        let beforeBackgroundWrites = transport.writes.count
        let beforeBackgroundRF = transport.dataWrites.count
        let beforeBackgroundDisconnects = transport.disconnects
        let frameBytes = KISSFrame.data(beacon.ax25)
        transport.onEvent?(.bytes(Array(frameBytes.prefix(12))))
        model.setForeground(false)
        check(model.running && model.radioConnected && model.preview == nil, "Background preserves the established link and cancels reviews")
        check(model.activitySnapshot?.background == true, "Live Activity snapshot identifies background reception")
        date += 3_600
        model.checkRadio()
        check(model.running && transport.writes.count == beforeBackgroundWrites, "Suspended foreground watchdog sends no polling and does not expire")
        transport.onEvent?(.bytes(Array(frameBytes.dropFirst(12))))
        transport.receive(message)
        check(model.packetCount == 2 && model.history.stations.count == 1, "Receive fragmented packets and messages across a long background interval")
        check(model.activitySnapshot?.packets == 2 && model.activitySnapshot?.lastSource == "N0CALL-1", "Activity reports real background packet counts and last heard")
        review(); model.transmit()
        check(model.preview == nil && transport.dataWrites.count == beforeBackgroundRF, "Beacon review and RF transmission are blocked in background")
        check(transport.disconnects == beforeBackgroundDisconnects, "Ordinary background reception does not disconnect")
        let connection = model.activitySessionID
        model.setForeground(true)
        check(model.running && model.activitySessionID == connection && transport.writes.last == BBLinkProtocol.query(0xF1), "Return uses the same connection and requests fresh status")
        check(model.activitySnapshot?.phase == .checking && model.beaconBlocker != nil, "Foreground return waits for a fresh radio reply before allowing a new beacon")
        transport.radio(true)
        check(model.activitySnapshot?.phase == .monitoring && model.beaconBlocker == nil, "Fresh reply restores reviewed foreground beacon access")
        let encodedActivity = try JSONEncoder().encode(model.activitySnapshot!)
        let decodedActivity = try JSONDecoder().decode(APRSActivityState.self, from: encodedActivity)
        check(encodedActivity.count < 1_024 && decodedActivity == model.activitySnapshot, "Bounded activity state round trips")
        check(!String(decoding: encodedActivity, as: UTF8.self).contains("hello"), "Lock Screen state contains no message body")
        model.setForeground(false); transport.onEvent?(.closed("Bluetooth lost while locked"))
        check(!model.running && model.activitySnapshot == nil, "Bluetooth loss in background ends the activity and reception")
        let stoppedConnections = transport.connections
        model.setForeground(true)
        check(transport.connections == stoppedConnections && !model.running, "Foreground does not reconnect a lost link or resend")
        startTX(); date += 11; transport.radio(true); review(); transport.holdData = true; model.transmit()
        check(model.sending, "Begin queued beacon before background transition")
        let interrupted = transport.pending; transport.pending = nil
        model.setForeground(false)
        check(!model.running && !model.sending && model.preview == nil, "Background aborts an unfinished beacon submission")
        interrupted?(.success(()))
        check(!model.running && model.result?.contains("partly or fully") == true, "Late beacon completion cannot restart collection or hide submission uncertainty")
        model.setForeground(true); transport.holdData = false; model.scan()
        model.setForeground(false)
        check(!model.scanning && !model.running, "Unconnected scans stop when leaving the app")
        let bounded = APRSActivityState(adapter: String(repeating: "📻", count: 500), packets: Int.max, stations: Int.max,
            lastSource: String(repeating: "N0CALL", count: 500), lastPacketAt: nil, startedAt: date,
            radioCheckedAt: nil, phase: .checking, background: true)
        let boundedBytes = try JSONEncoder().encode(bounded)
        check(boundedBytes.count < 1_024, "Activity strings and counters remain bounded")
        model.setForeground(true); date += 11; startTX()
        let position = BBPosition()
        model.navigation.deviceProvider = position; model.navigation.select(.device); model.navigation.startTracking()
        let fix = try APRSPositionFix(source:.device,provider:"synthetic-phone",latitude:40,longitude:-75,
            timestamp:date,receivedAt:date,accuracy:5,speed:20,course:90)
        position.update?(.success(fix))
        let beforeMovement = transport.dataWrites.count
        model.reviewMovementSession(symbol:">",comment:"Movement")
        check(model.navigation.preview != nil && transport.dataWrites.count == beforeMovement, "Movement review cannot transmit")
        model.navigation.arm(model.navigation.preview!.id,confirmed:true); model.navigation.tick()
        for _ in 0..<100 where model.navigation.sending { await Task.yield() }
        let expectedMovement = try APRSOutboundPacket.beacon(from:model.callsign,path:model.path,latitude:40,longitude:-75,symbol:">",comment:"Movement")
        check(transport.dataWrites.count == beforeMovement+1 && transport.dataWrites.last == KISSFrame.data(expectedMovement.ax25), "Armed movement sends exactly one current-position frame over the existing B.B. Link writer")
        check(model.preview == nil && model.beaconBlocker != nil && model.navigation.submitted == 1, "Manual beacons do not overlap an armed movement session")
        model.path = ""; check(!model.navigation.armed, "Station/path edit immediately invalidates movement authorization")
        model.reviewMovementSession(symbol:">",comment:"Movement"); model.navigation.arm(model.navigation.preview!.id,confirmed:true)
        model.setForeground(false); model.navigation.tick()
        check(!model.navigation.armed && !model.navigation.tracking && transport.dataWrites.count == beforeMovement+1, "Phone background stops movement RF and device tracking without rearming")
        model.setForeground(true); check(!model.navigation.armed, "Foreground return does not restore an RF session")
        model.stop()
        print("B.B. Link checks passed (\(assertions) assertions). No physical Bluetooth connection or RF transmission.")
    }
}
