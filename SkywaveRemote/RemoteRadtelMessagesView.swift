import SwiftUI

/// Uses the same local contacts/quick texts, explicit review and delivery labels
/// as the direct Kenwood/Radtel composers. The inbox and retries live on the Mac.
@MainActor struct RemoteAPRSMessagesView: View {
    @ObservedObject var model: RemoteAPRSModel
    let prepare: (String, String) -> Void
    let send: () -> Void
    let cancel: (UUID) -> Void
    @State private var recipient = ""
    @State private var text = ""
    @State private var mine = true
    @State private var confirmsRadioSettings = false
    @FocusState private var messageFocused: Bool
    private let composerID = "remote-aprs-message-composer"
    private var validation: String? {
        do {
            _ = try APRSOutboundPacket.message(from: model.state?.callsign ?? "", to: recipient,
                path: model.state?.path ?? "", text: text, identifier: "00001")
            return nil
        } catch { return error.localizedDescription }
    }
    var body: some View {
        ScrollViewReader { scroll in
            Form {
                if let state = model.state, let messaging = state.messageState {
                    Section("Message access · Mac radio") {
                        LabeledContent("My callsign / SSID", value: state.callsign)
                        LabeledContent("Path", value: state.path.isEmpty ? "Direct RF" : state.path)
                        Text(messaging.guidance + " Leaving Through Mac, backgrounding or disconnecting cancels further phone message attempts.").font(.caption).foregroundStyle(.secondary)
                        if let blocker = messaging.messageBlocker { Text(blocker).font(.caption).foregroundStyle(.orange) }
                    }
                    Section("Send a message") {
                        APRSMessageAidsView(library: .shared, recipient: $recipient, text: $text)
                        TextField("Recipient callsign / SSID", text: $recipient).autocorrectionDisabled().textInputAutocapitalization(.characters).id(composerID)
                        TextField("Message · up to 67 ASCII characters", text: $text, axis: .vertical).lineLimit(2...4).focused($messageFocused)
                        Text("\(text.utf8.count)/67").font(.caption)
                        if let validation, !text.isEmpty { Text(validation).font(.caption).foregroundStyle(.secondary) }
                        Button(model.messageBusy ? "Waiting for Mac…" : "Review Message…") {
                            messageFocused = false; confirmsRadioSettings = false; prepare(recipient, text)
                        }.disabled(validation != nil || messaging.messageBlocker != nil || model.messageBusy || model.busy)
                        if let result = model.messageResult { Text(result).font(.callout).textSelection(.enabled) }
                    }
                    Section("Conversations") {
                        Toggle("My messages and bulletins", isOn: $mine)
                        let local = try? APRSAddress(state.callsign).text
                        let partner = try? APRSAddress(recipient).text
                        let rows = messaging.messages.filter { (!mine || $0.source == local || $0.addressee == local || $0.kind == .bulletin) && (recipient.isEmpty || $0.source == partner || $0.addressee == partner) }
                        if !recipient.isEmpty { Button("Show All Conversations") { recipient = "" } }
                        ForEach(rows) { row in
                            VStack(alignment: .leading, spacing: 5) {
                                Text("\(row.source) → \(row.addressee)").bold()
                                Text(row.text).textSelection(.enabled)
                                if let route = row.transmitRoute { Text(route.summary).font(.caption).foregroundStyle(.secondary) }
                                APRSMessageOriginView(record: row)
                                Text(row.direction == .sent ? "\(row.delivery.label) · \(row.attempts) attempts" : "\(row.kind.rawValue.capitalized) · \(row.copies) copies").font(.caption).foregroundStyle(.secondary)
                                if let detail = row.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                                if row.direction == .received, row.kind == .text, (try? APRSOutboundPacket.messageRecipient(row.source)) != nil {
                                    Button("Reply") {
                                        model.cancelReview(); recipient = row.source
                                        withAnimation { scroll.scrollTo(composerID, anchor: .top) }; messageFocused = true
                                    }.buttonStyle(.borderless)
                                        .accessibilityLabel("Reply to \(row.source)")
                                        .accessibilityHint("Opens the composer and keyboard. Review is required before sending.")
                                }
                                if row.delivery == .waiting { Button("Cancel retries") { cancel(row.id) } }
                            }
                        }
                        if rows.isEmpty { Text("Messages appear here as they are heard. The Mac relays its latest 80 message records.").foregroundStyle(.secondary) }
                    }
                } else { Text("The Mac's APRS source changed. Close Messages and check the selected session.") }
            }
            .sheet(item: Binding(get: { model.messagePreview }, set: { if $0 == nil, model.messagePreview != nil { model.cancelReview() } })) { preview in
                NavigationStack {
                    Form {
                        Section("Review RF message") {
                            Text("\(preview.station) → \(preview.recipient)").bold()
                            if let route = preview.route { APRSTransmitRouteView(route: route) }
                            Text(preview.text).textSelection(.enabled)
                            Text(preview.path.isEmpty ? "Direct RF" : preview.path)
                            Text("\(model.state?.receiver ?? "Radio") · Through Mac. Check its APRS frequency, modem, power and antenna. Only a matching peer ACK confirms delivery.").font(.caption)
                            Text(model.state?.messageState?.guidance ?? "").font(.caption)
                            Toggle("I checked the radio settings", isOn: $confirmsRadioSettings)
                            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                                Button("Send Message", action: send)
                                    .disabled(!confirmsRadioSettings || timeline.date >= preview.expiresAt || preview.context != model.state?.messageState?.context)
                                Text("Single-use review, valid for 60 seconds on this connection and station.").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.navigationTitle("Message Preview")
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.cancelReview() } } }
                }
            }
            .onChange(of: recipient) { _, _ in model.cancelReview() }
            .onChange(of: text) { _, _ in model.cancelReview() }
            .onDisappear { model.cancelReview() }
        }
    }
}
