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
        let enrichedStations = stations.map { item in var copy = item; copy.reception = largeHeader; copy.receivedVia = input; copy.lastRFHeardAt = now; return copy }
        let enrichedPackets = packets.map { item in var copy = item; copy.reception = largeHeader; copy.receivedVia = input; return copy }
        let enriched = state(enrichedStations, enrichedPackets)
        check(enriched.valid && (try? SkywaveRemote.frame(.aprs(enriched))) == nil, "Optional enrichment can exceed the transport's total budget despite valid individual fields")
        let lean = enriched.boundingReceptionMetadata()
        check(lean.stations.allSatisfy { $0.receivedVia == nil && $0.lastRFHeardAt == nil } && lean.packets.allSatisfy { $0.receivedVia == nil },
              "Optional provenance is shed with oversized enrichment before core radio/control data")
        check(lean.valid && lean.stations.allSatisfy { $0.reception == nil } && lean.packets.allSatisfy { $0.reception == nil }, "Oversized enrichment is omitted conservatively")
        let leanFrame = try SkywaveRemote.frame(.aprs(lean))
        check(leanFrame.count <= SkywaveRemote.maximumFrameSize + 4 && lean.stations.map(\.id) == base.stations.map(\.id)
              && lean.packets.map(\.id) == base.packets.map(\.id) && lean.connected && lean.origin == "usb", "All original history, control context and connection state are preserved")
        check(normal.boundingReceptionMetadata().stations[0].reception == header, "Ordinary snapshots retain the inspector header")
        print("PASS: \(checks) reception wire assertions; old/new decoding, source validation and bounded enrichment with preserved core history. Base \(baseFrame.count) bytes, lean \(leanFrame.count) bytes.")
        return 0
    } catch { preconditionFailure("Reception wire validation failed: \(error)") }
}
