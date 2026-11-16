import Foundation

struct SAMEHeader: Codable, Equatable, Sendable {
    let raw: String
    let originator: String
    let event: String
    let areas: [String]
    let validityMinutes: Int
    let day: Int
    let hour: Int
    let minute: Int
    let sender: String

    init?(_ raw: String) {
        let parts = raw.split(separator: "-", omittingEmptySubsequences: false)
        guard (7...37).contains(parts.count), parts[0] == "ZCZC", parts.last == "",
              Self.isCode(parts[1]), Self.isCode(parts[2]) else { return nil }
        // Some broadcasts omit the trailing space padding from the eight-byte sender field.
        let sender = parts[parts.count - 2]
        guard (1...8).contains(sender.utf8.count),
              sender.utf8.allSatisfy({ (32...126).contains($0) }) else { return nil }
        let time = parts[parts.count - 3]
        guard time.utf8.count == 7, Self.isDigits(time),
              let day = Int(time.prefix(3)), (1...366).contains(day),
              let hour = Int(time.dropFirst(3).prefix(2)), hour < 24,
              let minute = Int(time.suffix(2)), minute < 60 else { return nil }
        let lastArea = parts[parts.count - 4].split(separator: "+", omittingEmptySubsequences: false)
        guard lastArea.count == 2, lastArea[1].utf8.count == 4, Self.isDigits(lastArea[1]),
              let hours = Int(lastArea[1].prefix(2)), let minutes = Int(lastArea[1].suffix(2)),
              minutes < 60, hours + minutes > 0 else { return nil }
        let areaCodes = Array(parts[3..<(parts.count - 4)]) + [lastArea[0]]
        guard areaCodes.allSatisfy({ $0.utf8.count == 6 && Self.isDigits($0) }) else { return nil }

        self.raw = raw
        originator = String(parts[1])
        event = String(parts[2])
        areas = areaCodes.map(String.init)
        validityMinutes = hours * 60 + minutes
        self.day = day
        self.hour = hour
        self.minute = minute
        self.sender = sender.trimmingCharacters(in: .whitespaces)
    }

    private static func isCode(_ value: Substring) -> Bool {
        value.utf8.count == 3 && value.utf8.allSatisfy { (65...90).contains($0) }
    }

    private static func isDigits(_ value: Substring) -> Bool {
        value.utf8.allSatisfy { (48...57).contains($0) }
    }

    var isTest: Bool { ["RWT", "RMT", "NPT", "DMO"].contains(event) }

    func issued(near reception: Date) -> Date? {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let currentYear = utc.component(.year, from: reception)
        return ((currentYear - 1)...(currentYear + 1)).compactMap { year -> Date? in
            guard let first = utc.date(from: DateComponents(year: year, month: 1, day: 1, hour: hour, minute: minute)),
                  let date = utc.date(byAdding: .day, value: day - 1, to: first),
                  utc.component(.year, from: date) == year else { return nil }
            return date
        }.min { abs($0.timeIntervalSince(reception)) < abs($1.timeIntervalSince(reception)) }
    }

    func matches(_ filter: [String]) -> Bool {
        filter.isEmpty || areas.contains { area in
            area == "000000" || filter.contains { code in
                guard code.count == 6 else { return false }
                let countyMatches = area.suffix(5) == code.suffix(5)
                let stateMatches = area.hasSuffix("000") && area.dropFirst().prefix(2) == code.dropFirst().prefix(2)
                return (countyMatches || stateMatches) && (area.first == "0" || code.first == "0" || area.first == code.first)
            }
        }
    }

    var title: String {
        Self.eventNames[event] ?? "SAME alert (\(event))"
    }

    private static let eventNames = [
        "ADR": "Administrative Message", "AVA": "Avalanche Watch", "AVW": "Avalanche Warning",
        "BHW": "Boil Water Warning", "BZW": "Blizzard Warning", "CAE": "Child Abduction Emergency",
        "CDW": "Civil Danger Warning", "CEM": "Civil Emergency Message", "CFA": "Coastal Flood Watch",
        "CFW": "Coastal Flood Warning", "DBA": "Dam Watch", "DBW": "Dam Break Warning",
        "DEW": "Contagious Disease Warning", "DMO": "Practice/Demo Warning", "DSW": "Dust Storm Warning",
        "EAN": "National Emergency Message", "EQW": "Earthquake Warning", "EVI": "Evacuation Immediate",
        "EWW": "Extreme Wind Warning", "FFA": "Flash Flood Watch", "FFW": "Flash Flood Warning",
        "FFS": "Flash Flood Statement", "FLA": "Flood Watch", "FLW": "Flood Warning",
        "FLS": "Flood Statement", "FRW": "Fire Warning", "FSW": "Flash Freeze Warning",
        "HLS": "Hurricane Local Statement", "HMW": "Hazardous Materials Warning", "HUA": "Hurricane Watch",
        "HUW": "Hurricane Warning", "HWA": "High Wind Watch", "HWW": "High Wind Warning",
        "LEW": "Law Enforcement Warning", "LAE": "Local Area Emergency", "MEP": "Missing and Endangered Persons",
        "NPT": "Nationwide Test", "NUW": "Nuclear Power Plant Warning", "RHW": "Radiological Hazard Warning",
        "RMT": "Required Monthly Test", "RWT": "Required Weekly Test", "SMW": "Special Marine Warning",
        "SPS": "Special Weather Statement", "SPW": "Shelter In Place Warning", "SSA": "Storm Surge Watch",
        "SSW": "Storm Surge Warning", "SVA": "Severe Thunderstorm Watch", "SVR": "Severe Thunderstorm Warning",
        "SVS": "Severe Weather Statement", "TOA": "Tornado Watch", "TOR": "Tornado Warning",
        "TRA": "Tropical Storm Watch", "TRW": "Tropical Storm Warning", "TSA": "Tsunami Watch",
        "TSW": "Tsunami Warning", "VOW": "Volcano Warning", "WSA": "Winter Storm Watch", "WSW": "Winter Storm Warning"
    ]
}

