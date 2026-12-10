import AppKit
@testable import SkywaveSDR

/// Hold only the fake KISS data write so cancellation can happen after dequeue.
private final class HeldBeaconTransport: SerialPacketTransport, @unchecked Sendable {
    let base = TestKenwoodTransport()
    private let condition = NSCondition()
    private var started = false
    private var released = false
    init() { base.mode = 2; base.allowPacketWrites = true }
    var hasStarted: Bool { condition.lock(); defer { condition.unlock() }; return started }
    func release() { condition.lock(); released = true; condition.broadcast(); condition.unlock() }
    func read() throws -> [UInt8]? { try base.read() }
    func write(_ bytes: [UInt8]) throws {
        if bytes.count > 2, bytes[0] == 0xC0, bytes[1] == 0 {
            condition.lock(); started = true
            let end = Date().addingTimeInterval(5)
            while !released { precondition(condition.wait(until: end), "Held fake write must be released promptly") }
            condition.unlock()
        }
        try base.write(bytes)
    }
    func close() { release(); base.close() }
}

@_cdecl("aprs_sent_beacon_remote_check_main")
func aprsSentBeaconRemoteCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false
        Task { @MainActor in
            var checks = 0
            func check(_ condition: @autoclosure () -> Bool, _ label: String) { checks += 1; precondition(condition(), label) }
            func wait(_ label: String, until condition: () -> Bool) async {
                let end = Date().addingTimeInterval(8)
                while !condition() { precondition(Date() < end, label); try! await Task.sleep(for: .milliseconds(10)) }
            }
            let suite = "APRSSentBeaconRemote.\(UUID())", prefs = UserDefaults(suiteName: suite)!
            defer { prefs.removePersistentDomain(forName: suite) }
            prefs.set("N0TEST", forKey: "aprsStationCallsign"); prefs.set("", forKey: "aprsTransmitPath")
            let first = SerialPacketPort(id: "qa-usb-a", name: "TH-D74 fixture A", path: "/no-radio-a", isKenwood: true, physicalUSBIdentity: "qa-physical-a")
            let replug = SerialPacketPort(id: "qa-usb-a-replug", name: "TH-D74 fixture A", path: "/no-radio-a-replug", isKenwood: true, physicalUSBIdentity: "qa-physical-a")
            let second = SerialPacketPort(id: "qa-usb-b", name: "TH-D74 fixture B", path: "/no-radio-b", isKenwood: true, physicalUSBIdentity: "qa-physical-b")
            let wire = TestKenwoodTransport(); wire.mode = 2; wire.allowPacketWrites = true
            let serial = APRSSerialInput(discover: { [first, replug, second] }, connect: { _, _, _ in wire },
                verify: { _, _ in TestKenwoodTransport.packetSettings(mode: .kiss) })
            serial.refreshPorts()
            let beacon = APRSBeaconTransmitter()
            let usb = KenwoodRemoteAPRS(serial: serial, beacon: beacon,
                inbox: APRSMessageInbox(historyURL: nil, preferences: prefs), preferences: prefs)
            let initial = beacon.sentBeaconHistory
            let a = usb.sentHistory(portID: first.id, source: .kiss, isKenwood: true)
            let b = usb.sentHistory(portID: second.id, source: .kiss, isKenwood: true)
            check(a !== b && a.namespace.contains("qa-physical-a"), "Different physical radios have different history owners")
            check(a === usb.sentHistory(portID: replug.id, source: .kiss, isKenwood: true), "Replugged interfaces use their physical owner")
            check(a !== usb.sentHistory(portID: first.id, source: .kenwood, isKenwood: true), "Different input formats retain separate histories")
            check(a !== usb.sentHistory(portID: first.id, source: .kiss, isKenwood: false), "Generic USB and Kenwood windows do not share a source owner")
            let unknown = usb.sentHistory(portID: "", source: .kiss, isKenwood: true)
            check(unknown !== a && unknown.records.isEmpty && unknown.namespace.hasPrefix("usb:unselected:"), "No selection yields explicit unassigned memory history")
            check(beacon.sentBeaconHistory === initial && !serial.isRunning, "History browsing never switches or starts a writer")
            usb.start(portID: first.id, source: .kiss, baud: 9600, allowTransmit: true, acknowledge: false)
            await wait("Fixture USB connection") { serial.isConnected }
            usb.synchronize()
            check(beacon.sentBeaconHistory === a, "Writer and chosen window observe the exact cached source store")
            let owner = UUID(), draft = RemoteBeaconDraft(id: UUID(), latitude: 40, longitude: -75,
                symbol: ">", comment: "Remote history fixture", positionDescription: "Explicit fixture coordinates")
            let preview = try! usb.prepare(draft, owner: owner)
            check(a.records.isEmpty && wire.packetWrites.isEmpty, "Review does not record a send or touch the fake TNC")
            let result = await usb.send(token: preview.token, owner: owner)
            check(result.message.contains("handed") && wire.packetWrites.count == 1, "Explicit Through Mac send uses existing fake TNC writer once")
            check(a.records.count == 1 && a.records[0].status == .submitted && a.records[0].tnc2 == preview.tnc2,
                "Authoritative remote writer records exact submitted frame")
            check(a.records[0].sourceOwnerKey == a.namespace && a.records[0].route?.via.kind == .kenwoodUSB,
                "History retains frozen physical owner and route")
            _ = await usb.send(token: preview.token, owner: owner)
            check(wire.packetWrites.count == 1 && a.records.count == 1, "Consumed review cannot duplicate a packet or attempt")
            let snapshot = usb.snapshot(), capture = snapshot.sentBeaconHistory!
            check(snapshot.valid && capture.sourceID == a.namespace && capture.records.count == 1, "USB snapshot captures only its selected source")
            check(capture.historyRecords == a.records, "Independent wire DTO reconstructs exact history provenance")
            check(snapshot.stations.isEmpty && snapshot.packets.isEmpty, "Outgoing history does not enter received station or packet counts")
            let decoded = try! JSONDecoder().decode(RemoteAPRSState.self, from: JSONEncoder().encode(snapshot))
            check(decoded.valid && decoded.sentBeaconHistory?.historyRecords == a.records, "Optional history survives the real wire Codable format")
            struct Legacy: Decodable { let revision: Int; let receiver: String; let packets: [RemoteAPRSPacket] }
            check((try! JSONDecoder().decode(Legacy.self, from: JSONEncoder().encode(snapshot))).packets.isEmpty, "Older peer decoders ignore new optional history")
            var oldJSON = try! JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as! [String: Any]
            oldJSON.removeValue(forKey: "sentBeaconHistory")
            let old = try! JSONDecoder().decode(RemoteAPRSState.self, from: JSONSerialization.data(withJSONObject: oldJSON))
            check(old.valid && old.sentBeaconHistory == nil, "Old Mac history stays unavailable, not an invented complete empty archive")

            var bad = snapshot
            bad.sentBeaconHistory = .init(sourceID: "another owner", sourceLabel: "Other", sourceOrigin: "usb", capturedAt: .now,
                records: capture.records, totalRecords: 1, persistent: true)
            check(!bad.valid, "Mixed physical/source owner is rejected")
            bad.sentBeaconHistory = .init(sourceID: capture.sourceID, sourceLabel: "Fixture", sourceOrigin: "radtel", capturedAt: .now,
                records: capture.records, totalRecords: 1, persistent: true)
            check(!bad.valid, "RF history cannot change relay origin")
            bad.sentBeaconHistory = .init(sourceID: capture.sourceID, sourceLabel: "Fixture", sourceOrigin: "usb", capturedAt: .now,
                records: capture.records + capture.records, totalRecords: 2, persistent: true)
            check(!bad.valid, "Duplicated attempt identities are rejected")
            bad.sentBeaconHistory = .init(sourceID: capture.sourceID, sourceLabel: "Fixture", sourceOrigin: "usb", capturedAt: .now,
                records: capture.records, totalRecords: 0, persistent: true)
            check(!bad.valid, "Truncated capture cannot claim fewer total attempts than included rows")
            var internet = RemoteAPRSState(revision: 1, receiver: "Internet fixture", status: "Stopped", connected: false,
                callsign: "N0TEST", path: "", beaconBlocker: "Receive only", stations: [], packets: [], origin: "aprsIS",
                internet: .init(server: "fixture.invalid", filter: "", loginStatus: "Receive only"))
            internet.sentBeaconHistory = capture
            check(!internet.valid, "Internet feed cannot carry an RF source history")

            usb.stop(); await serial.stopAndWait()
            let emptySerial = APRSSerialInput(discover: { [] }, connect: { _, _, _ in throw APRSOperationError.invalid("No physical radio in checks") })
            let reopened = KenwoodRemoteAPRS(serial: emptySerial, inbox: APRSMessageInbox(historyURL: nil, preferences: prefs), preferences: prefs)
            let retained = reopened.sentHistory(portID: replug.id, source: .kiss, isKenwood: true)
            check(retained.namespace == a.namespace && retained.records == a.records, "Saved physical mapping reopens correct history while port unavailable")
            check(reopened.sentHistory(portID: second.id, source: .kiss, isKenwood: true).records.isEmpty, "Another unavailable radio never adopts first radio's history")

            let held = HeldBeaconTransport()
            let heldSerial = APRSSerialInput(discover: { [second] }, connect: { _, _, _ in held },
                verify: { _, _ in TestKenwoodTransport.packetSettings(mode: .kiss) })
            heldSerial.refreshPorts()
            let heldUSB = KenwoodRemoteAPRS(serial: heldSerial,
                inbox: APRSMessageInbox(historyURL: nil, preferences: prefs), preferences: prefs)
            heldUSB.start(portID: second.id, source: .kiss, baud: 9600, allowTransmit: true, acknowledge: false)
            await wait("Held fixture connection") { heldSerial.isConnected }
            let heldPreview = try! heldUSB.prepare(draft, owner: owner)
            let operation = Task { @MainActor in await heldUSB.send(token: heldPreview.token, owner: owner) }
            await wait("Fake write dequeued") { held.hasStarted }
            operation.cancel(); held.release()
            let cancelledResult = await operation.value
            check(cancelledResult.message.contains("uncertain") && !cancelledResult.message.hasPrefix("Beacon handed"),
                "Cancellation during completed host callback returns uncertainty, not unconditional handoff")
            check(heldUSB.beacon.sentBeaconHistory.records.first?.status == .uncertain && held.base.packetWrites.count == 1,
                "Post-dequeue cancellation retains uncertain attempt after exactly one fake write")
            _ = await heldUSB.send(token: heldPreview.token, owner: owner)
            check(held.base.packetWrites.count == 1 && heldUSB.beacon.sentBeaconHistory.records.count == 1,
                "Cancelled uncertain review is consumed and never replayed")
            heldUSB.stop(); await heldSerial.stopAndWait()

            let packet = try! APRSOutboundPacket.beacon(from: "N0TEST", path: "WIDE1-1", latitude: 40, longitude: -75,
                symbol: ">", comment: String(repeating: "\\", count: 43))
            let large = APRSSentBeaconHistoryStore(preferences: prefs, namespace: "qa:large")
            for index in 0..<40 {
                let id = try! large.begin(packet: packet, origin: .manual, routeLabel: String(repeating: "\\", count: 160))
                large.finish(id, status: .submitted, detail: String(repeating: "\\", count: 1_000) + "\(index)")
            }
            let bounded = RemoteAPRSSentBeaconHistory(store: large, sourceLabel: "Large capture", origin: "usb")!
            check(bounded.valid && bounded.records.count == 30 && bounded.totalRecords == 40, "Wire captures newest30 with explicit complete archive total")
            check(bounded.guidance.contains("30 of 40"), "Partial capture is explicit in export guidance")
            let date = Date.now
            var candidate: RemoteAPRSState?
            for trailCount in 0...8 {
                let stations = (0..<80).map { index in RemoteAPRSStation(id: "N\(index)TEST", source: "N\(index)TEST", heardAt: date,
                    latitude: 40, longitude: -75, positionAt: date, detail: String(repeating: "\\", count: 256),
                    weather: String(repeating: "\\", count: 160), trail: (0..<trailCount).map { _ in .init(latitude: 40, longitude: -75, time: date) }) }
                let packets = (0..<60).map { _ in RemoteAPRSPacket(id: UUID(), time: date, source: "N0PEER", line: String(repeating: "\\", count: 512),
                    message: String(repeating: "\\", count: 256), dataBody: String(repeating: "\\", count: 512)) }
                let core = RemoteAPRSState(revision: 1, receiver: "Fixture", status: "Connected", connected: true,
                    callsign: "N0TEST", path: "", beaconBlocker: nil, stations: stations, packets: packets, origin: "usb")
                if (try? SkywaveRemote.frame(.aprs(core))) != nil { candidate = core }
            }
            var full = candidate!; let receivedIDs = full.packets.map(\.id)
            full.sentBeaconHistory = bounded
            check(full.valid && (try? SkywaveRemote.frame(.aprs(full))) == nil, "Bounded optional rows can exceed remaining full-frame budget")
            let lean = full.boundingReceptionMetadata()
            check(lean.valid && (try? SkywaveRemote.frame(.aprs(lean))) != nil, "Outgoing capture trims to the existing encrypted frame budget")
            check(lean.packets.map(\.id) == receivedIDs && lean.packets.allSatisfy { $0.dataBody != nil }, "Outgoing history is reduced before preexisting reception data")
            check(lean.sentBeaconHistory?.totalRecords == 40 && (lean.sentBeaconHistory?.records.count ?? 30) < 30,
                "Budget trim preserves full archive total and marks partial records")
            let corruptKey = "qa:corrupt.rfSentBeaconHistory.v1", bytes = Data("unreadable original".utf8)
            prefs.set(bytes, forKey: corruptKey)
            let corrupt = APRSSentBeaconHistoryStore(preferences: prefs, namespace: "qa:corrupt")
            let temporaryID = try! corrupt.begin(packet: packet, origin: .manual, routeLabel: "Fixture TNC")
            corrupt.finish(temporaryID, status: .uncertain)
            let temporary = RemoteAPRSSentBeaconHistory(store: corrupt, sourceLabel: "Fixture TNC", origin: "usb")!
            check(!temporary.persistent && temporary.records.count == 1 && prefs.data(forKey: corruptKey) == bytes,
                "Temporary capture reports persistence failure without replacing unreadable bytes")
            check(temporary.guidance.contains("temporary") && temporary.historyRecords.first?.status == .uncertain,
                "Readonly capture preserves uncertain outcome and temporary provenance")
            print("PASS: \(checks) radio sent-beacon relay checks; physical/source isolation, exact outgoing provenance, optional backward compatibility and wire-budget trimming. Fake USB only; no radio/RF/public traffic.")
            finished = true
        }
        while !finished { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        return 0
    }
}
