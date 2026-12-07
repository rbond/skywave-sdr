import Foundation

@main struct APRSMapOverlayChecks {
    static func main() throws {
        var checks = 0
        func check(_ condition: Bool, _ message: String) { checks += 1; precondition(condition, message) }
        let date = Date(timeIntervalSince1970: 200_000)
        let radioInput = APRSReceiveSource(kind: .kenwoodUSB)
        let radtelInput = APRSReceiveSource(kind: .radtelBluetooth, radioID: UUID())
        let internetInput = APRSReceiveSource(kind: .aprsIS)
        func packet(_ seconds: Double, input: APRSReceiveSource?, source: String = "N0PEER", body: String = "!3400.00N/08400.00W>RF", path: String = "WIDE2-1") -> APRSPacket {
            var packet = APRSPacket(tnc2: "\(source)>APRS\(path.isEmpty ? "" : "," + path):\(body)", time: date.addingTimeInterval(seconds))!
            packet.receivedVia = input; return packet
        }
        func canonical(_ history: APRSStationHistory) throws -> Data {
            let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
            return try encoder.encode(history)
        }
        var radio = APRSStationHistory(), internet = APRSStationHistory()
        let rf = packet(-2_520, input: radioInput)
        let net = packet(-300, input: internetInput, body: "!3500.00N/08500.00W>Internet", path: "TCPIP*,qAR,N0GATE")
        let radioStatus = packet(-60, input: radioInput, body: ">Newer RF status")
        let internetStatus = packet(0, input: internetInput, body: ">Newest Internet status", path: "TCPIP*,qAC,T2TEST")
        radio.receive(rf); radio.receive(radioStatus)
        internet.receive(net); internet.receive(internetStatus)
        let radioBefore = try canonical(radio), internetBefore = try canonical(internet)
        let combined = APRSMapOverlay.stations(radio: radio, internet: internet)
        check(combined.count == 1 && combined[0].id == rf.station, "Matching station IDs produce one map station")
        check(combined[0].packet.id == internetStatus.id && combined[0].packet.path == internetStatus.path,
              "Overlay preserves the actual newest packet and its original Internet header")
        check(combined[0].lastRFHeardAt == radioStatus.time && combined[0].lastInternetHeardAt == internetStatus.time,
              "RF and Internet reception clocks remain independent")
        check(combined[0].positionAt == net.time && combined[0].position == net.position && combined[0].positionReceivedVia == internetInput,
              "Newest position is independent of the newer status reception")
        check(combined[0].latestPositions?.count == 2 && combined[0].validPositions, "Combined latest input-category cache remains bounded")

        var filter = APRSMapFilter(input: .rf, maxAge: .minutes30, oldPresentation: .fade)
        let rfMap = APRSMapOverlay.mappedStations(radio: radio, internet: internet, filter: filter, at: date)
        check(rfMap.count == 1 && rfMap[0].position == rf.position && rfMap[0].positionReceivedVia == radioInput,
              "RF filter chooses RF coordinates while Internet position is newer")
        check(filter.isOld(rfMap[0], at: date) && rfMap[0].positionAt == rf.time && rfMap[0].packet.id == internetStatus.id,
              "Recent RF/Internet status cannot make an old RF position fresh")
        check(rfMap[0].trail.allSatisfy { $0.receivedVia == radioInput }, "Filtered map trails contain only actual RF observations")
        filter.oldPresentation = .hide
        check(APRSMapOverlay.mappedStations(radio: radio, internet: internet, filter: filter, at: date).isEmpty,
              "Source selection precedes position-age hiding")
        filter.input = .internet
        check(APRSMapOverlay.mappedStations(radio: radio, internet: internet, filter: filter, at: date).first?.position == net.position,
              "Internet filter selects its fresh position")
        check(APRSMapOverlay.mappedStations(radio: radio, internet: nil, filter: filter, at: date).isEmpty,
              "Overlay off plus Internet filter stays empty without a radio fallback")
        filter.input = .all; filter.maxAge = .any
        check(APRSMapOverlay.stations(radio: radio, internet: nil).first?.packet.id == radioStatus.id,
              "Disabling overlay restores radio-only packet detail and provenance")
        check(try canonical(radio) == radioBefore && canonical(internet) == internetBefore,
              "Projection/filtering never changes either source archive or original packet list")

        // The older RF point must survive the short combined trail and an
        // independently bounded Internet archive with many newer observations.
        for index in 0..<45 {
            internet.receive(packet(Double(index + 1), input: internetInput,
                body: "!3500.00N/08500.00W>Net update \(index)", path: "TCPIP*,qAR,N0GATE"))
        }
        let busy = APRSMapOverlay.stations(radio: radio, internet: internet)[0]
        check(busy.trail.count == 32 && busy.trail.allSatisfy { $0.receivedVia == internetInput }, "Combined trail retains the existing 32-observation cap")
        check(busy.latestPositions?.contains(where: { $0.receivedVia == radioInput && $0.position == rf.position }) == true,
              "Latest RF position survives more than 32 newer Internet reports")
        filter.input = .rf
        check(APRSMapOverlay.mappedStations(radio: radio, internet: internet, filter: filter, at: date.addingTimeInterval(60)).first?.position == rf.position,
              "RF query can retrieve the retained RF point after Internet trail truncation")

        // Neither source may consume the other source's 500-station allowance.
        var radioFleet = APRSStationHistory(), internetFleet = APRSStationHistory()
        for index in 0..<500 {
            radioFleet.receive(packet(Double(-2_000 - index), input: radioInput, source: String(format: "R%05d", index)))
            internetFleet.receive(packet(Double(-index), input: internetInput, source: String(format: "I%05d", index),
                body: "!3500.00N/08500.00W>Internet fleet", path: "TCPIP*,qAR,N0GATE"))
        }
        filter.input = .all
        let fleet = APRSMapOverlay.mappedStations(radio: radioFleet, internet: internetFleet, filter: filter, at: date)
        check(fleet.count == 1_000, "A map projection has no combined 500-station archive cap")
        check(fleet.prefix(350).allSatisfy { radioFleet.stations[$0.id] != nil }, "Rendering cap prioritizes retained radio station IDs after filter sorting")
        check(Set(fleet.map(\.id)).count == 1_000, "Separate source bounds never create duplicate map IDs")
        filter.input = .internet
        let internetOnly = APRSMapOverlay.mappedStations(radio: radioFleet, internet: internetFleet, filter: filter, at: date)
        check(internetOnly.count == 500 && internetOnly.allSatisfy { $0.positionReceivedVia == internetInput },
              "Explicit Internet-only filtering does not manufacture RF-priority coordinates")
        check(radioFleet.stations.count == 500 && internetFleet.stations.count == 500, "Projection does not evict either store's radio or Internet stations")

        // Unknown origin is not inferred from an archive's label or TCPIP path.
        var legacyRadio = APRSStationHistory(), legacyInternet = APRSStationHistory()
        legacyRadio.receive(packet(-10, input: nil, path: "TCPIP*,qAR,N0GATE"))
        legacyInternet.receive(packet(0, input: nil, body: "!3500.00N/08500.00W>Unknown input"))
        filter.input = .all
        let unknown = APRSMapOverlay.mappedStations(radio: legacyRadio, internet: legacyInternet, filter: filter, at: date)
        check(unknown.count == 1 && unknown[0].positionReceivedVia == nil
              && unknown[0].lastRFHeardAt == nil && unknown[0].lastInternetHeardAt == nil, "Overlay labels cannot invent unknown reception provenance or clocks")
        filter.input = .rf
        check(APRSMapOverlay.mappedStations(radio: legacyRadio, internet: legacyInternet, filter: filter, at: date).isEmpty,
              "Unknown samples cannot enter RF-only results")
        filter.input = .internet
        check(APRSMapOverlay.mappedStations(radio: legacyRadio, internet: legacyInternet, filter: filter, at: date).isEmpty,
              "Unknown samples cannot enter Internet-only results")

        // An object withdrawal belongs to its source history, even if a late
        // older live object temporarily recreated that source's station cache.
        func object(_ seconds: Double, _ input: APRSReceiveSource, live: Bool, longitude: String = "08400.00W") -> APRSPacket {
            packet(seconds, input: input, source: "N0OWNER",
                body: ";TESTOBJ  \(live ? "*" : "_")061200z3400.00N/\(longitude)>Object", path: input.isRF ? "WIDE2-1" : "TCPIP*,qAR,N0GATE")
        }
        var rfObjects = APRSStationHistory(), netObjects = APRSStationHistory()
        let rfObject = object(-100, radioInput, live: true)
        let netObject = object(-50, internetInput, live: true, longitude: "08500.00W")
        rfObjects.receive(rfObject); netObjects.receive(netObject)
        netObjects.receive(object(0, internetInput, live: false))
        let rfSurvives = APRSMapOverlay.stations(radio: rfObjects, internet: netObjects)
        check(rfSurvives.count == 1 && rfSurvives[0].packet.id == rfObject.id && rfSurvives[0].position == rfObject.position,
              "An Internet withdrawal cannot erase the independently retained radio object")
        netObjects.receive(netObject)
        check(netObjects.stations[netObject.station] != nil, "Fixture includes a delayed live packet after its source withdrawal")
        let delayed = APRSMapOverlay.stations(radio: rfObjects, internet: netObjects)
        check(delayed.count == 1 && delayed[0].positionObservations.allSatisfy { $0.receivedVia == radioInput },
              "Retained Internet withdrawal suppresses only the delayed Internet object")
        filter.input = .internet
        check(APRSMapOverlay.mappedStations(radio: rfObjects, internet: netObjects, filter: filter, at: date).isEmpty,
              "Withdrawn Internet coordinates cannot return through a source filter")
        let restoredObject = object(10, internetInput, live: true, longitude: "08600.00W")
        netObjects.receive(restoredObject)
        let restored = APRSMapOverlay.stations(radio: rfObjects, internet: netObjects)[0]
        check(restored.positionObservations.contains(where: { $0.position == restoredObject.position })
              && !restored.positionObservations.contains(where: { $0.position == netObject.position }),
              "New source object restores its layer without reviving its pre-withdrawal trail")
        rfObjects.receive(object(20, radioInput, live: false))
        check(APRSMapOverlay.stations(radio: rfObjects, internet: netObjects).first?.packet.id == restoredObject.id,
              "A radio withdrawal cannot erase the independently restored Internet object")
        netObjects.receive(object(30, internetInput, live: false))
        check(APRSMapOverlay.stations(radio: rfObjects, internet: netObjects).isEmpty, "An object disappears when both layers have withdrawn it")

        // Same object name from another original owner is a different station.
        var distinctOwners = APRSStationHistory()
        distinctOwners.receive(packet(0, input: internetInput, source: "N0OTHER", body: ";TESTOBJ  *061200z3400.00N/08500.00W>Other owner"))
        check(APRSMapOverlay.stations(radio: radio, internet: distinctOwners).count == 2, "Object-name collisions never merge different original owners")
        var radtel = APRSStationHistory(); radtel.receive(packet(-10, input: radtelInput))
        filter.input = .rf
        let radtelMap = APRSMapOverlay.mappedStations(radio: radtel, internet: internet, filter: filter, at: date.addingTimeInterval(60))
        check(radtelMap.first?.positionReceivedVia == radtelInput && radtelMap.first?.positionReceivedVia?.radioID == radtelInput.radioID,
              "Radtel physical-radio provenance survives an Internet copy of the same station")
        let again = APRSMapOverlay.stations(radio: radio, internet: internet)
        check(again.map(\.id) == APRSMapOverlay.stations(radio: radio, internet: internet).map(\.id), "Map projection order is deterministic")
        print("PASS: \(checks) pure APRS overlay assertions; independent histories, source/freshness selection, retained RF positions, radio-priority bounds, unknown provenance and source-specific object withdrawals. No sockets, RF, notifications or store writes.")
    }
}
