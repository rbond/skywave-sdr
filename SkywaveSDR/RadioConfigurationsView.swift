import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct RadioConfigurationsView: View {
    @Environment(\.studioMapDetail) private var studio
    @StateObject private var model: RadioConfigurationModel
    @ObservedObject private var usage = KenwoodUseMonitor.shared
    @Environment(\.dismiss) private var dismiss
    @State private var deleteRequested = false
    @State private var fileError: String?
    init(port: SerialPacketPort) { _model = StateObject(wrappedValue: RadioConfigurationModel(port: port)) }
    init(model: RadioConfigurationModel) { _model = StateObject(wrappedValue: model) }
    private var blocker: String? { model.busy ? nil : usage.startBlocker(for: model.port.id) }
    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 9 : 12) {
            let subtitle = "\(model.port.name) · USB first · Supported operating settings"
            HStack {
                if studio {
                    StudioToolHeading(title: "Radio Configurations", symbol: "externaldrive", subtitle: subtitle)
                } else {
                    Label("Radio Configurations", systemImage: "externaldrive").font(.title2.bold())
                }
                Spacer()
                Button("Done") { dismiss() }.disabled(model.busy)
            }
            if !studio { Text(subtitle).font(.callout).foregroundStyle(.secondary) }
            VStack(alignment: .leading, spacing: studio ? 8 : 12) {
                TextField("Snapshot name", text: $model.name).textFieldStyle(.roundedBorder).disabled(model.busy)
                HStack {
                    Button("Read & Save Current Setup") { Task { await model.capture() } }.disabled(model.busy || blocker != nil)
                    Button("Import…", action: importFile).disabled(model.busy)
                    Spacer()
                    if model.busy { ProgressView().controlSize(.small) }
                }
            }
            .studioToolPanel(studio)
            if let blocker { Text(blocker).font(.callout).foregroundStyle(.orange) }
            KenwoodControlRecoveryView()
            HSplitView {
                VStack(alignment: .leading, spacing: 6) {
                    if studio {
                        StudioMapListHeader(title: "Snapshots", count: model.configurations.count, symbol: "archivebox")
                    }
                    List(selection: $model.selectedID) {
                        ForEach(model.configurations) { item in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.name).fontWeight(.medium)
                                Text("\(item.settings.model) · \(item.capturedAt.formatted(date: .abbreviated, time: .shortened))\(item.recovery ? " · Recovery" : "")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }.tag(item.id)
                        }
                    }
                    .scrollContentBackground(studio ? .hidden : .automatic)
                    .disabled(model.busy)
                }
                .studioToolPanel(studio, padding: 8)
                .frame(minWidth: 230, idealWidth: 250, maxWidth: 280)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if let selected = model.selected {
                            MapSelectionTitle(title: selected.name, symbol: "radio")
                            Text("Firmware \(selected.settings.firmware ?? "unknown")").font(.caption)
                            ForEach(KenwoodBand.allCases) { band in
                                if let value = selected.settings.bands[band] {
                                    Text("\(band.label) · \(value.sourceDescription) · \(value.frequency.map(KenwoodSetupDraft.mhz) ?? "unknown") MHz · TX \(value.power?.label ?? "unknown")").font(.callout)
                                }
                            }
                            GroupBox("Capture and restore coverage") { Text(selected.coverage).font(.caption).frame(maxWidth: .infinity, alignment: .leading) }
                                .groupBoxStyle(StudioRadioSectionStyle(studio: studio))
                            if let issue = model.restoreProblem { Text(issue).font(.caption).foregroundStyle(.orange) }
                            HStack {
                                Button("Rename") { model.rename() }
                                Button("Export…", action: exportFile)
                                Button("Delete…", role: .destructive) { deleteRequested = true }
                            }.disabled(model.busy)
                            Divider()
                            Button("Read Current & Preview Restore") { Task { await model.prepareRestore() } }
                                .disabled(model.busy || blocker != nil || model.restoreProblem != nil)
                            if model.preview != nil {
                                GroupBox {
                                    VStack(alignment: .leading, spacing: 5) {
                                        if model.changes.isEmpty { Text("Reported settings already match.") }
                                        ForEach(model.changes, id: \.self) { Text($0) }
                                    }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
                                } label: {
                                    MapSelectionTitle(title: "Setting differences", symbol: "arrow.left.arrow.right")
                                }
                                .groupBoxStyle(StudioRadioSectionStyle(studio: studio))
                                Text("The preview lists setting differences. Restore also stops the TNC, reapplies saved operating settings including matching values, and reselects the saved TNC mode/data band. A recovery snapshot is saved first. Channel contents are not rewritten and Skywave transmissions are not resumed.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            if let result = model.lastResult { Text(result).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
                        } else {
                            Text("Save the radio’s current setup or select a configuration.").foregroundStyle(.secondary)
                        }
                    }.padding(12)
                }
                .studioToolPanel(studio, padding: 0)
                .frame(minWidth: 350)
            }.frame(minHeight: 320)
            if model.preview != nil {
                HStack {
                    Text("\(model.changes.count) setting differences").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Restore & Verify") { Task { await model.restore() } }
                        .buttonStyle(.borderedProminent).disabled(model.busy || blocker != nil || model.changes.isEmpty)
                }
                .studioToolPanel(studio, padding: 8)
            }
            Text(fileError ?? model.status).font(.callout).foregroundStyle(model.failed || fileError != nil ? Color.orange : Color.secondary)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        .padding(20).frame(width: 830, height: 650)
        .studioDetailCanvas(studio)
        .interactiveDismissDisabled(model.busy)
        .onDisappear { model.cancel() }
        .confirmationDialog("Delete this saved configuration?", isPresented: $deleteRequested) {
            Button("Delete", role: .destructive) { model.delete() }
        } message: { Text("The radio’s settings will not change.") }
    }
    private func importFile() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.json]; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let file = try FileHandle(forReadingFrom: url); defer { try? file.close() }
            model.importConfiguration(try file.read(upToCount: 65_537) ?? Data()); fileError = nil
        } catch { fileError = error.localizedDescription }
    }
    private func exportFile() {
        guard let selected = model.selected else { return }
        let panel = NSSavePanel(); panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = selected.name.replacingOccurrences(of: "/", with: "-") + ".skywave-radio.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let scoped = url.startAccessingSecurityScopedResource(); defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do { try selected.encoded().write(to: url, options: .atomic); fileError = nil }
        catch { fileError = error.localizedDescription }
    }
}

struct RadioConfigurationShortcut: View {
    let portID: String
    @State private var port: SerialPacketPort?
    @State private var missing = false
    var body: some View {
        Button("Radio Configurations…") {
            port = SerialPacketPort.discover().first { $0.id == portID && $0.supportsKenwoodSetup }
            missing = port == nil
        }
            .disabled(portID.isEmpty)
            .sheet(item: $port) { RadioConfigurationsView(port: $0) }
            .alert("Reconnect the selected Kenwood USB radio.", isPresented: $missing) { Button("OK", role: .cancel) {} }
    }
}
