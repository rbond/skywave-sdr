import Foundation

/// Editable receive-only connection preferences, shared by Mac and iPhone.
/// Each app persists its own draft and owns a separate Internet session.
struct APRSISSettings: Codable, Equatable {
    var callsign = ""
    var useArea = true
    var latitude = ""
    var longitude = ""
    var radiusKM = 100
    var callsigns = ""
    var useCustomServer = false
    var host = APRSISConfiguration.defaultHost
    var port = String(APRSISConfiguration.defaultPort)

    var server: String { useCustomServer ? "\(host):\(port)" : "\(APRSISConfiguration.defaultHost):\(APRSISConfiguration.defaultPort)" }
    var subscription: APRSISSubscription {
        get throws {
            var area: APRSISSubscription.Range?
            if useArea {
                func coordinate(_ text: String) -> Double? {
                    Double(text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "−", with: "-"))
                }
                guard let lat = coordinate(latitude), let lon = coordinate(longitude),
                      APRSPosition(latitude: lat, longitude: lon).valid else {
                    throw APRSOperationError.invalid("Enter the area center in decimal latitude and longitude, or turn off Nearby area and choose callsigns.")
                }
                area = .init(center: .init(latitude: lat, longitude: lon), radiusKM: radiusKM)
            }
            let sourceCalls = callsigns.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ";" }).map(String.init)
            return try APRSISSubscription(range: area, callsigns: sourceCalls).validated()
        }
    }

    func applying(subscription: APRSISSubscription) throws -> Self {
        let feed = try subscription.validated()
        var result = self
        result.useArea = feed.range != nil
        result.latitude = feed.range.map { String($0.center.latitude) } ?? ""
        result.longitude = feed.range.map { String($0.center.longitude) } ?? ""
        result.radiusKM = feed.range?.radiusKM ?? 100
        result.callsigns = feed.callsigns.joined(separator: ", ")
        return result
    }

    /// Stage watched sources without changing the active subscription.
    /// The complete merged request must validate; sources are never truncated.
    func addingFollowedCallsigns(_ additions: [String]) throws -> Self {
        let existing = callsigns.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ";" }).map(String.init)
        let merged = try Set((existing + additions).map { try APRSISCallsign.normalized($0) }).sorted()
        var result = self
        result.callsigns = merged.joined(separator: ", ")
        _ = try result.subscription
        return result
    }

    /// Only the incoming subscription may change on an existing connection.
    /// Compare validated effective values to permit harmless formatting changes.
    func liveConfiguration(matching active: APRSISConfiguration) throws -> APRSISConfiguration {
        let candidate = try configuration
        guard candidate.callsign == active.callsign, candidate.host == active.host, candidate.port == active.port else {
            throw APRSISConfigurationError.invalid("Disconnect APRS-IS before changing the login callsign or server. Apply Feed changes only the incoming subscription.")
        }
        return candidate
    }

    var configuration: APRSISConfiguration {
        get throws {
            let feed = try subscription
            guard let number = useCustomServer ? UInt16(port.trimmingCharacters(in: .whitespaces)) : APRSISConfiguration.defaultPort, number > 0 else {
                throw APRSOperationError.invalid("Enter a TCP port from 1 to 65535.")
            }
            return try APRSISConfiguration(callsign: callsign, host: useCustomServer ? host : APRSISConfiguration.defaultHost,
                port: number, subscription: feed).validated()
        }
    }
    var problem: String? {
        do { _ = try configuration; return nil } catch { return error.localizedDescription }
    }
}
