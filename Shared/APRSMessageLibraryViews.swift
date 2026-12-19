import SwiftUI

enum APRSMessageLibraryTab: String, CaseIterable, Identifiable {
    case contacts = "Contacts", quickMessages = "Quick Messages"
    var id: Self { self }
}

private struct ContactEditRequest: Identifiable {
    let id = UUID()
    var contact: APRSContact? = nil
    var callsign = ""
}
private struct QuickEditRequest: Identifiable {
    let id = UUID()
    var message: APRSQuickMessage? = nil
    var text = ""
}

/// Draft/filter helpers only: this view has no sender or connection handle.
@MainActor struct APRSMessageAidsView: View {
    enum Mode: Equatable { case compose, filter }
    @ObservedObject var library: APRSMessageLibrary
    @Binding var recipient: String
    @Binding var text: String
    var mode = Mode.compose
    @State private var showLibrary = false
    @State private var tab = APRSMessageLibraryTab.contacts
    @State private var contactEditor: ContactEditRequest?
    @State private var quickEditor: QuickEditRequest?
    @State private var chosenContact: APRSContact?
    @State private var chosenMessage: APRSQuickMessage?
    @State private var replacement: APRSQuickMessage?
    @State private var confirmReplacement = false

    private var validRecipient: Bool { (try? APRSOutboundPacket.messageRecipient(recipient)) != nil }
    private var validText: Bool { (try? APRSOutboundPacket.validateMessageText(text)) != nil }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Menu(mode == .compose ? "Contacts" : "Filter by Contact", systemImage: "person.crop.rectangle") {
                    ForEach(library.matchingContacts().prefix(8)) { contact in
                        Button(contact.favorite ? "★ \(contact.label)" : contact.label) { recipient = contact.callsign }
                    }
                    if library.contacts.isEmpty { Text("No saved APRS contacts") }
                    Divider()
                    Button("Manage Contacts…") { openLibrary(.contacts) }
                    Button(library.contact(for: recipient) == nil ? "Save This Callsign as Contact…" : "Edit This Contact…") {
                        contactEditor = .init(contact: library.contact(for: recipient), callsign: recipient)
                    }.disabled(!validRecipient || !library.writable)
                }
                if mode == .compose {
                    Menu("Quick Message", systemImage: "text.bubble") {
                        ForEach(library.matchingQuickMessages().prefix(12)) { message in
                            Button(message.title) { choose(message) }
                        }
                        if library.quickMessages.isEmpty { Text("No saved quick messages") }
                        Divider()
                        Button("Manage Quick Messages…") { openLibrary(.quickMessages) }
                        Button("Save Current Text…") { quickEditor = .init(text: text) }
                            .disabled(!validText || !library.writable)
                    }
                }
            }
            if let contact = library.contact(for: recipient), !contact.name.isEmpty {
                Text(contact.label).font(.caption).foregroundStyle(.secondary)
            }
            Text(mode == .compose ? "Selections fill the draft. Sending still requires the existing transmit controls."
                 : "Contacts filter heard conversations. This input remains receive-only.")
                .font(.caption).foregroundStyle(.secondary)
            if let issue = library.loadIssue { Text(issue).font(.caption).foregroundStyle(.orange) }
        }
        .sheet(isPresented: $showLibrary, onDismiss: {
            if let chosenContact { recipient = chosenContact.callsign }
            if let chosenMessage { choose(chosenMessage) }
            chosenContact = nil; chosenMessage = nil
        }) {
            APRSMessageLibraryView(library: library, tab: tab,
                selectContact: { chosenContact = $0 },
                selectMessage: mode == .compose ? { chosenMessage = $0 } : nil)
        }
        .sheet(item: $contactEditor) { request in
            APRSContactEditor(library: library, contact: request.contact, initialCallsign: request.callsign)
        }
        .sheet(item: $quickEditor) { request in
            APRSQuickMessageEditor(library: library, message: request.message, initialText: request.text)
        }
        .confirmationDialog("Replace the current draft text?", isPresented: $confirmReplacement, titleVisibility: .visible) {
            Button("Replace Draft Text") {
                if let replacement { text = replacement.text }
                replacement = nil
            }
            Button("Cancel", role: .cancel) { replacement = nil }
        } message: { Text(replacement?.text ?? "") }
    }
    private func openLibrary(_ tab: APRSMessageLibraryTab) {
        self.tab = tab; chosenContact = nil; chosenMessage = nil; showLibrary = true
    }
    private func choose(_ message: APRSQuickMessage) {
        guard mode == .compose else { return }
        if text.isEmpty || text == message.text { text = message.text }
        else { replacement = message; confirmReplacement = true }
    }
}

