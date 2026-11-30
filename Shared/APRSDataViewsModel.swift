import Foundation

enum APRSDataPanel: String, Identifiable { case telemetry = "Telemetry", bulletins = "Bulletins"; var id: Self { self } }

/// A bounded receive-side interpretation of retained packets. It owns no radio,
/// persistence, ACK or sender. Metadata is applied in retained arrival order, never
/// retroactively to readings heard before it. APRS101 chapters 13/14.
enum APRSDataDecoder {
    struct Envelope {
        let packet: APRSPacket
        let via: String?
    }
    static func envelope(_ packet: APRSPacket) -> Envelope? {
        guard packet.body.utf8.count <= 512, packet.time.timeIntervalSince1970.isFinite,
              (try? APRSAddress(packet.source)) != nil else { return nil }
        if packet.body.first == "}" {
            guard let inner = APRSPacket(tnc2: String(packet.body.dropFirst()), time: packet.time),
                  inner.body.first != "}", (try? APRSAddress(inner.source)) != nil else { return nil }
            return .init(packet: inner, via: packet.source)
        }
        return .init(packet: packet, via: nil)
    }
    static func isCandidate(_ packet: APRSPacket) -> Bool {
        guard let item = envelope(packet) else { return false }
        if item.packet.body.hasPrefix("T#") { return true }
        guard let message = message(item.packet) else { return false }
        return isDefinition(message) || message.addressee.hasPrefix("BLN")
    }
    static func portableBody(_ packet: APRSPacket) -> String? { isCandidate(packet) ? packet.body : nil }

    struct Message { let source: String, addressee: String, text: String }
    static func message(_ packet: APRSPacket) -> Message? {
        let bytes = Array(packet.body.utf8)
        guard bytes.count >= 11, bytes.count <= 78, bytes[0] == 58, bytes[10] == 58,
              bytes.allSatisfy({ (32...126).contains($0) }) else { return nil }
        let address = String(decoding: bytes[1..<10], as: UTF8.self).trimmingCharacters(in: .whitespaces)
        return .init(source: (try? APRSAddress(packet.source).text) ?? packet.source,
            addressee: address.hasPrefix("BLN") ? address : (try? APRSAddress(address).text) ?? address,
            text: String(decoding: bytes.dropFirst(11), as: UTF8.self))
    }
    static func isDefinition(_ message: Message) -> Bool { ["PARM.", "UNIT.", "EQNS.", "BITS."].contains { message.text.hasPrefix($0) } }

    struct Reading {
        let sequence: String
        let analog: [Double?]
        let bits: [Bool]?
        let comment: String
    }
    static func reading(_ body: String) -> Reading? {
        guard body.utf8.count <= 512, body.utf8.allSatisfy({ (32...126).contains($0) }), body.hasPrefix("T#") else { return nil }
        let bytes = Array(body.utf8)
        guard bytes.count >= 6 else { return nil }
        let sequence = String(decoding: bytes[2..<5], as: UTF8.self)
        guard sequence == "MIC" || sequence.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        let start: Int
        if bytes[5] == 44 { start = 6 }
        else if sequence == "MIC" { start = 5 }
        else { return nil }
        let fields = String(decoding: bytes.dropFirst(start), as: UTF8.self).split(separator: ",", maxSplits: 5, omittingEmptySubsequences: false)
        guard !fields.isEmpty, fields.count <= 6 else { return nil }
        var analog: [Double?] = []
        for field in fields.prefix(5) {
            if field.isEmpty { analog.append(nil); continue }
            // Accept finite decimal observations used by modern senders as
            // well as classic 000–255 / extended 000–999 values. Never clamp.
            guard let value = decimal(String(field)), abs(value) <= 1e12 else { return nil }
            analog.append(value)
        }
        while analog.count < 5 { analog.append(nil) }
        var bits: [Bool]?, comment = ""
        if fields.count == 6, !fields[5].isEmpty {
            let digital = Array(fields[5].utf8)
            guard digital.count >= 8, digital.prefix(8).allSatisfy({ $0 == 48 || $0 == 49 }) else { return nil }
            bits = digital.prefix(8).map { $0 == 49 }
            comment = String(decoding: digital.dropFirst(8), as: UTF8.self)
        }
        guard analog.contains(where: { $0 != nil }) || bits != nil else { return nil }
        return .init(sequence: sequence, analog: analog, bits: bits, comment: comment)
    }
    static func decimal(_ text: String) -> Double? {
        guard !text.isEmpty, text.utf8.count <= 24 else { return nil }
        let bytes = Array(text.utf8)
        let digits = (bytes.first == 43 || bytes.first == 45) ? Array(bytes.dropFirst()) : bytes
        guard digits.contains(where: { (48...57).contains($0) }), digits.filter({ $0 == 46 }).count <= 1,
              digits.allSatisfy({ (48...57).contains($0) || $0 == 46 }), let value = Double(text), value.isFinite else { return nil }
        return value
    }

