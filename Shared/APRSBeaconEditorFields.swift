#if os(macOS)
import SwiftUI

struct APRSBeaconPositionFields: View {
    @Binding var latitude: String
    @Binding var longitude: String
    @Binding var symbol: String
    @Binding var comment: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Latitude (decimal degrees)").font(.caption)
            TextField("Latitude (north +, south −)", text: $latitude)
            Text("Longitude (decimal degrees)").font(.caption)
            TextField("Longitude (east +, west −)", text: $longitude)
            Text("North/east: positive · South/west: negative").font(.caption).foregroundStyle(.secondary)
            APRSBeaconSymbolPicker(symbol: $symbol)
            TextField("Comment (optional)", text: $comment, axis: .vertical).lineLimit(2...3)
            Text("\(comment.utf8.count)/43 ASCII characters").font(.caption).foregroundStyle(.secondary)
        }.textFieldStyle(.roundedBorder)
    }
}

struct APRSBeaconPacketPreview: View {
    @Environment(\.studioMapDetail) private var studio
    var packet: APRSOutboundPacket?
    var body: some View {
        if let packet {
            VStack(alignment: .leading, spacing: 4) {
                Text("Packet preview").font(.caption.bold())
                Text(packet.tnc2).font(.caption.monospaced()).textSelection(.enabled)
            }
            .studioDetailPanel(studio, padding: 8)
        }
    }
}

@MainActor struct MacAPRSBeaconReviewView: View {
    @Environment(\.studioMapDetail) private var studio
    var radioLabel: String
    var radioDetail: String
    var packet: APRSOutboundPacket
    var position: APRSPositionFix?
    var expiresAt: Date
    var deadline: ContinuousClock.Instant? = nil
    var route: APRSTransmitRoute? = nil
    var canTransmit: () -> Bool
    var transmit: (Bool) -> Void
    var cancel: () -> Void
    @State private var confirmed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if studio {
                StudioDetailHeader(title: "Review Beacon", symbol: "location.circle", subtitle: radioLabel)
            } else {
                Text("Review Beacon").font(.title2)
                Text(radioLabel).font(.headline)
            }
            if let route { APRSTransmitRouteView(route: route) }
            Text(radioDetail).font(.caption).foregroundStyle(.secondary)
            Text(packet.tnc2).font(.body.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .studioDetailPanel(studio)
            if let position {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in Text(position.summary(at: timeline.date)).font(.caption) }
            } else { Text("Manual / saved position · GPS freshness is not known.").font(.caption).foregroundStyle(.secondary) }
            if route == nil {
                Text("Path: \(packet.path.isEmpty ? "Direct RF" : packet.path.map(\.text).joined(separator: ","))").font(.caption)
            }
            Toggle("I checked this position and the radio’s APRS frequency, modem, power, path and antenna", isOn: $confirmed)
            Text("This submits one beacon to the radio. Successful transport submission does not confirm RF transmission or reception by another station. A submission already in progress cannot be recalled.")
                .font(.caption).foregroundStyle(.secondary)
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                let expired = timeline.date >= expiresAt || (deadline.map { ContinuousClock.now >= $0 } ?? false)
                Text(expired ? "Review expired · review a new beacon." : "Single-use review · expires at \(expiresAt.formatted(date: .omitted, time: .standard))")
                    .font(.caption).foregroundStyle(expired ? Color.orange : .secondary)
                Button("Transmit Beacon Once") { transmit(confirmed) }
                    .buttonStyle(.borderedProminent)
                    .disabled(!confirmed || expired || !canTransmit())
            }
            Button("Cancel", action: cancel)
        }.padding(24).frame(width: 520).studioDetailCanvas(studio)
    }
}
#endif
