import Foundation

struct PiStarCall: Decodable, Identifiable {
    let time_utc: String
    let mode: String
    let callsign: String
    let target: String
    let src: String
    let duration: String?
    let loss: String?
    let bit_error_rate: String?
    let rssi: String?

    var id: String { [time_utc, mode, callsign, target, src].joined(separator: "|") }
    var isRF: Bool { src.caseInsensitiveCompare("RF") == .orderedSame }
    var date: Date? {
        let stamp = time_utc.replacingOccurrences(of: " ", with: "T")
        let utc = stamp.hasSuffix("Z") ? stamp : stamp + "Z"
        return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(utc))
            ?? (try? Date.ISO8601FormatStyle().parse(utc))
    }
    var seconds: Double? { Self.number(duration).flatMap { $0 >= 0 ? $0 : nil } }
    var ber: Double? { Self.number(bit_error_rate).flatMap { (0...100).contains($0) ? $0 : nil } }
    var signal: Double? {
        guard let rssi else { return nil }
        // Some versions include an S-meter label before the dBm value.
        if let value = rssi.range(of: #"-\d+(?:\.\d+)?\s*dBm"#, options: [.regularExpression, .caseInsensitive]) {
            return Self.number(String(rssi[value]))
        }
        guard let value = Double(rssi.trimmingCharacters(in: .whitespaces)), (-160...0).contains(value) else { return nil }
        return value < 0 ? value : nil
    }

    private static func number(_ text: String?) -> Double? {
        guard let text, let match = text.range(of: #"-?\d+(?:\.\d+)?"#, options: .regularExpression) else { return nil }
        return Double(text[match]).flatMap { $0.isFinite ? $0 : nil }
    }
}

struct PiStarStatus: Equatable {
    let modes: [String]
    let networks: [String]
    let radio: [String]
    let reflector: String?

    init?(html: String) {
        let tables = Self.matches(#"(?is)<table\b[^>]*>(.*?)</table>"#, in: html).map { $0[0] }
        let modes = tables.first { $0.contains("Modes Enabled") }
        let networks = tables.first { $0.contains("Network Status") }
        guard modes != nil || networks != nil else { return nil }
        self.modes = Self.greenLabels(modes)
        self.networks = Self.greenLabels(networks)
        let radioTable = tables.first { $0.contains("Radio Info") } ?? ""
        radio = Self.matches(#"(?is)<tr>\s*<th>(Tx|Rx|FW)</th>\s*<td\b[^>]*>(.*?)</td>"#, in: radioTable)
            .map { "\($0[0]) \(Self.plain($0[1]))" }
        reflector = tables.first { $0.contains("D-Star Network") }
            .flatMap { Self.matches(#"(?is)<td\b[^>]*colspan=["']2["'][^>]*>(.*?)</td>"#, in: $0).last?.first }
            .map(Self.plain)
    }

    private static func greenLabels(_ table: String?) -> [String] {
        guard let table else { return [] }
        return matches(#"(?is)<td\b((?:"[^"]*"|'[^']*'|[^'">])*)>(.*?)</td>"#, in: table)
            .filter { $0[0].range(of: #"background(?:-color)?\s*:\s*(?:#0b0|#00bb00|#00b000|#00ff00|green)\s*(?:;|["'])"#,
                                  options: [.regularExpression, .caseInsensitive]) != nil }
            .map { plain($0[1]) }
    }

    private static func plain(_ html: String) -> String {
        html.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func matches(_ pattern: String, in text: String) -> [[String]] {
        let regex = try! NSRegularExpression(pattern: pattern)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
            (1..<match.numberOfRanges).map { index in
                Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
            }
        }
    }
}

final class PiStarClient: Sendable {
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static let shared = PiStarClient()
    private let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)

    static func localAddress(_ input: String) -> String? {
        let octets = input.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        guard octets.count == 4, octets.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        let numbers = octets.compactMap { UInt8($0) }
        guard numbers.count == 4 else { return nil }
        let first = numbers[0], second = numbers[1]
        guard first == 10 || (first == 172 && (16...31).contains(second)) ||
                (first == 192 && second == 168) || (first == 169 && second == 254) else { return nil }
        return numbers.map(String.init).joined(separator: ".")
    }

    func read(host: String) async -> (calls: [PiStarCall]?, status: PiStarStatus?, reachable: Bool) {
        guard Self.localAddress(host) == host else { return (nil, nil, false) }
        async let calls = fetch(host, path: "api/last_heard.php?num_transmissions=30")
        async let status = fetch(host, path: "mmdvmhost/repeaterinfo.php")
        let (activity, dashboard) = await (calls, status)
        let decoded = activity.data.flatMap { try? JSONDecoder().decode([PiStarCall].self, from: $0) }
        let parsed = dashboard.data.flatMap { PiStarStatus(html: String(decoding: $0, as: UTF8.self)) }
        return (decoded, parsed, activity.responded || dashboard.responded)
    }

    private func fetch(_ host: String, path: String) async -> (data: Data?, responded: Bool) {
        guard let url = URL(string: "http://\(host)/\(path)"),
              let (data, response) = try? await session.data(for: URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)),
              let http = response as? HTTPURLResponse else { return (nil, false) }
        return (http.statusCode == 200 && data.count <= 512_000 ? data : nil, true)
    }

}
