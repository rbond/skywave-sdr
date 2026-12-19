import Combine
import Foundation

struct AviationWeatherBroadcast: Codable, Equatable, Identifiable, Sendable {
    let frequency: UInt32
    let service: String
    let sector: String
    let remarks: String
    var id: String { "\(frequency)|\(service)|\(sector)" }
    var frequencyLabel: String { String(format: "%.3f", Double(frequency) / 1_000_000) }
    var serviceLabel: String {
        let parts = service.split(separator: " ", maxSplits: 1)
        if parts.count == 2, ["ATIS", "AWOS", "ASOS"].contains(where: { parts[1].hasPrefix($0) }) { return String(parts[1]) }
        return service
    }
    var label: String { [serviceLabel, sector].filter { !$0.isEmpty }.joined(separator: " · ") }
}

struct AviationAirport: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let code: String
    let faaID: String
    let name: String
    let city: String
    let state: String
    let type: String
    let use: String
    let latitude: Double
    let longitude: Double
    var broadcasts: [AviationWeatherBroadcast]
    var place: String { [city, state].filter { !$0.isEmpty }.joined(separator: ", ") }
    var typeLabel: String {
        switch type { case "A": "Airport"; case "H": "Heliport"; case "C": "Seaplane base"
        case "G": "Gliderport"; case "U": "Ultralight field"; case "B": "Balloonport"; default: "Landing facility" }
    }
}

struct NearbyAviationAirport: Identifiable {
    let airport: AviationAirport
    let miles: Double
    var id: String { airport.id }
}

struct AviationAirportSnapshot: Codable, Sendable {
    static let source = URL(string: "https://www.faa.gov/air_traffic/flight_info/aeronav/Aero_Data/NASR_Subscription/")!
    static let cache = URL.applicationSupportDirectory.appendingPathComponent("Skywave SDR/Aviation Weather/Airports.json")
    let effectiveDate: String
    let airports: [AviationAirport]

    func nearby(latitude: Double, longitude: Double, radius: Double, includeOtherSites: Bool = false,
                weatherOnly: Bool = false, query: String = "") -> [NearbyAviationAirport] {
        guard latitude.isFinite, longitude.isFinite, (-90...90).contains(latitude), (-180...180).contains(longitude),
              radius.isFinite, radius > 0, radius <= 500 else { return [] }
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return airports.compactMap { airport in
            guard (includeOtherSites || airport.type == "A"), (!weatherOnly || !airport.broadcasts.isEmpty),
                  query.isEmpty || [airport.code, airport.faaID, airport.name, airport.city, airport.state]
                    .contains(where: { $0.localizedStandardContains(query) }) else { return nil }
            let radians = Double.pi / 180
            let a = pow(sin((airport.latitude - latitude) * radians / 2), 2) +
                cos(latitude * radians) * cos(airport.latitude * radians) * pow(sin((airport.longitude - longitude) * radians / 2), 2)
            let miles = 3958.7613 * 2 * asin(sqrt(min(1, max(0, a))))
            return miles <= radius ? NearbyAviationAirport(airport: airport, miles: miles) : nil
        }.sorted { $0.miles == $1.miles ? $0.airport.code < $1.airport.code : $0.miles < $1.miles }
    }

    static func load(from url: URL) throws -> Self {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard (1...16 * 1024 * 1024).contains(size) else { throw RadioError.message("The airport directory is empty or too large.") }
        let snapshot = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard !snapshot.airports.isEmpty, date(snapshot.effectiveDate) != nil,
              Set(snapshot.airports.map(\.id)).count == snapshot.airports.count,
              snapshot.airports.allSatisfy({ !$0.code.isEmpty && !$0.name.isEmpty && $0.latitude.isFinite && $0.longitude.isFinite &&
                  (-90...90).contains($0.latitude) && (-180...180).contains($0.longitude) &&
                  $0.broadcasts.allSatisfy { (108_000_000...400_000_000).contains($0.frequency) } }) else {
            throw RadioError.message("The airport directory contains invalid data.")
        }
        return snapshot
    }

