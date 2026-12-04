import Foundation

@main @MainActor struct OriginChecks {
    static func main() async throws {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(value(), message) }
        let date = Date(), kenwood = APRSReceiveSource(kind: .kenwoodUSB), radioID = UUID()
        let radtel = APRSReceiveSource(kind: .radtelBluetooth, radioID: radioID)
        let internet = APRSReceiveSource(kind: .aprsIS)
        func packet(_ seconds: Double, via: APRSReceiveSource?, path: String = "WIDE1-1*", body: String = "!3400.00N/08400.00W>Origin QA", source: String = "N0PEER") -> APRSPacket {
            var value = APRSPacket(tnc2: "\(source)>APRS,\(path):\(body)", time: date.addingTimeInterval(seconds))!
            value.receivedVia = via; return value
        }
        let rf = packet(0, via: kenwood), ble = packet(2, via: radtel, path: "WIDE2-1*"), net = packet(4, via: internet, path: "TCPIP*,qAR,IGATE")
        let encoded = try JSONEncoder().encode(ble)
        let restored = try JSONDecoder().decode(APRSPacket.self, from: encoded)
        check(restored.receivedVia == radtel && restored.id == ble.id && restored.path == ble.path, "Input identity persists without rewriting packet header or identity")
        var old = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        old.removeValue(forKey: "receivedVia")
        let legacy = try JSONDecoder().decode(APRSPacket.self, from: JSONSerialization.data(withJSONObject: old))
        check(legacy.receivedVia == nil, "Older archives retain unknown provenance")
        let rfWithNetworkPath = packet(6, via: kenwood, path: "TCPIP*,qAR,IGATE")
        check(rfWithNetworkPath.receivedVia?.isRF == true && APRSRouteInspection(APRSReceptionHeader(packet: rfWithNetworkPath).outer).kind == .network,
              "Internet path metadata does not change the actual RF input")
        check(packet(0, via: nil, path: "TCPIP*").receivedVia == nil, "A path cannot fabricate an Internet ingress")
        var history = APRSStationHistory()
        history.receive(rf); history.receive(ble); history.receive(net)
        check(history.recent.count == 3 && history.stations[rf.station]?.lastRFHeardAt == ble.time,
              "Every original reception is retained and RF time follows only RF inputs")
        check(history.stations[rf.station]?.lastInternetHeardAt == net.time, "Internet freshness is tracked separately")
        history.receive(packet(-10, via: kenwood))
        check(history.stations[rf.station]?.packet.time == net.time && history.stations[rf.station]?.lastRFHeardAt == ble.time,
              "Delayed older observations cannot move the station or RF clock backwards")
        let groups = APRSPacketGroup.grouped([rf, ble, net])
        check(groups.count == 1 && groups[0].copies == 3 && groups[0].sourceLabels.count == 3,
              "Matching payloads coalesce across inputs and paths without losing their input labels")
        check(APRSPacketGroup.grouped([rf, rf]).first?.copies == 1, "A duplicated archive record ID cannot create an extra reception claim")
        let inspection = APRSReceptionRecord(packet: ble, recent: [rf, ble, net])
        check(inspection.receivedVia == radtel && inspection.matchingCopies == 3 && inspection.variants.count == 3,
              "Reception inspection preserves the original paths and input variants")
        let samePath = APRSReceptionRecord(packet: rf, recent: [rf, packet(1, via: radtel)])
        check(samePath.variants.count == 2, "Two radio inputs with the same RF path remain distinct variants")
        check(APRSPacketGroup.grouped([rf, packet(31, via: kenwood)]).count == 2, "Repeating a payload beyond the short copy window stays separate")
        check(APRSPacketGroup.grouped([rf, packet(20, via: radtel), packet(40, via: internet)]).count == 2,
              "Copy grouping cannot chain an arbitrarily long stream into one row")
        check(APRSPacketGroup.grouped([rf, packet(1, via: kenwood, body: ">Changed")]).count == 2,
              "Different payloads are never treated as duplicate receptions")
        var unknownHistory = APRSStationHistory(); unknownHistory.receive(legacy)
        check(unknownHistory.stations[legacy.station]?.lastRFHeardAt == nil && unknownHistory.stations[legacy.station]?.lastInternetHeardAt == nil,
              "Legacy unknown history cannot fabricate RF or Internet freshness")
        let reloaded = try JSONDecoder().decode(APRSStationHistory.self, from: JSONEncoder().encode(history))
        check(reloaded.stations[rf.station]?.lastRFHeardAt == ble.time && reloaded.recent.count == 4,
              "Loading history preserves freshness without replaying reception")
        var merged = unknownHistory; merged.merge(history)
        check(merged.stations[rf.station]?.lastRFHeardAt == ble.time && merged.stations[rf.station]?.lastInternetHeardAt == net.time,
              "Merging saved inputs retains both freshness clocks")
        let notifications = APRSMessageNotificationCopies()
        check(notifications.accept(from: "N0PEER", to: "N0LOCAL", text: "Hello", identifier: "A1", at: date), "First live personal message can notify")
        check(!notifications.accept(from: "N0PEER", to: "N0LOCAL", text: "Hello", identifier: "A1", at: date.addingTimeInterval(2)),
              "A second radio's copy does not create another notification")
        check(notifications.accept(from: "N0PEER", to: "N0OTHER", text: "Hello", identifier: "A1", at: date), "Different recipients remain independent")
        check(notifications.accept(from: "N0PEER", to: "N0LOCAL", text: "Changed", identifier: "A1", at: date), "Different message text is not suppressed")
        check(notifications.accept(from: "N0PEER", to: "N0LOCAL", text: "Hello", identifier: "A1", at: date.addingTimeInterval(1_801)), "A later reused message ID can notify again")
        let connection = UUID()
        let route = APRSTransmitRoute(via: radtel, callsign: "N0LOC-9", path: "WIDE2-1", connection: connection)
        check(route.valid && route.summary.contains("Radtel") && route.summary.contains("N0LOC-9"), "Sending route identifies actual radio/transport and station")
        check(!APRSTransmitRoute(via: .init(kind: .sdr), callsign: "N0LOC-9", path: "").valid, "SDR provenance cannot become a sending route")
        check(!APRSTransmitRoute(via: internet, callsign: "N0LOC-9", path: "WIDE2-1").valid, "An Internet route cannot carry an RF digipeater draft")
        let inbox = APRSMessageInbox(historyURL: nil)
        var frames: [[UInt8]] = []
        let id = try inbox.sendMessage(from: route.callsign, to: "N0PEER", path: route.path, text: "Frozen route", route: route, send: { frames.append($0) })
        for _ in 0..<100 where frames.isEmpty { await Task.yield() }
        check(frames.count == 1 && inbox.records.first?.transmitRoute == route, "A queued message preserves its original route while using the existing injected sender")
        let saved = try JSONDecoder().decode(APRSMessageRecord.self, from: JSONEncoder().encode(inbox.records[0]))
        check(saved.transmitRoute == route, "Sent-message history retains the connection/station route")
        var oldMessage = try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as! [String: Any]
        oldMessage.removeValue(forKey: "transmitRoute")
        let oldRecord = try JSONDecoder().decode(APRSMessageRecord.self, from: JSONSerialization.data(withJSONObject: oldMessage))
        check(oldRecord.transmitRoute == nil, "Old sent-message history remains readable without inventing a route")
        do {
            _ = try inbox.sendMessage(from: "N0BAD", to: "N0PEER", path: route.path, text: "Mismatch", route: route, send: { _ in preconditionFailure("Mismatched route sent") })
            preconditionFailure("Mismatched sender accepted")
        } catch { checks += 1 }
        do {
            _ = try inbox.sendMessage(from: route.callsign, to: "N0PEER", path: "", text: "Mismatch", route: route, send: { _ in preconditionFailure("Mismatched path sent") })
            preconditionFailure("Mismatched path accepted")
        } catch { checks += 1 }
        inbox.cancel(id)
        check(frames.count == 1 && inbox.records.first?.transmitRoute?.connection == connection,
              "Cancellation retains route history and does not choose a fallback sender")
        let receiving = APRSMessageInbox(historyURL: nil)
        let message = try APRSOutboundPacket.message(from: "N0PEER", to: route.callsign, path: "", text: "From Internet", identifier: "NET01")
        let received = APRSPacket(tnc2: message.tnc2)!.received(on: internet)
        var acknowledgements = 0
        receiving.receive(received, localCallsign: route.callsign, path: "", acknowledge: true, send: { _ in acknowledgements += 1 })
        for _ in 0..<100 { await Task.yield() }
        check(acknowledgements == 0 && receiving.records.count == 1, "Known Internet input can be displayed but cannot trigger a radio automatic ACK")
        receiving.receive(received.received(on: kenwood), localCallsign: route.callsign, path: "", acknowledge: true, send: { _ in acknowledgements += 1 })
        for _ in 0..<100 where acknowledgements == 0 { await Task.yield() }
        check(acknowledgements == 1, "An actual RF copy still uses the existing opt-in ACK path")
        print("PASS: \(checks) APRS ingress, copy grouping, notification and frozen-route checks; synthetic packets and sender only, no network or RF.")
    }
}
