import SwiftUI

/// Presentation only. Each source keeps its own connection, review and sender.
@MainActor struct APRSMessagesLayout<Connection: View, Conversations: View, Compose: View, Settings: View>: View {
    @Environment(\.studioMapDetail) private var studio
    let showsCompose: Bool
    private let connection: Connection
    private let conversations: Conversations
    private let compose: Compose
    private let settings: Settings
    @State private var settingsExpanded = false

    init(showsCompose: Bool = true,
         @ViewBuilder connection: () -> Connection,
         @ViewBuilder conversations: () -> Conversations,
         @ViewBuilder compose: () -> Compose,
         @ViewBuilder settings: () -> Settings) {
        self.showsCompose = showsCompose
        self.connection = connection(); self.conversations = conversations()
        self.compose = compose(); self.settings = settings()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 12 : 16) {
            section("Connection and station", systemImage: "antenna.radiowaves.left.and.right") { connection }
            section("Conversations", systemImage: "bubble.left.and.bubble.right") { conversations }
            if showsCompose { section("Compose", systemImage: "square.and.pencil") { compose } }
            GroupBox {
                DisclosureGroup("Connection-specific settings", isExpanded: $settingsExpanded) {
                    settings.padding(.top, 8)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textFieldStyle(.roundedBorder)
    }

    private func section<Content: View>(_ title: String, systemImage: String,
                                       @ViewBuilder content: () -> Content) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            #if os(macOS)
            if studio {
                Label(title, systemImage: systemImage).font(.headline)
                    .foregroundStyle(StudioDeskColors.highlight).padding(.bottom, 3)
            } else {
                Label(title, systemImage: systemImage).font(.headline)
            }
            #elseif os(iOS)
            Label(title, systemImage: systemImage).font(.headline)
                .foregroundStyle(studio ? PhoneStudio.accent : .primary)
            #else
            Label(title, systemImage: systemImage).font(.headline)
            #endif
        }
    }
}

/// Shared draft fields; validation and Review remain source-owned callbacks.
@MainActor struct APRSMessageComposerFields: View {
    @Binding var recipient: String
    @Binding var text: String
    var library: APRSMessageLibrary? = nil
    var canReview = false
    var problem: String? = nil
    var focusMessage: FocusState<Bool>.Binding? = nil
    let review: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            APRSMessageAidsView(library: library ?? .shared, recipient: $recipient, text: $text)
            VStack(alignment: .leading, spacing: 4) {
                Text("Recipient callsign / SSID").font(.caption).foregroundStyle(.secondary)
                TextField("Recipient callsign / SSID", text: $recipient)
                    #if os(iOS)
                    .autocorrectionDisabled().textInputAutocapitalization(.characters)
                    #endif
                    .accessibilityLabel("APRS message recipient callsign and SSID")
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("Message").font(.caption).foregroundStyle(.secondary)
                messageField
            }
            Text("\(text.utf8.count)/67 printable ASCII characters")
                .font(.caption).foregroundStyle(text.utf8.count > 67 ? Color.orange : .secondary)
            if let problem { Text(problem).font(.caption).foregroundStyle(.orange) }
            Button("Review Message", systemImage: "doc.text.magnifyingglass", action: review)
                .buttonStyle(.borderedProminent).labelStyle(.titleAndIcon).disabled(!canReview)
            Text("Review checks the station, recipient, message and sending route. Sending requires the next confirmation.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .textFieldStyle(.roundedBorder)
        .fixedSize(horizontal: false, vertical: true)
    }
    @ViewBuilder private var messageField: some View {
        if let focusMessage {
            TextField("Message", text: $text, axis: .vertical).lineLimit(3...6)
                .focused(focusMessage).accessibilityLabel("APRS message text")
        } else {
            TextField("Message", text: $text, axis: .vertical).lineLimit(3...6)
                .accessibilityLabel("APRS message text")
        }
    }
}

/// Frozen review presentation. Source callbacks own freshness, single use,
/// permission, routing, cancellation and retry policy.
@MainActor struct APRSMessageReviewPage: View {
    let station: String
    let recipient: String
    let text: String
    let routeSummary: String
    var path: String? = nil
    var packet: String? = nil
    var policy = ""
    var confirmation: Binding<Bool>? = nil
    var confirmationLabel = "I checked the radio settings"
    let problem: @MainActor () -> String?
    let send: @MainActor () -> Void
    let cancel: @MainActor () -> Void
    var edit: (@MainActor () -> Void)? = nil

    var body: some View {
        NavigationStack {
            Form {
                Section("Review message") {
                    Text("\(station) → \(recipient)").font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(routeSummary).font(.subheadline.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    if let path { LabeledContent("Path", value: path.isEmpty ? "Direct RF" : path) }
                    Text(text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    if !policy.isEmpty { Text(policy).font(.caption).foregroundStyle(.secondary) }
                    Text("APRS messages are public. Submission alone does not confirm delivery to the recipient.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let packet {
                        DisclosureGroup("Packet details") {
                            Text(packet).font(.caption.monospaced()).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Section {
                    if let confirmation { Toggle(confirmationLabel, isOn: confirmation) }
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        let issue = problem()
                        VStack(alignment: .leading, spacing: 10) {
                            if let issue { Text(issue).font(.caption).foregroundStyle(.orange) }
                            Button("Send Message", systemImage: "paperplane") {
                                guard problem() == nil, confirmation?.wrappedValue != false else { return }
                                send()
                            }
                            .buttonStyle(.borderedProminent).labelStyle(.titleAndIcon)
                            .disabled(issue != nil || confirmation?.wrappedValue == false)
                        }
                    }
                    if let edit { Button("Edit & Review Again", action: edit) }
                }
            }
            .formStyle(.grouped)
            .studioDetailPage("Review Message", symbol: "paperplane",
                subtitle: "Check the message and route before sending")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: cancel) } }
        }
        #if os(macOS)
        .frame(minWidth: 480, idealWidth: 540, minHeight: 420, idealHeight: 560)
        #endif
    }
}
