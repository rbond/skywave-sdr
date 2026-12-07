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
    var configuration: APRSISConfiguration {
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
            guard let number = useCustomServer ? UInt16(port.trimmingCharacters(in: .whitespaces)) : APRSISConfiguration.defaultPort, number > 0 else {
                throw APRSOperationError.invalid("Enter a TCP port from 1 to 65535.")
            }
            return try APRSISConfiguration(callsign: callsign, host: useCustomServer ? host : APRSISConfiguration.defaultHost, port: number,
                subscription: .init(range: area, callsigns: sourceCalls)).validated()
        }
    }
    var problem: String? {
        do { _ = try configuration; return nil } catch { return error.localizedDescription }
    }
}
