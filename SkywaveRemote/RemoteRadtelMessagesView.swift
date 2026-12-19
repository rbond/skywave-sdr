import SwiftUI

/// Phone presentation over the Mac-owned radio inbox and reviewed sender.
@MainActor struct RemoteAPRSMessagesView: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var model: RemoteAPRSModel
    let prepare: (String, String) -> Void
    let send: () -> Void
    let cancel: (UUID) -> Void
    @State private var recipient = ""
    @State private var text = ""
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
    private func policy(for state: RemoteAPRSState) -> String {
        let attempts = state.origin == "kenwoodBluetooth"
            ? "One submission attempt, with up to 120 seconds to receive an APRS acknowledgement."
            : "Up to four attempts at 0/30/90/210 seconds, within a 330-second window."
        return attempts + " Leaving Through Mac, backgrounding or disconnecting cancels further phone message attempts."
    }
    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                if let state = model.state, let messaging = state.messageState {
                    APRSMessagesLayout {
                        Label("Send via \(state.receiver)", systemImage: "desktopcomputer")
                            .fontWeight(studio ? .semibold : nil)
                            .fixedSize(horizontal: false, vertical: studio)
                        LabeledContent("Station", value: state.callsign.isEmpty ? "Not configured on Mac" : state.callsign)
                        LabeledContent("Path", value: state.path.isEmpty ? "Direct RF" : state.path)
                        if let blocker = messaging.messageBlocker {
                            Text(blocker).font(.callout).foregroundStyle(.orange)
                        } else if model.messageBusy || model.busy {
                            Label("Waiting for the Mac", systemImage: "hourglass").foregroundStyle(.secondary)
                        } else {
                            Label("Ready to review messages through Mac", systemImage: "checkmark.circle").foregroundStyle(.green)
                        }
                        Text(policy(for: state)).font(studio ? .footnote : .caption).foregroundStyle(.secondary)
                    } conversations: {
                        let scope: APRSRadioConversationScope = state.radtel.map { .radtel($0.radioID) }
                            ?? (state.origin == "kenwoodBluetooth" ? .bluetooth : .init(id: "kenwood-usb", kinds: [.kenwoodUSB, .usbTNC]))
                        APRSStoredRadioConversationsView(records: messaging.messages, localCallsign: state.callsign,
                            scope: scope, persistenceScope: model.conversationScope.map { $0 + "|" + (state.sentBeaconHistory?.sourceID ?? "source-unavailable") },
                            showsHeading: false, reply: { peer in
                                model.cancelReview(); recipient = peer
                                withAnimation { scroll.scrollTo(composerID, anchor: .top) }
                                messageFocused = true
                            }, cancel: cancel)
                            .id((model.conversationScope ?? "temporary") + "|" + (state.sentBeaconHistory?.sourceID ?? "source-unavailable") + "|" + scope.id)
                        if messaging.messages.isEmpty {
                            Text("Messages appear here as they are heard. The Mac relays its latest 80 message records.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    } compose: {
                        APRSMessageComposerFields(recipient: $recipient, text: $text,
                            canReview: validation == nil && messaging.messageBlocker == nil && !model.messageBusy && !model.busy,
                            problem: text.isEmpty ? nil : validation, focusMessage: $messageFocused) {
                                messageFocused = false; confirmsRadioSettings = false; prepare(recipient, text)
                            }
                            .id(composerID)
                        if let result = model.messageResult { Text(result).font(.callout).textSelection(.enabled) }
                    } settings: {
                        Text("Station, transmit access, automatic acknowledgements and notifications are configured on the Mac for this radio.")
                            .font(.callout).foregroundStyle(.secondary)
                        Text(messaging.guidance).font(.caption).foregroundStyle(.secondary)
                        Text("Check the radio's APRS frequency, modem, power and antenna before confirming a message. Only a matching peer APRS acknowledgement confirms receipt.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.all, studio ? 12 : nil)
                } else {
                    Text("The Mac's APRS source changed. Close Messages and check the selected session.")
                        .padding()
                }
            }
            .studioDetailCanvas(studio)
            .sheet(item: Binding(get: { model.messagePreview }, set: { if $0 == nil, model.messagePreview != nil { model.cancelReview() } })) { preview in
                APRSMessageReviewPage(station: preview.station, recipient: preview.recipient, text: preview.text,
                    routeSummary: preview.route?.summary ?? "RF radio · Through Mac", path: preview.path,
                    policy: reviewPolicy(preview), confirmation: $confirmsRadioSettings,
                    confirmationLabel: "I checked the radio settings",
                    problem: { reviewProblem(preview) }, send: {
                        guard confirmsRadioSettings, reviewProblem(preview) == nil else { return }
                        send()
                    }, cancel: { model.cancelReview() })
            }
            .onChange(of: recipient) { _, _ in model.cancelReview() }
            .onChange(of: text) { _, _ in model.cancelReview() }
            .onDisappear { model.cancelReview() }
        }
    }
    private func reviewPolicy(_ preview: RemoteRadtelMessagePreview) -> String {
        let oneAttempt = preview.route.map { $0.via.kind == .kenwoodBluetooth || $0.via.kind == .bbLink }
            ?? (model.state?.origin == "kenwoodBluetooth")
        return (oneAttempt
            ? "One submission attempt, followed by up to 120 seconds waiting for an APRS acknowledgement."
            : "Sending authorizes up to four bounded attempts; Cancel Further Attempts stops later submissions.")
            + " Check the radio's APRS frequency, modem, power and antenna. This single-use review expires after 60 seconds."
    }
    private func reviewProblem(_ preview: RemoteRadtelMessagePreview) -> String? {
        guard model.messagePreview?.token == preview.token else { return "This review ended or was already used. Review again." }
        guard Date.now < preview.expiresAt else { return "This 60-second review expired. Review again." }
        guard preview.context == model.state?.messageState?.context else {
            return "The Mac's radio, station or connection changed. Review again."
        }
        return model.state?.messageState?.messageBlocker
    }
}
