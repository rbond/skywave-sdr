import SwiftUI

/// Both platforms use the same threads over their own Internet archives.
/// The surrounding APRS page remains responsible for scrolling.
@MainActor struct APRSISConversationContent: View {
    @ObservedObject var transmitter: APRSISTransmitController
    @ObservedObject var inbox: APRSMessageInbox
    @ObservedObject var readStatus: APRSISConversationStore
    let localCallsign: String?
    var initialRecipient = ""
    var library: APRSMessageLibrary? = nil
    @Environment(\.scenePhase) private var scenePhase
    @State private var search = ""
    @State private var unreadOnly = false
    @State private var personalOnly = true
    @State private var selectedPeer: String?
    @State private var visibleMessages = 100
    @State private var visibleThreads = 50
    @State private var recipient = ""
    @State private var draft = ""
    @State private var review: APRSISTransmitController.MessageReview?
    @State private var composeIssue: String?
    @FocusState private var messageFocused: Bool
    @State private var showResetOutbox = false
    @State private var showResetReadStatus = false
    @State private var resetIssue: String?

    private var local: String? { APRSISConversationProjection.normalized(localCallsign) }
    private var allThreads: [APRSISConversation] {
        APRSISConversationProjection.conversations(localCallsign: local, incoming: inbox.records, outgoing: transmitter.records)
    }
    private var threads: [APRSISConversation] {
        APRSISConversationProjection.conversations(localCallsign: local, incoming: inbox.records, outgoing: transmitter.records,
            search: search, unreadOnly: unreadOnly, isUnread: { readStatus.unreadCount(in: $0) > 0 })
    }
    private var selected: APRSISConversation? { allThreads.first { $0.peer == selectedPeer } }
    private var unreadTotal: Int { allThreads.reduce(0) { $0 + readStatus.unreadCount(in: $1) } }
    private var recents: [String] { APRSISConversationProjection.recentRecipients(localCallsign: local, outgoing: transmitter.records) }
    private var heardTraffic: [APRSMessageRecord] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return inbox.records.filter { row in
            row.direction == .received && row.receivedVia?.isRF != true
                && row.time.timeIntervalSince1970.isFinite && row.lastHeard.timeIntervalSince1970.isFinite
                && row.text.utf8.count <= 512 && row.source.utf8.count <= 40 && row.addressee.utf8.count <= 40
                && !(local.map { call in APRSISConversationProjection.belongsToConversation(row, localCallsign: call) } ?? false)
                && (query.isEmpty || row.source.localizedCaseInsensitiveContains(query)
                    || row.addressee.localizedCaseInsensitiveContains(query) || row.text.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        APRSMessagesLayout {
            connectionSummary
        } conversations: {
            conversationContent
        } compose: {
            APRSISMessageDraftFields(transmitter: transmitter, recipient: $recipient, text: $draft,
                library: library, issue: composeIssue, focusMessage: $messageFocused, review: prepareMessage)
                .id("aprs-is-inline-message-composer")
        } settings: {
            acknowledgementControls
            recoveryControls
        }
        .fixedSize(horizontal: false, vertical: true)
        .sheet(item: $review) { frozen in
            APRSISMessageReviewScreen(transmitter: transmitter, review: frozen,
                onSubmitted: {
                    review = nil; draft = ""; composeIssue = nil; messageFocused = false
                    selectedPeer = frozen.to; visibleMessages = 100
                }, onCancelled: { review = nil },
                onEdit: { review = nil; composeIssue = nil; messageFocused = true },
                onFailure: { review = nil; composeIssue = $0 })
        }
        .onAppear { if recipient.isEmpty { recipient = initialRecipient } }
        .onDisappear { cancelReview() }
        .onChange(of: local) { _, _ in
            cancelReview(); selectedPeer = nil; search = ""; visibleMessages = 100; visibleThreads = 50
            recipient = ""; draft = ""; composeIssue = nil; personalOnly = true; unreadOnly = false
        }
        .onChange(of: initialRecipient) { _, value in
            if draft.isEmpty { cancelReview(); recipient = value }
        }
        .onChange(of: recipient) { _, _ in cancelReview() }
        .onChange(of: draft) { _, _ in cancelReview() }
        .onChange(of: scenePhase) { _, phase in if phase == .background { cancelReview() } }
        .onChange(of: search) { _, _ in visibleThreads = 50 }
        .onChange(of: unreadOnly) { _, _ in visibleThreads = 50 }
        .onChange(of: selected?.incomingIDs) { _, _ in
            if let selected { readStatus.markRead(selected) }
        }
    }

    private var connectionSummary: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("APRS-IS · Internet", systemImage: "globe.americas")
                .font(.subheadline.weight(.semibold))
            Text("Station: \(local ?? "Not configured")").font(.callout)
            if transmitter.ready { Text("Transmit Ready").font(.caption).foregroundStyle(.green) }
            if let problem = transmitter.transmitProblem { Text(problem).font(.caption).foregroundStyle(.secondary) }
            if let status = transmitter.status { Text(status).font(.caption).foregroundStyle(.secondary) }
            if let issue = transmitter.storageError { Text(issue).font(.caption).foregroundStyle(.orange) }
            if let issue = inbox.storageError { Text(issue).font(.caption).foregroundStyle(.orange) }
            if let issue = readStatus.storageError { Text(issue).font(.caption).foregroundStyle(.orange) }
            if let resetIssue { Text(resetIssue).font(.caption).foregroundStyle(.orange) }
        }
    }
    private var conversationContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let local {
                Text("Station: \(local)").font(.caption).foregroundStyle(.secondary)
                Text("\(unreadTotal) unread \(unreadTotal == 1 ? "message" : "messages")")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Text("Submitted means handed to APRS-IS. Acknowledged means a matching response arrived from the recipient. Cancelling stops further attempts.")
                    .font(.caption).foregroundStyle(.secondary)
                recentRecipients
                if let thread = selected { conversation(thread) } else { threadList }
                if !personalOnly { otherFeedTraffic }
            } else {
                Text("Set an APRS-IS station callsign in Connection & feed to view its saved conversations.")
                    .font(.callout).foregroundStyle(.secondary)
                otherFeedTraffic
            }
        }
    }
    @ViewBuilder private var recoveryControls: some View {
        if transmitter.historyNeedsReset {
            Button("Reset Saved Outbox", systemImage: "trash", role: .destructive) { showResetOutbox = true }
                .buttonStyle(.bordered).labelStyle(.titleAndIcon)
                .confirmationDialog("Reset saved APRS-IS outbox?", isPresented: $showResetOutbox, titleVisibility: .visible) {
                    Button("Reset Outgoing History", role: .destructive) {
                        do { try transmitter.resetOutgoingHistory(); resetIssue = nil }
                        catch { resetIssue = error.localizedDescription }
                    }
                } message: {
                    Text("This replaces unreadable outgoing message history on this device. Received messages, radio history and station settings are kept.")
                }
        }
        if readStatus.needsReset {
            Button("Reset Read Status", role: .destructive) { showResetReadStatus = true }
                .buttonStyle(.bordered)
                .confirmationDialog("Reset conversation read status?", isPresented: $showResetReadStatus, titleVisibility: .visible) {
                    Button("Reset Read Status", role: .destructive) { readStatus.resetReadStatus() }
                } message: {
                    Text("Retained incoming messages will appear unread again. No message or radio history is deleted.")
                }
        }
    }
    @ViewBuilder private var recentRecipients: some View {
        if !recents.isEmpty {
            Menu("Recent Recipients", systemImage: "clock") {
                ForEach(recents, id: \.self) { peer in Button(peer) { reply(to: peer) } }
            }.labelStyle(.titleAndIcon)
        }
    }
    private func prepareMessage() {
        messageFocused = false
        do { review = try transmitter.prepareMessage(to: recipient, text: draft); composeIssue = nil }
        catch { composeIssue = error.localizedDescription }
    }
    private func cancelReview() {
        if let review { transmitter.cancelReview(review) }
        review = nil
    }
    private func reply(to peer: String) {
        cancelReview(); recipient = peer; composeIssue = nil; messageFocused = true
    }
    private var threadList: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Search callsign or message", text: $search).textFieldStyle(.roundedBorder)
                .accessibilityLabel("Search APRS-IS conversations and heard messages")
            Toggle("Unread conversations only", isOn: $unreadOnly)
            Toggle("Messages to my station only", isOn: $personalOnly)
            Button("Mark All Conversations Read") { readStatus.markAllRead(allThreads) }
                .disabled(unreadTotal == 0 || readStatus.needsReset)
            if threads.isEmpty {
                Text(allThreads.isEmpty ? "No conversations for this station yet. Incoming personal messages and reviewed sends appear together here." : "No conversations match these filters.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(Array(threads.prefix(visibleThreads))) { thread in
                Button {
                    selectedPeer = thread.peer; visibleMessages = 100
                    readStatus.markRead(thread)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            Text(thread.peer).font(.subheadline.weight(.semibold))
                            if readStatus.unreadCount(in: thread) > 0 {
                                Text("\(readStatus.unreadCount(in: thread)) unread").font(.caption.weight(.semibold))
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(.tint.opacity(0.15), in: Capsule())
                            }
                            Spacer(minLength: 0)
                        }
                        Text(thread.preview).font(.callout).lineLimit(2)
                        if let latest = thread.messages.last, case .outgoing(let record) = latest.content {
                            Text(record.delivery.label).font(.caption.weight(.semibold))
                                .foregroundStyle(record.delivery == .acknowledged ? Color.green : .secondary)
                        }
                        Text(thread.lastActivity.formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                    .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint("Open this exact callsign and SSID conversation.")
            }
            if threads.count > visibleThreads {
                Button("Show More Conversations") { visibleThreads = min(1_000, visibleThreads + 50) }
            }
        }
    }
    private func conversation(_ thread: APRSISConversation) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button("All Conversations", systemImage: "chevron.left") { selectedPeer = nil; visibleMessages = 100 }
                .labelStyle(.titleAndIcon)
            HStack {
                Text(thread.peer).font(.headline)
                Spacer(minLength: 0)
                Button("Reply", systemImage: "arrowshape.turn.up.left") { reply(to: thread.peer) }
                    .labelStyle(.titleAndIcon).disabled(!transmitter.ready || transmitter.historyNeedsReset)
            }
            Text("Exact station pair: \(thread.localCallsign) ↔ \(thread.peer)")
                .font(.caption).foregroundStyle(.secondary)
            if thread.messages.count > visibleMessages {
                Button("Show Earlier Messages") { visibleMessages = min(1_000, visibleMessages + 100) }
            }
            ForEach(Array(thread.messages.suffix(visibleMessages))) { message in messageRow(message) }
        }
    }
    @ViewBuilder private func messageRow(_ message: APRSISConversationMessage) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            switch message.content {
            case .incoming(let record):
                Text("\(record.source) → \(record.addressee)").font(.caption.weight(.semibold))
                Text(record.text).textSelection(.enabled)
                Text("Received · \(record.time.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
                APRSMessageOriginView(record: record)
                if record.copies > 1 { Text("\(record.copies) matching copies").font(.caption).foregroundStyle(.secondary) }
            case .outgoing(let record):
                Text("\(record.from) → \(record.to)").font(.caption.weight(.semibold))
                Text(record.text).textSelection(.enabled)
                Text(record.delivery.label).font(.subheadline.weight(.semibold))
                    .foregroundStyle(record.delivery == .acknowledged ? Color.green : .secondary)
                Text("\(record.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(record.attempts) \(record.attempts == 1 ? "attempt" : "attempts")")
                    .font(.caption).foregroundStyle(.secondary)
                if let detail = record.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                if record.delivery.isPending {
                    Button("Cancel Further Attempts", role: .destructive) { transmitter.cancelMessage(id: record.id) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
        .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
    }
    private var otherFeedTraffic: some View {
        DisclosureGroup("Other feed traffic · latest 100") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Heard messages for other stations, bulletins, telemetry and acknowledgements stay separate from personal conversations and unread counts.")
                    .font(.caption).foregroundStyle(.secondary)
                if heardTraffic.isEmpty { Text("No matching other feed traffic.").foregroundStyle(.secondary) }
                ForEach(heardTraffic.prefix(100)) { record in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(record.source) → \(record.addressee)").font(.caption.weight(.semibold))
                        Text(record.text).textSelection(.enabled)
                        Text("\(record.kind.rawValue.capitalized) · \(record.lastHeard.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                        APRSMessageOriginView(record: record)
                        if record.kind == .text,
                           let peer = APRSISConversationProjection.replyRecipient(source: record.source, localCallsign: local) {
                            Button("Reply via APRS-IS", systemImage: "arrowshape.turn.up.left") { reply(to: peer) }
                                .labelStyle(.titleAndIcon).disabled(!transmitter.ready || transmitter.historyNeedsReset)
                        }
                    }
                    Divider()
                }
            }.padding(.top, 6)
        }
    }
    private var acknowledgementControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Toggle("Acknowledge messages addressed to this station", isOn: $transmitter.automaticAcknowledgements)
                .disabled(!transmitter.ready)
            Text("Automatic acknowledgements apply to numbered messages for this connected Internet station. They reset when this connection ends.")
                .font(.caption).foregroundStyle(.secondary)
            if let status = transmitter.acknowledgementStatus { Text(status).font(.caption).foregroundStyle(.secondary) }
        }
    }
}
