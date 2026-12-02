import Foundation

/// Editable position input independent of a radio or connection. Validation and
/// encoding use the same outbound APRS implementation as the existing senders.
struct APRSBeaconDraft: Equatable, Sendable {
    var callsign = ""
    var path = ""
    var latitude = ""
    var longitude = ""
    var symbol = "-"
    var comment = ""

    func packet(messagingCapable: Bool = false) throws -> APRSOutboundPacket {
        guard let lat = Double(latitude.trimmingCharacters(in: .whitespacesAndNewlines)),
              let lon = Double(longitude.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw APRSOperationError.invalid("Enter latitude and longitude in decimal degrees. North/east are positive; south/west are negative.")
        }
        return try .beacon(from: callsign, path: path, latitude: lat, longitude: lon,
                           symbol: symbol, comment: comment, messagingCapable: messagingCapable)
    }
    var problem: String? {
        do { _ = try packet(); return nil } catch { return error.localizedDescription }
    }
}