    struct Equation: Equatable {
        let a: Double, b: Double, c: Double
        func convert(_ raw: Double) -> Double? {
            let value = a * raw * raw + b * raw + c
            return value.isFinite ? value : nil
        }
    }
    struct Definition {
        var names: [String] = [], units: [String] = [], equations: [Equation?] = []
        var sense: [Bool]?, project: String?
        var heard: [String: Date] = [:]
        mutating func apply(_ message: Message, at date: Date) -> Bool {
            guard message.source == message.addressee else { return false }
            let prefix = String(message.text.prefix(5)), payload = String(message.text.dropFirst(5))
            let fields = payload.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            switch prefix {
            case "PARM.", "UNIT.":
                guard fields.count <= 13 else { return false }
                if prefix == "PARM." { names = fields } else { units = fields }
            case "EQNS.":
                guard fields.count <= 15 else { return false }
                var values: [Double?] = []
                for field in fields {
                    if field.isEmpty { values.append(nil) }
                    else if let value = APRSDataDecoder.decimal(field), abs(value) <= 1e12 { values.append(value) }
                    else { return false }
                }
                equations = stride(from: 0, to: values.count, by: 3).map { index in
                    guard index + 2 < values.count, let a = values[index], let b = values[index + 1], let c = values[index + 2] else { return nil }
                    return Equation(a: a, b: b, c: c)
                }
            case "BITS.":
                let bytes = Array(payload.utf8)
                guard bytes.count >= 8, bytes.prefix(8).allSatisfy({ $0 == 48 || $0 == 49 }), bytes.count == 8 || bytes[8] == 44 else { return false }
                sense = bytes.prefix(8).map { $0 == 49 }
                project = bytes.count > 8 ? String(decoding: bytes.dropFirst(9), as: UTF8.self) : nil
            default: return false
            }
            heard[prefix] = date; return true
        }
        func name(_ index: Int) -> String { index < names.count && !names[index].isEmpty ? names[index] : index < 5 ? "A\(index + 1)" : "B\(index - 4)" }
        func unit(_ index: Int) -> String? { index < units.count && !units[index].isEmpty ? units[index] : nil }
        func equation(_ index: Int) -> Equation? { index < equations.count ? equations[index] : nil }
    }

    enum BulletinKind: String, CaseIterable, Identifiable { case general = "General", group = "Group", announcement = "Announcements"; var id: Self { self } }
    struct BulletinAddress {
        let kind: BulletinKind
        let identifier: String
        let group: String?
        static func parse(_ text: String) -> Self? {
            let bytes = Array(text.utf8)
            guard bytes.count >= 4, bytes.count <= 9, text.hasPrefix("BLN") else { return nil }
            if (48...57).contains(bytes[3]) {
                let group = String(decoding: bytes.dropFirst(4), as: UTF8.self)
                guard group.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
                return .init(kind: group.isEmpty ? .general : .group, identifier: String(UnicodeScalar(bytes[3])), group: group.isEmpty ? nil : group)
            }
            guard bytes.count == 4, (65...90).contains(bytes[3]) else { return nil }
            return .init(kind: .announcement, identifier: String(UnicodeScalar(bytes[3])), group: nil)
        }
    }
}

