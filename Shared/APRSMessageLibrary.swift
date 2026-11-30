import Combine
import Foundation

struct APRSContact: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    let callsign: String
    let favorite: Bool
    var label: String { name.isEmpty ? callsign : "\(name) · \(callsign)" }

    static func make(id: UUID = UUID(), name: String, callsign: String, favorite: Bool = false) throws -> Self {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard APRSMessageLibrary.shortLabel(name, maximum: 80, allowEmpty: true) else {
            throw APRSOperationError.invalid("Use a shorter, single-line contact name.")
        }
        return Self(id: id, name: name, callsign: try APRSOutboundPacket.messageRecipient(callsign).text, favorite: favorite)
    }
    var valid: Bool { (try? Self.make(id: id, name: name, callsign: callsign, favorite: favorite)) == self }
}

struct APRSQuickMessage: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String
    let text: String
    static func make(id: UUID = UUID(), title: String, text: String) throws -> Self {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard APRSMessageLibrary.shortLabel(title, maximum: 60, allowEmpty: false) else {
            throw APRSOperationError.invalid("Give the quick message a short, single-line title.")
        }
        try APRSOutboundPacket.validateMessageText(text)
        return Self(id: id, title: title, text: text)
    }
    var valid: Bool { (try? Self.make(id: id, title: title, text: text)) == self }
}

/// A frozen, validated recipient/body pair. It contains no sender, radio access
/// or authorization, and must still pass the existing transmission review.
struct APRSMessageDraft: Identifiable, Equatable, Sendable {
    let id = UUID()
    let recipient: String
    let text: String
    init(recipient: String, text: String) throws {
        self.recipient = try APRSOutboundPacket.messageRecipient(recipient).text
        try APRSOutboundPacket.validateMessageText(text)
        self.text = text
    }
}

struct APRSMessageLibraryArchive: Codable {
    let version: Int
    let contacts: [APRSContact]
    let quickMessages: [APRSQuickMessage]
    var valid: Bool {
        version == 1 && contacts.count <= 200 && quickMessages.count <= 100
            && contacts.allSatisfy(\.valid) && quickMessages.allSatisfy(\.valid)
            && Set(contacts.map(\.id)).count == contacts.count
            && Set(contacts.map(\.callsign)).count == contacts.count
            && Set(quickMessages.map(\.id)).count == quickMessages.count
            && Set(quickMessages.map { $0.title.lowercased() }).count == quickMessages.count
    }
}

/// Local APRS-only library, shared by transports within an app. No OS Contacts
/// access, automatic cross-device sync, message queue or radio dependency.
@MainActor final class APRSMessageLibrary: ObservableObject {
    static let shared = APRSMessageLibrary()
    nonisolated static let storageKey = "aprsMessageLibrary.v1"
    @Published private(set) var contacts: [APRSContact] = []
    @Published private(set) var quickMessages: [APRSQuickMessage] = []
    @Published private(set) var loadIssue: String?
    var writable: Bool { loadIssue == nil }
    private let preferences: UserDefaults

    init(preferences: UserDefaults = .standard) {
        self.preferences = preferences
        guard preferences.object(forKey: Self.storageKey) != nil else { quickMessages = Self.starters; return }
        if let data = preferences.data(forKey: Self.storageKey), data.count <= 131_072,
           let saved = try? JSONDecoder().decode(APRSMessageLibraryArchive.self, from: data), saved.valid {
            contacts = saved.contacts; quickMessages = saved.quickMessages
        } else {
            loadIssue = "Saved contacts and quick messages could not be read. The existing data has been kept. Reset the library to start a new one."
        }
    }

