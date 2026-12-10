import Foundation
@testable import SkywaveSDR

@_cdecl("aprs_radio_conversations_check_main") func aprsRadioConversationsCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ detail: String) { precondition(value(), detail); checks += 1 }
        let suite = "RadioConversationQA." + UUID().uuidString, preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let date = Date(timeIntervalSince1970: 1_800_000_000), radio = UUID(), otherRadio = UUID()
        let local = "N0SELF-7", peer = "N0PEER-9", scope = APRSRadioConversationScope.radtel(radio)
        func row(_ source: String = "N0PEER-9", _ to: String = "N0SELF-7", text: String = "hello", time: Date? = nil,
                 kind: APRSMessage.Kind = .text, sent: Bool = false, id: UUID = UUID(), via: APRSReceiveSource? = nil) -> APRSMessageRecord {
            let input = via ?? APRSReceiveSource(kind: .radtelUSB, radioID: radio)
            return .init(id: id, time: time ?? date, lastHeard: time ?? date, source: source, addressee: to, text: text,
                identifier: "42", kind: kind, direction: sent ? .sent : .received,
                delivery: sent ? .waiting : .received, attempts: 0, copies: 1,
                transmitRoute: sent ? .init(via: input, callsign: source, path: "") : nil,
                receivedVia: sent ? nil : input, detail: nil)
        }
        let incoming = row(), outgoing = row(local, peer, text: "reply", time: date.addingTimeInterval(1), sent: true)
        let records = [outgoing, incoming, row("N0PEER-8"), row(peer, "N0SELF-8"), row(local, local),
            row(peer, "ALL"), row(peer, local, kind: .acknowledgement), row("BLN1", local),
            row(peer, local, via: .init(kind: .aprsIS)), row(peer, local, via: .init(kind: .radtelUSB, radioID: otherRadio))]
        let threads = APRSRadioConversationProjection.conversations(records: records, localCallsign: local, scope: scope)
        check(threads.count == 2, "Exact peer SSIDs stay separate; self/groups/ACKs/other local/Internet/other radio excluded")
        let thread = threads.first { $0.peer == peer }!
        check(thread.messages.map(\.id) == [incoming.id, outgoing.id], "Incoming and outgoing use the existing IDs in chronological order")
        check(thread.messages.last?.delivery == .waiting && thread.messages.last?.attempts == 0, "Queued first write is never projected as a submitted message")
        check(thread.incomingIDs == [incoming.id], "Outgoing records do not count as unread")
        check(APRSRadioConversationProjection.conversations(records: records, localCallsign: "N0SELF-8", scope: scope).count == 1, "Changing local SSID never inherits old threads")
        check(APRSRadioConversationProjection.conversations(records: records, localCallsign: "bad-99", scope: scope).isEmpty, "Invalid local station does not reveal personal threads")
        check(APRSRadioConversationProjection.conversations(records: records, localCallsign: local, scope: scope, search: "REPLY").count == 1, "Message search ignores case")
        check(APRSRadioConversationProjection.conversations(records: records, localCallsign: local, scope: scope, search: "n0peer-8").count == 1, "Callsign search retains exact SSID")
        let reads = APRSRadioConversationStore(preferences: preferences, key: "radtel.read", now: { date })
        check(reads.unreadCount(in: thread) == 1, "A personal incoming message starts unread")
        check(APRSRadioConversationProjection.conversations(records: records, localCallsign: local, scope: scope,
            unreadOnly: true, isUnread: { reads.unreadCount(in: $0) > 0 }).count == 2, "Unread filter evaluates personal incoming IDs")
        reads.markRead(thread)
        check(reads.unreadCount(in: thread) == 0, "Opening a thread marks only its incoming IDs read")
        let reopened = APRSRadioConversationStore(preferences: preferences, key: "radtel.read", now: { date })
        check(reopened.unreadCount(in: thread) == 0, "Read markers survive reopening the same device/inbox namespace")
        check(APRSRadioConversationStore(preferences: preferences, key: "other.read").unreadCount(in: thread) == 1, "Another device/inbox key does not inherit reads")
        var duplicate = incoming; duplicate.copies = 4; duplicate.lastHeard = date.addingTimeInterval(100)
        let duplicateThread = APRSRadioConversationProjection.conversations(records: [duplicate, outgoing], localCallsign: local, scope: scope).first!
        check(reads.unreadCount(in: duplicateThread) == 0, "Repeated copies with the same inbox ID stay read")
        var acknowledged = outgoing; acknowledged.delivery = .acknowledged; acknowledged.lastHeard = date.addingTimeInterval(200)
        acknowledged.deliveryReceivedVia = .init(kind: .radtelBluetooth, radioID: radio); acknowledged.deliveryReceivedAt = date.addingTimeInterval(200)
        let acknowledgedThread = APRSRadioConversationProjection.conversations(records: [incoming, acknowledged], localCallsign: local, scope: scope).first!
        check(acknowledgedThread.lastActivity == outgoing.time && reads.unreadCount(in: acknowledgedThread) == 0, "ACK changes neither thread ordering nor unread status")
        check(acknowledgedThread.messages.last?.deliveryReceivedVia == acknowledged.deliveryReceivedVia, "ACK receipt provenance is retained independently from the original sending route")
        let simultaneous = row(text: "another message", time: incoming.time)
        let expanded = APRSRadioConversationProjection.conversations(records: [incoming, simultaneous, outgoing], localCallsign: local, scope: scope).first!
        check(reads.unreadCount(in: expanded) == 1, "A distinct ID at the same timestamp remains unread")
        reads.markRead(threads, refreshExisting: true)
        check(threads.allSatisfy { reads.unreadCount(in: $0) == 0 }, "Mark all read includes every current exact peer")
        let otherIdentity = APRSRadioConversationProjection.conversations(records: [row(peer, "N0SELF-8")], localCallsign: "N0SELF-8", scope: scope).first!
        check(reads.unreadCount(in: otherIdentity) == 1, "Read markers do not cross local station identities")
        let otherScope = APRSRadioConversationProjection.conversations(records: [row(via: .init(kind: .radtelUSB, radioID: otherRadio))], localCallsign: local, scope: .radtel(otherRadio)).first!
        check(reads.unreadCount(in: otherScope) == 1 && otherScope.id != thread.id, "Read markers do not cross physical radios")
        let unknownScope = APRSRadioConversationScope.radtel(nil)
        let separated = APRSRadioConversationProjection.conversations(records: [incoming, row(via: .init(kind: .radtelUSB, radioID: otherRadio))], localCallsign: local, scope: unknownScope)
        check(separated.count == 2 && Set(separated.map(\.id)).count == 2, "An unavailable current radio identity never merges known archived radios")
        let offlineRadtel = APRSRadioConversationProjection.conversations(records: [incoming], localCallsign: local, scope: .radtel(nil)).first!
        check(offlineRadtel.id == thread.id, "Known Radtel records retain the same read key before and after current radio identity discovery")
        let bluetoothRow = row(via: .init(kind: .kenwoodBluetooth, radioID: radio))
        let offlineBluetooth = APRSRadioConversationProjection.conversations(records: [bluetoothRow], localCallsign: local, scope: .bluetoothRadio(nil)).first!
        let connectedBluetooth = APRSRadioConversationProjection.conversations(records: [bluetoothRow], localCallsign: local, scope: .bluetoothRadio(radio)).first!
        check(offlineBluetooth.id == connectedBluetooth.id, "Known Bluetooth records retain the same read key offline and after reconnect")
        reads.markRead(offlineBluetooth)
        check(reads.unreadCount(in: connectedBluetooth) == 0, "Discovering the same Bluetooth radio cannot make a read message unread")
        let btCopy = row(text: "BT reception", via: .init(kind: .radtelBluetooth, radioID: radio))
        check(APRSRadioConversationProjection.conversations(records: [incoming, btCopy], localCallsign: local, scope: scope).first?.messages.count == 2, "USB and Bluetooth for the same Radtel remain one physical-radio thread")
        let recents = APRSRadioConversationProjection.recentRecipients(records: [outgoing, row(local, "N0PEER-8", time: date.addingTimeInterval(2), sent: true), row("N0SELF-8", "N0OTHER", sent: true), outgoing], localCallsign: local, scope: scope)
        check(recents == ["N0PEER-8", peer], "Recent recipients are unique, ordered, local-identity scoped and retain SSID")
        var unknown = incoming; unknown.receivedVia = nil
        check(APRSRadioConversationProjection.conversations(records: [unknown], localCallsign: local, scope: scope).count == 1, "Legacy unknown-origin records retain their existing isolated inbox boundary")
        let legacyOnline = APRSRadioConversationProjection.conversations(records: [unknown], localCallsign: local, scope: scope).first!
        let legacyOffline = APRSRadioConversationProjection.conversations(records: [unknown], localCallsign: local, scope: .radtel(nil)).first!
        check(legacyOnline.id == legacyOffline.id && legacyOnline.id != thread.id, "Legacy unknown-radio threads keep a stable separate family key offline and online")
        reads.markRead(legacyOffline)
        check(reads.unreadCount(in: legacyOnline) == 0, "Discovering a physical radio cannot make the separate legacy thread unread again")
        let legacyBTOnline = APRSRadioConversationProjection.conversations(records: [unknown], localCallsign: local, scope: .bluetoothRadio(radio)).first!
        let legacyBTOffline = APRSRadioConversationProjection.conversations(records: [unknown], localCallsign: local, scope: .bluetoothRadio(nil)).first!
        check(legacyBTOnline.id == legacyBTOffline.id && legacyBTOnline.id != legacyOnline.id, "Unknown Bluetooth reads stay stable across identity discovery and separate from Radtel")
        check(!APRSRadioConversationProjection.individual("ALL-1") && !APRSRadioConversationProjection.individual("BLN1") && !APRSRadioConversationProjection.individual("BEACON"), "Groups and bulletin addresses are not personal peers")
        var oversized = incoming; oversized = row(text: String(repeating: "x", count: 513))
        check(APRSRadioConversationProjection.conversations(records: [oversized], localCallsign: local, scope: scope).isEmpty, "Oversized decoded content is withheld from thread projection")
        check(APRSRadioConversationProjection.conversations(records: [row(time: Date(timeIntervalSince1970: .infinity))], localCallsign: local, scope: scope).isEmpty, "Nonfinite dates cannot enter thread sorting")
        let corrupt = Data("broken".utf8); preferences.set(corrupt, forKey: "corrupt")
        let damaged = APRSRadioConversationStore(preferences: preferences, key: "corrupt")
        check(damaged.needsReset && damaged.storageError != nil, "Damaged read data exposes explicit recovery")
        damaged.markRead(thread)
        check(preferences.data(forKey: "corrupt") == corrupt, "Reading a damaged archive never overwrites its bytes")
        damaged.resetReadStatus()
        check(!damaged.needsReset && damaged.unreadCount(in: thread) == 1, "Explicit reset replaces only read markers")
        let many = (0..<500).map { index in row("Q" + String(format: "%05d", index), text: "message \(index)") }
        let manyThreads = APRSRadioConversationProjection.conversations(records: many, localCallsign: local, scope: scope)
        reads.markRead(manyThreads, refreshExisting: true)
        check(manyThreads.count == 500 && manyThreads.allSatisfy { reads.unreadCount(in: $0) == 0 }, "Mark all covers the full 500-record current inbox")
        let bounded = APRSRadioConversationStore(preferences: preferences, key: "radtel.read")
        check(manyThreads.allSatisfy { bounded.unreadCount(in: $0) == 0 }, "The bounded persisted archive retains all current reads")
        check((preferences.data(forKey: "radtel.read")?.count ?? .max) <= APRSRadioConversationStore.maximumBytes, "Read-marker storage stays within its byte limit")
        let temporary = APRSRadioConversationStore(preferences: nil, key: "temporary")
        temporary.markRead(thread)
        check(temporary.unreadCount(in: thread) == 0 && preferences.data(forKey: "temporary") == nil, "A remote viewer without Mac identity uses memory-only reads")
        print("PASS: \(checks) RF conversation assertions; exact station/peer/source identities, authoritative delivery/provenance, unread persistence, duplicates, groups, search/recents and corrupt/bounded read storage. No sends, radios, location, network or Keychain.")
        return 0
    }
}
