import SwiftUI

/// Keep the correction tied to the selected session, independent of the live receiver.
struct HistoricalProfileRow: View {
    let run: OvernightSession
    let notebook: DiscoveryNotebook
    let journal: SignalJournalStore
    var setups: [DiscoverySetup] = []
    var isCheckpoint = false
    let pending: (UUID) -> Bool
    let onSave: (HistoricalProfileResult) -> Void
    @State private var selection: OvernightSession?

    var body: some View {
        HStack {
            Text(run.setup?.label ?? "No saved profile")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            if run.completion != nil && !isCheckpoint {
                Button("Correct historical profile…", systemImage: "pencil") { selection = run }
                    .controlSize(.small).fixedSize()
                    .help("Correct the antenna or location for this session without changing the live profile.")
            }
        }
        .sheet(item: $selection) { selected in
            HistoricalProfileView(run: selected, notebook: notebook, journal: journal, setups: setups, pending: pending) { result in
                notebook.updateHistoricalProfile(result)
                onSave(result)
            }
        }
    }
}

struct HistoricalProfileView: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let run: OvernightSession
    let notebook: DiscoveryNotebook
    let journal: SignalJournalStore
    var setups: [DiscoverySetup] = []
    let pending: (UUID) -> Bool
    let onSave: (HistoricalProfileResult) -> Void

    private enum Stage {
        case editing
        case review(HistoricalProfilePreview)
        case saved(HistoricalProfileResult)
    }

    @Environment(\.dismiss) private var dismiss
    @State private var stage = Stage.editing
    @State private var antenna = ""
    @State private var site = ""
    @State private var working = false
    @State private var issue = ""

    private var newAntenna: String { antenna.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var newSite: String { site.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var tooLong: Bool { newAntenna.count > 60 || newSite.count > 60 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if studio {
                StudioToolHeading(title: "Correct historical profile", symbol: "antenna.radiowaves.left.and.right",
                                  subtitle: run.receiver)
            } else {
                Label("Correct historical profile", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.title2.bold())
            }
            VStack(alignment: .leading, spacing: 4) {
                if !studio { Text(run.receiver).font(.headline) }
                Text(run.start.formatted(date: .abbreviated, time: .standard) + " – " +
                     run.through.formatted(date: .abbreviated, time: .standard))
                    .foregroundStyle(.secondary).font(.callout)
            }
            Divider()
            switch stage {
            case .editing: editor
            case .review(let preview): review(preview)
            case .saved(let result): success(result)
            }
            if !issue.isEmpty {
                Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            actions
        }
        .onChange(of: antenna) { _, _ in issue = "" }
        .onChange(of: site) { _, _ in issue = "" }
        .textFieldStyle(.roundedBorder)
        .frame(width: 548, alignment: .leading).padding(20)
        .studioDetailCanvas(studio)
        .interactiveDismissDisabled(working)
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Enter only the labels you want to replace. Each blank field keeps the original value on every record.")
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 12) {
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    Text("Recorded for this session")
                    Text("Replacement")
                }.font(.callout.bold()).foregroundStyle(.secondary)
                GridRow {
                    Text("Antenna")
                    Text(run.setup?.antenna ?? "Unassigned")
                        .frame(width: 198, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    replacement("Antenna", value: $antenna, key: \.antenna)
                }
                GridRow {
                    Text("Location")
                    Text(run.setup?.site ?? "Unassigned")
                        .frame(width: 198, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    replacement("Location", value: $site, key: \.site)
                }
            }.studioToolPanel(studio)
            if tooLong {
                Text("Use up to 60 characters per label.").foregroundStyle(.orange)
            }
            Text("This changes saved labels for one receiver session only. Live profiles, location coordinates, recordings and review decisions stay as they are.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func replacement(_ title: String, value: Binding<String>, key: KeyPath<DiscoverySetup, String>) -> some View {
        let names = Set(setups.map { $0[keyPath: key] }).filter { !$0.isEmpty }.sorted()
        return HStack(spacing: 4) {
            TextField(title, text: value, prompt: Text("Leave unchanged"))
            if !names.isEmpty {
                Menu {
                    Button("Leave unchanged") { value.wrappedValue = "" }
                    Divider()
                    ForEach(names, id: \.self) { name in
                        Button(name) { value.wrappedValue = name }
                    }
                } label: { Image(systemName: "list.bullet") }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel("Choose a recorded " + title.lowercased())
                .help("Choose an existing " + title.lowercased() + " name")
            }
        }
    }

    private func review(_ preview: HistoricalProfilePreview) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Review changes").font(.headline)
                Spacer()
                Text(preview.changes == 1 ? "1 metadata file" : "\(preview.changes) metadata files")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 9) {
                change("Antenna", from: run.setup?.antenna, to: newAntenna)
                change("Location", from: run.setup?.site, to: newSite)
            }.fixedSize(horizontal: false, vertical: true)
            HStack {
                count("Training samples", preview.samples)
                count("Journal entries", preview.entries)
                count("History windows", preview.windows)
            }.padding(12).discoverySurface(studio, classicOpacity: 0.5, radius: 9)
            if preview.changes == 0 {
                Text("These labels already match. No changes are needed.").foregroundStyle(.secondary)
            } else {
                Text("The replacement applies to all linked records, including those with different labels. Skywave will back up the original files before applying changes.")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func change(_ label: String, from: String?, to: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            if to.isEmpty {
                Text("Keep each original label")
            } else {
                Text((from ?? "Unassigned") + " → " + to).bold()
            }
        }
    }

    private func count(_ title: String, _ value: Int) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            Text(value.formatted()).font(.title3.bold()).monospacedDigit()
                .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func success(_ result: HistoricalProfileResult) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Profile corrected", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.mint)
            Text(result.preview.revised.label).fixedSize(horizontal: false, vertical: true)
            Text("Backup of original files").font(.callout.bold())
            Text(result.backup.path).font(.callout).foregroundStyle(.secondary)
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Open backup", systemImage: "folder") { NSWorkspace.shared.open(result.backup) }
                Button("Copy path", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(result.backup.path, forType: .string)
                }
            }
        }
    }

    private var actions: some View {
        HStack {
            if working { ProgressView().controlSize(.small) }
            Spacer()
            switch stage {
            case .editing:
                cancel
                Button(working ? "Checking records…" : "Review changes") { prepare() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(tooLong || run.completion == nil)
            case .review(let preview):
                Button("Back") { issue = ""; stage = .editing }
                cancel
                Button(working ? "Saving…" : "Apply correction") { apply(preview) }
                    .buttonStyle(.borderedProminent)
                    .disabled(preview.changes == 0 || run.completion == nil)
            case .saved:
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.disabled(working)
    }

    private var cancel: some View {
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
    }

    private func prepare() {
        guard !newAntenna.isEmpty || !newSite.isEmpty else {
            issue = "No changes to review. Enter a replacement antenna or location."
            return
        }
        let edit = HistoricalProfileEdit(antenna: newAntenna.isEmpty ? nil : newAntenna,
                                         site: newSite.isEmpty ? nil : newSite)
        perform { service in
            notebook.waitForWrites()
            stage = .review(try await service.preview(run: run, edit: edit))
        }
    }

    private func apply(_ preview: HistoricalProfilePreview) {
        perform { service in
            let result = try await service.apply(preview)
            stage = .saved(result)
            onSave(result)
        }
    }

    private func perform(_ action: @escaping @MainActor (HistoricalProfiles) async throws -> Void) {
        guard !working, run.completion != nil else { return }
        guard !pending(run.id) else {
            issue = "Skywave is finishing the last captures for this session. Try again in a moment."
            return
        }
        working = true
        issue = ""
        Task { @MainActor in
            defer { working = false }
            do { try await action(HistoricalProfiles(root: notebook.reports.root, journal: journal)) }
            catch {
                issue = error.localizedDescription
                stage = .editing
            }
        }
    }
}