    nonisolated static func shortLabel(_ text: String, maximum: Int, allowEmpty: Bool) -> Bool {
        (allowEmpty || !text.isEmpty) && text.utf8.count <= maximum
            && text.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) }
    }
    nonisolated static let starters: [APRSQuickMessage] = [
        .init(id: UUID(uuidString: "AC000001-0000-4000-8000-000000000001")!, title: "On my way", text: "On my way."),
        .init(id: UUID(uuidString: "AC000001-0000-4000-8000-000000000002")!, title: "Arrived", text: "Arrived at the destination."),
        .init(id: UUID(uuidString: "AC000001-0000-4000-8000-000000000003")!, title: "Stand by", text: "Please stand by."),
        .init(id: UUID(uuidString: "AC000001-0000-4000-8000-000000000004")!, title: "Confirm receipt", text: "Please confirm receipt."),
        .init(id: UUID(uuidString: "AC000001-0000-4000-8000-000000000005")!, title: "Thanks", text: "Thanks, 73.")
    ]

    func contact(for input: String) -> APRSContact? {
        guard let call = try? APRSOutboundPacket.messageRecipient(input).text else { return nil }
        return contacts.first { $0.callsign == call }
    }
    func matchingContacts(_ query: String = "") -> [APRSContact] {
        let query = String(query.prefix(160)).trimmingCharacters(in: .whitespacesAndNewlines)
        return contacts.filter { query.isEmpty || $0.label.localizedCaseInsensitiveContains(query) }.sorted {
            if $0.favorite != $1.favorite { return $0.favorite }
            let order = $0.label.localizedStandardCompare($1.label)
            return order == .orderedSame ? $0.callsign < $1.callsign : order == .orderedAscending
        }
    }
    func matchingQuickMessages(_ query: String = "") -> [APRSQuickMessage] {
        let query = String(query.prefix(160)).trimmingCharacters(in: .whitespacesAndNewlines)
        return quickMessages.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.text.localizedCaseInsensitiveContains(query) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
    @discardableResult func saveContact(id: UUID? = nil, name: String, callsign: String, favorite: Bool) throws -> APRSContact {
        let value = try APRSContact.make(id: id ?? UUID(), name: name, callsign: callsign, favorite: favorite)
        if let id, !contacts.contains(where: { $0.id == id }) { throw APRSOperationError.invalid("This contact was removed. Add it again if needed.") }
        guard !contacts.contains(where: { $0.id != value.id && $0.callsign == value.callsign }) else {
            throw APRSOperationError.invalid("That callsign/SSID is already saved. Edit its existing contact.")
        }
        var updated = contacts.filter { $0.id != value.id }; updated.append(value)
        try commit(contacts: updated, quickMessages: quickMessages)
        return value
    }
    @discardableResult func saveQuickMessage(id: UUID? = nil, title: String, text: String) throws -> APRSQuickMessage {
        let value = try APRSQuickMessage.make(id: id ?? UUID(), title: title, text: text)
        if let id, !quickMessages.contains(where: { $0.id == id }) { throw APRSOperationError.invalid("This quick message was removed. Add it again if needed.") }
        guard !quickMessages.contains(where: { $0.id != value.id && $0.title.lowercased() == value.title.lowercased() }) else {
            throw APRSOperationError.invalid("That quick-message title is already used. Choose another title.")
        }
        var updated = quickMessages.filter { $0.id != value.id }; updated.append(value)
        try commit(contacts: contacts, quickMessages: updated)
        return value
    }
    func deleteContact(_ id: UUID) throws { try commit(contacts: contacts.filter { $0.id != id }, quickMessages: quickMessages) }
    func deleteQuickMessage(_ id: UUID) throws { try commit(contacts: contacts, quickMessages: quickMessages.filter { $0.id != id }) }
    func resetUnreadableLibrary() throws {
        guard !writable else { return }
        try persist(.init(version: 1, contacts: [], quickMessages: Self.starters))
    }
    private func commit(contacts: [APRSContact], quickMessages: [APRSQuickMessage]) throws {
        guard writable else { throw APRSOperationError.invalid("Reset the unreadable library before saving changes.") }
        guard contacts.count <= 200, quickMessages.count <= 100 else {
            throw APRSOperationError.invalid("Keep up to 200 contacts and 100 quick messages. Remove an entry before adding another.")
        }
        try persist(.init(version: 1, contacts: contacts, quickMessages: quickMessages))
    }
    private func persist(_ saved: APRSMessageLibraryArchive) throws {
        guard saved.valid else { throw APRSOperationError.invalid("The library contains invalid or duplicate entries.") }
        let data = try JSONEncoder().encode(saved)
        guard data.count <= 131_072 else { throw APRSOperationError.invalid("The saved library is too large.") }
        preferences.set(data, forKey: Self.storageKey)
        contacts = saved.contacts; quickMessages = saved.quickMessages; loadIssue = nil
    }
}