    func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    static func cycle(at now: Date) -> Date {
        let anchor = date("2026-10-29")!
        let interval = 28.0 * 86_400
        return anchor.addingTimeInterval(floor(now.timeIntervalSince(anchor) / interval) * interval)
    }
    static func date(_ text: String) -> Date? {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0); formatter.dateFormat = "yyyy-MM-dd"; formatter.isLenient = false
        guard let value = formatter.date(from: text), formatter.string(from: value) == text else { return nil }
        return value
    }
    static func cycleLabel(_ cycle: Date, format: String = "yyyy-MM-dd") -> String {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0); formatter.dateFormat = format
        return formatter.string(from: cycle)
    }

    static func build(airportsCSV: Data, frequenciesCSV: Data, effectiveDate: String) throws -> Self {
        guard date(effectiveDate) != nil else { throw RadioError.message("The FAA effective date is invalid.") }
        let expected = effectiveDate.replacingOccurrences(of: "-", with: "/")
        var airports: [String: AviationAirport] = [:]
        try AviationCSV.read(airportsCSV, required: ["EFF_DATE", "SITE_NO", "ARPT_ID", "ICAO_ID", "ARPT_NAME", "LAT_DECIMAL", "LONG_DECIMAL", "SITE_TYPE_CODE", "ARPT_STATUS", "CITY", "STATE_CODE", "FACILITY_USE_CODE"]) { row in
            guard row["EFF_DATE"] == expected else { throw RadioError.message("The FAA airport data has a different effective date.") }
            guard row["ARPT_STATUS"] == "O", let lat = Double(row["LAT_DECIMAL"] ?? ""), let lon = Double(row["LONG_DECIMAL"] ?? ""),
                  lat.isFinite, lon.isFinite, (-90...90).contains(lat), (-180...180).contains(lon),
                  let ident = row["ARPT_ID"], !ident.isEmpty, let name = row["ARPT_NAME"], !name.isEmpty else { return }
            let type = row["SITE_TYPE_CODE"] ?? ""
            let airport = AviationAirport(id: (row["SITE_NO"] ?? ident) + type,
                code: row["ICAO_ID"].flatMap { $0.isEmpty ? nil : $0 } ?? ident, faaID: ident, name: name,
                city: row["CITY"] ?? "", state: row["STATE_CODE"] ?? "", type: type, use: row["FACILITY_USE_CODE"] ?? "",
                latitude: lat, longitude: lon, broadcasts: [])
            guard airports[ident] == nil else { throw RadioError.message("The FAA directory contains duplicate airport identifiers.") }
            airports[ident] = airport
        }
        try AviationCSV.read(frequenciesCSV, required: ["EFF_DATE", "SERVICED_FACILITY", "FREQ", "FREQ_USE", "SECTORIZATION", "REMARK"]) { row in
            guard row["EFF_DATE"] == expected else { throw RadioError.message("The FAA frequency data has a different effective date.") }
            let service = row["FREQ_USE"] ?? ""
            let tokens = service.uppercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            guard tokens.contains(where: { ["ATIS", "AWOS", "ASOS"].contains(String($0)) }),
                  let ident = row["SERVICED_FACILITY"], airports[ident] != nil,
                  let mhz = Double(row["FREQ"] ?? ""), mhz.isFinite, (108...400).contains(mhz) else { return }
            let broadcast = AviationWeatherBroadcast(frequency: UInt32((mhz * 1_000_000).rounded()), service: service,
                sector: row["SECTORIZATION"] ?? "", remarks: row["REMARK"] ?? "")
            if airports[ident]?.broadcasts.contains(where: { $0.id == broadcast.id }) == false { airports[ident]?.broadcasts.append(broadcast) }
        }
        guard !airports.isEmpty else { throw RadioError.message("The FAA directory contains no usable airports.") }
        return Self(effectiveDate: effectiveDate, airports: airports.values.map { airport in
            var airport = airport; airport.broadcasts.sort { $0.frequency == $1.frequency ? $0.id < $1.id : $0.frequency < $1.frequency }; return airport
        }.sorted { $0.id < $1.id })
    }

    static func fromArchives(airports: URL, frequencies: URL, effectiveDate: String) throws -> Self {
        func member(_ file: URL, _ name: String) throws -> Data {
            guard let archive = sk_fcc_zip_open(file.path) else { throw RadioError.message("The FAA download is not a readable ZIP archive.") }
            defer { sk_fcc_zip_close(archive) }
            var length = 0
            guard let bytes = sk_fcc_zip_extract(archive, name, 32 * 1024 * 1024, &length) else {
                throw RadioError.message("The FAA archive is missing a readable \(name).")
            }
            defer { sk_fcc_zip_free(bytes) }
            return Data(bytes: bytes, count: length)
        }
        return try build(airportsCSV: member(airports, "APT_BASE.csv"), frequenciesCSV: member(frequencies, "FRQ.csv"), effectiveDate: effectiveDate)
    }

    static func download(at now: Date = .now) async throws -> Self {
        let cycle = cycle(at: now), label = cycleLabel(cycle, format: "dd_MMM_yyyy")
        func download(_ group: String) async throws -> URL {
            let url = URL(string: "https://nfdc.faa.gov/webContent/28DaySub/extra/\(label)_\(group)_CSV.zip")!
            let (file, response) = try await URLSession.shared.download(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 90))
            guard let response = response as? HTTPURLResponse, response.statusCode == 200,
                  let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, (1...32 * 1024 * 1024).contains(size) else {
                try? FileManager.default.removeItem(at: file)
                throw RadioError.message("The FAA airport download is unavailable. The saved directory is still available; try Refresh later.")
            }
            return file
        }
        let airports = try await download("APT")
        defer { try? FileManager.default.removeItem(at: airports) }
        let frequencies = try await download("FRQ")
        defer { try? FileManager.default.removeItem(at: frequencies) }
        try Task.checkCancellation()
        let snapshot = try await Task.detached(priority: .utility) {
            try fromArchives(airports: airports, frequencies: frequencies, effectiveDate: cycleLabel(cycle))
        }.value
        guard snapshot.airports.count > 10_000, snapshot.airports.filter({ !$0.broadcasts.isEmpty }).count > 1000 else {
            throw RadioError.message("The FAA directory was incomplete. The saved directory has been kept.")
        }
        return snapshot
    }
}

