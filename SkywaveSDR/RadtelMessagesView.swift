import SwiftUI

/// Reuses the common contacts, quick-message composer, conversations, delivery
/// status and retry controls. Only the Radtel session supplies RF access.
@MainActor struct RadtelMessagesView: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var receiver: RadtelAPRS
    var initialRecipient = ""
    var library: APRSMessageLibrary? = nil
    var additionalSettings: AnyView? = nil
    var body: some View {
        APRSMessageView(inbox: receiver.inbox, callsign: $receiver.beaconDraft.callsign, path: $receiver.beaconDraft.path,
            source: .radtel, settingsLocked: receiver.messageStationLocked,
            transmitBlocker: receiver.messageBlocker, send: receiver.messageSender(), transmitRoute: receiver.transmitRoute,
            initialRecipient: initialRecipient, library: library, conversationScope: .radtel(receiver.radioID),
            sourceSettings: AnyView(settings), authorizationID: receiver.messageAccessID.uuidString)
            .padding(.trailing, 4)
    }
    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let additionalSettings { additionalSettings }
            if studio { MapSelectionTitle(title: "Radtel acknowledgements", symbol: "envelope.badge") }
            Toggle("Auto-ack numbered messages to my exact callsign / SSID", isOn: Binding(get: { receiver.automaticAcknowledgements }, set: { receiver.setAutomaticAcknowledgements($0) }))
                .disabled(receiver.messageBlocker != nil)
            Text("Enable APRS transmit in Radtel APRS Map’s connection controls to send beacons and messages. Automatic ACKs have their own opt-in. Check the Radtel’s APRS frequency, modem, power and antenna; KISS cannot read those settings. Messages may continue while Skywave is in the background with the Mac awake.")
                .font(.caption).foregroundStyle(.secondary)
            if let blocker = receiver.messageBlocker { Text(blocker).font(.caption).foregroundStyle(.orange) }
            if receiver.beaconRecoveryRequired {
                Text(receiver.messageResult ?? "An earlier packet write failed or was interrupted. Stop reception, restart the radio and restore the selected KISS port before acknowledging recovery.")
                    .font(.caption).foregroundStyle(.orange)
                Button("I Restarted the Radio and Restored the KISS Port") { receiver.acknowledgeBeaconRecovery() }
                    .disabled(receiver.active)
            }
        }.textFieldStyle(.roundedBorder).studioDetailPanel(studio).padding(.trailing, 4)
    }
}
