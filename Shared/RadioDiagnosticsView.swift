import SwiftUI
import UniformTypeIdentifiers

struct DiagnosticReportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws {
        text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self)
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

@MainActor struct RadioDiagnosticTarget: Identifiable {
    let id: String
    let title: String
    var savedOnly = false
    let capture: () -> RadioDiagnosticSnapshot
}

/// Snapshots and exported reports stay frozen until the user runs checks again.
/// Providers inspect existing state; they must never open or write a radio.
@MainActor struct RadioDiagnosticsView: View {
    let targets: [RadioDiagnosticTarget]
    var initialID: String? = nil
    var showsDone = false
    var refresh: (() -> Void)? = nil
    @State private var selectedID = ""
    @State private var showSavedConnections = false
    @State private var symptom = DiagnosticSymptom.overview
    @State private var report: RadioDiagnosticReport?
    @State private var preview = false
    @Environment(\.dismiss) private var dismiss

    private var visibleTargets: [RadioDiagnosticTarget] {
        showSavedConnections ? targets : targets.filter { !$0.savedOnly }
    }
    private var target: RadioDiagnosticTarget? {
        let visible = visibleTargets
        return visible.first { $0.id == selectedID } ?? visible.first { $0.id == initialID } ?? visible.first
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Check a connection and get guided next steps. Checks inspect existing sessions without interrupting reception, opening a second connection or transmitting.")
                        .font(.callout).foregroundStyle(.secondary)
                    Picker("Radio connection", selection: Binding(get: { target?.id ?? "" }, set: { selectedID = $0 })) {
                        ForEach(visibleTargets) { Text($0.title).tag($0.id) }
                    }
                    if targets.contains(where: { $0.savedOnly }) {
                        Toggle("Show saved connections", isOn: $showSavedConnections)
                    }
                    Picker("What needs attention?", selection: $symptom) {
                        ForEach(DiagnosticSymptom.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Button("Run Checks", systemImage: "stethoscope") { runChecks() }
                        .disabled(target == nil)
                }
                if let report {
                    Section("Check results") {
                        Text("Captured \(report.capturedAt.formatted(date: .omitted, time: .standard)). Run checks again after changing your setup.")
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(report.checks) { check in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(alignment: .firstTextBaseline) {
                                    Label(check.title, systemImage: icon(check.state)).font(.headline)
                                    Spacer()
                                    Text(check.state.rawValue).font(.caption.bold()).foregroundStyle(color(check.state))
                                }
                                Text(check.detail).font(.callout)
                                if let next = check.nextStep {
                                    Text("Next: \(next)").font(.callout).foregroundStyle(.secondary)
                                }
                            }.padding(.vertical, 4)
                        }
                    }
                    Section("Support report") {
                        Button("Preview Support Report", systemImage: "doc.text.magnifyingglass") { preview = true }
                        Text("Review before exporting. Callsigns, locations, packet/message contents, device identifiers and credentials are excluded. Nothing uploads automatically.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)
            .studioDetailPage("Diagnostics & Support", symbol: "stethoscope",
                subtitle: target?.title ?? "No connection selected")
            .toolbar {
                if showsDone { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            }
            .onAppear {
                selectedID = target?.id ?? ""
                runChecks()
            }
            .onChange(of: selectedID) { _, _ in runChecks() }
            .onChange(of: initialID) { _, id in
                if let id, visibleTargets.contains(where: { $0.id == id }) { selectedID = id }
            }
            .onChange(of: symptom) { _, _ in runChecks() }
            .onChange(of: visibleTargets.map(\.id)) { _, ids in
                if !ids.contains(selectedID) { selectedID = target?.id ?? "" }
            }
            .sheet(isPresented: $preview) {
                if let report { DiagnosticReportPreview(text: report.text()) }
            }
        }
        #if os(macOS)
        .frame(minWidth: 640, minHeight: 540)
        #endif
    }

    private func runChecks() {
        refresh?()
        guard let target else { report = nil; return }
        let snapshot = target.capture()
        let now = Date.now
        RadioDiagnosticEvents.shared.record(.checksRun, for: snapshot.connection, at: now)
        report = RadioDiagnosticReport(snapshot: snapshot, symptom: symptom, at: now,
            events: RadioDiagnosticEvents.shared.recent(for: snapshot.connection))
    }
    private func icon(_ state: RadioDiagnosticCheck.State) -> String {
        switch state {
        case .passed: "checkmark.circle.fill"
        case .attention: "exclamationmark.triangle.fill"
        case .waiting: "clock"
        case .unavailable: "minus.circle"
        case .unknown: "questionmark.circle"
        }
    }
    private func color(_ state: RadioDiagnosticCheck.State) -> Color {
        switch state {
        case .passed: .green
        case .attention: .orange
        default: .secondary
        }
    }
}

@MainActor struct DiagnosticReportPreview: View {
    let text: String
    @State private var exporting = false
    @State private var exportError: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("This is exactly what will be exported. Raw app logs are not attached.")
                        .font(.callout).foregroundStyle(.secondary)
                    if let exportError { Text(exportError).foregroundStyle(.orange) }
                    Text(text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.padding()
            }
            .studioDetailPage("Support Report Preview", symbol: "doc.text.magnifyingglass",
                subtitle: "Review the contents before exporting")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Export…") { exportError = nil; exporting = true } }
            }
            .fileExporter(isPresented: $exporting, document: DiagnosticReportDocument(text: text),
                          contentType: .plainText, defaultFilename: "Skywave-Support-Report") { result in
                if case .failure = result { exportError = "The report could not be saved. Choose another location and try again." }
            }
        }
        #if os(macOS)
        .frame(minWidth: 640, minHeight: 540)
        #endif
    }
}
