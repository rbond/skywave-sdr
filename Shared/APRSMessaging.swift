import Foundation

/// A frozen description of the sender selected by a connection. This metadata
/// never chooses a writer or authorizes transmission; existing senders do that.
struct APRSTransmitRoute: Codable, Equatable, Sendable {
    let via: APRSReceiveSource
    let callsign: String
    let path: String
    var connection: UUID? = nil
    var valid: Bool {
        APRSOutboundPacket.stationProblem(callsign: callsign, path: path) == nil
            && via.kind != .sdr
            && (via.kind != .aprsIS || path.isEmpty)
    }
    var summary: String { "Send via \(via.label) · \((try? APRSAddress(callsign).text) ?? (callsign.isEmpty ? "Station not set" : callsign))" }
}

/// Cross-input notification coalescing is independent of each radio's inbox,
/// message retries and ACK handling. Saved history never enters this cache.
final class APRSMessageNotificationCopies: @unchecked Sendable {
    private struct Key: Hashable { let from: String; let to: String; let text: String; let identifier: String? }
    private let lock = NSLock()
    private var seen: [Key: Date] = [:]
    func accept(from: String, to: String, text: String, identifier: String?, at date: Date = .now) -> Bool {
        lock.withLock {
            let key = Key(from: from, to: to, text: text, identifier: identifier)
            let window: TimeInterval = identifier == nil ? 30 : 1_800
            if let old = seen[key], abs(date.timeIntervalSince(old)) < window { return false }
            seen = seen.filter { abs(date.timeIntervalSince($0.value)) < 1_800 }
            if seen.count >= 1_000, let oldest = seen.min(by: { $0.value < $1.value }) { seen.removeValue(forKey: oldest.key) }
            seen[key] = date; return true
        }
    }
}

enum APRSOperationError: LocalizedError {
    case invalid(String)
    var errorDescription: String? { if case .invalid(let message) = self { message } else { nil } }
}

/// APRS101 chapter 14 and the APRS 1.1 reply-ACK extension.
struct APRSMessage: Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case text, acknowledgement, rejection, bulletin, telemetry }
    let source: String
    let addressee: String
    let text: String
    let identifier: String?
    let replyAcknowledgement: String?
    let kind: Kind

    static func parse(_ packet: APRSPacket, depth: Int = 0) -> Self? {
        // An IGate/digipeater may wrap an original message in third-party format.
        if packet.body.first == "}", depth < 2,
           let inner = APRSPacket(tnc2: String(packet.body.dropFirst()), time: packet.time) {
            return parse(inner, depth: depth + 1)
        }
        let bytes = Array(packet.body.utf8)
        guard bytes.count >= 11, bytes[0] == 58, bytes[10] == 58,
              bytes[1..<10].allSatisfy({ (32...126).contains($0) }) else { return nil }
        let addressee = String(decoding: bytes[1..<10], as: UTF8.self).trimmingCharacters(in: .whitespaces).uppercased()
        guard !addressee.isEmpty else { return nil }
        // Some Kenwood KISS messages include CR/LF inside the AX.25 payload.
        // Accept only terminal line endings here; keep the raw packet untouched
        // and continue rejecting controls embedded in actual message text.
        var payload = bytes.dropFirst(11)
        while payload.last == 13 || payload.last == 10 { payload = payload.dropLast() }
        var text = String(decoding: payload, as: UTF8.self)
        var identifier: String?
        var reply: String?
        var kind = Kind.text
        if (text.hasPrefix("ack") || text.hasPrefix("rej")), validIdentifier(String(text.dropFirst(3))) {
            kind = text.hasPrefix("ack") ? .acknowledgement : .rejection
            identifier = String(text.dropFirst(3))
            reply = identifier.flatMap { parts($0).reply }
        } else {
            if let mark = text.lastIndex(of: "{") {
                let suffix = String(text[text.index(after: mark)...])
                if validIdentifier(suffix) {
                    identifier = suffix
                    reply = parts(suffix).reply
                    text = String(text[..<mark])
                }
            }
            if addressee.hasPrefix("BLN") { kind = .bulletin }
            else if ["PARM.", "UNIT.", "EQNS.", "BITS."].contains(where: text.hasPrefix) { kind = .telemetry }
        }
        guard text.utf8.count <= 67, text.utf8.allSatisfy({ (32...126).contains($0) }) else { return nil }
        return Self(source: (try? APRSAddress(packet.source))?.text ?? packet.source.uppercased(),
                    addressee: (try? APRSAddress(addressee))?.text ?? addressee, text: text,
                    identifier: identifier, replyAcknowledgement: reply, kind: kind)
    }

    static func parts(_ identifier: String) -> (number: String, reply: String?) {
        let pieces = identifier.split(separator: "}", maxSplits: 1, omittingEmptySubsequences: false)
        return (String(pieces[0]), pieces.count == 2 && !pieces[1].isEmpty ? String(pieces[1]) : nil)
    }

    static func validIdentifier(_ text: String) -> Bool {
        guard (1...5).contains(text.utf8.count) else { return false }
        let pieces = text.split(separator: "}", omittingEmptySubsequences: false)
        guard pieces.count <= 2, !pieces[0].isEmpty else { return false }
        return pieces.allSatisfy { $0.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) } }
    }
}

struct APRSAddress: Equatable, Sendable {
    let call: String
    let ssid: UInt8
    var text: String { call + (ssid == 0 ? "" : "-\(ssid)") }

