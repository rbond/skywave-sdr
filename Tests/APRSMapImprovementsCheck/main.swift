import Foundation

@main struct APRSMapImprovementsChecks {
    static func main() throws {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) {
            checks += 1; precondition(value(), message)
        }
        let now = Date(timeIntervalSince1970: 50_000)
        let rf = APRSReceiveSource(kind: .bbLink), internet = APRSReceiveSource(kind: .aprsIS)
        func packet(_ body: String, age: Double = 0, input: APRSReceiveSource = rf,
                    source: String = "N0PEER", destination: String = "APRS") -> APRSPacket {
            APRSPacket(tnc2: "\(source)>\(destination):\(body)", time: now.addingTimeInterval(-age))!.received(on: input)
        }
        let car = packet("!3400.00N/08400.00W>Car", age: 1_000)
        let weather = packet("!3500.00NR08500.00W_000/000t071", age: 60, input: internet)
        check(car.symbol == "/>", "Uncompressed primary symbol comes from table and code bytes")
        check(weather.symbol == "R_" && weather.weather?.temperatureF == 71, "An alternate overlay retains weather decoding")
        check(packet("=3400.00N\\08400.00W#Digi").symbol == "\\#", "Messaging position keeps the alternate table")
        check(packet("@191200z3400.00N/08400.00W[Person").symbol == "/[", "Timestamped messaging position decodes its own symbol")
        check(packet("/191200z3400.00N208400.00W>Car").symbol == "2>", "Timestamped numeric overlay is preserved")
        check(packet("!3400.00Na08400.00W>Invalid uncompressed table").symbol == nil, "Lowercase overlays are not valid in uncompressed reports")
        check(packet("!3400.00N/08400.00W☀").symbol == nil, "A Unicode code cannot index a symbol sprite")
        check(packet("!not a position /_").symbol == nil, "A symbol-like comment does not identify a position symbol")
        check(packet(">Status contains />").symbol == nil, "Status text never supplies a symbol")
        check(packet("_191200z000/000t071").symbol == nil, "Positionless weather does not invent a positioned symbol")

        let compressed = packet("!/5L!!<*e7>7P[")
        check(compressed.symbol == "/>" && compressed.position != nil, "Base91 compressed position keeps its primary symbol")
        check(packet("!\\5L!!<*e7#7P[").symbol == "\\#", "Compressed alternate table keeps its own symbol")
        check(packet("!R5L!!<*e7&7P[").symbol == "R&", "Compressed alpha overlay remains uppercase")
        check(packet("!d5L!!<*e7>7P[").symbol == "3>", "Compressed d overlay normalizes to 3 per APRS101")
        check(packet("!a5L!!<*e7>7P[").symbol == "0>" && packet("!j5L!!<*e7>7P[").symbol == "9>", "Both compressed numeric overlay endpoints normalize")
        check(packet("!35L!!<*e7>7P[").position == nil && packet("!k5L!!<*e7>7P[").position == nil,
              "Compressed reports cannot begin with digits or out-of-range lowercase overlays")

        let micE = #"`p<jl"xK\>"7n} Mobile^"# + "\r"
        check(packet(micE, destination: "S3UW6U").symbol == "\\K", "Mic-E table/code order is decoded correctly")
        var micBytes = Array(micE.utf8); micBytes[7] = 62; micBytes[8] = 47
        check(packet(String(decoding: micBytes, as: UTF8.self), destination: "S3UW6U").symbol == "/>", "Mic-E primary car is read from payload, not its SSID")
        micBytes[8] = 51
        check(packet(String(decoding: micBytes, as: UTF8.self), destination: "S3UW6U").symbol == "3>", "Mic-E numeric overlay is retained")
        check(packet(micE, destination: "BAD").symbol == nil, "A malformed Mic-E destination cannot supply a false symbol")

        let object = packet(";WEATHER  *191200z3400.00N/08400.00W_000/000t071")
        check(object.object == "WEATHER" && object.symbol == "/_", "Object identity and symbol are decoded together")
        let item = packet(")AID#2!3400.00N/08400.00WAFirst aid")
        check(item.object == "AID#2" && item.symbol == "/A" && item.position != nil, "Variable-length item supports its standard symbol")
        check(packet(")MOBIL!\\5L!!<*e79VsT").symbol == "\\9", "Compressed item reports retain the alternate gas-station symbol")
        check(packet(")AB!3400.00N/08400.00W>").object == nil, "Item names shorter than three characters are rejected")
        check(packet(")ABCDEFGHIJ!3400.00N/08400.00W>").object == nil, "Item names longer than nine characters are rejected")
        let killedItem = packet(")AID#2_3400.00N/08400.00WAClosed")
        var items = APRSStationHistory(); items.receive(item); items.receive(killedItem)
        check(killedItem.isObjectRemoval && items.stations[item.station] == nil, "Item withdrawal removes the same named item without replay")

