import SwiftUI

struct LocationProfileControls: View {
    @ObservedObject var session: RadioSession
    @State private var edit: ProfileEdit?
    var compact = false

    var body: some View {
        Group {
            if compact {
                Menu {
                    Picker("Location Profile", selection: Binding(get: { session.activeProfileID }, set: session.selectProfile)) {
                        ForEach(session.locationProfiles) { profile in
                            Text(profile.name).tag(profile.id)
                        }
                    }.pickerStyle(.inline)
                    Divider()
                    Button("New Profile…") { edit = .create }
                    if let profile = session.activeProfile {
                        Button("Rename Current Profile…") { edit = .rename(profile) }
                    }
                } label: {
                    Label(session.activeProfile?.name ?? "Location", systemImage: "mappin.and.ellipse")
                        .lineLimit(1)
                }
                .menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel("Location profile")
                .accessibilityValue(session.activeProfile?.name ?? "No selection")
            } else { regular }
        }
        .controlSize(.small)
        .disabled(session.activeBand == .pins || session.locationProfiles.isEmpty)
        .help(session.activeBand == .pins ? "Stop scanning pins before changing profiles." : "Choose which location’s pins to show.")
        .sheet(item: $edit) { edit in
            LocationProfileEditor(edit: edit, session: session)
        }
    }

    private var regular: some View {
        HStack(spacing: 10) {
            Picker("Location Profile", selection: Binding(get: { session.activeProfileID }, set: session.selectProfile)) {
                ForEach(session.locationProfiles) { profile in
                    Text(profile.name).tag(profile.id)
                }
            }
            .frame(maxWidth: 280, alignment: .leading)

            Menu("Manage Profiles") {
                Button("New Profile…") { edit = .create }
                if let profile = session.activeProfile {
                    Button("Rename Current Profile…") { edit = .rename(profile) }
                }
            }
            .fixedSize()
            Spacer()
        }

    }
}

private enum ProfileEdit: Identifiable {
    case create
    case rename(LocationProfile)

    var id: Int64 { profile?.id ?? 0 }
    var profile: LocationProfile? {
        if case .rename(let profile) = self { return profile }
        return nil
    }
}

private struct LocationProfileEditor: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let edit: ProfileEdit
    let session: RadioSession
    @Environment(\.dismiss) private var dismiss
    @FocusState private var editingName: Bool
    @State private var name: String
    @State private var error: String?

    init(edit: ProfileEdit, session: RadioSession) {
        self.edit = edit
        self.session = session
        _name = State(initialValue: edit.profile?.name ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            let title = edit.profile == nil ? "New Location Profile" : "Rename Location Profile"
            if studio {
                StudioToolHeading(title: title, symbol: "mappin.and.ellipse", subtitle: "Pinned stations")
            } else { Text(title).font(.title2.bold()) }
            TextField("Location name", text: $name, prompt: Text("e.g. Baltimore"))
                .textFieldStyle(.roundedBorder)
                .focused($editingName)
            if let error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(edit.profile == nil ? "Create" : "Save", action: save)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22)
        .frame(width: 390)
        .studioDetailCanvas(studio)
        .onAppear { editingName = true }
    }

    private func save() {
        do {
            if let profile = edit.profile {
                try session.renameProfile(profile.id, to: name)
            } else {
                try session.createProfile(name: name)
            }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
