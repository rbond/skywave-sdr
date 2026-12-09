import SwiftUI

/// A packet row uses only that packet's own position report. Messages/status
/// do not borrow a newer symbol from the station history. Older remote peers
/// without a complete report retain an explicit unavailable symbol.
enum APRSActivitySymbolSource {
    static func symbol(for packet: APRSPacket) -> String? { packet.symbol }
    static func symbol(for packet: RemoteAPRSPacket) -> String? {
        guard packet.valid else { return nil }
        return packet.reportedSymbol ?? packet.dataPacket?.symbol
    }
}

struct APRSActivitySymbol: View {
    let symbol: String?
    var packet = false

    var body: some View {
        APRSStationMapIcon(symbol: symbol, isSelected: false)
            .scaleEffect(0.82).frame(width: 28, height: 28)
            .accessibilityLabel(symbol.flatMap { APRSSymbol(rawValue: $0)?.accessibilityDescription }
                ?? (packet ? "No APRS symbol in this packet" : "APRS symbol not recorded"))
    }
}

/// These are the existing supported outbound choices. Showing their artwork
/// changes no beacon encoding, radio settings or reviewed-send permissions.
struct APRSBeaconSymbolPicker: View {
    @Binding var symbol: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Beacon symbol", selection: $symbol) {
                Text("Fixed station").tag("-")
                Text("Vehicle").tag(">")
                Text("Person").tag("[")
            }
            HStack(spacing: 8) {
                APRSActivitySymbol(symbol: "/" + symbol)
                Text("Reported by your position beacons. Messages use your callsign/SSID; they have no separate symbol.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
