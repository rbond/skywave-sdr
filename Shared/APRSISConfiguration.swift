import Foundation

enum APRSISConfigurationError: LocalizedError {
    case invalid(String)
    var errorDescription: String? { if case .invalid(let text) = self { text } else { nil } }
}

/// Selecting transmit access is separate from a server verifying the login.
/// Existing saved configurations decode as receive only.
enum APRSISAccessMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case receiveOnly, transmit
    var id: Self { self }
    var label: String { self == .receiveOnly ? "Receive Only" : "Enable Transmit" }
}

enum APRSISAuthenticationStatus: String, Codable, Sendable {
    case receiveOnly, verifying, transmitReady, passcodeRejected
    var label: String {
        switch self {
        case .receiveOnly: "Receive Only"
        case .verifying: "Checking Passcode"
        case .transmitReady: "Transmit Ready"
        case .passcodeRejected: "Passcode Rejected"
        }
    }
}

/// An entered/issued credential, never part of Codable connection settings or
/// feed presets. Clear text is exposed only for Keychain storage and login.
struct APRSISPasscode: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    private let value: Int
    init(_ text: String) throws {
        let digits = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...5).contains(digits.utf8.count),
              digits.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = Int(digits), (0...32_767).contains(number) else {
            throw APRSISConfigurationError.invalid("Enter an APRS-IS passcode from 0 to 32767. Receive Only uses -1 automatically.")
        }
        value = number
    }
    var stringValue: String { String(value) }
    var description: String { "APRSISPasscode(<redacted>)" }
    var debugDescription: String { description }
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

/// Typed, additive subscriptions only. User-selected sources remain exact;
/// a non-persisted own-station family is derived only from a validated login.
struct APRSISSubscription: Codable, Equatable, Sendable {
    struct Range: Codable, Equatable, Sendable {
        var center: APRSPosition
        var radiusKM: Int
    }
    var range: Range? = nil
    var callsigns: [String] = []
    private var ownBase: String? = nil
    private enum CodingKeys: String, CodingKey { case range, callsigns }

    init(range: Range? = nil, callsigns: [String] = []) {
        self.range = range; self.callsigns = callsigns
    }

    /// Effective wire subscriptions expose this for honest feed descriptions,
    /// without inserting a wildcard into the editable callsigns or presets.
    var ownStationBase: String? { ownBase }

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
        var result = Self(range: range, callsigns: unique)
        result.ownBase = ownBase
        return result
    }

    fileprivate func includingOwnStations(for validatedLogin: String) throws -> Self {
        let call = try APRSISCallsign.normalized(validatedLogin)
        var result = try validated()
        result.ownBase = String(call.split(separator: "-")[0])
        return result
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
        var sources = normalized.callsigns
        if let ownBase = normalized.ownBase {
            // Match the bare call and its SSIDs, never a longer callsign prefix.
            sources += [ownBase, ownBase + "-*"]
        }
        if !sources.isEmpty { filters.append("b/" + Set(sources).sorted().joined(separator: "/")) }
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
    var accessMode: APRSISAccessMode = .receiveOnly

    var problem: String? {
        do { _ = try validated(); return nil } catch { return error.localizedDescription }
    }

    /// Own-station traffic must remain visible on another connected device even
    /// outside the chosen area. This affects only reception; it does not cause
    /// a server to echo this connection's transmitted packets or replay history.
    var effectiveSubscription: APRSISSubscription {
        get throws {
            let config = try validated()
            return try config.subscription.includingOwnStations(for: config.callsign)
        }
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
        return Self(callsign: call, host: hostname, port: port, subscription: try subscription.validated(), accessMode: accessMode)
    }

    /// A receive-only login always uses -1, even if an unrelated credential is
    /// supplied. Transmit access requires an explicitly entered credential.
    /// APRS-IS Connecting.aspx: every line includes CRLF in its 512-byte limit.
    func loginLine(version: String, passcode: APRSISPasscode? = nil) throws -> String {
        let config = try validated()
        guard !version.isEmpty, version.utf8.count <= 32,
              version.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw APRSISConfigurationError.invalid("The APRS-IS software version must be one printable ASCII word of at most 32 characters.")
        }
        let loginPasscode: String
        if config.accessMode == .transmit {
            guard let passcode else {
                throw APRSISConfigurationError.invalid("Enter and save your APRS-IS passcode before connecting with transmit enabled.")
            }
            loginPasscode = passcode.stringValue
        } else { loginPasscode = "-1" }
        let line = "user \(config.callsign) pass \(loginPasscode) vers SkywaveSDR \(version) filter \(try config.effectiveSubscription.filterText)\r\n"
        guard line.utf8.count <= 512 else { throw APRSISConfigurationError.invalid("The APRS-IS login and subscription are too long.") }
        return line
    }
}

extension APRSISConfiguration {
    private enum CodingKeys: String, CodingKey { case callsign, host, port, subscription, accessMode }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        callsign = try values.decode(String.self, forKey: .callsign)
        host = try values.decode(String.self, forKey: .host)
        port = try values.decode(UInt16.self, forKey: .port)
        subscription = try values.decode(APRSISSubscription.self, forKey: .subscription)
        accessMode = try values.decodeIfPresent(APRSISAccessMode.self, forKey: .accessMode) ?? .receiveOnly
    }
}
