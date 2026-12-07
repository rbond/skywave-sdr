import Foundation
@testable import SkywaveSDR

@_cdecl("aprs_reception_wire_check_main") func aprsReceptionWireCheckMain() -> Int32 {
    do {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(value(), message) }
        let now = Date.now
        let packet = APRSPacket(tnc2: "N0TEST>APRS,N0DIGI*,WIDE2-1:>Inspector wire QA", time: now)!
        let header = APRSReceptionHeader(packet: packet)
        var station = RemoteAPRSStation(id: "N0TEST", source: "N0TEST", heardAt: now, latitude: nil, longitude: nil, positionAt: nil,
            detail: packet.body, weather: "", reception: header)
        var remotePacket = RemoteAPRSPacket(id: packet.id, time: now, source: "N0TEST", line: "N0TEST>APRS,N0DIGI*,WIDE2-1:>Inspector wire QA", message: nil, reception: header)
        let input = APRSReceiveSource(kind: .kenwoodUSB)
        station.receivedVia = input; station.lastRFHeardAt = now; remotePacket.receivedVia = input
        func state(_ stations: [RemoteAPRSStation], _ packets: [RemoteAPRSPacket]) -> RemoteAPRSState {
            .init(revision: 1, receiver: "TH-D74", status: "Connected", connected: true, callsign: "N0USER", path: "", beaconBlocker: nil,
                  stations: stations, packets: packets, origin: "usb", packetsPerMinute: 1)
        }
        let normal = state([station], [remotePacket])
        check(normal.valid, "Optional header facts are valid for the original packet source")
        let encoded = try JSONEncoder().encode(normal)
        let decoded = try JSONDecoder().decode(RemoteAPRSState.self, from: encoded)
        check(decoded.stations[0].reception == header && decoded.packets[0].reception == header, "Both station and packet facts survive the production Codable format")
        check(decoded.stations[0].receivedVia == input && decoded.stations[0].lastRFHeardAt == now && decoded.packets[0].receivedVia == input,
              "Actual input and RF freshness survive the relay separately from path markings")
        struct LegacyStation: Decodable { let id: String; let source: String; let detail: String }
        struct LegacyPacket: Decodable { let id: UUID; let source: String; let line: String }
        struct LegacySnapshot: Decodable { let revision: Int; let stations: [LegacyStation]; let packets: [LegacyPacket] }
        let oldClient = try JSONDecoder().decode(LegacySnapshot.self, from: encoded)
        check(oldClient.stations[0].source == "N0TEST" && oldClient.packets[0].line.contains("N0DIGI*"), "An old decoder ignores the enrichment without losing existing content")
        station.reception = nil; station.receivedVia = nil; station.lastRFHeardAt = nil
        remotePacket.reception = nil; remotePacket.receivedVia = nil
        let oldMac = try JSONDecoder().decode(RemoteAPRSState.self, from: JSONEncoder().encode(state([station], [remotePacket])))
        check(oldMac.valid && oldMac.stations[0].reception == nil && oldMac.packets[0].reception == nil,
            "Absent metadata stays unavailable rather than defaulting to an empty/direct path")
        check(oldMac.stations[0].receivedVia == nil && oldMac.stations[0].lastRFHeardAt == nil && oldMac.packets[0].receivedVia == nil,
              "Older Mac snapshots do not acquire invented radio-input or freshness evidence")
        let internet = APRSReceiveSource(kind: .aprsIS)
        let rfPosition = RemoteAPRSTrailPoint(latitude: 39.7, longitude: -105.1, time: now.addingTimeInterval(-42 * 60), receivedVia: input)
        let internetPosition = RemoteAPRSTrailPoint(latitude: 39.8, longitude: -105.2, time: now.addingTimeInterval(-2 * 60), receivedVia: internet)
        var mixed = RemoteAPRSStation(id: "N0MOVE", source: "N0MOVE", heardAt: now,
            latitude: internetPosition.latitude, longitude: internetPosition.longitude, positionAt: internetPosition.time,
            detail: ">New status does not refresh the position", weather: "", trail: [internetPosition],
            receivedVia: input, positionReceivedVia: internet, positionObservations: [rfPosition, internetPosition])
        check(mixed.valid, "Distinct latest RF and Internet position observations fit the optional relay metadata")
        let mixedRoundTrip = try JSONDecoder().decode(RemoteAPRSStation.self, from: JSONEncoder().encode(mixed))
        check(mixedRoundTrip.positionReceivedVia == internet && mixedRoundTrip.positionObservations?.first?.receivedVia == input,
            "Position and latest-packet input remain distinct through Codable")
        var filter = APRSMapFilter()
        check(filter.mappedStations(from: [mixed], at: now).first?.latitude == 39.8,
            "All inputs selects the newest Internet position")
        filter.input = .rf
        let rfOnly = filter.mappedStations(from: [mixed], at: now).first
        check(rfOnly?.latitude == 39.7 && rfOnly?.positionAt == rfPosition.time && rfOnly?.positionReceivedVia == input,
            "RF selects the retained RF position even after it falls out of the eight-point relay trail")
        check(rfOnly?.heardAt == now && rfOnly?.trail?.isEmpty == true,
            "A fresh status remains fresh packet evidence without importing Internet trail coordinates")
        check(filter.isOld(positionAt: rfOnly?.positionAt, at: now), "RF position age does not inherit the fresh status packet time")
        filter.oldPresentation = .hide
        check(filter.mappedStations(from: [mixed], at: now).isEmpty, "A stale RF position is hidden despite a fresh Internet position")
        filter.input = .internet
        check(filter.mappedStations(from: [mixed], at: now).first?.latitude == 39.8,
            "Internet filtering retains its own fresh position")
        mixed.positionObservations = nil; mixed.positionReceivedVia = nil
        mixed.trail = [RemoteAPRSTrailPoint(latitude: 39.8, longitude: -105.2, time: internetPosition.time)]
        filter.input = .rf
        check(filter.mappedStations(from: [mixed], at: now).isEmpty,
            "An older Mac's unknown position input is not invented from the latest RF status input")
        filter.input = .all
        check(filter.mappedStations(from: [mixed], at: now).first?.positionReceivedVia == nil,
            "All inputs preserves an older Mac's unknown position provenance")
        mixed.positionObservations = [rfPosition, rfPosition]
        check(!mixed.valid, "Repeated position buckets cannot inflate optional relay metadata")
        station.reception = APRSReceptionHeader(packet: APRSPacket(tnc2: "N0OTHER>APRS:>Different source")!)
        check(!station.valid, "A station's reception header cannot silently refer to a different origin")
        remotePacket.reception = station.reception
        check(!remotePacket.valid, "A packet's metadata must match the packet source")

        var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(header)) as! [String: Any]
        var outer = object["outer"] as! [String: Any]
        outer["path"] = Array(repeating: "N0DIGI", count: 17); object["outer"] = outer
        let oversized = try JSONDecoder().decode(APRSReceptionHeader.self, from: JSONSerialization.data(withJSONObject: object))
        check(!oversized.valid, "Wire validation rejects excessive header arrays")
        outer["path"] = ["N0DIGI\n"]; object["outer"] = outer
        let control = try JSONDecoder().decode(APRSReceptionHeader.self, from: JSONSerialization.data(withJSONObject: object))
        check(!control.valid, "Wire header facts cannot contain control characters")

        // Maximal optional header facts are allowed to be omitted so they cannot
        // starve core status/history/control in the existing 256 KiB frame limit.
        outer["source"] = "N0TEST"; outer["destination"] = String(repeating: "D", count: 40)
        outer["path"] = Array(repeating: String(repeating: "A", count: 40), count: 16)
        object["outer"] = outer; object["thirdParty"] = true; object["embedded"] = outer; object["nestedThirdParty"] = false
        let largeHeader = try JSONDecoder().decode(APRSReceptionHeader.self, from: JSONSerialization.data(withJSONObject: object))
        check(largeHeader.valid, "Worst-case bounded metadata fixture is valid")
        let trail = (0..<8).map { RemoteAPRSTrailPoint(latitude: 45.12345678901234, longitude: -89.12345678901234, time: now.addingTimeInterval(Double($0))) }
        let stations = (0..<80).map { index in
            RemoteAPRSStation(id: String(format: "%02d", index) + String(repeating: "X", count: 78), source: "N0TEST", heardAt: now,
                latitude: 45.12345678901234, longitude: -89.12345678901234, positionAt: now,
                detail: String(repeating: "\\\"", count: 90), weather: String(repeating: "\\\"", count: 40), trail: trail)
        }
        let packets = (0..<60).map { _ in
            RemoteAPRSPacket(id: UUID(), time: now, source: "N0TEST", line: String(repeating: "\\\"", count: 256), message: String(repeating: "\\\"", count: 128))
        }
        let base = state(stations, packets)
        check(base.valid, "Worst-case base history remains within field bounds")
        let baseFrame = try SkywaveRemote.frame(.aprs(base))
        check(baseFrame.count <= SkywaveRemote.maximumFrameSize + 4, "Legacy content fits before enrichment")
        let enrichedStations = stations.map { item in
            var copy = item; copy.reception = largeHeader; copy.receivedVia = input; copy.lastRFHeardAt = now
            copy.positionReceivedVia = internet; copy.positionObservations = [rfPosition, internetPosition]
            copy.trail = item.trail?.map { point in var enriched = point; enriched.receivedVia = input; return enriched }
            return copy
        }
        let enrichedPackets = packets.map { item in var copy = item; copy.reception = largeHeader; copy.receivedVia = input; return copy }
        let enriched = state(enrichedStations, enrichedPackets)
        check(enriched.valid && (try? SkywaveRemote.frame(.aprs(enriched))) == nil, "Optional enrichment can exceed the transport's total budget despite valid individual fields")
        let lean = enriched.boundingReceptionMetadata()
        check(lean.stations.allSatisfy { $0.receivedVia == nil && $0.lastRFHeardAt == nil } && lean.packets.allSatisfy { $0.receivedVia == nil },
              "Optional provenance is shed with oversized enrichment before core radio/control data")
        check(lean.stations.allSatisfy { $0.positionReceivedVia == nil && $0.positionObservations == nil && $0.trail?.allSatisfy({ $0.receivedVia == nil }) == true },
            "Oversized snapshots shed position provenance while retaining the original trail points")
        check(lean.valid && lean.stations.allSatisfy { $0.reception == nil } && lean.packets.allSatisfy { $0.reception == nil }, "Oversized enrichment is omitted conservatively")
        let leanFrame = try SkywaveRemote.frame(.aprs(lean))
        check(leanFrame.count <= SkywaveRemote.maximumFrameSize + 4 && lean.stations.map(\.id) == base.stations.map(\.id)
              && lean.packets.map(\.id) == base.packets.map(\.id) && lean.connected && lean.origin == "usb", "All original history, control context and connection state are preserved")
        check(normal.boundingReceptionMetadata().stations[0].reception == header, "Ordinary snapshots retain the inspector header")
        let feedMetadata = RemoteAPRSISState(server: "noam.aprs2.net:14580", filter: "r/39.75/-105/50",
            loginStatus: "Receive-only login confirmed", lastLineAt: now, lastPacketAt: now)
        var feed = RemoteAPRSState(revision: 1, receiver: "APRS-IS", status: "Connected", connected: true,
            callsign: "N0CALL", path: "", beaconBlocker: "APRS-IS is receive only", stations: [], packets: [],
            origin: "aprsIS", internet: feedMetadata)
        check(feed.valid && feed.isInternet, "An explicit Internet source carries a read-only feed summary")
        let feedRoundTrip = try JSONDecoder().decode(RemoteAPRSState.self, from: JSONEncoder().encode(feed))
        check(feedRoundTrip.internet?.server == feedMetadata.server && feedRoundTrip.service == nil,
            "The Internet session summary survives Codable without a radio-control service")
        feed.service = .init(running: true, canStart: false, canStop: true, portName: "Injected radio", startBlocker: nil, transmitEnabled: false)
        check(!feed.valid, "An Internet snapshot cannot expose radio service controls")
        feed.service = nil; feed.kenwoodMessages = .init(context: UUID(), messageBlocker: nil, messages: [], guidance: "Injected sender")
        check(!feed.valid, "An Internet snapshot cannot expose a radio message sender")
        feed.kenwoodMessages = nil; feed.internet = nil
        check(!feed.valid, "An Internet origin cannot masquerade as a legacy USB snapshot without its feed summary")
        feed.internet = feedMetadata
        feed = RemoteAPRSState(revision: 1, receiver: "APRS-IS", status: "Connected", connected: true,
            callsign: "N0CALL", path: "", beaconBlocker: "Receive only", stations: [],
            packets: [RemoteAPRSPacket(id: UUID(), time: now, source: "N0TEST", line: ">Fixture", message: nil, receivedVia: input)],
            origin: "aprsIS", internet: feedMetadata)
        check(!feed.valid, "Internet-only snapshots cannot claim RF packet reception")
        let unknownInputPacket = RemoteAPRSPacket(id: UUID(), time: now, source: "N0TEST", line: ">Fixture", message: nil)
        let leanFeed = RemoteAPRSState(revision: 1, receiver: "APRS-IS", status: "Connected", connected: true,
            callsign: "N0CALL", path: "", beaconBlocker: "Receive only", stations: [], packets: [unknownInputPacket],
            origin: "aprsIS", internet: feedMetadata)
        check(leanFeed.valid, "Budget-shed Internet reception metadata stays unknown rather than becoming RF")
        let route = APRSTransmitRoute(via: input, callsign: "N0CALL", path: "WIDE1-1")
        var sent = APRSMessageRecord(id: UUID(), time: now, lastHeard: now, source: "N0CALL", addressee: "N0TEST",
            text: "Wire provenance check", identifier: "123", kind: .text, direction: .sent, delivery: .acknowledged,
            attempts: 1, copies: 1, transmitRoute: route, deliveryReceivedVia: internet, deliveryReceivedAt: now,
            detail: "Acknowledged")
        let withMessages = RemoteAPRSState(revision: 1, receiver: "TH-D74", status: "Connected", connected: true,
            callsign: "N0CALL", path: "WIDE1-1", beaconBlocker: nil, stations: enrichedStations, packets: enrichedPackets,
            origin: "usb", kenwoodMessages: .init(context: UUID(), messageBlocker: nil, messages: [sent], guidance: ""))
        check(withMessages.valid, "Matching ACK ingress metadata remains optional valid wire content")
        let leanMessageState = withMessages.boundingReceptionMetadata()
        let leanMessage = leanMessageState.kenwoodMessages?.messages.first
        check(leanMessage?.deliveryReceivedVia == nil && leanMessage?.deliveryReceivedAt == nil && leanMessage?.transmitRoute == route,
            "Oversized snapshots shed ACK ingress metadata while preserving the original RF sending route")
        check((try? SkywaveRemote.frame(.aprs(leanMessageState))) != nil,
            "Message metadata shedding preserves the bounded core snapshot")
        sent.deliveryReceivedAt = Date(timeIntervalSince1970: .infinity)
        check(!RemoteAPRSMessageState(context: UUID(), messageBlocker: nil, messages: [sent], guidance: "").valid,
            "Nonfinite ACK timestamps are rejected on the remote wire")
        print("PASS: \(checks) reception wire assertions; old/new decoding, source validation and bounded enrichment with preserved core history. Base \(baseFrame.count) bytes, lean \(leanFrame.count) bytes.")
        return 0
    } catch { preconditionFailure("Reception wire validation failed: \(error)") }
}
