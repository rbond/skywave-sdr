import SwiftUI

/// A shared display over a radio's existing inbox/outbox. Composer and cancel
/// closures are supplied by the current screen and retain their original routes.
@MainActor struct APRSRadioConversationsView: View {
    let records: [APRSMessageRecord]
    @ObservedObject var readStatus: APRSRadioConversationStore
    let localCallsign: String?
    let scope: APRSRadioConversationScope
    var showsHeading = true
    var initialPeer = ""
    var reply: ((String) -> Void)? = nil
    var cancel: ((UUID) -> Void)? = nil
    @State private var search = ""
    @State private var unreadOnly = false
    @State private var personalOnly = true
    @State private var selectedThreadID: String?
    @State private var visibleThreads = 50
    @State private var visibleMessages = 100
    @State private var resetReadStatus = false

    private var local: String? { APRSRadioConversationProjection.normalized(localCallsign) }
    private var identity: String { scope.id + "|" + (local ?? "") }
    private var allThreads: [APRSRadioConversation] {
        APRSRadioConversationProjection.conversations(records: records, localCallsign: local, scope: scope)
    }
    private var threads: [APRSRadioConversation] {
        APRSRadioConversationProjection.conversations(records: records, localCallsign: local, scope: scope,
            search: search, unreadOnly: unreadOnly, isUnread: { readStatus.unreadCount(in: $0) > 0 })
    }
    private var selected: APRSRadioConversation? { allThreads.first { $0.id == selectedThreadID } }
    private var unread: Int { allThreads.reduce(0) { $0 + readStatus.unreadCount(in: $1) } }
    private var recents: [String] { APRSRadioConversationProjection.recentRecipients(records: records, localCallsign: local, scope: scope) }
    private var heard: [APRSMessageRecord] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return records.prefix(500).filter { row in
            row.direction == .received && APRSRadioConversationProjection.safe(row) && scope.accepts(row)
                && (local.map { APRSRadioConversationProjection.peer(row, local: $0, scope: scope) == nil } ?? true)
                && (query.isEmpty || row.source.localizedCaseInsensitiveContains(query)
                    || row.addressee.localizedCaseInsensitiveContains(query) || row.text.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsHeading { Text(local.map { "Conversations · " + $0 } ?? "Radio conversations").font(.headline) }
            if let local {
                Text("\(unread) unread \(unread == 1 ? "message" : "messages")")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Text("Submission alone does not confirm reception. Acknowledged means the existing sender matched the recipient's APRS acknowledgement. Cancelling stops further attempts.")
                    .font(.caption).foregroundStyle(.secondary)
                if let thread = selected { conversation(thread) }
                else { threadList(local: local) }
            } else {
                Text("Set your station callsign / SSID to show personal conversations. This source's heard traffic remains available below.")
                    .font(.callout).foregroundStyle(.secondary)
                searchField
            }
            if !personalOnly || local == nil { otherTraffic }
            if let issue = readStatus.storageError { Text(issue).font(.caption).foregroundStyle(.orange) }
            if readStatus.needsReset {
                Button("Reset Read Status", role: .destructive) { resetReadStatus = true }
                    .confirmationDialog("Reset radio conversation read status?", isPresented: $resetReadStatus, titleVisibility: .visible) {
                        Button("Reset Read Status", role: .destructive) { readStatus.resetReadStatus() }
                    } message: {
                        Text("Retained incoming messages will appear unread again. Messages, radio history and sending settings are kept.")
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { selectInitialPeer() }
        .onChange(of: initialPeer) { _, _ in selectInitialPeer() }
        .onChange(of: identity) { _, _ in
            selectedThreadID = nil; search = ""; personalOnly = true; unreadOnly = false
            visibleThreads = 50; visibleMessages = 100
        }
        .onChange(of: search) { _, _ in visibleThreads = 50 }
        .onChange(of: unreadOnly) { _, _ in visibleThreads = 50 }
        .onChange(of: selected?.incomingIDs) { _, _ in if let selected { readStatus.markRead(selected) } }
    }
    private var searchField: some View {
        TextField("Search callsign or message", text: $search).textFieldStyle(.roundedBorder)
            .accessibilityLabel("Search radio conversations and heard messages")
    }
    private func threadList(local: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            searchField
            Toggle("Unread conversations only", isOn: $unreadOnly)
            Toggle("Messages to my station only", isOn: $personalOnly)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { markAllButton; recentMenu }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 8) { markAllButton; recentMenu }
            }
            if threads.isEmpty {
                Text(allThreads.isEmpty ? "No personal conversations for this station yet." : "No conversations match these filters.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(Array(threads.prefix(visibleThreads))) { thread in
                Button { open(thread) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            Text(thread.peer).font(.subheadline.weight(.semibold))
                            if readStatus.unreadCount(in: thread) > 0 {
                                Text("\(readStatus.unreadCount(in: thread)) unread").font(.caption.weight(.semibold))
                                    .padding(.horizontal, 6).padding(.vertical, 2).background(.tint.opacity(0.15), in: Capsule())
                            }
                            Spacer(minLength: 0)
                        }
                        if scope.radioID == nil, let radioID = thread.messages.first.flatMap({ $0.transmitRoute?.via.radioID ?? $0.receivedVia?.radioID }) {
                            Text("Saved radio · " + radioID.uuidString.prefix(8)).font(.caption).foregroundStyle(.secondary)
                        } else if thread.scope.hasSuffix(":unknown") {
                            Text("Saved messages · radio identity unavailable").font(.caption).foregroundStyle(.secondary)
                        }
                        Text(thread.preview).font(.callout).lineLimit(2)
                        if let latest = thread.messages.last, latest.direction == .sent {
                            Text(deliveryLabel(latest)).font(.caption.weight(.semibold))
                                .foregroundStyle(latest.delivery == .acknowledged ? Color.green : .secondary)
                        }
                        Text(thread.lastActivity.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                    .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityHint("Open this exact callsign and SSID conversation.")
            }
            if threads.count > visibleThreads { Button("Show More Conversations") { visibleThreads = min(500, visibleThreads + 50) } }
        }
    }
    private var markAllButton: some View {
        Button("Mark All Conversations Read") { readStatus.markRead(allThreads, refreshExisting: true) }
            .disabled(unread == 0 || readStatus.needsReset)
    }
    @ViewBuilder private var recentMenu: some View {
        if !recents.isEmpty {
            Menu("Recent Recipients", systemImage: "clock") {
                ForEach(recents, id: \.self) { peer in Button(peer) { if let thread = allThreads.first(where: { $0.peer == peer }) { open(thread) }; reply?(peer) } }
            }.labelStyle(.titleAndIcon)
        }
    }
    private func conversation(_ thread: APRSRadioConversation) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button("All Conversations", systemImage: "chevron.left") { selectedThreadID = nil; visibleMessages = 100 }
                .labelStyle(.titleAndIcon)
            HStack {
                Text(thread.peer).font(.headline)
                Spacer(minLength: 0)
                if let reply { Button("Reply", systemImage: "arrowshape.turn.up.left") { reply(thread.peer) }.labelStyle(.titleAndIcon) }
            }
            Text("Exact station pair: \(thread.localCallsign) ↔ \(thread.peer)").font(.caption).foregroundStyle(.secondary)
            if thread.messages.count > visibleMessages { Button("Show Earlier Messages") { visibleMessages = min(500, visibleMessages + 100) } }
            ForEach(Array(thread.messages.suffix(visibleMessages))) { record in recordRow(record) }
        }
    }
    private func recordRow(_ row: APRSMessageRecord) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("\(row.source) → \(row.addressee)").font(.caption.weight(.semibold))
            Text(row.text).textSelection(.enabled)
            if row.direction == .sent {
                Text(deliveryLabel(row)).font(.subheadline.weight(.semibold))
                    .foregroundStyle(row.delivery == .acknowledged ? Color.green : .secondary)
                Text("\(row.time.formatted(date: .abbreviated, time: .shortened)) · \(row.attempts) \(row.attempts == 1 ? "attempt" : "attempts")")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Received · \(row.time.formatted(date: .abbreviated, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                if row.kind != .text { Text(row.kind.rawValue.capitalized).font(.caption).foregroundStyle(.secondary) }
                if row.copies > 1 { Text("\(row.copies) matching copies").font(.caption).foregroundStyle(.secondary) }
            }
            if let route = row.transmitRoute { Text(route.summary).font(.caption).foregroundStyle(.secondary) }
            APRSMessageOriginView(record: row)
            if let detail = row.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            if row.direction == .sent, row.delivery == .waiting, let cancel {
                Button("Cancel Further Attempts", role: .destructive) { cancel(row.id) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(10)
        .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 8))
    }
    private var otherTraffic: some View {
        DisclosureGroup("Other heard traffic · latest 100") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Messages for other stations, groups, bulletins, telemetry and acknowledgements stay separate from personal conversations and unread counts.")
                    .font(.caption).foregroundStyle(.secondary)
                if heard.isEmpty { Text("No matching other heard traffic.").foregroundStyle(.secondary) }
                ForEach(Array(heard.prefix(100))) { row in
                    recordRow(row)
                    if row.kind == .text, let source = APRSRadioConversationProjection.normalized(row.source),
                       source != local, APRSRadioConversationProjection.individual(source), let reply {
                        Button("Reply to \(source)") { reply(source) }.buttonStyle(.borderless)
                    }
                }
            }.padding(.top, 6)
        }
    }
    private func deliveryLabel(_ row: APRSMessageRecord) -> String {
        row.delivery == .waiting ? "Queued / awaiting acknowledgement" : row.delivery.label
    }
    private func open(_ thread: APRSRadioConversation) {
        selectedThreadID = thread.id; visibleMessages = 100; readStatus.markRead(thread)
    }
    private func selectInitialPeer() {
        guard let peer = APRSRadioConversationProjection.normalized(initialPeer),
              let thread = allThreads.first(where: { $0.peer == peer }) else { return }
        open(thread)
    }
}

/// A remote viewer keeps its own read markers; it never changes the Mac's inbox.
@MainActor struct APRSStoredRadioConversationsView: View {
    let records: [APRSMessageRecord]
    let localCallsign: String
    let scope: APRSRadioConversationScope
    let showsHeading: Bool
    let reply: ((String) -> Void)?
    let cancel: ((UUID) -> Void)?
    @StateObject private var readStatus: APRSRadioConversationStore
    init(records: [APRSMessageRecord], localCallsign: String, scope: APRSRadioConversationScope, persistenceScope: String?, showsHeading: Bool = true,
         reply: ((String) -> Void)?, cancel: ((UUID) -> Void)?) {
        self.records = records; self.localCallsign = localCallsign; self.scope = scope; self.showsHeading = showsHeading; self.reply = reply; self.cancel = cancel
        _readStatus = StateObject(wrappedValue: APRSRadioConversationStore(preferences: persistenceScope == nil ? nil : .standard,
            key: "radioConversationRead:" + (persistenceScope ?? "temporary") + ".v1"))
    }
    var body: some View {
        APRSRadioConversationsView(records: records, readStatus: readStatus, localCallsign: localCallsign,
            scope: scope, showsHeading: showsHeading, reply: reply, cancel: cancel)
    }
}