        check(APRSPacket.validSymbol("/>") && APRSPacket.validSymbol("R&") && APRSPacket.validSymbol("9#"), "Primary, alternate and numeric overlay pairs are valid")
        check(!APRSPacket.validSymbol("a>") && !APRSPacket.validSymbol("/😀") && !APRSPacket.validSymbol("/>extra") && !APRSPacket.validSymbol("/\u{7f}"), "Noncanonical or oversized symbol fields are rejected")

        var history = APRSStationHistory(); history.receive(car); history.receive(weather)
        let status = packet(">Fresh RF status with no symbol")
        history.receive(status)
        let station = history.stations["N0PEER"]!
        check(station.packet.symbol == nil && station.positionSymbol == "R_", "A later status preserves the positioned report's symbol")
        var filter = APRSMapFilter()
        filter.input = .rf
        let rfMap = filter.mappedStations(from: [station], at: now)
        check(rfMap.first?.position == car.position && rfMap.first?.positionSymbol == "/>", "RF filtering selects the RF symbol with its RF coordinates")
        filter.input = .internet
        check(filter.mappedStations(from: [station], at: now).first?.positionSymbol == "R_", "Internet filtering retains the Internet symbol")
        filter.stationKinds = [.vehicles]
        check(filter.mappedStations(from: [station], at: now).isEmpty, "An Internet weather position cannot match a retained RF vehicle's type")
        filter.input = .rf
        check(filter.mappedStations(from: [station], at: now).count == 1, "Vehicle filtering applies after choosing the RF position")
        filter.stationKinds = [.weather]
        check(filter.mappedStations(from: [station], at: now).isEmpty, "A newer weather cache cannot reclassify the RF car")
        filter.stationKinds = [.vehicles, .weather]; filter.input = .all
        check(filter.mappedStations(from: [station], at: now).count == 1, "Multiple station types form an additive filter")
        filter.stationKinds = []
        check(filter.mappedStations(from: [station], at: now).count == 1, "An empty station-type selection restores all types")

        for (symbol, kind): (String, APRSMapFilter.StationKind) in [
            ("/>", .vehicles), ("\\>", .vehicles), ("1>", .vehicles), ("/b", .vehicles),
            ("/_", .weather), ("R_", .weather), ("\\T", .weather),
            ("/-", .fixed), ("\\-", .fixed), ("R&", .fixed),
            ("/#", .digipeaters), ("N#", .digipeaters), ("/[", .people), ("/.", .other)
        ] { check(APRSMapFilter.StationKind.kind(for: symbol) == kind, "Reported symbol \(symbol) classifies as \(kind.rawValue)") }
        check(APRSMapFilter.StationKind.kind(for: nil) == .other && APRSMapFilter.StationKind.kind(for: "bad") == .other,
              "Unavailable or malformed symbols remain Other")

        let unknownSample = APRSStationHistory.PositionSample(position: car.position!, time: car.time, receivedVia: rf)
        let knownSample = APRSStationHistory.PositionSample(position: car.position!, time: car.time, receivedVia: rf, symbol: "/>")
        let enriched = APRSStationHistory.PositionSample.ordered([unknownSample, knownSample])
        check(enriched.count == 1 && enriched[0].symbol == "/>", "Same-time symbol enrichment keeps one original observation")
        check(APRSStationHistory.PositionSample.ordered([knownSample, unknownSample]) == enriched,
              "An absent same-time symbol cannot overwrite known evidence when merge order reverses")
        let conflictingSample = APRSStationHistory.PositionSample(position: car.position!, time: car.time, receivedVia: rf, symbol: "/_")
        check(APRSStationHistory.PositionSample.ordered([knownSample, conflictingSample]) == APRSStationHistory.PositionSample.ordered([conflictingSample, knownSample]),
              "Conflicting same-time symbols resolve deterministically without relying on dictionary or receive order")
        let netSample = APRSStationHistory.PositionSample(position: car.position!, time: car.time, receivedVia: internet, symbol: "/_")
        check(APRSStationHistory.PositionSample.ordered([knownSample, netSample]).count == 2,
              "Identical coordinates and receipt times keep distinct RF/Internet symbols separate")
        check(packet(")Aid#2!3400.00N/08400.00WA").station != item.station, "Item identity remains case-sensitive")
        check(packet(")AID\u{01}2!3400.00N/08400.00WA").object == nil, "Control characters cannot become item names")

