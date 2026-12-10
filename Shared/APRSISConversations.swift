import Combine
import Foundation

/// A display projection over the Internet inbox and existing, authoritative outbox.
/// It never receives packets, sends replies, or changes delivery state.
struct APRSISConversationMessage: Identifiable, Sendable {
    enum Content: Sendable {
        case incoming(APRSMessageRecord)
        case outgoing(APRSISOutgoingMessage)
    }
    let content: Content
    var id: String {
        switch content { case .incoming(let record): "received:" + record.id.uuidString; case .outgoing(let record): "sent:" + record.id.uuidString }
    }
    var time: Date {
        switch content { case .incoming(let record): record.time; case .outgoing(let record): record.createdAt }
    }
    var text: String {
        switch content { case .incoming(let record): record.text; case .outgoing(let record): record.text }
    }
    var incomingID: UUID? {
        if case .incoming(let record) = content { record.id } else { nil }
    }
}

struct APRSISConversation: Identifiable, Sendable {
    let localCallsign: String
    let peer: String
    let messages: [APRSISConversationMessage]
    var id: String { localCallsign + "|" + peer }
    var incomingIDs: Set<UUID> { Set(messages.compactMap(\.incomingID)) }
    var lastActivity: Date { messages.last?.time ?? .distantPast }
    var preview: String { messages.last?.text ?? "" }
}

enum APRSISConversationProjection {
    static func normalized(_ value: String?) -> String? {
        value.flatMap { try? APRSISCallsign.normalized($0) }
    }
    private static func individual(_ call: String) -> Bool {
        !["ALL", "CQ", "QST", "BEACON", "ID"].contains(call) && !call.hasPrefix("BLN")
    }
    static func replyRecipient(source: String, localCallsign: String?) -> String? {
        guard let local = normalized(localCallsign), let peer = normalized(source), peer != local, individual(peer) else { return nil }
        return peer
    }
    static func belongsToConversation(_ record: APRSMessageRecord, localCallsign: String) -> Bool {
        guard let local = normalized(localCallsign), record.direction == .received, record.kind == .text,
              record.receivedVia?.isRF != true, record.time.timeIntervalSince1970.isFinite,
              record.text.utf8.count <= 512,
              normalized(record.addressee) == local,
              let peer = normalized(record.source), peer != local, individual(peer) else { return false }
        return true
    }
    static func conversations(localCallsign: String?, incoming: [APRSMessageRecord], outgoing: [APRSISOutgoingMessage],
                              search: String = "", unreadOnly: Bool = false,
                              isUnread: (APRSISConversation) -> Bool = { _ in true }) -> [APRSISConversation] {
        guard let local = normalized(localCallsign) else { return [] }
        var messages: [String: [APRSISConversationMessage]] = [:]
        for record in incoming.prefix(500) where belongsToConversation(record, localCallsign: local) {
            guard let peer = normalized(record.source) else { continue }
            messages[peer, default: []].append(.init(content: .incoming(record)))
        }
        for record in outgoing.prefix(500) {
            guard normalized(record.from) == local, let peer = normalized(record.to), peer != local,
                  individual(peer), record.createdAt.timeIntervalSince1970.isFinite,
                  record.text.utf8.count <= 67 else { continue }
            messages[peer, default: []].append(.init(content: .outgoing(record)))
        }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return messages.map { peer, entries in
            APRSISConversation(localCallsign: local, peer: peer, messages: entries.sorted {
                $0.time != $1.time ? $0.time < $1.time : $0.id < $1.id
            })
        }.filter { thread in
            (!unreadOnly || isUnread(thread)) && (query.isEmpty || thread.peer.localizedCaseInsensitiveContains(query)
                || thread.messages.contains { $0.text.localizedCaseInsensitiveContains(query) })
        }.sorted { $0.lastActivity != $1.lastActivity ? $0.lastActivity > $1.lastActivity : $0.peer < $1.peer }
    }
    static func recentRecipients(localCallsign: String?, outgoing: [APRSISOutgoingMessage], limit: Int = 8) -> [String] {
        guard let local = normalized(localCallsign), limit > 0 else { return [] }
        var seen: Set<String> = []
        let scoped: [APRSISOutgoingMessage] = outgoing.filter {
            normalized($0.from) == local && $0.createdAt.timeIntervalSince1970.isFinite
        }
        let ordered = scoped.sorted {
            $0.createdAt != $1.createdAt ? $0.createdAt > $1.createdAt : $0.id.uuidString < $1.id.uuidString
        }
        var result: [String] = []
        for record in ordered {
            guard let peer = normalized(record.to), peer != local, individual(peer) else { continue }
            guard seen.insert(peer).inserted else { continue }
            result.append(peer)
            if result.count >= min(limit, 32) { break }
        }
        return result
    }
}

