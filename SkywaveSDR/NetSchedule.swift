import Foundation

struct NetDestination: Equatable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case hf = "HF", vhf = "VHF / UHF", digital = "Digital voice", online = "Online", other = "Other"
        var symbol: String {
            switch self {
            case .hf: "waveform"
            case .vhf: "antenna.radiowaves.left.and.right"
            case .digital: "point.3.connected.trianglepath.dotted"
            case .online: "globe"
            case .other: "calendar"
            }
        }
    }

    let kind: Kind
    let frequency: UInt32?
    let mode: ReceiverMode?
    let inferred: Bool
    let isDStar: Bool
    let details: [String]

    init(title: String, location: String) {
        let text = location.uppercased().replacingOccurrences(of: "−", with: "-")
        let context = title.uppercased() + " " + text
        func matches(_ pattern: String, in value: String) -> [String] {
            let expression = try! NSRegularExpression(pattern: pattern)
            return expression.matches(in: value, range: NSRange(value.startIndex..., in: value)).map {
                (value as NSString).substring(with: $0.range)
            }
        }
        func contains(_ pattern: String, in value: String) -> Bool {
            value.range(of: pattern, options: .regularExpression) != nil
        }
        let online = contains(#"^(?:HTTPS?://|WWW\.|[\w.-]+\.(?:COM|ORG|NET)\b)"#, in: text)
        isDStar = !online && contains(#"\b(?:D[ -]?STAR|REFLECTORS?|(?:REF|XRF|DCS)\d{3}[A-Z])\b"#, in: context)
        let digital = isDStar || contains(#"\b(?:DIGITAL|DMR|ECHOLINK|FUSION|C4FM)\b"#, in: context)
        // Strip secondary quantities before considering a bare MHz value. Never
        // use a band number, node ID, tone, offset or drift allowance as the dial.
        let tonePattern = #"\b(?:PL(?:\s+TONE)?|CTCSS|TONE)[ :]*\d+(?:\.\d+)?\s*(?:HZ)?|\b\d+(?:\.\d+)?\s*\(TONE\)"#
        let tolerance = #"(?:\+/?-|±)\s*\d+(?:\.\d+)?\s*KHZ"#
        let clean = text.replacingOccurrences(of: tonePattern, with: " ", options: .regularExpression)
            .replacingOccurrences(of: tolerance, with: " ", options: .regularExpression)
        let candidates = matches(#"(?<![\w.])\d{1,4}(?:\.\d{1,6})?\s*[+-]?\s*MHZ\b|(?<![\w.])\d{1,4}\.\d{3,6}(?![\w.]|\s*(?:K?HZ|METERS?))"#, in: clean)
        var notes: [String] = []
        if let allowance = matches(tolerance, in: text).first {
            notes.append("±" + allowance.filter { $0.isNumber || $0 == "." } + " kHz")
        }
        if contains(#"\d\s*-\s*(?:MHZ|\(MINUS)|MHZ\s*-(?!\d)|MINUS OFFSET"#, in: text) { notes.append("Negative offset") }
        if contains(#"\d\s*\+\s*MHZ|MHZ\s*\+(?![/-])|PLUS OFFSET"#, in: text) { notes.append("Positive offset") }
        if let tone = matches(tonePattern, in: text).first {
            notes.append("PL " + tone.filter { $0.isNumber || $0 == "." } + " Hz")
        }
        if contains(#"\bSIMPLEX\b"#, in: context) { notes.append("Simplex") }
        details = notes
        if !online, candidates.count == 1, let candidate = candidates.first,
           let hz = Self.hertz(String(candidate.prefix { $0.isNumber || $0 == "." })),
           candidate.contains("MHZ") || contains(#"\b(?:REPEATER|PL|TONE|OFFSET|USB|LSB|FM|AM)\b"#, in: text)
              || text == candidate {
            frequency = hz
        } else {
            frequency = nil
        }
        if online { kind = .online }
        else if digital { kind = .digital }
        else if let frequency { kind = frequency < 30_000_000 ? .hf : .vhf }
        else { kind = .other }

        let explicit = matches(#"\b(?:USB|LSB|FM|AM)\b"#, in: text)
        inferred = explicit.isEmpty && frequency != nil && !digital
        if let frequency, !digital, explicit.count <= 1 {
            switch explicit.first {
            case "USB": mode = .amateurUSB
            case "LSB": mode = .amateurLSB
            case "AM": mode = .amateurAM
            case "FM": mode = .amateurFM
            default:
                mode = frequency >= 30_000_000 ? .amateurFM : (frequency < 10_000_000 ? .amateurLSB : .amateurUSB)
            }
        } else { mode = nil }
    }

    static func hertz(_ mhz: String) -> UInt32? {
        guard mhz.range(of: #"^\d{1,4}(?:\.\d{1,6})?$"#, options: .regularExpression) != nil,
              let value = Double(mhz), (0.001...2000).contains(value) else { return nil }
        return UInt32((value * 1_000_000).rounded())
    }
}

struct NetOccurrence: Identifiable, Sendable {
    struct ID: Hashable, Sendable {
        let series: String
        let start: Date
    }
    let id: ID
    let title: String
    let location: String
    let start: Date
    let end: Date
    let allDay: Bool
    let destination: NetDestination

    init(series: String, title: String, location: String, start: Date, end: Date, allDay: Bool = false) {
        id = ID(series: series, start: start)
        self.title = title
        self.location = location.trimmingCharacters(in: .whitespacesAndNewlines)
        self.start = start
        self.end = end
        self.allDay = allDay
        destination = NetDestination(title: title, location: self.location)
    }

    func isLive(at date: Date) -> Bool { start <= date && date < end }
}

struct NetCalendar: Identifiable, Sendable {
    let id: String
    let title: String
    let account: String

    static func selection(in calendars: [Self], preferred: String?) -> String? {
        if let preferred { return calendars.first { $0.id == preferred }?.id }
        let radio = calendars.filter { $0.title.caseInsensitiveCompare("Radio") == .orderedSame }
        return radio.count == 1 ? radio[0].id : nil
    }
}
