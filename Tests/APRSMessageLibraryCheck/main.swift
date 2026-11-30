import Foundation

@main struct MessageLibraryChecks {
    @MainActor static func main() throws {
        var checks = 0
        @MainActor func check(_ value: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(value(), message) }
        @MainActor func rejects(_ message: String, _ operation: () throws -> Void) {
            do { try operation(); preconditionFailure(message) } catch { checks += 1 }
        }
        let suite = "MessageLibraryQA.\(UUID())", prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set("Keep this station", forKey: "aprsStationCallsign")
        prefs.set(Data("Keep conversations".utf8), forKey: "directAPRSMessages")
        let book = APRSMessageLibrary(preferences: prefs)
        check(book.writable && book.contacts.isEmpty && book.quickMessages.count == 5, "Fresh library offers starter text")
        check(prefs.object(forKey: APRSMessageLibrary.storageKey) == nil, "Reading/rendering a fresh library performs no preference write")
        check(book.quickMessages.allSatisfy(\.valid), "All starter messages obey the sender's format constraints")
        let a = try book.saveContact(name: " José ", callsign: " n0peer-07 \n", favorite: false)
        let b = try book.saveContact(name: "Zed", callsign: "N0PEER-9", favorite: true)
        let zero = try book.saveContact(name: "", callsign: "n0peer-0", favorite: false)
        check(a.callsign == "N0PEER-7" && a.name == "José" && zero.callsign == "N0PEER", "Names trim and exact SSIDs normalize without collapsing different stations")
        check(book.contact(for: "n0peer-007")?.id == a.id && book.contact(for: "N0PEER-00")?.id == zero.id, "Lookup uses canonical AX.25 addresses")
        check(book.matchingContacts()[0].id == b.id && book.matchingContacts("josé").first?.id == a.id,
            "Favorites lead the contact list and names are searchable")
        check(book.matchingContacts("-9").first?.id == b.id, "Callsign/SSID search remains precise")
        let saved = prefs.data(forKey: APRSMessageLibrary.storageKey)
        rejects("Duplicate canonical callsign must not overwrite a contact") { try book.saveContact(name: "Duplicate", callsign: "N0PEER-7", favorite: false) }
        rejects("SSID zero aliases cannot create duplicate contacts") { try book.saveContact(name: "Duplicate", callsign: "N0PEER-00", favorite: false) }
        check(prefs.data(forKey: APRSMessageLibrary.storageKey) == saved, "Rejected duplicates preserve the existing archive")
        for call in ["ALL", "ALL-7", "QST", "CQ", "BLN1", "N0PEER-16", "TOOLONG", "-1", "N0X-", "N0X,ABC"] {
            rejects("Invalid/group recipient \(call) is not a contact target") { try book.saveContact(name: "Bad", callsign: call, favorite: false) }
        }
        for ssid in 0...15 {
            let contact = try APRSContact.make(name: "Radio", callsign: "N0CALL-\(ssid)")
            check(contact.callsign == (ssid == 0 ? "N0CALL" : "N0CALL-\(ssid)"), "Every legal SSID keeps its canonical meaning")
        }
        rejects("Names cannot inject another display row") { _ = try APRSContact.make(name: "First\nSecond", callsign: "N0TEST") }
        rejects("UTF-8 name budget is bounded") { _ = try APRSContact.make(name: String(repeating: "é", count: 41), callsign: "N0TEST") }
        rejects("Editing a removed contact cannot resurrect it") { try book.saveContact(id: UUID(), name: "Gone", callsign: "N0GONE", favorite: false) }
        let quick = try book.saveQuickMessage(title: " Field reply ", text: "Can you copy?")
        check(quick.title == "Field reply" && book.matchingQuickMessages("copy").first?.id == quick.id, "Quick messages search both titles and text")
        rejects("Case-only duplicate titles are ambiguous") { try book.saveQuickMessage(title: "FIELD REPLY", text: "Different") }
        for text in ["", "   ", String(repeating: "A", count: 68), "Line\nBreak", "Curly{", "Pipe|", "Tilde~", "café", "\tTabbed"] {
            rejects("Quick messages follow the same on-air text validation") { _ = try APRSQuickMessage.make(title: "Invalid", text: text) }
            rejects("The original sender rejects the same invalid text") { _ = try APRSOutboundPacket.message(from: "N0USER", to: "N0PEER", path: "", text: text, identifier: "A1") }
        }
        let maximum = try APRSQuickMessage.make(title: "Maximum", text: String(repeating: "A", count: 67))
        check(maximum.valid, "The full valid 67-character payload is retained")
        rejects("A blank title is not saved") { try book.saveQuickMessage(title: "  ", text: "Hello") }
        rejects("A title cannot insert control characters") { try book.saveQuickMessage(title: "First\rSecond", text: "Hello") }
        rejects("Editing a removed template cannot recreate it silently") { try book.saveQuickMessage(id: UUID(), title: "Gone", text: "Hello") }
        let draft = try APRSMessageDraft(recipient: a.callsign, text: quick.text)
        _ = try book.saveContact(id: a.id, name: "Renamed", callsign: "N0NEW-9", favorite: true)
        _ = try book.saveQuickMessage(id: quick.id, title: "Field reply", text: "Updated template")
        check(draft.recipient == "N0PEER-7" && draft.text == "Can you copy?", "Editing the library cannot retarget or rewrite an already selected/reviewed draft")
        let encoded = try APRSOutboundPacket.message(from: "N0USER", to: draft.recipient, path: "WIDE2-1", text: draft.text, identifier: "A1")
        let received = APRSMessage.parse(APRSPacket(ax25: encoded.ax25, time: .now)!)!
        check(received.addressee == "N0PEER-7" && received.text == "Can you copy?" && !encoded.tnc2.contains("José"),
            "Only the selected exact address and text enter the packet; contact names/titles stay local")
        rejects("A group cannot become a reviewed contact draft") { _ = try APRSMessageDraft(recipient: "ALL", text: "Hello") }
        let restored = APRSMessageLibrary(preferences: prefs)
        check(restored.contacts == book.contacts && restored.quickMessages == book.quickMessages, "Contacts, stable IDs, favorites and custom text survive recreation")
        try book.deleteContact(b.id)
        for message in book.quickMessages { try book.deleteQuickMessage(message.id) }
        check(APRSMessageLibrary(preferences: prefs).quickMessages.isEmpty, "Deleting all quick messages stays empty after relaunch")
        check(draft.recipient == "N0PEER-7" && draft.text == "Can you copy?", "Deleting library records does not mutate an existing draft")
        check(prefs.string(forKey: "aprsStationCallsign") == "Keep this station" && prefs.data(forKey: "directAPRSMessages") == Data("Keep conversations".utf8),
            "Library operations do not alter station configuration or conversations")

        let limitSuite = suite + ".limits", limitPrefs = UserDefaults(suiteName: limitSuite)!
        defer { limitPrefs.removePersistentDomain(forName: limitSuite) }
        let limited = APRSMessageLibrary(preferences: limitPrefs)
        for n in 0..<200 { try limited.saveContact(name: "Contact \(n)", callsign: String(format: "K%05d", n), favorite: false) }
        rejects("Contact count is bounded") { try limited.saveContact(name: "Extra", callsign: "N0MORE", favorite: false) }
        let edit = limited.contacts[0]
        _ = try limited.saveContact(id: edit.id, name: "Edited at capacity", callsign: edit.callsign, favorite: true)
        check(limited.contacts.count == 200, "Capacity does not prevent editing an existing contact")
        for n in 0..<95 { try limited.saveQuickMessage(title: "Saved \(n)", text: "Message \(n)") }
        rejects("Template count is bounded") { try limited.saveQuickMessage(title: "Extra", text: "More") }
        let editQuick = limited.quickMessages[0]
        _ = try limited.saveQuickMessage(id: editQuick.id, title: "Edited at capacity", text: "Updated")
        check(limited.quickMessages.count == 100, "Capacity allows editing an existing quick message")

        let invalidArchives: [Any] = [Data("broken JSON".utf8), Data(repeating: 65, count: 131_073), "Wrong preference type", 12,
            try JSONEncoder().encode(APRSMessageLibraryArchive(version: 2, contacts: [], quickMessages: [])),
            try JSONEncoder().encode(APRSMessageLibraryArchive(version: 1, contacts: [zero, zero], quickMessages: [])),
            try JSONEncoder().encode(APRSMessageLibraryArchive(version: 1, contacts: [.init(id: UUID(), name: "Noncanonical", callsign: "n0peer", favorite: false)], quickMessages: []))]
        for (index, original) in invalidArchives.enumerated() {
            let badSuite = suite + ".bad\(index)", badPrefs = UserDefaults(suiteName: badSuite)!
            badPrefs.set(original, forKey: APRSMessageLibrary.storageKey)
            let before = String(describing: badPrefs.object(forKey: APRSMessageLibrary.storageKey))
            let bad = APRSMessageLibrary(preferences: badPrefs)
            check(!bad.writable && bad.loadIssue != nil, "Unreadable, oversized or future data is preserved")
            rejects("A save cannot overwrite an unreadable archive") { try bad.saveContact(name: "Test", callsign: "N0TEST", favorite: false) }
            check(String(describing: badPrefs.object(forKey: APRSMessageLibrary.storageKey)) == before, "Rejected writes leave unreadable data unchanged")
            try bad.resetUnreadableLibrary()
            check(bad.writable && bad.contacts.isEmpty && bad.quickMessages == APRSMessageLibrary.starters, "Only explicit reset recovers the unreadable library")
            badPrefs.removePersistentDomain(forName: badSuite)
        }
        print("PASS: \(checks) contacts/quick-message assertions; canonical SSIDs, duplicates, limits, persistence, shared format validation, frozen drafts and protected corruption recovery. No radio access or RF.")
    }
}