    init(_ input: String) throws {
        let pieces = input.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            .split(separator: "-", omittingEmptySubsequences: false)
        guard (1...2).contains(pieces.count), (1...6).contains(pieces[0].utf8.count),
              pieces[0].utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }) else {
            throw APRSOperationError.invalid("Use an AX.25 callsign of 1–6 letters/digits, optionally followed by -0 through -15.")
        }
        let suffix = pieces.count == 2 ? String(pieces[1]) : "0"
        guard !suffix.isEmpty, suffix.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = UInt8(suffix), value <= 15 else {
            throw APRSOperationError.invalid("The callsign SSID must be between 0 and 15.")
        }
        call = String(pieces[0]); ssid = value
    }

    func bytes(last: Bool, command: Bool = false) -> [UInt8] {
        call.padding(toLength: 6, withPad: " ", startingAt: 0).utf8.map { $0 << 1 }
            + [0x60 | (command ? 0x80 : 0) | (ssid << 1) | (last ? 1 : 0)]
    }
}

struct APRSOutboundPacket: Sendable {
    let source: APRSAddress
    let path: [APRSAddress]
    let body: String
    var tnc2: String { "\(source.text)>APRS\(path.map { "," + $0.text }.joined()):\(body)" }
    var ax25: [UInt8] {
        let destination = try! APRSAddress("APRS")
        return destination.bytes(last: false, command: true) + source.bytes(last: path.isEmpty)
            + path.enumerated().flatMap { $0.element.bytes(last: $0.offset == path.count - 1) }
            + [0x03, 0xF0] + Array(body.utf8)
    }

    static func route(_ text: String) throws -> [APRSAddress] {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let parts = text.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count <= 8 else { throw APRSOperationError.invalid("Digipeater path: use at most eight repeaters.") }
        return try parts.enumerated().map { index, part in
            do { return try APRSAddress(String(part)) }
            catch {
                throw APRSOperationError.invalid("Digipeater path entry \(index + 1) (\(part.prefix(24))) is invalid. Use a callsign with an optional numeric SSID, such as WIDE2-1, or leave the path blank for direct RF.")
            }
        }
    }

    static func stationProblem(callsign: String, path: String) -> String? {
        do { _ = try APRSAddress(callsign) }
        catch { return "My station callsign: \(error.localizedDescription)" }
        do { _ = try route(path) }
        catch { return error.localizedDescription }
        return nil
    }

    static func messageRecipient(_ text: String) throws -> APRSAddress {
        let recipient = try APRSAddress(text)
        guard !["ALL", "QST", "CQ"].contains(recipient.call), !recipient.call.hasPrefix("BLN") else {
            throw APRSOperationError.invalid("Address a message to an individual station, not a bulletin or group.")
        }
        return recipient
    }

    static func validateMessageText(_ text: String) throws {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty, text.utf8.count <= 67,
              text.utf8.allSatisfy({ (32...126).contains($0) && ![123, 124, 126].contains($0) }) else {
            throw APRSOperationError.invalid("Use 1–67 printable ASCII characters, excluding {, | and ~.")
        }
    }

    static func message(from: String, to: String, path: String, text: String, identifier: String) throws -> Self {
        let recipient = try messageRecipient(to)
        try validateMessageText(text)
        guard APRSMessage.validIdentifier(identifier) else { throw APRSOperationError.invalid("Invalid APRS message identifier.") }
        return try Self(source: APRSAddress(from), path: route(path),
                        body: ":\(recipient.text.padding(toLength: 9, withPad: " ", startingAt: 0)):\(text){\(identifier)")
    }

    static func acknowledgement(from: String, to: String, path: String, identifier: String) throws -> Self {
        let recipient = try APRSAddress(to)
        guard APRSMessage.validIdentifier(identifier) else { throw APRSOperationError.invalid("Invalid APRS acknowledgement identifier.") }
        return try Self(source: APRSAddress(from), path: route(path),
                        body: ":\(recipient.text.padding(toLength: 9, withPad: " ", startingAt: 0)):ack\(identifier)")
    }

    static func beacon(from: String, path: String, latitude: Double, longitude: Double,
                       symbol: String, comment: String, messagingCapable: Bool = true) throws -> Self {
        guard latitude.isFinite, longitude.isFinite, (-90...90).contains(latitude), (-180...180).contains(longitude) else {
            throw APRSOperationError.invalid("Enter latitude between -90 and 90 and longitude between -180 and 180.")
        }
        guard ["-", ">", "["].contains(symbol), comment.utf8.count <= 43,
              comment.utf8.allSatisfy({ (32...126).contains($0) }) else {
            throw APRSOperationError.invalid("Use a supported symbol and at most 43 printable ASCII characters for the comment.")
        }
        func coordinate(_ value: Double, latitude: Bool) -> String {
            let hundredths = Int((abs(value) * 6_000).rounded())
            let degree = hundredths / 6_000, minutes = hundredths % 6_000
            let hemisphere = latitude ? (value.sign == .minus ? "S" : "N") : (value.sign == .minus ? "W" : "E")
            return String(format: latitude ? "%02d%02d.%02d%@" : "%03d%02d.%02d%@", degree, minutes / 100, minutes % 100, hemisphere)
        }
        // '=' advertises that the station can exchange APRS messages.
        let body = "\(messagingCapable ? "=" : "!")\(coordinate(latitude, latitude: true))/\(coordinate(longitude, latitude: false))\(symbol)\(comment)"
        return try Self(source: APRSAddress(from), path: route(path), body: body)
    }
}

enum KISSFrame {
    static func data(_ ax25: [UInt8]) -> [UInt8] {
        [0xC0, 0x00] + ax25.flatMap { byte -> [UInt8] in
            switch byte {
            case 0xC0: [0xDB, 0xDC]
            case 0xDB: [0xDB, 0xDD]
            default: [byte]
            }
        } + [0xC0]
    }
}
