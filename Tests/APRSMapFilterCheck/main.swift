import Foundation

@main struct APRSMapFilterChecks {
    static func main() throws {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) {
            checks += 1; precondition(value(), message)
        }
        let now = Date(timeIntervalSince1970: 10_000)
        let rf = APRSReceiveSource(kind: .kenwoodUSB), internet = APRSReceiveSource(kind: .aprsIS)
        func packet(_ age: Double, _ input: APRSReceiveSource?, _ body: String, source: String = "N0PEER") -> APRSPacket {
            APRSPacket(tnc2: "\(source)>APRS,TCPIP*,qAR,GATE:\(body)", time: now.addingTimeInterval(-age))!.received(on: input ?? rf)
        }
        let own = APRSSubmittedBeacon(source: "N0LOCAL-I", position: .init(latitude: 40, longitude: -75), symbol: "/>", submittedAt: now)
        var ownFilter = APRSMapFilter()
        check(own.valid && ownFilter.submittedBeacon(own, latestReceivedAt: nil, at: now) == own,
              "A submitted own position can render without any received station history")
        ownFilter.input = .rf
        check(ownFilter.submittedBeacon(own, latestReceivedAt: nil, at: now) == nil,
              "A local Internet submission is never shown as an RF observation")
        ownFilter.input = .internet; ownFilter.stationKinds = [.weather]
        check(ownFilter.submittedBeacon(own, latestReceivedAt: nil, at: now) == nil,
              "Submitted markers respect the selected symbol types")
        ownFilter.stationKinds = []; ownFilter.oldPresentation = .hide
        check(ownFilter.submittedBeacon(own, latestReceivedAt: nil, at: now.addingTimeInterval(1_801)) == nil,
              "Saved submitted coordinates cannot bypass the hide-old-position filter")
        ownFilter.oldPresentation = .fade
        check(ownFilter.submittedBeacon(own, latestReceivedAt: now, at: now) == nil,
              "A genuine equal-or-newer received position supersedes its local submitted marker")
        check(ownFilter.submittedBeacon(own, latestReceivedAt: now.addingTimeInterval(-1), at: now) == own,
              "An older received position cannot hide a newly submitted position")
        let invalidMarker = APRSSubmittedBeacon(source: "N0BAD---X", position: own.position, symbol: own.symbol, submittedAt: now)
        check(!invalidMarker.valid && ownFilter.submittedBeacon(invalidMarker, latestReceivedAt: nil, at: now) == nil,
              "Malformed remote marker identity never renders as a submitted station")
        var history = APRSStationHistory()
        let oldRF = packet(2_520, rf, "!3400.00N/08400.00W>Old RF position")
        let newInternet = packet(300, internet, "!3500.00N/08500.00W>New Internet position")
        let freshStatus = packet(0, rf, ">Recent status, no position")
        history.receive(oldRF); history.receive(newInternet); history.receive(freshStatus)
        let station = history.stations["N0PEER"]!
        check(station.positionAt == newInternet.time && station.packet.time == now, "Position reception age stays separate from the latest status packet")
        check(station.positionReceivedVia == internet, "Current position retains its actual Internet input")
        var filter = APRSMapFilter()
        let all = filter.mappedStations(from: [station], at: now)
        check(all.first?.position == newInternet.position && !filter.isOld(all[0], at: now), "All inputs selects the latest position observation")
        filter.input = .rf
        let rfMap = filter.mappedStations(from: [station], at: now)
        check(rfMap.count == 1 && rfMap[0].position == oldRF.position && rfMap[0].positionReceivedVia == rf, "RF map chooses RF coordinates despite a newer Internet position")
        check(rfMap[0].packet.id == freshStatus.id && rfMap[0].positionAt == oldRF.time && filter.isOld(rfMap[0], at: now), "Recent RF status cannot refresh the older RF position")
        check(rfMap[0].trail.allSatisfy { $0.receivedVia == rf }, "RF trails cannot include Internet positions or classify TCPIP paths as Internet inputs")
        filter.oldPresentation = .hide
        check(filter.mappedStations(from: [station], at: now).isEmpty, "Hide applies the cutoff after selecting the matching input's position")
        filter.maxAge = .any
        check(filter.mappedStations(from: [station], at: now).first?.position == oldRF.position, "Any age restores the retained old RF position")
        filter.input = .internet; filter.maxAge = .minutes15
        check(filter.mappedStations(from: [station], at: now).first?.position == newInternet.position, "Internet view selects only its matching fresh position")

        // A busy Internet stream must not evict the last RF observation.
        for index in 0..<45 {
            history.receive(packet(Double(100 - index), internet, "!3500.00N/08500.00W>Internet \(index)"))
        }
        let busy = history.stations["N0PEER"]!
        check(busy.trail.count == 32 && busy.trail.allSatisfy { $0.receivedVia == internet }, "Regular trails keep their existing 32-sample bound")
        check(busy.latestPositions?.count == 2 && busy.validPositions, "Latest per-input-category observations remain bounded independently of the trail")
        filter.input = .rf; filter.maxAge = .any
        check(filter.mappedStations(from: [busy], at: now).first?.position == oldRF.position, "RF position survives more than 32 Internet position updates")
        let restored = try JSONDecoder().decode(APRSStationHistory.self, from: JSONEncoder().encode(history))
        check(filter.mappedStations(from: Array(restored.stations.values), at: now).first?.position == oldRF.position, "Archive roundtrip preserves the older RF observation after trail truncation")
        check(restored.recent.map(\.id) == history.recent.map(\.id), "Migration neither replays nor reorders original receptions")
        let twice = try JSONDecoder().decode(APRSStationHistory.self, from: JSONEncoder().encode(restored))
        check(twice.stations["N0PEER"]?.positionObservations == restored.stations["N0PEER"]?.positionObservations, "Provenance migration is idempotent")

