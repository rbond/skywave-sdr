import SwiftUI

/// Phone-native review over the existing Radtel inbox and sender.
@MainActor struct RadtelPhoneMessagesView: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var receiver: RadtelAPRS
    @ObservedObject private var inbox: APRSMessageInbox
    @ObservedObject private var tools: APRSLocalToolsStore
    @Binding var recipient: String
    @State private var text = ""
    @State private var error: String?
    @State private var review: Review?
    @State private var consumedReview: UUID?
    @FocusState private var messageFocused: Bool
    private let composerID = "radtel-phone-message-composer"
    private let policy = "Up to four attempts at 0/30/90/210 seconds, within a 330-second window. A matching peer APRS acknowledgement confirms receipt. Leaving the foreground cancels further attempts."
    private struct Review: Identifiable {
        let id = UUID()
        let draft: APRSMessageDraft
        let station: String
        let path: String
        let route: APRSTransmitRoute?
        let connection: UUID?
        let access: UUID
        let deadline = ContinuousClock.now.advanced(by: .seconds(60))
    }
    init(receiver: RadtelAPRS, recipient: Binding<String>) {
        self.receiver = receiver; inbox = receiver.inbox; tools = receiver.tools; _recipient = recipient
    }
    private var validation: String? {
        do { _ = try APRSOutboundPacket.message(from: receiver.beaconDraft.callsign, to: recipient, path: receiver.beaconDraft.path, text: text, identifier: "00001"); return nil }
        catch { return error.localizedDescription }
    }
    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                APRSMessagesLayout {
                    APRSTransmitRouteView(route: receiver.transmitRoute)
                        .padding(.vertical, studio ? 3 : 0)
                    LabeledContent("Station", value: receiver.beaconDraft.callsign.isEmpty ? "Not configured" : receiver.beaconDraft.callsign)
                        .fontWeight(studio ? .semibold : nil)
                    LabeledContent("Path", value: receiver.beaconDraft.path.isEmpty ? "Direct RF" : receiver.beaconDraft.path)
                    if let blocker = receiver.messageBlocker {
                        Text(blocker).font(.callout).foregroundStyle(.orange)
                    } else {
                        Label("Ready to review messages", systemImage: "checkmark.circle").foregroundStyle(.green)
                    }
                    Text(policy).font(studio ? .footnote : .caption).foregroundStyle(.secondary)
                } conversations: {
                    APRSRadioConversationsView(records: inbox.records, readStatus: inbox.conversations,
                        localCallsign: receiver.beaconDraft.callsign, scope: .radtel(receiver.radioID), showsHeading: false,
                        initialPeer: recipient, reply: { peer in
                            review = nil; error = nil; recipient = peer
                            withAnimation { scroll.scrollTo(composerID, anchor: .top) }
                            messageFocused = true
                        }, cancel: { inbox.cancel($0) })
                    if !inbox.acknowledgementStatus.isEmpty { Text(inbox.acknowledgementStatus).font(.caption) }
                    if let issue = inbox.storageError { Text(issue).foregroundStyle(.orange) }
                } compose: {
                    APRSMessageComposerFields(recipient: $recipient, text: $text,
                        canReview: receiver.messageBlocker == nil && validation == nil,
                        problem: text.isEmpty ? nil : validation, focusMessage: $messageFocused) {
                            do {
                                review = Review(draft: try .init(recipient: recipient, text: text),
                                    station: receiver.beaconDraft.callsign, path: receiver.beaconDraft.path,
                                    route: receiver.transmitRoute, connection: receiver.connectionID, access: receiver.messageAccessID)
                                error = nil
                            } catch { self.error = error.localizedDescription }
                        }
                        .id(composerID)
                    if let error { Text(error).foregroundStyle(.orange) }
                } settings: {
                    Toggle("Enable message sending", isOn: Binding(get: { receiver.messageTransmitEnabled }, set: { receiver.setMessageAccess($0) }))
                        .disabled(!receiver.connected || !receiver.beaconWriteCapable || receiver.beaconRecoveryRequired)
                    Toggle("Automatically acknowledge messages to me", isOn: Binding(get: { receiver.automaticAcknowledgements }, set: { receiver.setAutomaticAcknowledgements($0) }))
                        .disabled(receiver.messageBlocker != nil)
                    Toggle("Notify for new messages to my callsign", isOn: Binding(get: { tools.messageNotifications }, set: { enabled in Task { await tools.setMessageNotifications(enabled) } }))
                    if let notice = tools.notificationNotice { Text(notice).font(.caption).foregroundStyle(.orange) }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("My callsign / SSID").font(.caption).foregroundStyle(.secondary)
                        TextField("My callsign / SSID", text: $receiver.beaconDraft.callsign)
                            .autocorrectionDisabled().textInputAutocapitalization(.characters)
                        Text("Path · blank for direct RF").font(.caption).foregroundStyle(.secondary)
                        TextField("Path · blank for direct RF", text: $receiver.beaconDraft.path)
                            .autocorrectionDisabled().textInputAutocapitalization(.characters)
                    }.disabled(receiver.messageStationLocked)
                    Text("ACKs are short RF replies to numbered messages addressed to your exact callsign/SSID. Backgrounding cancels retries and disables transmit/ACK access; reception continues. Re-enable access explicitly when returning.")
                        .font(.caption).foregroundStyle(.secondary)
                    RadtelPhoneRecoveryView(receiver: receiver)
                }
                .padding(.all, studio ? 12 : nil)
            }
            .studioDetailCanvas(studio)
            .sheet(item: $review) { frozen in
                APRSMessageReviewPage(station: frozen.station, recipient: frozen.draft.recipient, text: frozen.draft.text,
                    routeSummary: frozen.route?.summary ?? "Radtel · direct Bluetooth KISS", path: frozen.path,
                    policy: "Check the Radtel's APRS frequency, modem, power and antenna. Sending authorizes up to four bounded attempts; Cancel Further Attempts stops later submissions. This single-use review expires after 60 seconds.",
                    problem: { reviewProblem(frozen) }, send: { submit(frozen) }, cancel: { review = nil })
            }
            .onChange(of: recipient) { _, _ in review = nil }
            .onChange(of: text) { _, _ in review = nil }
            .onChange(of: receiver.connectionID) { _, _ in review = nil }
            .onChange(of: receiver.messageAccessID) { _, _ in review = nil }
            .onChange(of: receiver.foreground) { _, value in if !value { review = nil } }
            .onDisappear { review = nil }
        }
    }
    private func reviewProblem(_ frozen: Review) -> String? {
        if consumedReview == frozen.id { return "This review was already used. Review again before sending another message." }
        guard ContinuousClock.now < frozen.deadline else { return "This 60-second review expired. Review again." }
        guard frozen.connection == receiver.connectionID, frozen.access == receiver.messageAccessID else {
            return "The connection or transmit access changed. Review again."
        }
        guard frozen.route == receiver.transmitRoute, frozen.station == receiver.beaconDraft.callsign,
              frozen.path == receiver.beaconDraft.path else { return "The station or sending route changed. Review again." }
        return receiver.messageBlocker
    }
    private func submit(_ frozen: Review) {
        guard reviewProblem(frozen) == nil, let sender = receiver.messageSender() else { return }
        consumedReview = frozen.id; review = nil
        do {
            try inbox.sendMessage(from: frozen.station, to: frozen.draft.recipient, path: frozen.path,
                text: frozen.draft.text, route: frozen.route, send: sender)
            text = ""; error = nil
        } catch { self.error = error.localizedDescription }
    }
}