/// Only read IDs are stored here. Message text and transport permissions remain
/// in the existing archives/session; a duplicate copy cannot become unread again.
@MainActor final class APRSISConversationStore: ObservableObject {
    private struct Marker: Codable {
        let local: String
        let peer: String
        var ids: Set<UUID>
        var updatedAt: Date
        var key: String { local + "|" + peer }
        var valid: Bool {
            APRSISConversationProjection.normalized(local) == local && APRSISConversationProjection.normalized(peer) == peer
                && local != peer && ids.count <= 500 && updatedAt.timeIntervalSince1970.isFinite
        }
    }
    private struct Archive: Codable { let version: Int; let markers: [Marker] }
    static let maximumMarkers = 500
    static let maximumReadIDs = 2_000
    static let maximumBytes = 262_144
    @Published private var markers: [String: Marker] = [:]
    @Published private(set) var storageError: String?
    @Published private(set) var needsReset = false
    private let preferences: UserDefaults
    private let key: String
    private let now: () -> Date

    init(preferences: UserDefaults, key: String, now: @escaping () -> Date = Date.init) {
        self.preferences = preferences; self.key = key; self.now = now
        guard let data = preferences.data(forKey: key) else { return }
        guard data.count <= Self.maximumBytes,
              let archive = try? JSONDecoder().decode(Archive.self, from: data), archive.version == 1,
              archive.markers.count <= Self.maximumMarkers, archive.markers.allSatisfy(\.valid),
              archive.markers.reduce(0, { $0 + $1.ids.count }) <= Self.maximumReadIDs,
              Set(archive.markers.map(\.key)).count == archive.markers.count else {
            needsReset = true
            storageError = "Saved conversation read status could not be loaded. Messages are retained; reset read status to replace the damaged data."
            return
        }
        markers = Dictionary(uniqueKeysWithValues: archive.markers.map { ($0.key, $0) })
    }
    func unreadCount(in conversation: APRSISConversation) -> Int {
        conversation.incomingIDs.subtracting(markers[conversation.id]?.ids ?? []).count
    }
    func markRead(_ conversation: APRSISConversation) {
        markRead([conversation])
    }
    func markRead(_ conversations: [APRSISConversation]) {
        saveReadStatus(conversations, refreshExisting: false)
    }
    func markAllRead(_ conversations: [APRSISConversation]) {
        saveReadStatus(conversations, refreshExisting: true)
    }
    private func saveReadStatus(_ conversations: [APRSISConversation], refreshExisting: Bool) {
        guard !needsReset else { return }
        let date = now()
        guard date.timeIntervalSince1970.isFinite else { return }
        var updated = markers
        var touched: Set<String> = []
        for thread in conversations where !thread.incomingIDs.isEmpty {
            let previous = updated[thread.id]?.ids ?? []
            let ids = previous.union(thread.incomingIDs)
            guard refreshExisting || ids != previous else { continue }
            // Retain only IDs still represented by this bounded inbox projection.
            let marker = Marker(local: thread.localCallsign, peer: thread.peer,
                ids: thread.incomingIDs, updatedAt: date)
            guard marker.valid else { continue }
            updated[thread.id] = marker
            touched.insert(thread.id)
        }
        guard !touched.isEmpty else { return }
        var bounded: [String: Marker] = [:], count = 0
        let ordered = updated.values.sorted {
            let firstTouched = touched.contains($0.key), secondTouched = touched.contains($1.key)
            if firstTouched != secondTouched { return firstTouched }
            return $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.key < $1.key
        }
        for marker in ordered {
            guard bounded.count < Self.maximumMarkers, count + marker.ids.count <= Self.maximumReadIDs else { continue }
            bounded[marker.key] = marker; count += marker.ids.count
        }
        markers = bounded
        persist()
    }
    func resetReadStatus() {
        markers = [:]; needsReset = false; storageError = nil
        persist()
    }
    private func persist() {
        guard !needsReset else { return }
        do {
            let data = try JSONEncoder().encode(Archive(version: 1, markers: markers.values.sorted { $0.key < $1.key }))
            guard data.count <= Self.maximumBytes else { throw APRSOperationError.invalid("Conversation read status exceeds its storage limit.") }
            preferences.set(data, forKey: key); storageError = nil
        } catch { storageError = "Conversation read status could not be saved: \(error.localizedDescription)" }
    }
}
