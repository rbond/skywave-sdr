import Foundation

@main struct AviationAirportChecks {
    static func rejects(_ operation: () throws -> Void) {
        do { try operation(); preconditionFailure("Invalid data was accepted") } catch {}
    }
    static func main() throws {
        var rows: [[String: String]] = []
        try AviationCSV.read(Data("\u{FEFF}id,name,note\r\n1,\"Field, West\",\"two \"\"quotes\"\"\r\nnext line\"\r\n2,Plain,\r\n".utf8), required: ["id", "name", "note"]) { rows.append($0) }
        precondition(rows.count == 2 && rows[0]["name"] == "Field, West" && rows[0]["note"] == "two \"quotes\"\r\nnext line" && rows[1]["note"] == "")
        for bad in ["id,id\n1,2\n", "id,name\n1\n", "id,name\n1,\"open", "id,name\n1,\"closed\"junk\n"] {
            rejects { try AviationCSV.read(Data(bad.utf8), required: ["id", "name"]) { _ in } }
        }
        let header = "EFF_DATE,SITE_NO,ARPT_ID,ICAO_ID,ARPT_NAME,LAT_DECIMAL,LONG_DECIMAL,SITE_TYPE_CODE,ARPT_STATUS,CITY,STATE_CODE,FACILITY_USE_CODE\n"
        let apt = header + "2026/10/29,1,AAA,KAAA,Weather Airport,34,-84,A,O,Here,GA,PU\n" +
            "2026/10/29,2,BBB,,Private Field,34.01,-84,A,O,Here,GA,PR\n" +
            "2026/10/29,3,HHH,,Hospital,34.001,-84,H,O,Here,GA,PR\n" +
            "2026/10/29,4,OLD,,Closed Field,34,-84,A,CI,Here,GA,PR\n" +
            "2026/10/29,5,BAD,,Invalid Latitude,nan,-84,A,O,Here,GA,PU\n" +
            "2026/10/29,6,EAST,,Date Line East,0,179.99,A,O,There,AK,PU\n" +
            "2026/10/29,7,WEST,,Date Line West,0,-179.99,A,O,There,AK,PU\n"
        let freqHeader = "EFF_DATE,SERVICED_FACILITY,FREQ,FREQ_USE,SECTORIZATION,REMARK\n"
        let frq = freqHeader + "2026/10/29,AAA,128.125,ATIS,ARR,\n" +
            "2026/10/29,AAA,128.125,ATIS,ARR,duplicate\n" +
            "2026/10/29,AAA,128.125,ATIS,DEP,\n" +
            "2026/10/29,AAA,121.5,GUARD,,\n" +
            "2026/10/29,AAA,nan,ASOS,,\n" +
            "2026/10/29,AAA,1500,ATIS,,\n" +
            "2026/10/29,AAA,118.1,NOTATIS,,\n"
        let snapshot = try AviationAirportSnapshot.build(airportsCSV: Data(apt.utf8), frequenciesCSV: Data(frq.utf8), effectiveDate: "2026-10-29")
        let area = snapshot.nearby(latitude: 34, longitude: -84, radius: 5)
        precondition(area.count == 2 && area[0].airport.code == "KAAA" && area[1].airport.code == "BBB")
        precondition(area[0].airport.broadcasts.count == 2 && area[1].airport.broadcasts.isEmpty)
        precondition(snapshot.nearby(latitude: 34, longitude: -84, radius: 5, weatherOnly: true).count == 1)
        precondition(snapshot.nearby(latitude: 34, longitude: -84, radius: 5, includeOtherSites: true).count == 3)
        precondition(snapshot.nearby(latitude: 34, longitude: -84, radius: 5, query: "private").first?.airport.faaID == "BBB")
        precondition(snapshot.nearby(latitude: 0, longitude: 180, radius: 5).count == 2)
        precondition(snapshot.nearby(latitude: .nan, longitude: -84, radius: 5).isEmpty)
        precondition(snapshot.nearby(latitude: 34, longitude: -84, radius: -1).isEmpty)
        rejects { _ = try AviationAirportSnapshot.build(airportsCSV: Data(apt.utf8), frequenciesCSV: Data(frq.replacingOccurrences(of: "2026/10/29", with: "2026/11/26").utf8), effectiveDate: "2026-10-29") }
        rejects { _ = try AviationAirportSnapshot.build(airportsCSV: Data((apt + "2026/10/29,8,AAA,,Duplicate,34,-84,A,O,Here,GA,PU\n").utf8), frequenciesCSV: Data(frq.utf8), effectiveDate: "2026-10-29") }
        let before = AviationAirportSnapshot.date("2026-11-25")!, next = AviationAirportSnapshot.date("2026-11-26")!
        precondition(AviationAirportSnapshot.cycleLabel(AviationAirportSnapshot.cycle(at: before)) == "2026-10-29")
        precondition(AviationAirportSnapshot.cycleLabel(AviationAirportSnapshot.cycle(at: next)) == "2026-11-26")
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AviationQA-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let saved = folder.appendingPathComponent("airports.json")
        try snapshot.save(to: saved)
        let reloaded = try AviationAirportSnapshot.load(from: saved)
        precondition(reloaded.airports == snapshot.airports)
        print("PASS: quoted CSV/BOM/CRLF, malformed input, closed/invalid records, all-airport radius queries, private fields without weather, filtering, dateline distance, frequency roles/deduplication and FAA cycle rollover")

        let bundled = try AviationAirportSnapshot.load(from: URL(fileURLWithPath: "SkywaveSDR/AviationAirports.json"))
        precondition(bundled.airports.count > 19_000)
        let marietta = bundled.nearby(latitude: 33.9526, longitude: -84.5499, radius: 50)
        let ryy = marietta.first { $0.airport.faaID == "RYY" }!
        precondition(ryy.airport.broadcasts.contains { $0.frequency == 128_125_000 && $0.service == "ATIS" })
        precondition(marietta.contains { $0.airport.faaID == "PDK" && $0.airport.broadcasts.contains { $0.frequency == 128_400_000 } })
        precondition(marietta.contains { $0.airport.broadcasts.isEmpty })
        if CommandLine.arguments.contains("--archives") {
            let native = try AviationAirportSnapshot.fromArchives(airports: URL(fileURLWithPath: ".build/aviation-weather-data/APT.zip"),
                frequencies: URL(fileURLWithPath: ".build/aviation-weather-data/FRQ.zip"), effectiveDate: bundled.effectiveDate)
            precondition(native.airports == bundled.airports)
            let zip = sk_fcc_zip_open(".build/aviation-weather-data/APT.zip")!
            defer { sk_fcc_zip_close(zip) }
            var length = 0
            precondition(sk_fcc_zip_extract(zip, "APT_BASE.csv", 10, &length) == nil && length == 0)
            precondition(sk_fcc_zip_extract(zip, "MISSING.csv", 100, &length) == nil)
        }
        print("PASS: bundled FAA directory round-trip, \(marietta.count) airports within 50 miles of Marietta including airports without weather, KRYY/PDK published channels and bounded native ZIP extraction")
    }
}
