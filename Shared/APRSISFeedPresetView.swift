import SwiftUI

@MainActor struct APRSISFeedPresetView: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var store: APRSISFeedPresetStore
    @Binding var settings: APRSISSettings
    var loadDisabled: Bool
    var isConnected: Bool
    var load: (UUID) throws -> Void
    @State private var expanded = false
    @State private var selectedID: UUID?
    @State private var name = ""
    @State private var issue: String?
    @State private var notice: String?
    @State private var deleting: APRSISFeedPreset?
    @State private var resetting = false
    private var selected: APRSISFeedPreset? { store.presets.first { $0.id == selectedID } }
    private var subscription: APRSISSubscription? { try? settings.subscription }

    init(store: APRSISFeedPresetStore, settings: Binding<APRSISSettings>, loadDisabled: Bool,
         load: @escaping (UUID) throws -> Void, isConnected: Bool = false,
         initiallyExpanded: Bool = false, initialSelection: UUID? = nil) {
        self.store = store; self._settings = settings; self.loadDisabled = loadDisabled; self.load = load
        self.isConnected = isConnected
        _expanded = State(initialValue: initiallyExpanded)
        _selectedID = State(initialValue: initialSelection)
        _name = State(initialValue: store.presets.first { $0.id == initialSelection }?.name ?? "")
    }

    var body: some View {
        DisclosureGroup("Feed presets", isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Save area, radius and followed callsigns on this device. Login and server settings stay separate.")
                    .font(.caption).foregroundStyle(.secondary)
                if let loadIssue = store.loadIssue {
                    Text(loadIssue).font(.caption).foregroundStyle(.orange)
                    Button("Reset Saved Presets…", role: .destructive) { resetting = true }
                } else {
                    Picker("Saved feed", selection: $selectedID) {
                        Text("Choose a preset").tag(Optional<UUID>.none)
                        ForEach(store.presets) { Text($0.name).tag(Optional($0.id)) }
                    }.pickerStyle(.menu)
                    if let selected {
                        Text(selected.summary).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Load Preset") {
                            perform {
                                try load(selected.id)
                                notice = isConnected ? "Loaded \(selected.name). Changes not applied. Choose Apply Feed." : "Loaded \(selected.name). Connect when ready."
                            }
                        }.disabled(loadDisabled)
                        if loadDisabled {
                            Text("Finish the location request before loading a preset.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    TextField("Preset name · e.g. Home or Traveling", text: $name)
                        .accessibilityLabel("Feed preset name")
                    Button("Save Current Feed as New Preset") {
                        perform {
                            guard let subscription else { throw APRSISConfigurationError.invalid("Choose a valid area or followed callsigns first.") }
                            selectedID = try store.save(name: name, subscription: subscription)
                            notice = "Saved feed preset."
                        }
                    }.disabled(subscription == nil || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if subscription == nil {
                        Text("Choose a valid area or followed callsigns before saving. A login is not required to save a feed.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let selected {
                        Button("Update Selected Feed") {
                            perform {
                                guard let subscription else { throw APRSISConfigurationError.invalid("Choose a valid area or followed callsigns first.") }
                                try store.update(id: selected.id, subscription: subscription)
                                notice = "Updated \(selected.name)."
                            }
                        }.disabled(subscription == nil)
                        Button("Rename Selected Preset") {
                            perform { try store.rename(id: selected.id, name: name); notice = "Renamed preset." }
                        }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        Button("Delete Selected Preset…", role: .destructive) { deleting = selected }
                    }
                    if store.presets.isEmpty { Text("No saved feed presets yet.").font(.caption).foregroundStyle(.secondary) }
                }
                if let issue { Text(issue).font(.caption).foregroundStyle(.orange) }
                if let notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: studio ? .infinity : nil, alignment: .leading)
            .studioDetailPanel(studio)
            .padding(.top, 6)
        }
        .onChange(of: selectedID) { _, _ in name = selected?.name ?? ""; issue = nil; notice = nil }
        .onChange(of: store.presets.map(\.id)) { _, ids in
            if let selectedID, !ids.contains(selectedID) { self.selectedID = nil }
        }
        .confirmationDialog("Delete this feed preset?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            if let deleting {
                Button("Delete \(deleting.name)", role: .destructive) {
                    perform { try store.remove(id: deleting.id); self.deleting = nil; notice = "Deleted preset." }
                }
            }
        } message: { Text("This removes only the saved preset. Current feed settings and reception are retained.") }
        .confirmationDialog("Reset saved feed presets?", isPresented: $resetting, titleVisibility: .visible) {
            Button("Reset Saved Presets", role: .destructive) { perform { try store.resetUnreadable(); selectedID = nil } }
        } message: { Text("Replace the unreadable preset data with an empty list. Connection settings and histories are retained.") }
    }

    private func perform(_ action: () throws -> Void) {
        issue = nil; notice = nil
        do { try action() } catch { issue = error.localizedDescription }
    }
}
