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
        check(receiving.records.first?.receivedVia == kenwood && receiving.records.first?.copies == 2,
              "A matching message retains the actual input of its latest copy")
        let newest = APRSPacket(tnc2: message.tnc2, time: received.time.addingTimeInterval(4))!.received(on: internet)
        receiving.receive(newest, localCallsign: route.callsign, path: "", acknowledge: false, send: nil)
        receiving.receive(received.received(on: radtel), localCallsign: route.callsign, path: "", acknowledge: false, send: nil)
        check(receiving.records.first?.receivedVia == internet && receiving.records.first?.lastHeard == newest.time
              && receiving.records.first?.copies == 4, "Delayed copies cannot move the incoming provenance or time backwards")
        let receivedRecord = try JSONDecoder().decode(APRSMessageRecord.self, from: JSONEncoder().encode(receiving.records[0]))
        check(receivedRecord.receivedVia == internet, "Incoming message provenance survives persistence")
        var oldIncoming = try JSONSerialization.jsonObject(with: JSONEncoder().encode(receivedRecord)) as! [String: Any]
        oldIncoming.removeValue(forKey: "receivedVia")
        let decodedOldIncoming = try JSONDecoder().decode(APRSMessageRecord.self, from: JSONSerialization.data(withJSONObject: oldIncoming))
        check(decodedOldIncoming.receivedVia == nil,
              "Legacy message history leaves its receiving input unknown")
        let unknownNewest = APRSPacket(tnc2: message.tnc2, time: newest.time.addingTimeInterval(1))!
        receiving.receive(unknownNewest, localCallsign: route.callsign, path: "", acknowledge: false, send: nil)
        check(receiving.records.first?.receivedVia == nil, "An unknown latest copy cannot inherit an older input")

        let deliveryInbox = APRSMessageInbox(historyURL: nil)
        defer { deliveryInbox.cancelPending() }
        var deliveryWrites = 0
        let outgoingID = try deliveryInbox.sendMessage(from: route.callsign, to: "N0PEER", path: route.path,
            text: "Cross-input ACK", route: route, send: { _ in deliveryWrites += 1 })
        for _ in 0..<100 where deliveryWrites == 0 { await Task.yield() }
        let outgoing = deliveryInbox.records.first { $0.id == outgoingID }!
        func response(_ text: String, source: String = "N0PEER", to: String? = nil, seconds: Double = 10,
                      via: APRSReceiveSource? = .init(kind: .aprsIS)) -> APRSPacket {
            var value = APRSPacket(source: source, destination: "APRS", path: ["TCPIP*"],
                body: ":" + (to ?? route.callsign).padding(toLength: 9, withPad: " ", startingAt: 0) + ":" + text,
                time: date.addingTimeInterval(seconds))!
            value.receivedVia = via; return value
        }
        deliveryInbox.receive(response("ack" + outgoing.identifier!, source: "N0OTHER"), localCallsign: route.callsign,
            path: route.path, acknowledge: false, send: nil)
        deliveryInbox.receive(response("ack" + outgoing.identifier!, to: "N0OTHER"), localCallsign: route.callsign,
            path: route.path, acknowledge: false, send: nil)
        check(deliveryInbox.records.first { $0.id == outgoingID }?.delivery == .waiting
              && deliveryInbox.records.first { $0.id == outgoingID }?.deliveryReceivedAt == nil,
              "An ACK with either wrong endpoint cannot establish delivery provenance")
        let originalResponse = response("ack" + outgoing.identifier!)
        let matching = APRSPacket(tnc2: "IGATE>APRS,TCPIP*:}N0PEER>APRS:" + originalResponse.body,
            time: originalResponse.time)!.received(on: internet)
        deliveryInbox.receive(matching, localCallsign: route.callsign, path: route.path, acknowledge: false, send: nil)
        let acknowledged = deliveryInbox.records.first { $0.id == outgoingID }!
        check(acknowledged.delivery == .acknowledged && acknowledged.deliveryReceivedVia == internet
              && acknowledged.deliveryReceivedAt == matching.time && acknowledged.transmitRoute == route,
              "A wrapped matching ACK records the outer Internet input and time separately from the original RF route")
        deliveryInbox.receive(response("ack" + outgoing.identifier!, seconds: 11, via: kenwood), localCallsign: route.callsign,
            path: route.path, acknowledge: false, send: nil)
        check(deliveryInbox.records.first { $0.id == outgoingID }?.deliveryReceivedVia == internet
              && deliveryInbox.records.first { $0.id == outgoingID }?.deliveryReceivedAt == matching.time && deliveryWrites == 1,
              "A later duplicate ACK cannot rewrite the established response input or trigger another write")
        let archivedACK = try JSONDecoder().decode(APRSMessageRecord.self, from: JSONEncoder().encode(acknowledged))
        check(archivedACK.deliveryReceivedVia == internet && archivedACK.deliveryReceivedAt == matching.time
              && archivedACK.transmitRoute == route, "Delivery provenance and the original route persist together")
        var legacyACK = try JSONSerialization.jsonObject(with: JSONEncoder().encode(archivedACK)) as! [String: Any]
        legacyACK.removeValue(forKey: "deliveryReceivedVia"); legacyACK.removeValue(forKey: "deliveryReceivedAt")
        let oldACK = try JSONDecoder().decode(APRSMessageRecord.self, from: JSONSerialization.data(withJSONObject: legacyACK))
        check(oldACK.delivery == .acknowledged && oldACK.deliveryReceivedVia == nil && oldACK.deliveryReceivedAt == nil
              && oldACK.transmitRoute == route, "Legacy acknowledged messages retain delivery and route without fabricating input or time")

        let rejectedID = try deliveryInbox.sendMessage(from: route.callsign, to: "N0PEER", path: route.path,
            text: "Rejection", route: route, send: { _ in deliveryWrites += 1 })
        for _ in 0..<100 where deliveryWrites < 2 { await Task.yield() }
        let rejectedIdentifier = deliveryInbox.records.first { $0.id == rejectedID }!.identifier!
        let rejection = response("rej" + rejectedIdentifier, seconds: 12, via: radtel)
        deliveryInbox.receive(rejection, localCallsign: route.callsign, path: route.path, acknowledge: false, send: nil)
        check(deliveryInbox.records.first { $0.id == rejectedID }?.delivery == .rejected
              && deliveryInbox.records.first { $0.id == rejectedID }?.deliveryReceivedVia == radtel
              && deliveryInbox.records.first { $0.id == rejectedID }?.deliveryReceivedAt == rejection.time,
              "Matching peer rejection records its actual radio input and time")

        let suite = "APRSOriginReplyQA.\(UUID())", preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        // A short existing identifier permits APRS's five-byte reply-ACK form.
        let replyRecord = APRSMessageRecord(id: UUID(), time: date, lastHeard: date, source: route.callsign,
            addressee: "N0PEER", text: "Reply ACK", identifier: "1", kind: .text, direction: .sent,
            delivery: .timedOut, attempts: 1, copies: 1, transmitRoute: route)
        preferences.set(try JSONEncoder().encode([replyRecord]), forKey: "messages")
        let replyInbox = APRSMessageInbox(historyURL: nil, preferences: preferences, preferenceKey: "messages")
        let reply = response("Hello{A}1", seconds: 13, via: kenwood)
        replyInbox.receive(reply, localCallsign: route.callsign, path: route.path, acknowledge: false, send: nil)
        check(replyInbox.records.first { $0.id == replyRecord.id }?.delivery == .acknowledged
              && replyInbox.records.first { $0.id == replyRecord.id }?.deliveryReceivedVia == kenwood
              && replyInbox.records.first { $0.id == replyRecord.id }?.transmitRoute == route,
              "A matching reply-ACK retains the receiving input without rewriting the original sending route")
        print("PASS: \(checks) APRS ingress, copy grouping, notification and frozen-route checks; synthetic packets and sender only, no network or RF.")
    }
}