@MainActor struct APRSMessageLibraryView: View {
    @ObservedObject var library: APRSMessageLibrary
    @State var tab = APRSMessageLibraryTab.contacts
    var selectContact: ((APRSContact) -> Void)? = nil
    var selectMessage: ((APRSQuickMessage) -> Void)? = nil
    @State private var search = ""
    @State private var contactEditor: ContactEditRequest?
    @State private var quickEditor: QuickEditRequest?
    @State private var error: String?
    @State private var reset = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Library", selection: $tab) {
                    ForEach(APRSMessageLibraryTab.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).padding()
                TextField("Search names, callsigns or quick text", text: $search).textFieldStyle(.roundedBorder).padding(.horizontal)
                List {
                    Section {
                        Text("Saved on this device for all APRS connections. This is an APRS-only library; it does not access your system Contacts or sync with another device.")
                            .font(.caption).foregroundStyle(.secondary)
                        if let issue = library.loadIssue {
                            Text(issue).foregroundStyle(.orange)
                            Button("Reset Unreadable Library…", role: .destructive) { reset = true }
                        }
                        if let error { Text(error).foregroundStyle(.orange) }
                    }
                    if tab == .contacts {
                        Section("\(library.contacts.count)/200 contacts") {
                            ForEach(library.matchingContacts(search)) { contact in
                                HStack(alignment: .top) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(contact.name.isEmpty ? contact.callsign : contact.name).font(.headline)
                                        if !contact.name.isEmpty { Text(contact.callsign).font(.caption.monospaced()) }
                                        if let selectContact {
                                            Button("Use Contact") { selectContact(contact); dismiss() }.font(.caption)
                                        }
                                    }
                                    Spacer()
                                    if contact.favorite { Image(systemName: "star.fill").foregroundStyle(.yellow) }
                                    Button("Edit") { contactEditor = .init(contact: contact) }.disabled(!library.writable)
                                }.padding(.vertical, 3)
                            }
                            if library.matchingContacts(search).isEmpty { Text("No matching contacts. Add a callsign/SSID or try another search.").foregroundStyle(.secondary) }
                        }
                    } else {
                        Section("\(library.quickMessages.count)/100 quick messages") {
                            ForEach(library.matchingQuickMessages(search)) { message in
                                VStack(alignment: .leading, spacing: 5) {
                                    HStack { Text(message.title).font(.headline); Spacer(); Button("Edit") { quickEditor = .init(message: message) }.disabled(!library.writable) }
                                    Text(message.text).font(.callout).textSelection(.enabled)
                                    Text("\(message.text.utf8.count)/67 ASCII characters").font(.caption).foregroundStyle(.secondary)
                                    if let selectMessage { Button("Use in Draft") { selectMessage(message); dismiss() }.font(.caption) }
                                }.padding(.vertical, 3)
                            }
                            if library.matchingQuickMessages(search).isEmpty { Text("No matching quick messages. Add reusable text or try another search.").foregroundStyle(.secondary) }
                        }
                    }
                }.listStyle(.inset)
            }
            .studioDetailPage("Contacts & Quick Messages", symbol: "person.2",
                subtitle: "\(library.contacts.count) \(library.contacts.count == 1 ? "contact" : "contacts") · \(library.quickMessages.count) \(library.quickMessages.count == 1 ? "quick message" : "quick messages") on this device")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button(tab == .contacts ? "Add Contact" : "Add Quick Message", systemImage: "plus") {
                        if tab == .contacts { contactEditor = .init() } else { quickEditor = .init() }
                    }.disabled(!library.writable || (tab == .contacts ? library.contacts.count >= 200 : library.quickMessages.count >= 100))
                }
            }
            .sheet(item: $contactEditor) { request in APRSContactEditor(library: library, contact: request.contact, initialCallsign: request.callsign) }
            .sheet(item: $quickEditor) { request in APRSQuickMessageEditor(library: library, message: request.message, initialText: request.text) }
            .confirmationDialog("Reset the unreadable saved library?", isPresented: $reset, titleVisibility: .visible) {
                Button("Replace with Empty Contacts and Starter Messages", role: .destructive) {
                    do { try library.resetUnreadableLibrary(); error = nil } catch { self.error = error.localizedDescription }
                }
            } message: { Text("This replaces the unreadable contacts/quick-message data on this device. APRS station history, conversations and radio settings are kept.") }
        }
        #if os(macOS)
        .frame(minWidth: 560, idealWidth: 640, minHeight: 560)
        #endif
    }
}

