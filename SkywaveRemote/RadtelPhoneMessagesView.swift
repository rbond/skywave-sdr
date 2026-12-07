import SwiftUI

/// Phone-native composer over the same shared contacts/library, inbox and
/// Radtel sender used on Mac. Selection prepares a draft; Review freezes it.
@MainActor struct RadtelPhoneMessagesView: View {
    @ObservedObject var receiver: RadtelAPRS
    @ObservedObject private var inbox: APRSMessageInbox
    @ObservedObject private var tools: APRSLocalToolsStore
    @Binding var recipient: String
    @State private var text = ""
    @State private var mine = true
    @State private var error: String?
    @State private var review: Review?
    @State private var consumedReview: UUID?
    @FocusState private var messageFocused: Bool
    private let composerID = "radtel-phone-message-composer"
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
    init(receiver: RadtelAPRS, recipient: Binding<String>) { self.receiver = receiver; inbox = receiver.inbox; tools = receiver.tools; _recipient = recipient }
    private var local: String? { try? APRSAddress(receiver.beaconDraft.callsign).text }
    private var partner: String? { try? APRSAddress(recipient).text }
    private var validation: String? {
        do { _ = try APRSOutboundPacket.message(from: receiver.beaconDraft.callsign, to: recipient, path: receiver.beaconDraft.path, text: text, identifier: "00001"); return nil }
        catch { return error.localizedDescription }
    }
    private var shown: [APRSMessageRecord] {
        inbox.records.filter { (!mine || $0.source == local || $0.addressee == local || $0.kind == .bulletin) && (recipient.isEmpty || $0.source == partner || $0.addressee == partner) }
    }
    var body: some View {
        ScrollViewReader { scroll in
            Form {
                Section("Message access") {
                    Toggle("Enable message sending", isOn: Binding(get: { receiver.messageTransmitEnabled }, set: { receiver.setMessageAccess($0) }))
                        .disabled(!receiver.connected || !receiver.beaconWriteCapable || receiver.beaconRecoveryRequired)
                    Toggle("Automatically acknowledge messages to me", isOn: Binding(get: { receiver.automaticAcknowledgements }, set: receiver.setAutomaticAcknowledgements))
                        .disabled(receiver.messageBlocker != nil)
                    Toggle("Notify for new messages to my callsign", isOn: Binding(get: { tools.messageNotifications }, set: { enabled in Task { await tools.setMessageNotifications(enabled) } }))
                    if let notice = tools.notificationNotice { Text(notice).font(.caption).foregroundStyle(.orange) }
                    TextField("My callsign / SSID", text: $receiver.beaconDraft.callsign).autocorrectionDisabled().textInputAutocapitalization(.characters).disabled(receiver.messageStationLocked)
                    TextField("Path · blank for direct RF", text: $receiver.beaconDraft.path).autocorrectionDisabled().textInputAutocapitalization(.characters).disabled(receiver.messageStationLocked)
                    Text("ACKs are short RF replies to numbered messages addressed to your exact callsign/SSID. Backgrounding cancels retries and disables transmit/ACK access; reception continues. Re-enable access explicitly when returning.").font(.caption).foregroundStyle(.secondary)
                    if let blocker = receiver.messageBlocker { Text(blocker).font(.caption).foregroundStyle(.orange) }
                    RadtelPhoneRecoveryView(receiver: receiver)
                }
                Section("Send a message") {
                    APRSTransmitRouteView(route: receiver.transmitRoute)
                    APRSMessageAidsView(library: .shared, recipient: $recipient, text: $text)
                    TextField("Recipient callsign / SSID", text: $recipient).autocorrectionDisabled().textInputAutocapitalization(.characters)
                        .id(composerID)
                    TextField("Message · up to 67 ASCII characters", text: $text, axis: .vertical).lineLimit(2...4)
                        .focused($messageFocused)
                    Text("\(text.utf8.count)/67").font(.caption)
                    if let validation, !text.isEmpty { Text(validation).font(.caption).foregroundStyle(.secondary) }
                    Button("Review Message…") {
                        do {
                            review = Review(draft: try .init(recipient: recipient, text: text), station: receiver.beaconDraft.callsign, path: receiver.beaconDraft.path, route: receiver.transmitRoute, connection: receiver.connectionID, access: receiver.messageAccessID)
                            error = nil
                        } catch { self.error = error.localizedDescription }
                    }.disabled(receiver.messageBlocker != nil || validation != nil)
                    Text("Up to four attempts at 0/30/90/210 seconds, within a 330-second window. Cancel retries from the message row. Bluetooth submission alone does not confirm delivery; a matching peer APRS ACK does.").font(.caption).foregroundStyle(.secondary)
                    if let error { Text(error).foregroundStyle(.orange) }
                }
                Section("Conversations") {
                    Toggle("My messages and bulletins", isOn: $mine)
                    if !recipient.isEmpty { Button("Show All Conversations") { recipient = "" } }
                    ForEach(shown.prefix(200)) { record in
                        VStack(alignment: .leading, spacing: 5) {
                            Text("\(record.source) → \(record.addressee)").bold()
                            Text(record.text).textSelection(.enabled)
                            if let route = record.transmitRoute { Text(route.summary).font(.caption).foregroundStyle(.secondary) }
                            APRSMessageOriginView(record: record)
                            Text(record.direction == .sent ? "\(record.delivery.label) · \(record.attempts) attempts" : "\(record.kind.rawValue.capitalized) · \(record.copies) copies").font(.caption).foregroundStyle(.secondary)
                            if let detail = record.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                            if record.direction == .received && record.kind == .text,
                               (try? APRSOutboundPacket.messageRecipient(record.source)) != nil {
                                Button("Reply") {
                                    review = nil; error = nil
                                    recipient = record.source
                                    withAnimation { scroll.scrollTo(composerID, anchor: .top) }
                                    messageFocused = true
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Reply to \(record.source)")
                                .accessibilityHint("Opens the message composer and keyboard. Review is required before sending.")
                            }
                            if record.delivery == .waiting { Button("Cancel retries") { inbox.cancel(record.id) } }
                        }
                    }
                    if shown.isEmpty { Text("Messages appear here as they are heard.").foregroundStyle(.secondary) }
                    if !inbox.acknowledgementStatus.isEmpty { Text(inbox.acknowledgementStatus).font(.caption) }
                    if let issue = inbox.storageError { Text(issue).foregroundStyle(.orange) }
                }
            }
            .sheet(item: $review) { frozen in
                NavigationStack {
                    Form {
                        Section("Review RF message") {
                            Text("\(frozen.station) → \(frozen.draft.recipient)").bold()
                            APRSTransmitRouteView(route: frozen.route)
                            Text(frozen.draft.text).textSelection(.enabled)
                            if frozen.route == nil { Text(frozen.path.isEmpty ? "Direct RF" : frozen.path) }
                            Text("Radtel · direct Bluetooth KISS. Check its APRS frequency, modem, power and antenna. Sending arms up to four bounded attempts; Cancel retries stops further submissions.").font(.caption)
                            TimelineView(.periodic(from: .now, by: 1)) { _ in
                                Button("Send Message") {
                                    guard valid(frozen), let sender = receiver.messageSender() else { return }
                                    consumedReview = frozen.id
                                    review = nil
                                    do { try inbox.sendMessage(from: frozen.station, to: frozen.draft.recipient, path: frozen.path, text: frozen.draft.text, route: frozen.route, send: sender); text = ""; error = nil }
                                    catch { self.error = error.localizedDescription }
                                }.disabled(!valid(frozen))
                            }
                            Text("Single-use review, valid for 60 seconds on this connection and station.").font(.caption).foregroundStyle(.secondary)
                        }
                    }.navigationTitle("Message Preview").toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { review = nil } } }
                }
            }
            .onChange(of: recipient) { _, _ in review = nil }
            .onChange(of: text) { _, _ in review = nil }
            .onChange(of: receiver.connectionID) { _, _ in review = nil }
            .onChange(of: receiver.messageAccessID) { _, _ in review = nil }
            .onChange(of: receiver.foreground) { _, value in if !value { review = nil } }
            .onDisappear { review = nil }
        }
    }
    private func valid(_ frozen: Review) -> Bool {
        consumedReview != frozen.id && receiver.messageBlocker == nil && frozen.route == receiver.transmitRoute && frozen.connection == receiver.connectionID && frozen.access == receiver.messageAccessID && frozen.station == receiver.beaconDraft.callsign && frozen.path == receiver.beaconDraft.path && ContinuousClock.now < frozen.deadline
    }
}
