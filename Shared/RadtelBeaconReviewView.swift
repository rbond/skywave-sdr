import SwiftUI

@MainActor struct RadtelBeaconReviewView: View {
    @ObservedObject var receiver: RadtelAPRS
    let preview: RadtelBeaconReview
    @State private var confirmsRadioSettings = false
    var body: some View {
        #if os(iOS)
        NavigationStack {
            ScrollView { content }
                .studioDetailPage("Beacon Preview", symbol: "location.circle", subtitle: "Radtel · \(receiver.transportLabel) KISS")
        }
        #else
        MacAPRSBeaconReviewView(radioLabel: "Radtel RT-950 Pro · \(preview.hardwareIdentity.suffix(6).uppercased()) · \(receiver.transportLabel) KISS",
            radioDetail: "Radio/endpoint identity was verified earlier through Link and selected by you. Current frequency, modem and power are not read over KISS.",
            packet: preview.packet, position: preview.position, expiresAt: preview.expiresAt, deadline: preview.deadline,
            route: preview.route,
            canTransmit: { receiver.beaconBlocker == nil && receiver.beaconPreview?.id == preview.id },
            transmit: { receiver.transmitBeacon(preview.id, confirmsRadioSettings: $0) }, cancel: receiver.cancelBeaconReview)
        #endif
    }
    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Review \(receiver.transportLabel) Beacon").font(.title2)
            if let route = preview.route { APRSTransmitRouteView(route: route) }
            Text("Radtel RT-950 Pro · \(preview.hardwareIdentity.suffix(6).uppercased()) · \(receiver.transportLabel) KISS")
                .font(.headline)
            Text("Radio/endpoint identity was verified earlier through Link and selected by you. Current frequency, modem and power are not read over KISS.")
                .font(.caption).foregroundStyle(.secondary)
            Text(preview.packet.tnc2).font(.body.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if let position = preview.position {
                TimelineView(.periodic(from: .now, by: 1)) { timeline in Text(position.summary(at: timeline.date)).font(.caption) }
            } else { Text("Manual / saved position · GPS freshness is not known.").font(.caption).foregroundStyle(.secondary) }
            if preview.route == nil {
                Text("Path: \(preview.packet.path.isEmpty ? "Direct RF" : preview.packet.path.map(\.text).joined(separator: ","))").font(.caption)
            }
            Toggle("I checked this position and the Radtel’s APRS frequency, modem, power and antenna", isOn: $confirmsRadioSettings)
            Text("This submits one beacon to the radio. Successful \(receiver.transportLabel) submission does not confirm RF transmission or reception by another station. A submission already in progress cannot be recalled.")
                .font(.caption).foregroundStyle(.secondary)
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                let expired = timeline.date >= preview.expiresAt || ContinuousClock.now >= preview.deadline
                Text(expired ? "Review expired · review a new beacon." : "Single-use review · expires at \(preview.expiresAt.formatted(date: .omitted, time: .standard))")
                    .font(.caption).foregroundStyle(expired ? Color.orange : .secondary)
                Button("Transmit Beacon Once") { receiver.transmitBeacon(preview.id, confirmsRadioSettings: confirmsRadioSettings) }
                    .buttonStyle(.borderedProminent)
                    .disabled(expired || !confirmsRadioSettings || receiver.beaconBlocker != nil || receiver.beaconPreview?.id != preview.id)
            }
            Button("Cancel") { receiver.cancelBeaconReview() }
        }.padding(24)
    }
}