enum AviationCSV {
    static func read(_ data: Data, required: Set<String>, receive: ([String: String]) throws -> Void) throws {
        guard !data.isEmpty, data.count <= 32 * 1024 * 1024 else { throw RadioError.message("The FAA CSV table is empty or too large.") }
        let bytes = Array(data); var position = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0
        var columns: [String]?, fields: [String] = [], field: [UInt8] = [], quoted = false, afterQuote = false, count = 0
        func finishField() throws {
            guard let value = String(bytes: field, encoding: .utf8), fields.count < 128 else { throw RadioError.message("The FAA CSV contains an invalid field.") }
            fields.append(value); field.removeAll(keepingCapacity: true); afterQuote = false
        }
        func finishRow() throws {
            try finishField()
            if let columns {
                guard fields.count == columns.count else { throw RadioError.message("The FAA CSV row has an unexpected number of fields.") }
                try receive(Dictionary(uniqueKeysWithValues: zip(columns, fields)))
            } else {
                guard Set(fields).count == fields.count, required.isSubset(of: Set(fields)) else { throw RadioError.message("The FAA CSV layout is missing required columns.") }
                columns = fields
            }
            fields.removeAll(keepingCapacity: true); count += 1
            guard count <= 250_000 else { throw RadioError.message("The FAA CSV contains too many rows.") }
            if count.isMultiple(of: 1024) { try Task.checkCancellation() }
        }
        while position < bytes.count {
            let byte = bytes[position]; position += 1
            if quoted {
                if byte == 34 {
                    if position < bytes.count, bytes[position] == 34 { field.append(34); position += 1 }
                    else { quoted = false; afterQuote = true }
                } else { field.append(byte) }
            } else if byte == 34, field.isEmpty, !afterQuote { quoted = true }
            else if byte == 44 { try finishField() }
            else if byte == 10 || byte == 13 {
                if byte == 13, position < bytes.count, bytes[position] == 10 { position += 1 }
                try finishRow()
            } else {
                guard !afterQuote, byte != 34 else { throw RadioError.message("The FAA CSV has malformed quoting.") }
                field.append(byte)
            }
            guard field.count <= 64 * 1024 else { throw RadioError.message("The FAA CSV field is too long.") }
        }
        guard !quoted else { throw RadioError.message("The FAA CSV contains an unfinished quoted field.") }
        if !field.isEmpty || !fields.isEmpty || afterQuote { try finishRow() }
        guard columns != nil else { throw RadioError.message("The FAA CSV has no header.") }
    }
}

@MainActor final class AviationAirportDirectory: ObservableObject {
    @Published private(set) var snapshot: AviationAirportSnapshot?
    @Published private(set) var busy = false
    @Published private(set) var status = ""
    @Published private(set) var failed = false
    private var refreshTask: Task<Void, Never>?

    init(snapshot: AviationAirportSnapshot? = nil) {
        self.snapshot = snapshot
    }

    func load() async {
        guard snapshot == nil else { return }
        let bundled = Bundle.main.url(forResource: "AviationAirports", withExtension: "json")
        let result = await Task.detached(priority: .utility) {
            [try? AviationAirportSnapshot.load(from: AviationAirportSnapshot.cache), bundled.flatMap { try? AviationAirportSnapshot.load(from: $0) }]
                .compactMap { $0 }.max { $0.effectiveDate < $1.effectiveDate }
        }.value
        if snapshot == nil || (result?.effectiveDate ?? "") > (snapshot?.effectiveDate ?? "") { snapshot = result }
        if snapshot == nil { failed = true; status = "Download the FAA airport directory to search nearby airports." }
    }
    func refresh() {
        guard !busy else { return }
        busy = true; failed = false; status = "Downloading FAA airport locations and weather frequencies…"
        refreshTask = Task {
            defer { busy = false; refreshTask = nil }
            do {
                let value = try await AviationAirportSnapshot.download()
                try Task.checkCancellation()
                try await Task.detached(priority: .utility) { try value.save(to: AviationAirportSnapshot.cache) }.value
                snapshot = value; status = "FAA airport directory refreshed."
            } catch { failed = true; status = error.localizedDescription }
        }
    }
}
