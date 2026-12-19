import SwiftUI

@MainActor struct RadtelBeaconView: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var receiver: RadtelAPRS
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if studio {
                    HStack {
                        MapSelectionTitle(title: "Position Beacon", symbol: "location.circle")
                        Spacer(minLength: 4)
                        StudioStatus(label: receiver.accessLabel, color: receiver.beaconTransmitEnabled ? .orange : .secondary)
                    }
                } else { Text("Position Beacon").font(.headline) }
                APRSTransmitRouteView(route: receiver.transmitRoute).studioDetailPanel(studio, padding: 8)
                Text("Enable APRS transmit in Radtel APRS Map’s connection controls.").font(.caption).foregroundStyle(.secondary)
                APRSStationFields(callsign: $receiver.beaconDraft.callsign, path: $receiver.beaconDraft.path,
                    locked: receiver.messageStationLocked || receiver.beaconSending)
                if !receiver.beaconWriteCapable {
                    Text("Enable APRS transmit in Radtel APRS Map’s connection controls. Receive-only connections must be stopped and reopened to allow writes.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                APRSBeaconNavigationView(navigation: receiver.navigation,
                    latitude: $receiver.beaconDraft.latitude, longitude: $receiver.beaconDraft.longitude,
                    review: receiver.reviewMovementSession)
                APRSBeaconPositionFields(latitude: $receiver.beaconDraft.latitude, longitude: $receiver.beaconDraft.longitude,
                    symbol: $receiver.beaconDraft.symbol, comment: $receiver.beaconDraft.comment)
                    .disabled(receiver.beaconSending)
                APRSBeaconPacketPreview(packet: try? receiver.beaconDraft.packet(messagingCapable: receiver.messageTransmitEnabled))
                    .studioDetailPanel(studio, padding: 8)
                if let blocker = receiver.beaconBlocker { Text(blocker).font(.caption).foregroundStyle(.orange) }
                Button("Review Beacon…") { receiver.reviewBeacon() }.disabled(receiver.beaconBlocker != nil)
                Text("A one-shot review sends one packet. Movement beaconing uses its own reviewed arm and live position source above. Automatic message acknowledgements have a separate opt-in in APRS Tools.")
                    .font(.caption).foregroundStyle(.secondary)
                if let result = receiver.beaconResult { Text(result).font(.callout).textSelection(.enabled) }
                APRSSentBeaconHistoryButton(store: receiver.sentBeaconHistory, currentCallsign: receiver.beaconDraft.callsign)
                if receiver.beaconRecoveryRequired {
                    Button("I Restarted the Radio and Restored the KISS Port") { receiver.acknowledgeBeaconRecovery() }
                        .disabled(receiver.active)
                    Text("Stop reception before acknowledging recovery. A partial transport write may have left a frame in the radio; restarting the radio clears it.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }.textFieldStyle(.roundedBorder).padding(.trailing, 4)
        }
        .onDisappear { receiver.cancelBeaconOperation(preserveMovement: true) }
        .sheet(item: Binding(get: { receiver.beaconPreview }, set: { if $0 == nil { receiver.cancelBeaconReview() } })) { preview in
            RadtelBeaconReviewView(receiver: receiver, preview: preview)
        }
    }
}
