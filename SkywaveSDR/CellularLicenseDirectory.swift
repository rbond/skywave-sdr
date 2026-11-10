import Combine
import Foundation

struct CellularCounty: Decodable, Identifiable, Hashable {
    let fips: String
    let name: String
    let state: String
    let path: String

    var id: String { fips }
    var label: String { "\(name), \(state)" }

    fileprivate var downloadURL: URL? {
        let parts = path.split(separator: "/")
        guard parts.count == 3, parts[0] == "county",
              parts[1] == state.lowercased(),
              parts[1].allSatisfy({ $0.isASCII && $0.isLowercase }),
              parts[2].allSatisfy({ $0.isASCII && ($0.isLowercase || $0.isNumber || $0 == "-") }) else { return nil }
        return URL(string: "https://carrierdepth.com/api/v1\(path).json")
    }
}

struct CellularCountyIndex: Decodable {
    let counties: [CellularCounty]

    func matches(_ query: String) -> [CellularCounty] {
        let parts = query.split(separator: ",", maxSplits: 1).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        guard let name = parts.first, !name.isEmpty else { return [] }
        if name.count == 5, name.allSatisfy(\.isNumber) {
            return counties.filter { $0.fips == name }
        }
        let candidates = counties.filter { county in
            (parts.count == 1 || county.state.lowercased() == parts[1]) &&
                county.name.lowercased().contains(name)
        }
        let exact = candidates.filter { county in
            let countyName = county.name.lowercased()
            return countyName == name || countyName == name + " county" || countyName == name + " parish"
        }
        return (exact.isEmpty ? candidates : exact).sorted { $0.label < $1.label }
    }
}

struct CellularLicenseSegment: Identifiable {
    let range: Range<UInt32>
    let record: CellularLicenseSnapshot.Block

    var id: UInt32 { range.lowerBound }
}

struct CellularLicenseSnapshot: Decodable {
    struct Block: Decodable {
        let holder: String
        let licensee: String
        let kind: String
        let callSigns: [String]
        let operatorID: String

        enum CodingKeys: String, CodingKey {
            case holder, licensee, kind, callSigns
            case operatorID = "operator"
        }
    }

    private struct PlanSlice: Decodable {
        let lo: Double
        let hi: Double
        let dir: String
        let row: Int?
    }

    let schema: String
    let county: CellularCounty
    let generated: String
    private let blocks: [Block]
    private let plan: [PlanSlice]

    func downlinks(in band: CellularBand) -> [CellularLicenseSegment] {
        plan.compactMap { slice in
            guard slice.dir == "DL", let row = slice.row, blocks.indices.contains(row) else { return nil }
            let lower = max(Double(band.downlink.lowerBound), (slice.lo * 1e6).rounded())
            let upper = min(Double(band.downlink.upperBound), (slice.hi * 1e6).rounded())
            guard lower < upper else { return nil }
            return CellularLicenseSegment(range: UInt32(lower)..<UInt32(upper), record: blocks[row])
        }.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    static func decode(_ data: Data, fips: String? = nil) throws -> Self {
        let snapshot = try JSONDecoder().decode(Self.self, from: data)
        guard snapshot.schema == "carrierdepth.county/2", fips == nil || snapshot.county.fips == fips else {
            throw URLError(.cannotParseResponse)
        }
        return snapshot
    }
}

@MainActor
final class CellularLicenseDirectory: ObservableObject {
    @Published private(set) var saved: [CellularLicenseSnapshot] = []
    @Published private(set) var matches: [CellularCounty] = []
    @Published private(set) var status = ""
    @Published private(set) var busy = false

    private let folder: URL
    private var index: CellularCountyIndex?
    private var task: Task<Void, Never>?

    init(folder: URL = URL.applicationSupportDirectory.appendingPathComponent("Skywave SDR/Cellular Licenses", isDirectory: true)) {
        self.folder = folder
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        saved = files.compactMap { url in
            guard url.pathExtension == "json", let data = try? Data(contentsOf: url) else { return nil }
            return try? CellularLicenseSnapshot.decode(data, fips: url.deletingPathExtension().lastPathComponent)
        }.sorted { $0.county.label < $1.county.label }
    }

    func search(_ query: String) {
        guard !busy else { return }
        matches = []
        busy = true
        status = "Searching the U.S. county directory…"
        task = Task {
            defer { busy = false; task = nil }
            do {
                if index == nil {
                    let url = URL(string: "https://carrierdepth.com/api/v1/counties.json")!
                    let data = try await fetch(url)
                    index = try JSONDecoder().decode(CellularCountyIndex.self, from: data)
                }
                try Task.checkCancellation()
                matches = index?.matches(query) ?? []
                status = matches.isEmpty ? "No matching area. Try a county or parish name with its state abbreviation, or a five-digit FIPS code." : ""
            } catch is CancellationError {
                status = ""
            } catch {
                SkywaveLog.failure(.database, "Cellular county directory lookup failed.", error)
                status = "County search failed. \(error.localizedDescription)"
            }
        }
    }

    func download(_ county: CellularCounty, completion: @escaping (String) -> Void) {
        guard !busy, let url = county.downloadURL else { return }
        busy = true
        status = "Downloading \(county.label)…"
        task = Task {
            defer { busy = false; task = nil }
            do {
                let data = try await fetch(url)
                try Task.checkCancellation()
                try store(data, for: county)
                SkywaveLog.event(.database, "Cellular license records saved for offline use.")
                status = "\(county.label) is available offline."
                completion(county.fips)
            } catch is CancellationError {
                status = ""
            } catch {
                SkywaveLog.failure(.database, "Cellular license download failed.", error)
                status = "Download failed. \(error.localizedDescription)"
            }
        }
    }

    func cancel() { task?.cancel() }

    func store(_ data: Data, for county: CellularCounty) throws {
        guard county.fips.utf8.count == 5, county.fips.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw URLError(.cannotParseResponse)
        }
        let snapshot = try CellularLicenseSnapshot.decode(data, fips: county.fips)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appendingPathComponent(county.fips + ".json"), options: .atomic)
        saved.removeAll { $0.county.fips == county.fips }
        saved.append(snapshot)
        saved.sort { $0.county.label < $1.county.label }
    }

    private func fetch(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 25))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
        return data
    }
}
