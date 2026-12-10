import Foundation
@testable import SkywaveSDR

@_cdecl("aprs_is_conversations_check_main") func aprsISConversationsCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) { precondition(value(), message); checks += 1 }
        let suite = "APRSISConversationsQA." + UUID().uuidString, preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let date = Date(timeIntervalSince1970: 1_800_000_000), local = "N0LOCAL-I", peer = "N0PEER-7"
        func incoming(_ text: String, source: String = "N0PEER-7", to: String = "N0LOCAL-I", at offset: Double = 0,
                      id: UUID = UUID(), kind: APRSMessage.Kind = .text, via: APRSReceiveSource? = .init(kind: .aprsIS)) -> APRSMessageRecord {
            .init(id: id, time: date.addingTimeInterval(offset), lastHeard: date.addingTimeInterval(offset), source: source,
                addressee: to, text: text, identifier: "42", kind: kind, direction: .received,
                delivery: .received, attempts: 0, copies: 1, receivedVia: via)
        }
        func outgoing(_ text: String, to: String = "N0PEER-7", from: String = "N0LOCAL-I", at offset: Double = 0,
                      id: UUID = UUID(), delivery: APRSISOutgoingMessage.Delivery = .awaitingAcknowledgement) -> APRSISOutgoingMessage {
            .init(id: id, from: from, to: to, text: text, identifier: "00", createdAt: date.addingTimeInterval(offset),
                updatedAt: date.addingTimeInterval(offset), attempts: 1, delivery: delivery, detail: nil)
        }
        let sharedID = UUID(), received = incoming("A personal message", at: 1, id: sharedID)
        let sent = outgoing("A reviewed reply", at: 2, id: sharedID)
        let otherSSID = incoming("Other SSID", source: "N0PEER-9", at: 3)
        let otherLocal = incoming("Other local identity", to: "N0LOCAL-9", at: 4)
        let unrelated = incoming("Heard elsewhere", to: "N0OTHER", at: 5)
        let ack = incoming("ack00", at: 6, kind: .acknowledgement)
        let bulletin = incoming("Club bulletin", to: "BLN1", at: 7, kind: .bulletin)
        let rf = incoming("RF archive cannot be an Internet conversation", at: 8, via: .init(kind: .kenwoodUSB))
        let legacy = incoming("Legacy provenance", source: "N0OLD", at: 9, via: nil)
        let allIncoming = [rf, bulletin, ack, unrelated, otherLocal, otherSSID, received, legacy]
        let allOutgoing = [sent, outgoing("Another account", from: "N0LOCAL-9"), outgoing("Group", to: "CQ"),
                           outgoing("Bulletin", to: "BLN1"), outgoing("Self", to: local)]
        let threads = APRSISConversationProjection.conversations(localCallsign: local, incoming: allIncoming, outgoing: allOutgoing)
        check(threads.count == 3 && Set(threads.map(\.peer)) == [peer, "N0PEER-9", "N0OLD"],
              "Only personal Internet messages for this exact local identity and individual recipients form threads")
        let thread = threads.first { $0.peer == peer }!
        check(thread.messages.count == 2 && thread.messages.map(\.text) == [received.text, sent.text],
              "Incoming and outgoing messages merge in chronological order")
        check(Set(thread.messages.map(\.id)).count == 2, "Incoming and outgoing IDs cannot collide across archives")
        check(threads.first?.peer == "N0OLD", "Conversation list orders by latest message, preserving legacy unknown provenance honestly")
        check(APRSISConversationProjection.conversations(localCallsign: "N0LOCAL-9", incoming: allIncoming, outgoing: allOutgoing)
            .first { $0.peer == peer }?.messages.count == 2, "Switching local SSID produces a separate exact-identity conversation")
        check(APRSISConversationProjection.conversations(localCallsign: nil, incoming: allIncoming, outgoing: allOutgoing).isEmpty,
              "Missing station identity cannot expose another account's conversations")
        check(APRSISConversationProjection.conversations(localCallsign: "BAD/INPUT", incoming: allIncoming, outgoing: allOutgoing).isEmpty,
              "Invalid station identity cannot become a conversation scope")
        check(APRSISConversationProjection.conversations(localCallsign: "n0local-i", incoming: allIncoming, outgoing: allOutgoing).count == 3,
              "Case-normalized callsigns retain exact SSID semantics")
        check(!APRSISConversationProjection.belongsToConversation(ack, localCallsign: local)
            && !APRSISConversationProjection.belongsToConversation(bulletin, localCallsign: local)
            && !APRSISConversationProjection.belongsToConversation(rf, localCallsign: local),
              "ACKs, bulletins and explicit RF observations never masquerade as incoming personal messages")
        check(APRSISConversationProjection.replyRecipient(source: "n0peer-7", localCallsign: local) == peer
            && APRSISConversationProjection.replyRecipient(source: local, localCallsign: local) == nil
            && APRSISConversationProjection.replyRecipient(source: "BLN1", localCallsign: local) == nil,
              "Heard personal traffic retains reviewed reply routing without permitting self or bulletin recipients")
        let searched = APRSISConversationProjection.conversations(localCallsign: local, incoming: allIncoming, outgoing: allOutgoing, search: "REVIEWED")
        check(searched.count == 1 && searched[0].peer == peer, "Search matches message contents without crossing identity scope")
        check(APRSISConversationProjection.conversations(localCallsign: local, incoming: allIncoming, outgoing: allOutgoing, search: "PEER-9").map(\.peer) == ["N0PEER-9"],
              "Search preserves exact SSIDs rather than collapsing a base callsign")

        let key = "conversations.read", read = APRSISConversationStore(preferences: preferences, key: key, now: { date })
        check(read.unreadCount(in: thread) == 1, "Only incoming personal records contribute unread counts")
        read.markRead(thread)
        check(read.unreadCount(in: thread) == 0, "Opening a thread marks its retained incoming IDs read")
        let stored = preferences.data(forKey: key)!
        read.markRead(thread)
        check(preferences.data(forKey: key) == stored, "Repeated rendering/read marking is a no-op")
        var duplicate = received; duplicate.copies = 5; duplicate.lastHeard = date.addingTimeInterval(100)
        let duplicateThread = APRSISConversationProjection.conversations(localCallsign: local, incoming: [duplicate], outgoing: [sent])[0]
        check(read.unreadCount(in: duplicateThread) == 0, "Duplicate heard copies do not make a read message unread again")
        var acknowledged = sent; acknowledged.delivery = .acknowledged; acknowledged.updatedAt = date.addingTimeInterval(200)
        let updated = APRSISConversationProjection.conversations(localCallsign: local, incoming: [received], outgoing: [acknowledged])[0]
        if case .outgoing(let status) = updated.messages.last!.content {
            check(status.delivery == .acknowledged && status.attempts == 1, "Thread retains authoritative delivery and attempt state from the original outbox")
        } else { preconditionFailure("Outgoing message missing") }
        check(read.unreadCount(in: updated) == 0 && updated.lastActivity == sent.createdAt,
              "An ACK updates delivery without inventing unread incoming traffic or another sent message")
        let sameTimestamp = incoming("New distinct message at the same time", at: 1)
        let withNew = APRSISConversationProjection.conversations(localCallsign: local, incoming: [received, sameTimestamp], outgoing: [sent])[0]
        check(read.unreadCount(in: withNew) == 1, "A new ID at an identical timestamp remains unread")
        let otherIdentity = APRSISConversationProjection.conversations(localCallsign: "N0LOCAL-9", incoming: [otherLocal], outgoing: [])[0]
        check(read.unreadCount(in: otherIdentity) == 1, "Read state never leaks between local SSIDs")
        let otherPeerThread = threads.first { $0.peer == "N0PEER-9" }!
        check(read.unreadCount(in: otherPeerThread) == 1, "Read state never leaks between peer SSIDs")
        let restored = APRSISConversationStore(preferences: preferences, key: key, now: { date })
        check(restored.unreadCount(in: thread) == 0 && restored.unreadCount(in: otherPeerThread) == 1,
              "Read markers restore per exact thread after reopening")
        check(APRSISConversationStore(preferences: preferences, key: "other-source").unreadCount(in: thread) == 1,
              "Another device/source namespace does not inherit Internet read markers")
        restored.markAllRead([withNew, otherPeerThread])
        check(restored.unreadCount(in: withNew) == 0 && restored.unreadCount(in: otherPeerThread) == 0
            && restored.unreadCount(in: otherIdentity) == 1, "Mark-all-read acts on the supplied current-identity conversations only")
        let unread = APRSISConversationProjection.conversations(localCallsign: local, incoming: allIncoming, outgoing: allOutgoing,
            unreadOnly: true, isUnread: { restored.unreadCount(in: $0) > 0 })
        check(unread.map(\.peer) == ["N0OLD"], "Unread filtering uses incoming read IDs instead of outgoing delivery state")
        let recipients = APRSISConversationProjection.recentRecipients(localCallsign: local,
            outgoing: [outgoing("older", to: peer, at: 1), outgoing("newer", to: "N0PEER-9", at: 3),
                       outgoing("newest", to: peer, at: 4), outgoing("foreign", to: "N0WRONG", from: "N0LOCAL-9", at: 5),
                       outgoing("group", to: "CQ", at: 6)])
        check(recipients == [peer, "N0PEER-9"], "Recent recipients are unique, chronological, exact-SSID and current-account scoped")
        check(APRSISConversationProjection.recentRecipients(localCallsign: local, outgoing: allOutgoing, limit: 0).isEmpty,
              "Recent recipient result remains bounded")

        let broken = Data("unreadable read markers".utf8), corruptKey = "broken.read"
        preferences.set(broken, forKey: corruptKey)
        let corrupt = APRSISConversationStore(preferences: preferences, key: corruptKey, now: { date })
        check(corrupt.needsReset && corrupt.storageError != nil, "Corrupt read markers present an explicit recovery state")
        corrupt.markRead(thread)
        check(preferences.data(forKey: corruptKey) == broken, "Opening or reading does not overwrite a damaged archive")
        corrupt.resetReadStatus()
        check(!corrupt.needsReset && corrupt.storageError == nil && corrupt.unreadCount(in: thread) == 1,
              "Explicit reset replaces only read status and leaves messages unread")
        check(!APRSISConversationStore(preferences: preferences, key: corruptKey).needsReset,
              "Reset read markers produce a valid reopenable archive")
        let many = APRSISConversationStore(preferences: preferences, key: "bounded", now: { date })
        let manyThreads = (0..<520).map { index -> APRSISConversation in
            let call = "N" + String(format: "%03d", index) + "QA"
            return .init(localCallsign: local, peer: call, messages: [.init(content: .incoming(incoming("bounded", source: call)))])
        }
        many.markRead(manyThreads)
        let archive = try! JSONSerialization.jsonObject(with: preferences.data(forKey: "bounded")!) as! [String: Any]
        check((archive["markers"] as! [[String: Any]]).count <= APRSISConversationStore.maximumMarkers,
              "Read-marker thread storage is bounded")
        let allCurrent = (0..<500).map { index -> APRSISConversation in
            let call = "X" + String(format: "%03d", index) + "QA"
            return .init(localCallsign: local, peer: call, messages: [.init(content: .incoming(incoming("current retained message", source: call)))])
        }
        many.markAllRead(allCurrent)
        check(allCurrent.allSatisfy { many.unreadCount(in: $0) == 0 },
              "Mark All Read can retain every one of the inbox's 500 possible current peers")
        let crowded = (0..<12).map { index -> APRSISConversation in
            let call = "N" + String(format: "%03d", index) + "QB"
            return .init(localCallsign: local, peer: call, messages: (0..<300).map { _ in .init(content: .incoming(incoming("bounded ids", source: call))) })
        }
        many.markRead(crowded)
        let boundedData = preferences.data(forKey: "bounded")!
        let bounded = try! JSONSerialization.jsonObject(with: boundedData) as! [String: Any]
        let markers = bounded["markers"] as! [[String: Any]]
        check(markers.reduce(0) { $0 + ($1["ids"] as! [String]).count } <= APRSISConversationStore.maximumReadIDs
            && boundedData.count <= APRSISConversationStore.maximumBytes,
              "Read-marker ID and byte counts stay bounded")
        check(!APRSISConversationStore(preferences: preferences, key: "bounded").needsReset,
              "Bounded read-marker archives restore without losing schema validity")
        restored.resetReadStatus()
        check(restored.unreadCount(in: thread) == 1 && received.text == "A personal message" && sent.delivery == .awaitingAcknowledgement,
              "Read actions and reset never mutate incoming text or outbox delivery state")
        print("PASS: \(checks) APRS-IS conversation assertions; exact local/peer SSIDs, merged authoritative delivery, unread/read persistence, duplicates, search/recents, corrupt-data preservation and bounds. No Keychain, location, network, radio, notifications or sends.")
        return 0
    }
}
