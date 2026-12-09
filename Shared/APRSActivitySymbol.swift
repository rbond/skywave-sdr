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


/// A local submission badge is deliberately different from received Internet/RF input.
struct APRSSubmittedBeaconMapIcon: View {
    let beacon: APRSSubmittedBeacon
    var isSelected = false
    var throughMac = false
    var body: some View {
        APRSStationMapIcon(symbol: beacon.symbol, isSelected: isSelected)
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: "paperplane.fill").font(.caption2.weight(.semibold))
                    .foregroundStyle(.blue).padding(3)
                    .background(.background, in: Circle()).offset(x: 3, y: 3)
            }
            .accessibilityLabel("\(beacon.source), submitted \(throughMac ? "on Mac" : "here") via APRS-IS, reception not confirmed")
    }
}

struct APRSSubmittedBeaconSummary: View {
    let beacon: APRSSubmittedBeacon
    var throughMac = false
    var showOnMap: (() -> Void)? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("\(beacon.source) · Submitted \(throughMac ? "on Mac" : "here")", systemImage: "paperplane")
                .font(.callout.weight(.semibold))
            Text("\(beacon.submittedAt.formatted(date: .abbreviated, time: .shortened)) · "
                + String(format: "%.5f, %.5f", locale: Locale(identifier: "en_US_POSIX"), beacon.position.latitude, beacon.position.longitude))
                .font(.caption).foregroundStyle(.secondary)
            Text("Saved outgoing position. Reception by another station is not confirmed.")
                .font(.caption).foregroundStyle(.secondary)
            if let showOnMap { Button("Show Submitted Beacon", action: showOnMap) }
        }.fixedSize(horizontal: false, vertical: true)
    }
}