struct APRSTelemetrySample: Identifiable {
    let id: UUID, source: String, time: Date, via: String?
    let reading: APRSDataDecoder.Reading
    let definition: APRSDataDecoder.Definition
    let packet: APRSPacket
}
struct APRSTelemetryStation: Identifiable {
    let id: String
    var samples: [APRSTelemetrySample] = []
    var definition = APRSDataDecoder.Definition()
    var lastDefinition: Date?
}
struct APRSBulletin: Identifiable {
    let id: String, source: String, address: String
    let kind: APRSDataDecoder.BulletinKind
    let identifier: String, group: String?
    var text: String, firstHeard: Date, lastHeard: Date, copies: Int, via: String?
    var packet: APRSPacket
}
struct APRSDataIssue: Identifiable { let id: UUID, source: String, time: Date, reason: String, packet: APRSPacket; let panel: APRSDataPanel }

struct APRSDataSnapshot {
    var telemetry: [APRSTelemetryStation] = []
    var bulletins: [APRSBulletin] = []
    var issues: [APRSDataIssue] = []
    init(packets: [APRSPacket]) {
        var stations: [String: APRSTelemetryStation] = [:], board: [String: APRSBulletin] = [:]
        var seen: Set<UUID> = []
        // History/relay arrays are newest first. Keep their actual arrival
        // order even if the receiving computer's wall clock moved backwards.
        let ordered = packets.prefix(400).reversed().filter { $0.time.timeIntervalSince1970.isFinite }
        for outer in ordered {
            guard seen.insert(outer.id).inserted, let envelope = APRSDataDecoder.envelope(outer) else { continue }
            let packet = envelope.packet, source = (try? APRSAddress(packet.source).text) ?? packet.source
            func issue(_ reason: String, panel: APRSDataPanel = .telemetry) { issues.append(.init(id: outer.id, source: source, time: packet.time, reason: reason, packet: outer, panel: panel)) }
            if packet.body.hasPrefix("T#") {
                guard let reading = APRSDataDecoder.reading(packet.body) else { issue("Unsupported or malformed T# telemetry. Inspect the original packet."); continue }
                var station = stations[source] ?? .init(id: source)
                station.samples.append(.init(id: outer.id, source: source, time: packet.time, via: envelope.via,
                    reading: reading, definition: station.definition, packet: outer))
                station.samples = Array(station.samples.suffix(120)); stations[source] = station
            } else if let message = APRSDataDecoder.message(packet), APRSDataDecoder.isDefinition(message), !message.addressee.hasPrefix("BLN") {
                var station = stations[source] ?? .init(id: source)
                if station.definition.apply(message, at: packet.time) {
                    station.lastDefinition = packet.time; stations[source] = station
                } else { issue("Telemetry definition is malformed or not self-addressed; it was not applied.") }
            } else if let message = APRSDataDecoder.message(packet), message.addressee.hasPrefix("BLN") {
                guard let address = APRSDataDecoder.BulletinAddress.parse(message.addressee),
                      !message.text.contains("|"), !message.text.contains("~") else { issue("Unsupported bulletin address or text. Inspect the original packet.", panel: .bulletins); continue }
                let key = source + ":" + message.addressee
                if var prior = board[key], prior.text.utf8.elementsEqual(message.text.utf8) {
                    prior.copies += 1; prior.lastHeard = packet.time; prior.packet = outer; prior.via = envelope.via; board[key] = prior
                } else {
                    board[key] = .init(id: key, source: source, address: message.addressee, kind: address.kind,
                        identifier: address.identifier, group: address.group, text: message.text,
                        firstHeard: packet.time, lastHeard: packet.time, copies: 1, via: envelope.via, packet: outer)
                }
            }
        }
        telemetry = stations.values.sorted { a, b in
            let ad = a.samples.last?.time ?? a.lastDefinition ?? .distantPast, bd = b.samples.last?.time ?? b.lastDefinition ?? .distantPast
            return ad == bd ? a.id < b.id : ad > bd
        }
        bulletins = board.values.sorted { $0.source == $1.source ? $0.address < $1.address : $0.source < $1.source }
        issues = Array(issues.reversed().prefix(20))
    }
}
