import Foundation

enum RadioNewsSource: String, Sendable {
    case fcc, arrl

    var title: String { self == .fcc ? "FCC Daily Digest" : "ARRL News" }
    var publisher: String { self == .fcc ? "Federal Communications Commission" : "ARRL News & Features" }
    var feedName: String { self == .fcc ? "FCC Recent Releases" : "ARRL News RSS" }
    var icon: String { self == .fcc ? "building.columns" : "antenna.radiowaves.left.and.right" }
    var siteLabel: String { self == .fcc ? "Daily Digest Archive" : "ARRL News & Features" }
    var feedURL: URL {
        switch self {
        case .fcc: URL(string: "https://api2.fcc.gov/api/exp/v1.0.0/edocspublic/rss")!
        case .arrl: URL(string: "https://www.arrl.org/news/rss")!
        }
    }
    var siteURL: URL {
        switch self {
        case .fcc: URL(string: "https://www.fcc.gov/edocs/daily-digest")!
        case .arrl: URL(string: "https://www.arrl.org/news-features")!
        }
    }

    func articleURL(_ text: String) -> URL? {
        guard var link = URLComponents(string: text), let scheme = link.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = link.host?.lowercased(),
              link.user == nil, link.password == nil else { return nil }
        let domain = self == .fcc ? "fcc.gov" : "arrl.org"
        guard host == domain || host.hasSuffix("." + domain) else { return nil }
        link.scheme = "https"
        return link.url
    }
}

struct RadioNewsItem: Codable, Identifiable, Sendable {
    let title: String
    let excerpt: String
    let url: URL
    let published: Date?
    var id: URL { url }
}

struct RadioNewsSnapshot: Codable, Sendable {
    let items: [RadioNewsItem]
    let refreshed: Date

    private static func cacheURL(for source: RadioNewsSource) -> URL {
        let directory = URL.applicationSupportDirectory.appendingPathComponent("Skywave SDR/Radio News", isDirectory: true)
        return directory.appendingPathComponent(source.rawValue + ".json")
    }

    static func cached(for source: RadioNewsSource) -> Self? {
        guard let data = try? Data(contentsOf: cacheURL(for: source)) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    static func fetch(_ source: RadioNewsSource) async throws -> Self {
        let request = URLRequest(url: source.feedURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        let snapshot = Self(items: try RadioNewsParser.parse(data, source: source), refreshed: Date())
        try Task.checkCancellation()
        try? snapshot.save(for: source)
        return snapshot
    }

    private func save(for source: RadioNewsSource) throws {
        let url = Self.cacheURL(for: source)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

final class RadioNewsParser: NSObject, XMLParserDelegate {
    private let source: RadioNewsSource
    private var items: [RadioNewsItem] = []
    private var seen = Set<URL>()
    private var fields: [String: String] = [:]
    private var field: String?
    private var itemDepth: Int?
    private var depth = 0
    private let dateFormat: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        return format
    }()

    private init(source: RadioNewsSource) { self.source = source }

    static func parse(_ data: Data, source: RadioNewsSource) throws -> [RadioNewsItem] {
        guard data.count <= 2_000_000 else { throw URLError(.dataLengthExceedsMaximum) }
        let input: Data
        if source == .fcc {
            // EDOCS can emit a bare ampersand in a document title or description.
            let repaired = String(decoding: data, as: UTF8.self)
                .replacingOccurrences(of: #"&(?!amp;|lt;|gt;|apos;|quot;|#[0-9]+;|#x[0-9a-fA-F]+;)"#,
                                      with: "&amp;", options: .regularExpression)
            input = Data(repaired.utf8)
        } else {
            input = data
        }
        let reader = RadioNewsParser(source: source)
        let xml = XMLParser(data: input)
        xml.shouldResolveExternalEntities = false
        xml.externalEntityResolvingPolicy = .never
        xml.delegate = reader
        guard xml.parse(), !reader.items.isEmpty else { throw URLError(.cannotDecodeContentData) }
        return reader.items
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        depth += 1
        if let itemDepth, depth == itemDepth + 1, ["title", "description", "link", "pubDate"].contains(elementName) {
            field = elementName
        } else if itemDepth == nil, depth == 3, elementName == "item" {
            itemDepth = depth
            fields.removeAll(keepingCapacity: true)
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if let field { fields[field, default: ""] += string }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        self.parser(parser, foundCharacters: String(decoding: CDATABlock, as: UTF8.self))
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        defer { depth -= 1 }
        guard let itemDepth else { return }
        if depth == itemDepth + 1 { field = nil }
        guard depth == itemDepth else { return }
        self.itemDepth = nil
        let title = Self.plainText(fields["title"] ?? "")
        let link = (fields["link"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard items.count < 75, !title.isEmpty, let url = source.articleURL(link), seen.insert(url).inserted else { return }
        let description = Self.plainText(fields["description"] ?? "")
        let excerpt = description == "." || description == title ? "" : Self.shortExcerpt(description)
        let date = fields["pubDate"].flatMap { dateFormat.date(from: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        items.append(RadioNewsItem(title: title, excerpt: excerpt, url: url, published: date))
    }

    private static func plainText(_ html: String) -> String {
        let blockTags = #"(?i)</?(?:p|br|div|li|ul|ol|h[1-6])\b[^>]*>"#
        let tags = #"(?s)</?[a-zA-Z][^>]*>"#
        var text = html.replacingOccurrences(of: blockTags, with: " ", options: .regularExpression)
            .replacingOccurrences(of: tags, with: "", options: .regularExpression)
        let entities = ["nbsp": " ", "amp": "&", "lt": "<", "gt": ">", "apos": "'", "quot": "\"",
                        "ndash": "–", "mdash": "—", "rsquo": "’", "lsquo": "‘",
                        "ldquo": "“", "rdquo": "”", "hellip": "…"]
        let pattern = try! NSRegularExpression(pattern: #"&(#x[0-9a-fA-F]+|#[0-9]+|[A-Za-z]+);"#)
        for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let range = Range(match.range, in: text), let keyRange = Range(match.range(at: 1), in: text) else { continue }
            let key = String(text[keyRange])
            let number = key.hasPrefix("#x") ? UInt32(key.dropFirst(2), radix: 16)
                : key.hasPrefix("#") ? UInt32(key.dropFirst()) : nil
            if let decoded = number.flatMap(Unicode.Scalar.init).map(String.init) ?? entities[key] {
                text.replaceSubrange(range, with: decoded)
            }
        }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func shortExcerpt(_ text: String) -> String {
        guard text.count > 260 else { return text }
        let prefix = text.prefix(260)
        return (prefix.lastIndex(of: " ").map { String(prefix[..<$0]) } ?? String(prefix)) + "…"
    }
}
