import Foundation

enum APRSISConfigurationError: LocalizedError {
    case invalid(String)
    var errorDescription: String? { if case .invalid(let text) = self { text } else { nil } }
}

/// APRS-IS permits a two-character alphanumeric SSID, unlike direct AX.25 RF.
/// This validator never authorizes transmission or rewrites a received header.
enum APRSISCallsign {
    static func normalized(_ input: String, minimumBaseLength: Int = 3) throws -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw APRSISConfigurationError.invalid("Use ASCII letters/digits for the APRS-IS callsign and suffix.")
        }
        let text = trimmed.uppercased()
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        func alphanumeric(_ part: Substring) -> Bool {
            part.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) }
        }
        guard (1...2).contains(parts.count), parts[0].utf8.count >= minimumBaseLength,
              text.utf8.count <= 9, alphanumeric(parts[0]),
              parts.count == 1 || ((1...2).contains(parts[1].utf8.count) && alphanumeric(parts[1])) else {
            throw APRSISConfigurationError.invalid("Use an APRS-IS callsign of 3–9 letters/digits, optionally including a one- or two-character callsign suffix.")
        }
        return parts.count == 2 && parts[1] == "0" ? String(parts[0]) : text
    }
}

/// Typed, additive subscriptions only. There is no arbitrary server command,
/// client position beacon, wildcard or packet transmission setting.
struct APRSISSubscription: Codable, Equatable, Sendable {
    struct Range: Codable, Equatable, Sendable {
        var center: APRSPosition
        var radiusKM: Int
    }
    var range: Range? = nil
    var callsigns: [String] = []

    var problem: String? {
        do { _ = try validated(); return nil } catch { return error.localizedDescription }
    }

    func validated() throws -> Self {
        if let range {
            guard range.center.valid, (1...1_000).contains(range.radiusKM) else {
                throw APRSISConfigurationError.invalid("Choose valid latitude/longitude and a nearby radius from 1 to 1000 km.")
            }
        }
        guard callsigns.count <= 32 else {
            throw APRSISConfigurationError.invalid("Subscribe to at most 32 exact source callsigns.")
        }
        let normalized = try callsigns.map { try APRSISCallsign.normalized($0) }
        let unique = Array(Set(normalized)).sorted()
        guard range != nil || !unique.isEmpty else {
            throw APRSISConfigurationError.invalid("Choose a nearby area or at least one source callsign before starting APRS-IS.")
        }
        return Self(range: range, callsigns: unique)
    }

    /// Safe for UI previews: invalid settings never become protocol text.
    var filterText: String {
        guard let normalized = try? validated() else { return "" }
        var filters: [String] = []
        if let range = normalized.range {
            let center = String(format: "%.5f/%.5f", locale: Locale(identifier: "en_US_POSIX"),
                                range.center.latitude, range.center.longitude)
            filters.append("r/\(center)/\(range.radiusKM)")
        }
        if !normalized.callsigns.isEmpty { filters.append("b/" + normalized.callsigns.joined(separator: "/")) }
        return filters.joined(separator: " ")
    }

    func controlLine() throws -> String {
        let line = "#filter \(try validated().filterText)\r\n"
        guard line.utf8.count <= 512 else { throw APRSISConfigurationError.invalid("The APRS-IS subscription is too long.") }
        return line
    }
}

struct APRSISConfiguration: Codable, Equatable, Sendable {
    static let defaultHost = "noam.aprs2.net"
    static let defaultPort: UInt16 = 14_580
    var callsign: String
    var host: String = Self.defaultHost
    var port: UInt16 = Self.defaultPort
    var subscription: APRSISSubscription

    var problem: String? {
        do { _ = try validated(); return nil } catch { return error.localizedDescription }
    }

    func validated() throws -> Self {
        let call = try APRSISCallsign.normalized(callsign)
        // Exactly eight hexadecimal characters represent a server IP in q paths
        // and are reserved for that use (APRS-IS q Construct specification).
        guard call.utf8.count != 8 || !call.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) }) else {
            throw APRSISConfigurationError.invalid("An APRS-IS login cannot be exactly eight hexadecimal characters.")
        }
        let hostname = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !hostname.isEmpty, hostname.utf8.count <= 253,
              hostname.utf8.allSatisfy({ (48...57).contains($0) || (97...122).contains($0) || [45, 46, 58].contains($0) }),
              hostname.utf8.contains(where: { (48...57).contains($0) || (97...122).contains($0) }), port != 0 else {
            throw APRSISConfigurationError.invalid("Use a TCP server hostname or IP address and a port from 1 to 65535; omit URLs and paths.")
        }
        return Self(callsign: call, host: hostname, port: port, subscription: try subscription.validated())
    }

    /// -1 is fixed by the implementation. No passcode or packet-writing API exists.
    /// APRS-IS Connecting.aspx: every line includes CRLF in its 512-byte limit.
    func loginLine(version: String) throws -> String {
        let config = try validated()
        guard !version.isEmpty, version.utf8.count <= 32,
              version.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw APRSISConfigurationError.invalid("The APRS-IS software version must be one printable ASCII word of at most 32 characters.")
        }
        let line = "user \(config.callsign) pass -1 vers SkywaveSDR \(version) filter \(config.subscription.filterText)\r\n"
        guard line.utf8.count <= 512 else { throw APRSISConfigurationError.invalid("The APRS-IS login and subscription are too long.") }
        return line
    }
}
