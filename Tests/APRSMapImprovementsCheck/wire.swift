import Foundation
@testable import SkywaveSDR

@_cdecl("aprs_map_improvements_wire_check_main") func aprsMapImprovementsWireCheckMain() -> Int32 {
    do {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(value(), message) }
        let now = Date(timeIntervalSince1970: 50_000)
        let rf = APRSReceiveSource(kind: .kenwoodUSB), internet = APRSReceiveSource(kind: .aprsIS)
        let rfPoint = RemoteAPRSTrailPoint(latitude: 34, longitude: -84, time: now.addingTimeInterval(-1_000), receivedVia: rf, symbol: "/>")
        let netPoint = RemoteAPRSTrailPoint(latitude: 35, longitude: -85, time: now.addingTimeInterval(-60), receivedVia: internet, symbol: "R_")
        var station = RemoteAPRSStation(id: "N0PEER", source: "N0PEER", heardAt: now,
            latitude: 35, longitude: -85, positionAt: netPoint.time, detail: ">Latest status has no symbol", weather: "71°F",
            trail: [netPoint], receivedVia: rf, positionReceivedVia: internet,
            positionObservations: [rfPoint, netPoint], positionSymbol: "R_")
        check(station.valid, "Station and per-observation optional symbols fit relay bounds")
        let encoded = try JSONEncoder().encode(station)
        let restored = try JSONDecoder().decode(RemoteAPRSStation.self, from: encoded)
        check(restored.positionSymbol == "R_" && restored.positionObservations?.first?.symbol == "/>", "Production Codable retains distinct RF and Internet position symbols")
        struct OldPoint: Decodable { let latitude: Double; let longitude: Double; let time: Date }
        struct OldStation: Decodable { let id: String; let trail: [OldPoint]? }
        let oldClient = try JSONDecoder().decode(OldStation.self, from: encoded)
        check(oldClient.id == station.id && oldClient.trail?.count == 1, "Old phone decoders ignore optional symbol metadata")

        var filter = APRSMapFilter()
        let all = filter.mappedStations(from: [restored], at: now)
        check(all.first?.positionSymbol == "R_" && all.first?.latitude == 35, "All-input relay projection uses symbol and coordinate from the same observation")
        filter.input = .rf
        let onlyRF = filter.mappedStations(from: [restored], at: now)
        check(onlyRF.first?.positionSymbol == "/>" && onlyRF.first?.latitude == 34 && onlyRF.first?.positionReceivedVia == rf,
              "RF relay map does not borrow the newer Internet weather symbol")
        filter.stationKinds = [.vehicles]
        check(filter.mappedStations(from: [restored], at: now).count == 1, "Relayed RF car matches the vehicle type")
        filter.stationKinds = [.weather]
        check(filter.mappedStations(from: [restored], at: now).isEmpty, "Weather cache cannot classify a relayed RF car as weather")
        filter.input = .internet
        check(filter.mappedStations(from: [restored], at: now).first?.positionSymbol == "R_", "Relayed Internet weather retains its normalized overlay")
        filter.stationKinds = []; filter.input = .all

        var legacyJSON = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        legacyJSON.removeValue(forKey: "positionSymbol")
        for key in ["trail", "positionObservations"] {
            var points = legacyJSON[key] as? [[String: Any]] ?? []
            for index in points.indices { points[index].removeValue(forKey: "symbol") }
            legacyJSON[key] = points
        }
        let legacy = try JSONDecoder().decode(RemoteAPRSStation.self, from: JSONSerialization.data(withJSONObject: legacyJSON))
        check(legacy.valid && legacy.positionSymbol == nil && legacy.trail?.first?.symbol == nil, "An older Mac's absent symbols remain explicitly unavailable")
        check(filter.mappedStations(from: [legacy], at: now).first?.positionSymbol == nil, "Position projection does not recover an unverified symbol from status text or weather cache")
        filter.stationKinds = [.weather]
        check(filter.mappedStations(from: [legacy], at: now).isEmpty, "An unknown legacy symbol cannot pass the weather type filter")
        filter.stationKinds = [.other]
        check(filter.mappedStations(from: [legacy], at: now).count == 1, "Other remains available for unknown legacy symbols")
        filter.stationKinds = []

        station.positionSymbol = "/😀"
        check(!station.valid, "A Unicode symbol field is rejected before sprite indexing")
        station.positionSymbol = "R_"
        station.trail?[0].symbol = "R_oversized"
        check(!station.valid, "Oversized per-point symbols are rejected")
        station.trail?[0].symbol = "R_"
        station.positionObservations?[0].symbol = "a>"
        check(!station.valid, "Only normalized canonical overlays are permitted in the relay")

        // Exercise optional symbol shedding using the real frame encoder.
        let largeHeader = APRSReceptionHeader(packet: APRSPacket(source: "N0PEER", destination: "APRS",
            path: Array(repeating: String(repeating: "D", count: 39) + "*", count: 16), body: ">Header", time: now)!)
        let stations = (0..<80).map { i in
            RemoteAPRSStation(id: String(format: "%02d", i) + String(repeating: "X", count: 78), source: "N0PEER", heardAt: now,
                latitude: 35, longitude: -85, positionAt: now, detail: String(repeating: "D", count: 256), weather: String(repeating: "W", count: 160),
                trail: Array(repeating: netPoint, count: 8), reception: largeHeader,
                receivedVia: rf, positionReceivedVia: internet, positionObservations: [rfPoint, netPoint], positionSymbol: "R_")
        }
        let packets = (0..<60).map { _ in
            RemoteAPRSPacket(id: UUID(), time: now, source: "N0PEER", line: String(repeating: "L", count: 512),
                message: String(repeating: "M", count: 256), reception: largeHeader, receivedVia: rf, reportedSymbol: "/>")
        }
        let snapshot = RemoteAPRSState(revision: 1, receiver: "Kenwood", status: "Connected", connected: true,
            callsign: "N0USER", path: "", beaconBlocker: nil, stations: stations, packets: packets, origin: "usb")
        check(snapshot.valid && (try? SkywaveRemote.frame(.aprs(snapshot))) == nil, "Valid optional symbol/provenance enrichment may exceed the frame budget")
        let lean = snapshot.boundingReceptionMetadata()
        check(lean.stations.allSatisfy { $0.positionSymbol == nil && $0.positionObservations == nil && $0.trail?.allSatisfy({ $0.symbol == nil }) == true },
              "Oversized snapshots shed optional symbols with their position provenance")
        check(lean.packets.allSatisfy { $0.reportedSymbol == nil }, "Optional per-packet symbols are shed without dropping packet rows")
        check(lean.valid && (try? SkywaveRemote.frame(.aprs(lean))) != nil,
              "Metadata shedding preserves the original history within the real transport limit")
        check(lean.stations.map(\.id) == snapshot.stations.map(\.id) && lean.packets.map(\.id) == snapshot.packets.map(\.id) && lean.connected && lean.origin == "usb",
              "Symbol enrichment never changes source selection, connection state, core history or control context")
        print("PASS: \(checks) native APRS symbol relay assertions; source/type isolation, old/new Codable compatibility, invalid fields and bounded optional metadata.")
        return 0
    } catch {
        print("FAIL: \(error)"); return 1
    }
}