/// Decodes SAME audio from Skywave's 48 kHz demodulators. A new instance starts with each tuning session.
/// The callback for a single receiver calls this in order, on its audio processing queue.
final class SAMEDecoder: @unchecked Sendable {
    enum Event: Equatable, Sendable {
        case alert(SAMEHeader)
        case end
    }

    private enum Burst: Equatable {
        case header(SAMEHeader)
        case end
    }

    private struct Framer {
        // LSB-first 0xAB on the wire, shifted into this register from the left.
        private var preamble: UInt32 = 0
        private var bytes: [UInt8] = []
        private var byte: UInt8 = 0
        private var bitCount = 0
        private var aligned = false

        mutating func push(_ mark: Bool) -> Burst? {
            if !aligned {
                preamble = (preamble >> 1) | (mark ? 0x80000000 : 0)
                aligned = preamble == 0xABABABAB
                return nil
            }
            byte = (byte >> 1) | (mark ? 0x80 : 0)
            bitCount += 1
            guard bitCount == 8 else { return nil }
            defer { byte = 0; bitCount = 0 }
            let value = byte & 0x7F
            if bytes.isEmpty && byte == 0xAB { return nil }
            bytes.append(value)
            let first = bytes[0]
            if bytes.count <= 4 {
                let marker: [UInt8] = first == 78 ? [78, 78, 78, 78] : [90, 67, 90, 67]
                if value != marker[bytes.count - 1] { reset() }
                else if bytes.count == 4 && first == 78 { reset(); return .end }
                return nil
            }
            guard (32...126).contains(value), bytes.count <= 252 else { reset(); return nil }
            if value == 45, let header = SAMEHeader(String(decoding: bytes, as: UTF8.self)) {
                reset()
                return .header(header)
            }
            return nil
        }

        private mutating func reset() {
            preamble = 0
            bytes.removeAll(keepingCapacity: true)
            aligned = false
        }
    }

    // The SAME symbol rate is 3125/6 baud. At 48 kHz this is 2304/25 samples
    // per symbol. Correlate over one symbol and try eight equally spaced phases.
    private static let phaseCount = 8
    private static let framesPerSecond = 48_000
    private static let period = 2304
    private static let window = 92
    private static let oscillators: [SIMD4<Float>] = (0..<period).map { index in
        let mark = 2 * Double.pi * Double(index * 25) / 576
        let space = 2 * Double.pi * Double(index * 25) / 768
        return SIMD4(Float(cos(mark)), Float(sin(mark)), Float(cos(space)), Float(sin(space)))
    }

    private var delay = Array(repeating: SIMD4<Float>.zero, count: window)
    private var total = SIMD4<Float>.zero
    private var cursor = 0
    private var oscillator = 0
    private var clock = 0
    private var phase = 0
    private var framers = Array(repeating: Framer(), count: phaseCount)
    private var frameCount = 0
    private var lastBurstFrame: Int?
    private var candidates: [(value: Burst, frame: Int)] = []
    private var activeHeader: SAMEHeader?

    func ingest(_ stereo: [Float]) -> [Event] {
        var events: [Event] = []
        for index in stride(from: 0, to: stereo.count - stereo.count % 2, by: 2) {
            let sample = (stereo[index] + stereo[index + 1]) * 0.5
            let contribution = Self.oscillators[oscillator] * (sample.isFinite ? sample : 0)
            total += contribution - delay[cursor]
            delay[cursor] = contribution
            cursor += 1
            if cursor == Self.window { cursor = 0 }
            oscillator += 1
            if oscillator == Self.period { oscillator = 0 }
            frameCount += 1

            clock += 25 * Self.phaseCount
            if clock >= Self.period {
                clock -= Self.period
                let mark = total[0] * total[0] + total[1] * total[1]
                let space = total[2] * total[2] + total[3] * total[3]
                if let burst = framers[phase].push(mark > space), let event = receive(burst) {
                    events.append(event)
                }
                phase = (phase + 1) % Self.phaseCount
            }
        }
        return events
    }

    private func receive(_ burst: Burst) -> Event? {
        // Multiple timing phases can decode the same physical burst.
        if let lastBurstFrame, frameCount - lastBurstFrame < Self.framesPerSecond / 2 { return nil }
        lastBurstFrame = frameCount
        candidates.removeAll { frameCount - $0.frame > 12 * Self.framesPerSecond }
        guard candidates.contains(where: { $0.value == burst }) else {
            candidates.append((burst, frameCount))
            return nil
        }
        candidates.removeAll()
        switch burst {
        case .header(let header):
            guard header != activeHeader else { return nil }
            activeHeader = header
            return .alert(header)
        case .end:
            guard activeHeader != nil else { return nil }
            activeHeader = nil
            return .end
        }
    }
}
