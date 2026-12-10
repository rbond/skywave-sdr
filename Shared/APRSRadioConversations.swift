import Combine
import Foundation

/// Selects display records from an existing radio archive. It never selects a sender.
struct APRSRadioConversationScope: Equatable, Sendable {
    let id: String
    let kinds: [APRSReceiveSource.Kind]
    var radioID: UUID? = nil

    static func radtel(_ radioID: UUID?) -> Self {
        .init(id: "radtel" + (radioID.map { ":" + $0.uuidString } ?? ""), kinds: [.radtelUSB, .radtelBluetooth], radioID: radioID)
    }
    static let bluetooth = Self(id: "kenwood-bluetooth", kinds: [.kenwoodBluetooth, .bbLink])
    static func bluetoothRadio(_ radioID: UUID?) -> Self {
        .init(id: bluetooth.id + (radioID.map { ":" + $0.uuidString } ?? ""), kinds: bluetooth.kinds, radioID: radioID)
    }
    static func input(_ input: APRSInputSource, route: APRSTransmitRoute?, kenwoodConnection: Bool = false) -> Self {
        var result: Self = switch input {
        case .sdr: .init(id: "sdr", kinds: [.sdr])
        case .kenwood: .init(id: "kenwood-usb", kinds: [.kenwoodUSB])
        case .kenwoodBluetooth: .bluetooth
        case .radtel: .radtel(route?.via.radioID)
        case .kiss:
            if route?.via.kind == .kenwoodUSB || kenwoodConnection { .init(id: "kenwood-usb", kinds: [.kenwoodUSB]) }
            else { .init(id: "usb-tnc", kinds: [.usbTNC]) }
        }
        if let radioID = route?.via.radioID, result.radioID == nil {
            result = .init(id: result.id + ":" + radioID.uuidString, kinds: result.kinds, radioID: radioID)
        }
        return result
    }
    func recordScope(_ record: APRSMessageRecord) -> String {
        let via = record.direction == .sent ? record.transmitRoute?.via : record.receivedVia
        guard let actual = via?.radioID else {
            return "unknown-radio:" + kinds.map(\.rawValue).sorted().joined(separator: "+") + ":unknown"
        }
        if radioID != nil { return id }
        return id + ":" + actual.uuidString
    }
    func accepts(_ record: APRSMessageRecord) -> Bool {
        let via = record.direction == .sent ? record.transmitRoute?.via : record.receivedVia
        // Older records keep their existing inbox boundary and unknown-origin label.
        guard let via else { return true }
        guard via.isRF, kinds.contains(via.kind) else { return false }
        if let radioID, let actual = via.radioID { return radioID == actual }
        return true
    }
}

struct APRSRadioConversation: Identifiable, Sendable {
    let scope: String
    let localCallsign: String
    let peer: String
    let messages: [APRSMessageRecord]
    var id: String { scope + "|" + localCallsign + "|" + peer }
    var incomingIDs: Set<UUID> { Set(messages.filter { $0.direction == .received }.map(\.id)) }
    var lastActivity: Date { messages.last?.time ?? .distantPast }
    var preview: String { messages.last?.text ?? "" }
}

enum APRSRadioConversationProjection {
    static func normalized(_ call: String?) -> String? { call.flatMap { try? APRSAddress($0).text } }
    static func individual(_ call: String) -> Bool {
        (try? APRSOutboundPacket.messageRecipient(call)) != nil && !["BEACON", "ID"].contains(call.split(separator: "-").first.map(String.init) ?? "")
    }
    static func safe(_ row: APRSMessageRecord) -> Bool {
        row.time.timeIntervalSince1970.isFinite && row.lastHeard.timeIntervalSince1970.isFinite
            && row.source.utf8.count <= 40 && row.addressee.utf8.count <= 40 && row.text.utf8.count <= 512
    }
    static func peer(_ row: APRSMessageRecord, local: String, scope: APRSRadioConversationScope) -> String? {
        guard safe(row), scope.accepts(row), row.kind == .text else { return nil }
        let peer: String?
        if row.direction == .received, normalized(row.addressee) == local { peer = normalized(row.source) }
        else if row.direction == .sent, normalized(row.source) == local { peer = normalized(row.addressee) }
        else { return nil }
        guard let peer, peer != local, individual(peer) else { return nil }
        return peer
    }
    static func conversations(records: [APRSMessageRecord], localCallsign: String?, scope: APRSRadioConversationScope,
        search: String = "", unreadOnly: Bool = false, isUnread: (APRSRadioConversation) -> Bool = { _ in true }) -> [APRSRadioConversation] {
        guard let local = normalized(localCallsign) else { return [] }
        var grouped: [String: (peer: String, source: String, rows: [APRSMessageRecord])] = [:]
        for row in records.prefix(500) {
            if let peer = peer(row, local: local, scope: scope) {
                let source = scope.recordScope(row), key = source + "|" + peer
                if grouped[key] == nil { grouped[key] = (peer, source, []) }
                grouped[key]?.rows.append(row)
            }
        }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return grouped.values.map { entry in
            APRSRadioConversation(scope: entry.source, localCallsign: local, peer: entry.peer, messages: entry.rows.sorted {
                $0.time != $1.time ? $0.time < $1.time : $0.id.uuidString < $1.id.uuidString
            })
        }.filter {
            (!unreadOnly || isUnread($0)) && (query.isEmpty || $0.peer.localizedCaseInsensitiveContains(query)
                || $0.messages.contains { $0.text.localizedCaseInsensitiveContains(query) })
        }.sorted { $0.lastActivity != $1.lastActivity ? $0.lastActivity > $1.lastActivity : $0.id < $1.id }
    }
    static func recentRecipients(records: [APRSMessageRecord], localCallsign: String?, scope: APRSRadioConversationScope) -> [String] {
        guard let local = normalized(localCallsign) else { return [] }
        var seen: Set<String> = [], result: [String] = []
        for row in records.prefix(500).sorted(by: { $0.time > $1.time }) where row.direction == .sent {
            if let peer = peer(row, local: local, scope: scope), seen.insert(peer).inserted {
                result.append(peer)
                if result.count == 8 { break }
            }
        }
        return result
    }
}