        // Save old schemas by removing only symbol enrichment. Reload recovers
        // matching raw reports without adding receptions, counts or trail points.
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(history)) as! [String: Any]
        var savedStations = json["stations"] as! [String: [String: Any]]
        for key in savedStations.keys {
            var saved = savedStations[key]!
            for field in ["trail", "latestPositions"] {
                var samples = saved[field] as? [[String: Any]] ?? []
                for index in samples.indices { samples[index].removeValue(forKey: "symbol") }
                saved[field] = samples
            }
            savedStations[key] = saved
        }
        json["stations"] = savedStations
        let migrated = try JSONDecoder().decode(APRSStationHistory.self, from: JSONSerialization.data(withJSONObject: json))
        check(migrated.recent.map(\.id) == history.recent.map(\.id), "Symbol migration preserves original reception identities and ordering")
        check(migrated.stations["N0PEER"]?.trail.count == station.trail.count, "Symbol enrichment does not duplicate old position observations")
        check(migrated.stations["N0PEER"]?.positionSymbol == "R_", "Legacy cache recovers the matching Internet symbol from original raw data")
        filter.input = .rf
        check(filter.mappedStations(from: Array(migrated.stations.values), at: now).first?.positionSymbol == "/>", "Legacy recovery retains distinct RF and Internet symbol evidence")
        let twice = try JSONDecoder().decode(APRSStationHistory.self, from: JSONEncoder().encode(migrated))
        check(twice.stations["N0PEER"]?.positionObservations == migrated.stations["N0PEER"]?.positionObservations, "Symbol migration is idempotent")

        let bare = APRSStationHistory.Station(packet: weather, position: car.position, weather: weather.weather)
        check(bare.positionSymbol == nil, "A legacy cached coordinate cannot borrow its latest packet's different-position symbol")
        filter.input = .all; filter.stationKinds = [.weather]
        check(filter.mappedStations(from: [bare], at: now).isEmpty, "Unknown legacy symbols do not acquire a weather type from cache contents")
        filter.stationKinds = [.other]
        check(filter.mappedStations(from: [bare], at: now).count == 1, "Unknown legacy symbols remain accessible through Other")

        // A long Internet stream retains the RF coordinate AND its symbol after
        // that report leaves both bounded recent packets and the normal trail.
        var busy = APRSStationHistory(); busy.receive(car)
        for i in 0..<405 { busy.receive(packet("!3500.00NR08500.00W_Weather \(i)", age: Double(500 - i), input: internet)) }
        filter.stationKinds = []; filter.input = .rf; filter.maxAge = .any
        check(busy.recent.count == 400 && busy.stations["N0PEER"]?.trail.count == 32, "Symbol retention preserves the existing archive bounds")
        check(filter.mappedStations(from: Array(busy.stations.values), at: now).first?.positionSymbol == "/>", "RF symbol survives 405 newer Internet reports")
        let archivedBusy = try JSONDecoder().decode(APRSStationHistory.self, from: JSONEncoder().encode(busy))
        check(filter.mappedStations(from: Array(archivedBusy.stations.values), at: now).first?.positionSymbol == "/>", "Per-input symbol survives archive reload after original packet eviction")

        var rfHistory = APRSStationHistory(), netHistory = APRSStationHistory()
        rfHistory.receive(car); netHistory.receive(weather)
        let beforeRF = try JSONEncoder().encode(rfHistory), beforeNet = try JSONEncoder().encode(netHistory)
        filter.maxAge = .minutes30
        let overlay = APRSMapOverlay.mappedStations(radio: rfHistory, internet: netHistory, filter: filter, at: now)
        check(overlay.first?.position == car.position && overlay.first?.positionSymbol == "/>", "Combined overlays retain the selected RF position's original symbol")
        let restoredRF = try JSONDecoder().decode(APRSStationHistory.self, from: beforeRF)
        let restoredNet = try JSONDecoder().decode(APRSStationHistory.self, from: beforeNet)
        check(restoredRF.recent.map(\.id) == rfHistory.recent.map(\.id)
              && restoredNet.recent.map(\.id) == netHistory.recent.map(\.id),
              "Map symbol projection does not replay Internet packets into the radio archive")
        print("PASS: \(checks) APRS symbol/model assertions; position formats, overlays, item withdrawal, source/type isolation, same-time evidence, bounded retention and archive migration. No network or RF.")
    }
}