        var other = APRSStationHistory(); other.receive(oldRF)
        other.merge(history)
        check(filter.mappedStations(from: Array(other.stations.values), at: now).first?.position == oldRF.position, "Merging archives retains the correct latest position per input category")
        var sameTime = APRSStationHistory()
        sameTime.receive(packet(0, rf, "!3400.00N/08400.00W>RF"))
        sameTime.receive(packet(0, internet, "!3500.00N/08500.00W>Internet"))
        check(sameTime.stations["N0PEER"]?.trail.count == 2, "Distinct input positions at the same receipt time are retained")
        check(filter.mappedStations(from: Array(sameTime.stations.values), at: now).first?.position == oldRF.position, "Same-time Internet coordinates cannot replace an RF-filtered position")

        // Removing all new metadata simulates an older archive. Neither a path
        // nor the latest station packet can invent a source for a cached point.
        var oldJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(sameTime)) as! [String: Any]
        var oldStations = oldJSON["stations"] as! [String: [String: Any]]
        for key in oldStations.keys {
            var value = oldStations[key]!
            var trail = value["trail"] as! [[String: Any]]
            for index in trail.indices { trail[index].removeValue(forKey: "receivedVia") }
            value["trail"] = trail; value.removeValue(forKey: "latestPositions")
            var latest = value["packet"] as! [String: Any]; latest.removeValue(forKey: "receivedVia"); value["packet"] = latest
            oldStations[key] = value
        }
        var oldRecent = oldJSON["recent"] as! [[String: Any]]
        for index in oldRecent.indices { oldRecent[index].removeValue(forKey: "receivedVia") }
        oldJSON["stations"] = oldStations; oldJSON["recent"] = oldRecent
        let legacy = try JSONDecoder().decode(APRSStationHistory.self, from: JSONSerialization.data(withJSONObject: oldJSON))
        let legacyStation = legacy.stations["N0PEER"]!
        check(legacyStation.positionObservations.allSatisfy { $0.receivedVia == nil }, "Old position observations retain unknown provenance")
        check(filter.mappedStations(from: [legacyStation], at: now).isEmpty, "Unknown observations never pass RF-only filtering")
        filter.input = .internet
        check(filter.mappedStations(from: [legacyStation], at: now).isEmpty, "Unknown observations never pass Internet-only filtering")
        filter.input = .all
        check(filter.mappedStations(from: [legacyStation], at: now).count == 1, "Unknown observations remain available under All inputs")

        let bare = APRSStationHistory.Station(packet: freshStatus, position: oldRF.position, weather: nil)
        filter.maxAge = .minutes30; filter.oldPresentation = .fade
        check(filter.mappedStations(from: [bare], at: now).count == 1 && filter.isOld(bare, at: now), "Unknown-age legacy coordinates remain available and faded")
        filter.oldPresentation = .hide
        check(filter.mappedStations(from: [bare], at: now).isEmpty, "Unknown-age coordinates cannot pass a finite age cutoff")
        filter.maxAge = .any
        check(filter.mappedStations(from: [bare], at: now).count == 1, "Any age can show legacy coordinates without a fabricated timestamp")
        filter.maxAge = .minutes30
        check(!filter.isOld(positionAt: now.addingTimeInterval(-1_800), at: now) && filter.isOld(positionAt: now.addingTimeInterval(-1_800.01), at: now), "Freshness cutoff includes its boundary and rejects older observations")
        check(filter.isOld(positionAt: now.addingTimeInterval(4), at: now), "A future timestamp cannot make a position perpetually fresh")
        filter.input = .all
        let visibleTrail = filter.filteredTrail(from: [
            .init(position: oldRF.position!, time: oldRF.time, receivedVia: rf),
            .init(position: newInternet.position!, time: newInternet.time, receivedVia: internet)
        ], at: now)
        check(visibleTrail.count == 1 && visibleTrail[0].receivedVia == internet, "Hidden old trail geometry obeys the same age cutoff as pins")

        var malformed = station
        malformed.latestPositions = Array(repeating: .init(position: oldRF.position!, time: oldRF.time, receivedVia: rf), count: 4)
        check(!malformed.validPositions, "Archive validation rejects oversized or repeated input-category caches")
        let removal = packet(0, rf, ";DEADOBJ  _061200z3400.00N/08400.00W>withdrawn")
        history.receive(removal)
        check(history.stations[removal.station] == nil, "Position provenance does not resurrect withdrawn objects")
        print("PASS: \(checks) APRS map assertions; mixed inputs, position freshness, trails, bounded retention, archive migration and unknown provenance. No network or RF.")
    }
}