@MainActor struct APRSContactEditor: View {
    @ObservedObject var library: APRSMessageLibrary
    var contact: APRSContact? = nil
    var initialCallsign = ""
    @State private var name = ""
    @State private var callsign = ""
    @State private var favorite = false
    @State private var error: String?
    @State private var deleting = false
    @Environment(\.dismiss) private var dismiss
    private var validation: String? {
        do { _ = try APRSContact.make(name: name, callsign: callsign, favorite: favorite); return nil }
        catch { return error.localizedDescription }
    }
    var body: some View {
        NavigationStack {
            Form {
                TextField("Name (optional)", text: $name)
                TextField("Callsign / SSID", text: $callsign).autocorrectionDisabled()
                Toggle("Favorite contact", isOn: $favorite)
                Text("SSID matters: N0CALL-7 and N0CALL-9 are separate contacts. -0 is saved as the bare callsign. Saving a contact does not change a draft or transmit.")
                    .font(.caption).foregroundStyle(.secondary)
                if let validation, !callsign.isEmpty { Text(validation).font(.caption).foregroundStyle(.orange) }
                if let error { Text(error).foregroundStyle(.orange) }
                if contact != nil { Button("Delete Contact…", role: .destructive) { deleting = true } }
            }
            .studioDetailPage(contact == nil ? "Add APRS Contact" : "Edit APRS Contact",
                symbol: "person.crop.circle", subtitle: "APRS contacts on this device")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do { try library.saveContact(id: contact?.id, name: name, callsign: callsign, favorite: favorite); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }.disabled(validation != nil || !library.writable)
                }
            }
            .onAppear { name = contact?.name ?? ""; callsign = contact?.callsign ?? initialCallsign; favorite = contact?.favorite ?? false }
            .confirmationDialog("Delete this APRS contact?", isPresented: $deleting, titleVisibility: .visible) {
                Button("Delete Contact", role: .destructive) {
                    do { if let contact { try library.deleteContact(contact.id) }; dismiss() } catch { self.error = error.localizedDescription }
                }
            }
        }
        .formStyle(.grouped)
        #if os(macOS)
        .frame(minWidth: 500, minHeight: 340)
        #endif
    }
}

@MainActor struct APRSQuickMessageEditor: View {
    @ObservedObject var library: APRSMessageLibrary
    var message: APRSQuickMessage? = nil
    var initialText = ""
    @State private var title = ""
    @State private var text = ""
    @State private var error: String?
    @State private var deleting = false
    @Environment(\.dismiss) private var dismiss
    private var validation: String? {
        do { _ = try APRSQuickMessage.make(title: title, text: text); return nil }
        catch { return error.localizedDescription }
    }
    var body: some View {
        NavigationStack {
            Form {
                TextField("Title", text: $title)
                TextField("Message text", text: $text, axis: .vertical).lineLimit(3...6).autocorrectionDisabled()
                Text("\(text.utf8.count)/67 ASCII characters").font(.caption).foregroundStyle(.secondary)
                Text("Plain text only. Choosing a quick message fills a draft; it does not send. Existing draft text is replaced only after confirmation.")
                    .font(.caption).foregroundStyle(.secondary)
                if let validation, !title.isEmpty || !text.isEmpty { Text(validation).font(.caption).foregroundStyle(.orange) }
                if let error { Text(error).foregroundStyle(.orange) }
                if message != nil { Button("Delete Quick Message…", role: .destructive) { deleting = true } }
            }
            .studioDetailPage(message == nil ? "Add Quick Message" : "Edit Quick Message",
                symbol: "text.bubble", subtitle: "Reusable text for APRS drafts")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do { try library.saveQuickMessage(id: message?.id, title: title, text: text); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }.disabled(validation != nil || !library.writable)
                }
            }
            .onAppear { title = message?.title ?? ""; text = message?.text ?? initialText }
            .confirmationDialog("Delete this quick message?", isPresented: $deleting, titleVisibility: .visible) {
                Button("Delete Quick Message", role: .destructive) {
                    do { if let message { try library.deleteQuickMessage(message.id) }; dismiss() } catch { self.error = error.localizedDescription }
                }
            }
        }
        .formStyle(.grouped)
        #if os(macOS)
        .frame(minWidth: 500, minHeight: 400)
        #endif
    }
}
