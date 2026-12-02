import SwiftUI

@MainActor struct RadtelBeaconView: View {
    @ObservedObject var receiver: RadtelAPRS
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Reviewed \(receiver.transportLabel) Beacon").font(.headline)
                Toggle("Enable reviewed beacons", isOn: Binding(get: { receiver.beaconTransmitEnabled }, set: { receiver.setBeaconAccess($0) }))
                    .disabled(!receiver.connected || !receiver.beaconWriteCapable || receiver.beaconRecoveryRequired || receiver.beaconSending)
                if !receiver.beaconWriteCapable {
                    Text("Before starting KISS, enable reviewed beacons or messages for this connection above. Receive-only connections must be stopped and reopened to allow writes.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                APRSBeaconNavigationView(navigation: receiver.navigation,
                    latitude: $receiver.beaconDraft.latitude, longitude: $receiver.beaconDraft.longitude,
                    review: receiver.reviewMovementSession)
                fields.disabled(receiver.beaconSending)
                if let blocker = receiver.beaconBlocker { Text(blocker).font(.caption).foregroundStyle(.orange) }
                Button("Review Beacon…") { receiver.reviewBeacon() }.disabled(receiver.beaconBlocker != nil)
                Text("A manual review sends one report. Movement beaconing needs its own reviewed arm above. Messages and automatic ACKs have separate opt-ins. Check the radio’s APRS frequency, modem and power; KISS cannot read those settings.")
                    .font(.caption).foregroundStyle(.secondary)
                if let result = receiver.beaconResult { Text(result).font(.callout).textSelection(.enabled) }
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
    private var fields: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("My callsign / SSID", text: $receiver.beaconDraft.callsign)
                .disabled(receiver.messageStationLocked)
            TextField("Digipeater path (blank = direct RF)", text: $receiver.beaconDraft.path)
                .disabled(receiver.messageStationLocked)
            TextField("Latitude (north +, south −)", text: $receiver.beaconDraft.latitude)
            TextField("Longitude (east +, west −)", text: $receiver.beaconDraft.longitude)
            Text("Decimal degrees · west longitudes need a minus sign.").font(.caption).foregroundStyle(.secondary)
            Picker("Symbol", selection: $receiver.beaconDraft.symbol) {
                Text("Fixed station").tag("-")
                Text("Vehicle").tag(">")
                Text("Person").tag("[")
            }
            TextField("Comment (optional)", text: $receiver.beaconDraft.comment)
            Text("\(receiver.beaconDraft.comment.utf8.count)/43 ASCII characters").font(.caption).foregroundStyle(.secondary)
        }
    }
}
