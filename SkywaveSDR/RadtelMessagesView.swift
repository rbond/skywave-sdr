import SwiftUI

/// Reuses the common contacts, quick-message composer, conversations, delivery
/// status and retry controls. Only the Radtel session supplies RF access.
@MainActor struct RadtelMessagesView: View {
    @ObservedObject var receiver: RadtelAPRS
    var initialRecipient = ""
    var library: APRSMessageLibrary? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Enable message sending", isOn: Binding(get: { receiver.messageTransmitEnabled }, set: { receiver.setMessageAccess($0) }))
                .disabled(!receiver.connected || !receiver.beaconWriteCapable || receiver.beaconRecoveryRequired)
            Toggle("Auto-ack numbered messages to my exact callsign / SSID", isOn: Binding(get: { receiver.automaticAcknowledgements }, set: { receiver.setAutomaticAcknowledgements($0) }))
                .disabled(receiver.messageBlocker != nil)
            Text("Check the Radtel’s APRS frequency, modem, power and antenna; KISS cannot read those settings. Message sending and automatic ACKs are separate opt-ins. They may continue while Skywave is in the background with the Mac awake.")
                .font(.caption).foregroundStyle(.secondary)
            if let blocker = receiver.messageBlocker { Text(blocker).font(.caption).foregroundStyle(.orange) }
            if receiver.beaconRecoveryRequired {
                Text(receiver.messageResult ?? "An earlier packet write failed or was interrupted. Stop reception, restart the radio and restore the selected KISS port before acknowledging recovery.")
                    .font(.caption).foregroundStyle(.orange)
                Button("I Restarted the Radio and Restored the KISS Port") { receiver.acknowledgeBeaconRecovery() }
                    .disabled(receiver.active)
            }
            APRSMessageView(inbox: receiver.inbox, callsign: $receiver.beaconDraft.callsign, path: $receiver.beaconDraft.path,
                source: .radtel, settingsLocked: receiver.messageStationLocked,
                transmitBlocker: receiver.messageBlocker, send: receiver.messageSender(),
                initialRecipient: initialRecipient, library: library)
                .frame(minHeight: 520)
        }.textFieldStyle(.roundedBorder).padding(.trailing, 4)
    }
}
