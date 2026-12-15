import Foundation
import CryptoKit

struct SignalReference: Identifiable, Codable, Equatable, Sendable {
    let name: String
    let source: URL
    let details: String
    let frequencies, widths: [Double]
    let modes, modulations, categories: [String]
    let location, acf: String
    let picture, audio: String?
    var id: String { source.absoluteString }
    var unidentified: Bool { categories.contains("UNID") }
    // SigIDWiki's numeric property does not distinguish two channels from endpoints.
    var knownRange: Bool {
        frequencies.count == 2 && frequencies[0] != frequencies[1] &&
            ["Amplitude Modulation (AM)", "FM Broadcast Radio", "WEFAX"].contains(name)
    }

    var supportedAudioMode: Bool {
        modes.contains { field in
            field.components(separatedBy: CharacterSet(charactersIn: ",/ ")).contains {
                ["AM", "WFM", "NFM", "USB", "LSB"].contains($0.uppercased())
            }
        }
    }

    static func hz(_ value: Double) -> String {
        let unit: (Double, String) = value >= 1e9 ? (1e9, "GHz") : value >= 1e6 ? (1e6, "MHz")
            : value >= 1000 ? (1000, "kHz") : (1, "Hz")
        return (value / unit.0).formatted(.number.precision(.fractionLength(0...6))) + " " + unit.1
    }

    func matches(_ query: String) -> Bool {
        guard !query.isEmpty else { return true }
        let words = [name, details, location] + modes + modulations + categories
        if words.contains(where: { $0.localizedStandardContains(query) }) { return true }
        let term = query.lowercased().replacingOccurrences(of: " ", with: "")
        for (suffix, scale) in [("ghz",1e9), ("mhz",1e6), ("khz",1e3), ("hz",1.0), ("",1e6)] where term.hasSuffix(suffix) {
            if let number = Double(term.dropLast(suffix.count)) {
                if knownRange && number * scale >= frequencies[0] && number * scale <= frequencies[1] { return true }
                return frequencies.contains { abs($0 - number * scale) < 0.5 }
            }
        }
        return false
    }

    // Wiki frequency lists mix operating channels and endpoints. Strong matches require
    // a listed channel, a known band plan, or additional measured evidence.
    func rank(at hz: Double, mode: String, width: Double?, period: Double?, spacing: Double?,
              audioOnly: Bool = false, gaps: Bool = false) -> (Int, [String]) {
        guard !unidentified else { return (0, []) }
        let nearest = frequencies.map { abs($0 - hz) }.min() ?? .infinity
        let tolerance = modes.contains("WFM") ? 100_000.0 : modes.contains("NFM") ? 6_250.0 : 3_000.0
        var score = 0, why: [String] = []
        var frequencyMatch = false
        if !knownRange && hz > 0 && nearest <= tolerance {
            frequencyMatch = true
            score += nearest < 10 ? 60 : 36
            why.append(nearest < 10 ? "Listed frequency" : "Near a listed frequency")
        } else if frequencies.count == 2, frequencies[0] < hz, hz < frequencies[1] {
            score += 5
            why.append("Between listed frequencies")
        }
        if name == "FM Broadcast Radio", (88e6...108e6).contains(hz) {
            frequencyMatch = true
            score += 40
            why.append("FM broadcast band")
        }
        if name == "Amplitude Modulation (AM)", mode == "AM", (1.7e6...30e6).contains(hz) {
            frequencyMatch = true
            score += 14
            why.append("Shortwave AM context only")
        }
        var matchingWidth = false
        if !audioOnly, let width, width > 0, !widths.isEmpty {
            let error = widths.map { abs(log2($0 / width)) }.min()!
            if error < 0.5 {
                matchingWidth = true
                score += 23
                why.append("Similar bandwidth")
            } else if error > 2 { score -= 20; why.append("Width differs") }
        }
        let expected: [String: Double] = ["FT8": 15, "FT4": 7.5, "WSPR": 120]
        var distinctive = false
        if let period, let seconds = expected[name], abs(period - seconds) < 0.6 {
            distinctive = true
            score += 20
            why.append("Repeating interval")
        }
        if let spacing, name == "Radio Teletype (RTTY)", abs(spacing - 170) < 12 {
            distinctive = true
            score += 20
            why.append("170 Hz tone shift")
        }
        // Two entries can also be unrelated channel frequencies. A dial between
        // them, or a similar width on a different band, is insufficient by itself.
        guard frequencyMatch || (matchingWidth && score > 23 && modes.contains(mode))
              || (distinctive && (hz == 0 || score > 20)) else { return (0, []) }
        if modes.contains(mode) { score += 8; why.append(mode + " selected") }
        else if !mode.isEmpty && !modes.isEmpty { score -= 10; why.append("Different mode") }
        if gaps { score -= 6; why.append("Sample gaps") }
        if audioOnly { why.append("Audio only") }
        return (min(100, max(0, score)), why)
    }
}