/// Read markers only. Archives and authoritative retry/delivery state stay in the existing inbox.
@MainActor final class APRSRadioConversationStore: ObservableObject {
    private struct Marker: Codable {
        let key: String
        let ids: Set<UUID>
        let updatedAt: Date
        var valid: Bool { !key.isEmpty && key.utf8.count <= 1_536 && ids.count <= 500 && updatedAt.timeIntervalSince1970.isFinite }
    }
    private struct Archive: Codable { let version: Int; let markers: [Marker] }
    static let maximumMarkers = 500
    static let maximumReadIDs = 2_000
    static let maximumBytes = 512_000
    @Published private var markers: [String: Marker] = [:]
    @Published private(set) var storageError: String?
    @Published private(set) var needsReset = false
    private let preferences: UserDefaults?
    private let key: String
    private let now: () -> Date

    init(preferences: UserDefaults?, key: String, now: @escaping () -> Date = Date.init) {
        self.preferences = preferences; self.key = key; self.now = now
        guard let data = preferences?.data(forKey: key) else { return }
        guard data.count <= Self.maximumBytes, let archive = try? JSONDecoder().decode(Archive.self, from: data),
              archive.version == 1, archive.markers.count <= Self.maximumMarkers, archive.markers.allSatisfy(\.valid),
              archive.markers.reduce(0, { $0 + $1.ids.count }) <= Self.maximumReadIDs,
              Set(archive.markers.map(\.key)).count == archive.markers.count else {
            needsReset = true; storageError = "Saved radio conversation read status could not be loaded. Messages are retained; reset read status to replace the damaged data."
            return
        }
        markers = Dictionary(uniqueKeysWithValues: archive.markers.map { ($0.key, $0) })
    }
    func unreadCount(in thread: APRSRadioConversation) -> Int { thread.incomingIDs.subtracting(markers[thread.id]?.ids ?? []).count }
    func markRead(_ thread: APRSRadioConversation) { markRead([thread]) }
    func markRead(_ threads: [APRSRadioConversation], refreshExisting: Bool = false) {
        guard !needsReset else { return }
        let date = now(); guard date.timeIntervalSince1970.isFinite else { return }
        var updated = markers, touched: Set<String> = []
        for thread in threads where !thread.incomingIDs.isEmpty {
            let ids = thread.incomingIDs
            guard refreshExisting || !ids.isSubset(of: updated[thread.id]?.ids ?? []) else { continue }
            let marker = Marker(key: thread.id, ids: ids, updatedAt: date)
            guard marker.valid else { continue }
            updated[thread.id] = marker; touched.insert(thread.id)
        }
        guard !touched.isEmpty else { return }
        let ordered = updated.values.sorted {
            if touched.contains($0.key) != touched.contains($1.key) { return touched.contains($0.key) }
            return $0.updatedAt != $1.updatedAt ? $0.updatedAt > $1.updatedAt : $0.key < $1.key
        }
        var bounded: [String: Marker] = [:], count = 0
        for marker in ordered where bounded.count < Self.maximumMarkers && count + marker.ids.count <= Self.maximumReadIDs {
            bounded[marker.key] = marker; count += marker.ids.count
        }
        markers = bounded; persist()
    }
    func resetReadStatus() { markers = [:]; needsReset = false; storageError = nil; persist() }
    private func persist() {
        guard !needsReset, let preferences else { return }
        do {
            let data = try JSONEncoder().encode(Archive(version: 1, markers: markers.values.sorted { $0.key < $1.key }))
            guard data.count <= Self.maximumBytes else { throw APRSOperationError.invalid("Radio conversation read status exceeds its storage limit.") }
            preferences.set(data, forKey: key); storageError = nil
        } catch { storageError = "Radio conversation read status could not be saved: \(error.localizedDescription)" }
    }
}
