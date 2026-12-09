import Foundation

/// A client-originated Internet packet. Construction cannot accept an RF path,
/// received header, server command, or arbitrary APRS body.
struct APRSISOutboundPacket: Equatable, Sendable {
    enum Kind: String, Sendable { case beacon, message, acknowledgement }
    let source: String
    let body: String
    let kind: Kind
    var tnc2: String { "\(source)>APRS,TCPIP*:\(body)" }
    var line: String { tnc2 + "\r\n" }
    var bytes: Data { Data(line.utf8) }

    private init(source: String, body: String, kind: Kind) throws {
        self.source = try APRSISCallsign.normalized(source)
        self.body = body; self.kind = kind
        guard body.utf8.allSatisfy({ (32...126).contains($0) }), line.utf8.count <= 512 else {
            throw APRSISTransmitError.invalidPacket("The APRS-IS packet must be printable ASCII and at most 512 bytes including its terminator.")
        }
    }

    static func beacon(from: String, latitude: Double, longitude: Double, symbol: String,
                       comment: String, messagingCapable: Bool = true) throws -> Self {
        guard latitude.isFinite, longitude.isFinite, (-90...90).contains(latitude), (-180...180).contains(longitude) else {
            throw APRSISTransmitError.invalidPacket("Enter latitude between -90 and 90 and longitude between -180 and 180.")
        }
        guard APRSPacket.validSymbol(symbol) else {
            throw APRSISTransmitError.invalidPacket("Choose a complete two-character APRS symbol.")
        }
        guard comment.utf8.count <= 43, comment.utf8.allSatisfy({ (32...126).contains($0) }) else {
            throw APRSISTransmitError.invalidPacket("Use at most 43 printable ASCII characters for the beacon comment.")
        }
        func coordinate(_ value: Double, latitude: Bool) -> String {
            let hundredths = Int((abs(value) * 6_000).rounded())
            let degree = hundredths / 6_000, minutes = hundredths % 6_000
            let hemisphere = latitude ? (value.sign == .minus ? "S" : "N") : (value.sign == .minus ? "W" : "E")
            return String(format: latitude ? "%02d%02d.%02d%@" : "%03d%02d.%02d%@", degree, minutes / 100, minutes % 100, hemisphere)
        }
        let code = Array(symbol.utf8)
        let body = "\(messagingCapable ? "=" : "!")\(coordinate(latitude, latitude: true))\(String(UnicodeScalar(code[0])))\(coordinate(longitude, latitude: false))\(String(UnicodeScalar(code[1])))\(comment)"
        return try Self(source: from, body: body, kind: .beacon)
    }

    static func message(from: String, to: String, text: String, identifier: String) throws -> Self {
        let recipient = try recipient(to)
        let source = try APRSISCallsign.normalized(from)
        guard recipient != source else { throw APRSISTransmitError.invalidPacket("Choose a recipient other than your own station callsign.") }
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty, text.utf8.count <= 67,
              text.utf8.allSatisfy({ (32...126).contains($0) && ![123, 124, 126].contains($0) }) else {
            throw APRSISTransmitError.invalidPacket("Use 1–67 printable ASCII message characters, excluding {, | and ~.")
        }
        try validateIdentifier(identifier)
        return try Self(source: source,
            body: ":\(recipient.padding(toLength: 9, withPad: " ", startingAt: 0)):\(text){\(identifier)", kind: .message)
    }

    static func acknowledgement(from: String, to: String, identifier: String) throws -> Self {
        let recipient = try recipient(to)
        let source = try APRSISCallsign.normalized(from)
        guard recipient != source else { throw APRSISTransmitError.invalidPacket("An acknowledgement cannot address the sending station itself.") }
        try validateIdentifier(identifier)
        return try Self(source: source,
            body: ":\(recipient.padding(toLength: 9, withPad: " ", startingAt: 0)):ack\(identifier)", kind: .acknowledgement)
    }

    private static func recipient(_ text: String) throws -> String {
        let call = try APRSISCallsign.normalized(text)
        guard !["ALL", "QST", "CQ"].contains(call), !call.hasPrefix("BLN") else {
            throw APRSISTransmitError.invalidPacket("Address an APRS-IS message to an individual station.")
        }
        return call
    }

    private static func validateIdentifier(_ text: String) throws {
        guard (1...5).contains(text.utf8.count), text.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        }) else { throw APRSISTransmitError.invalidPacket("Use a message identifier of 1–5 ASCII letters or digits.") }
    }
}

enum APRSISTransmitError: LocalizedError, Equatable, Sendable {
    case notAuthorized, staleConnection, sourceMismatch, queueFull, unsupported
    case cancelledBeforeSubmission, expiredBeforeSubmission, submissionUncertain
    case invalidPacket(String)
    var errorDescription: String? {
        switch self {
        case .notAuthorized: "Connect with verified APRS-IS transmit access before sending."
        case .staleConnection: "The APRS-IS connection changed. Review and send again."
        case .sourceMismatch: "The sending callsign changed. Review and send again."
        case .queueFull: "The APRS-IS send queue is full. Wait for or cancel a pending send."
        case .unsupported: "This APRS-IS transport does not support packet transmission."
        case .cancelledBeforeSubmission: "Cancelled before submission to APRS-IS."
        case .expiredBeforeSubmission: "The APRS-IS send expired before submission. Review and send again."
        case .submissionUncertain: "The connection or send ended after submission began. The packet may have reached APRS-IS."
        case .invalidPacket(let reason): reason
        }
    }
}