struct SignalCatalog: Codable, Sendable {
    let updated: Date
    let signals: [SignalReference]
    // Absent in the original Signal-only catalog, which also contained a few UNID tags.
    var includesUnidentified: Bool?
    var mediaNames: Set<String> { Set(signals.compactMap(\.picture) + signals.compactMap(\.audio)) }
    var unknownCount: Int { signals.filter(\.unidentified).count }

    func changes(from old: SignalCatalog) -> Int {
        var prior = Dictionary(old.signals.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        var changes = 0
        for entry in signals where prior.removeValue(forKey: entry.id) != entry { changes += 1 }
        return changes + prior.count
    }

    static func parse(_ data: Data, unidentified: Bool = false) throws -> ([SignalReference], Int?) {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let query = root["query"] as? [String: Any],
              let results = query["results"] as? [String: [String: Any]], !results.isEmpty else {
            throw SignalLibraryError.invalid
        }
        let signals = results.values.compactMap { page -> SignalReference? in
            guard let name = page["fulltext"] as? String, !name.isEmpty,
                  let link = page["fullurl"] as? String, let url = URL(string: link),
                  SignalLibrary.valid(url), let values = page["printouts"] as? [String: Any] else { return nil }
            func strings(_ key: String) -> [String] {
                (values[key] as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
            }
            func numbers(_ key: String) -> [Double] {
                (values[key] as? [Double] ?? []).filter { $0 > 0 && $0.isFinite }.sorted()
            }
            func filename(_ key: String) -> String? {
                guard var file = strings(key).first else { return nil }
                if file.hasPrefix("[[") { file.removeFirst(2) }
                if file.hasSuffix("]]") { file.removeLast(2) }
                if file.hasPrefix("File:") { file.removeFirst(5) }
                let name = file.components(separatedBy: "|")[0].trimmingCharacters(in: .whitespacesAndNewlines)
                return (name as NSString).pathExtension.isEmpty ? nil : name
            }
            var categories = (values["Category"] as? [[String: Any]] ?? []).compactMap { $0["fulltext"] as? String }
                .map { $0.replacingOccurrences(of: "Category:", with: "") }.filter { $0 != "Signal" }
            if unidentified && !categories.contains("UNID") { categories.append("UNID") }
            return SignalReference(name: name, source: url, details: strings("Signal description").joined(separator: " "),
                frequencies: numbers("Frequencies"), widths: numbers("Bandwidth"), modes: strings("Mode").sorted(),
                modulations: strings("Modulation").sorted(), categories: categories.sorted(),
                location: strings("Location").joined(separator: ", "), acf: strings("ACF").joined(separator: ", "),
                picture: filename("Picture"), audio: filename("Signal file"))
        }
        return (signals, root["query-continue-offset"] as? Int)
    }
}

enum SignalLibraryError: LocalizedError {
    case invalid, media, busy, space, metadata
    var errorDescription: String? {
        switch self {
        case .invalid: "Incomplete Signal Identification Wiki response. The previous catalog was kept."
        case .media: "Reference file unavailable or unsupported. Open the wiki entry for more samples."
        case .busy: "The wiki is busy. Please try again later."
        case .space: "There isn’t enough disk space. Free some space and resume the download."
        case .metadata: "The wiki did not return the file list. Try checking again."
        }
    }
}

actor SignalLibrary {
    static let shared = SignalLibrary()
    let folder: URL
    private var index: URL { folder.appendingPathComponent("catalog.json") }

    typealias Fetch = @Sendable (URL, Int) async throws -> Data
    let fetch: Fetch
    var checkedMedia: [String: SignalOfflinePlan.File] = [:]
    var checkStarted = Date.distantPast
    init(folder: URL = URL.applicationSupportDirectory.appending(path: "Skywave SDR/Signal ID"),
         fetch: @escaping Fetch = { try await SignalLibrary.download($0, limit: $1) }) {
        self.folder = folder
        self.fetch = fetch
    }

    func load() -> SignalCatalog? {
        try? JSONDecoder().decode(SignalCatalog.self, from: Data(contentsOf: index))
    }

    static func valid(_ url: URL) -> Bool {
        url.scheme == "https" && ["www.sigidwiki.com", "sigidwiki.com"].contains(url.host)
    }

    static func download(_ url: URL, limit: Int) async throws -> Data {
        guard Self.valid(url) else { throw SignalLibraryError.media }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("SkywaveSDR/1.0 (macOS Signal ID)", forHTTPHeaderField: "User-Agent")
        for attempt in 0...2 {
            try Task.checkCancellation()
            let (file, response) = try await URLSession.shared.download(for: request)
            defer { try? FileManager.default.removeItem(at: file) }
            guard let http = response as? HTTPURLResponse, let final = response.url, Self.valid(final)
            else { throw URLError(.badServerResponse) }
            if http.statusCode == 429 || http.statusCode >= 500 {
                guard attempt < 2 else { throw SignalLibraryError.busy }
                let suggested = http.value(forHTTPHeaderField: "Retry-After")
                let seconds = suggested.flatMap(Int.init) ?? (attempt == 0 ? 5 : 20)
                guard seconds <= 120 else { throw SignalLibraryError.busy }
                try await Task.sleep(for: .seconds(max(2, seconds)))
                continue
            }
            if [400, 403, 404, 410, 414].contains(http.statusCode) { throw SignalLibraryError.media }
            guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
            guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0, size <= limit
            else { throw SignalLibraryError.media }
            return try Data(contentsOf: file)
        }
        throw SignalLibraryError.busy
    }

    func api(_ items: [URLQueryItem]) async throws -> Data {
        var parts = URLComponents(string: "https://www.sigidwiki.com/api.php")!
        parts.queryItems = items + [URLQueryItem(name: "format", value: "json")]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw URLError(.badURL) }
        return try await fetch(url, 10_000_000)
    }

    func update() async throws -> SignalCatalog {
        let catalog = try await checkForUpdates()
        return try install(catalog)
    }

    func checkForUpdates() async throws -> SignalCatalog {
        var records = [String: SignalReference]()
        for category in ["Signal", "UNID"] {
            let entries = try await retrieve(category)
            for record in entries { records[record.id] = record }
        }
        return try validated(Array(records.values))
    }

    private func retrieve(_ category: String) async throws -> [SignalReference] {
        var entries = [SignalReference]()
        var offset = 0
        while true {
            try Task.checkCancellation()
            let query = "[[Category:\(category)]]|?Frequencies|?Bandwidth|?Modulation|?Mode|?Location|?Signal description|?Signal file|?Picture|?Category|?ACF|limit=500|offset=\(offset)"
            let data = try await api([.init(name: "action", value: "ask"), .init(name: "query", value: query)])
            let (page, next) = try SignalCatalog.parse(data, unidentified: category == "UNID")
            entries += page
            guard let next else { break }
            guard next > offset, next < 10_000 else { throw SignalLibraryError.invalid }
            offset = next
        }
        return entries
    }

    private func validated(_ signals: [SignalReference]) throws -> SignalCatalog {
        let previous = load()
        let unknown = signals.filter(\.unidentified)
        let known = signals.filter { !$0.unidentified }
        let oldUnknown = previous?.unknownCount ?? 0
        let oldKnown = (previous?.signals.count ?? 0) - oldUnknown
        guard known.count >= max(500, oldKnown * 9 / 10),
              unknown.count >= max(350, oldUnknown * 9 / 10),
              known.filter({ !$0.frequencies.isEmpty && !$0.modes.isEmpty }).count > known.count * 3 / 4,
              unknown.filter({ !$0.frequencies.isEmpty || $0.picture != nil || $0.audio != nil }).count > unknown.count * 3 / 4
        else { throw SignalLibraryError.invalid }
        return SignalCatalog(updated: Date(), signals: signals.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                             includesUnidentified: true)
    }

    func install(_ catalog: SignalCatalog) throws -> SignalCatalog {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Task.checkCancellation()
        try JSONEncoder().encode(catalog).write(to: index, options: .atomic)
        return catalog
    }

    func fileURL(_ name: String) throws -> URL {
        let key = SHA256.hash(data: Data(name.utf8)).map { String(format: "%02x", $0) }.joined()
        let ext = (name as NSString).pathExtension.lowercased()
        guard ["jpg","jpeg","png","gif","webp","bmp","mp3","wav","m4a","ogg","aif","aiff","flac"].contains(ext)
        else { throw SignalLibraryError.media }
        return folder.appendingPathComponent(key + "." + ext)
    }

}
