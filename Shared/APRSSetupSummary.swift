import Foundation

/// Read-only presentation of the app's station draft and existing radio reads.
/// Nil radio fields mean unknown, never values inferred from received traffic.
struct APRSSetupSummary: Codable, Equatable, Sendable {
    let callsign: String
    let path: String
    let transport: String
    let connected: Bool
    let transmitAccess: String
    var band: String? = nil
    var packetMode: String? = nil
    var frequencyHz: UInt64? = nil
    var modem: String? = nil
    var power: String? = nil
    var readAt: Date? = nil
    var settingsSource: String? = nil
    var note = "Radio settings have not been verified on this connection. Check the handheld or use the existing Packet Setup controls."

    var valid: Bool {
        [callsign, path, transport, transmitAccess, band, packetMode, modem, power, settingsSource, note]
            .compactMap { $0 }.allSatisfy { $0.utf8.count <= 1024 }
            && (frequencyHz.map { (100_000...2_000_000_000).contains($0) } ?? true)
            && (readAt?.timeIntervalSince1970.isFinite ?? true)
    }
    var stationText: String {
        (try? APRSAddress(callsign).text) ?? (callsign.isEmpty ? "Not set" : callsign)
    }
    var pathText: String {
        guard let entries = try? APRSOutboundPacket.route(path) else { return path }
        return entries.isEmpty ? "Direct RF · no digipeaters" : entries.map(\.text).joined(separator: ",")
    }
    var stationProblem: String? { APRSOutboundPacket.stationProblem(callsign: callsign, path: path) }
    var frequencyText: String {
        frequencyHz.map { String(format: "%.6f MHz", locale: Locale(identifier: "en_US_POSIX"), Double($0) / 1_000_000) }
            ?? "Not verified"
    }
}
