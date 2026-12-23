import SwiftUI

@MainActor final class SignalJournal: ObservableObject {
    @Published var entries = [SignalDiscovery]()
    @Published var warning = ""
    let store: SignalJournalStore
    init(store: SignalJournalStore = .shared) { self.store = store }

    func refresh() async {
        do {
            let result = try await store.list()
            entries = result.records
            warning = result.unreadable > 0 ? "\(result.unreadable) journal entries could not be read." : ""
        } catch { warning = error.localizedDescription }
    }
}

struct SignalJournalDraft: Identifiable {
    var entry: SignalDiscovery
    let media: SignalDiscoveryMedia?
    var id: UUID { entry.id }
}

struct SignalDiscoveryEditor: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    @ObservedObject var journal: SignalJournal
    @State var draft: SignalJournalDraft
    @State private var saving = false
    @State private var error = ""
    @Environment(\.dismiss) private var dismiss

    private var saveIssue: String? {
        if draft.entry.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Enter a station or signal name to save this observation."
        }
        if draft.entry.dx != nil && draft.entry.status != .confirmed {
            return "Only confirmed discoveries can go in the DX logbook. If you’re unsure, turn off Include in DX logbook and save the observation for later."
        }
        return nil
    }

    var body: some View {
        let title = draft.media == nil ? "Edit Discovery" : draft.entry.bookmark != nil ? "Save Bookmark" : "Save Discovery"
        let date = SignalDiscovery.utc(draft.entry.observation.scheduleTime ?? draft.entry.date)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if studio {
                    StudioToolHeading(title: title, symbol: draft.entry.bookmark == nil ? "book.closed" : "bookmark",
                                      subtitle: date)
                } else {
                    Label(title, systemImage: "book.closed").font(.title2.bold())
                }
                Spacer()
                SkywaveHelpButton(.idSave, status: saveIssue)
            }
            if !studio { Text(date).foregroundStyle(.secondary) }
            identification
            Text("Notes").font(.headline)
            TextEditor(text: $draft.entry.notes).font(.body).frame(height: 112)
                .scrollContentBackground(studio ? .hidden : .automatic)
                .border(.secondary.opacity(studio ? 0 : 0.3))
                .studioToolPanel(studio, padding: 6)
            if let media = draft.media {
                Text(["Measurements", media.rows.isEmpty ? nil : "waterfall", media.clip == nil ? nil : "audio excerpt"]
                    .compactMap { $0 }.joined(separator: " · ") + " · Stored on this Mac")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    saving = true
                    Task {
                        do {
                            try await journal.store.save(draft.entry, media: draft.media)
                            await journal.refresh()
                            dismiss()
                        } catch { self.error = error.localizedDescription; saving = false }
                    }
                }.keyboardShortcut(.defaultAction)
                    .disabled(saveIssue != nil)
            }
        }.padding(20).frame(width: 475).studioDetailCanvas(studio)
            .disabled(saving).interactiveDismissDisabled(saving)
    }

    private var identification: some View {
        VStack(alignment: .leading, spacing: 12) {
            if studio {
                HStack {
                    Text(draft.entry.observation.frequencyLabel).font(.headline.monospacedDigit())
                        .foregroundStyle(StudioDeskColors.highlight)
                    Spacer()
                    Text(draft.entry.observation.mode).font(.callout).foregroundStyle(.secondary)
                }
            }
            TextField("Station or signal name", text: $draft.entry.title).textFieldStyle(.roundedBorder)
            Picker("Identification", selection: $draft.entry.status) {
                ForEach(SignalDiscovery.Status.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            if draft.entry.dxEligible {
                Toggle("Include in DX logbook", isOn: Binding(
                    get: { draft.entry.dx != nil },
                    set: { draft.entry.dx = $0 ? DXReport() : nil }))
                if let report = Binding($draft.entry.dx) {
                    HStack {
                        TextField("Transmitter country", text: report.country)
                        TextField("Site (optional)", text: report.site)
                    }.textFieldStyle(.roundedBorder)
                    Picker("Readability", selection: report.quality) {
                        ForEach(1...5, id: \.self) { Text("\($0)").tag($0) }
                    }.pickerStyle(.segmented)
                    Text("1 = unintelligible, 5 = perfectly clear. Verify the station and choose Confirmed to log it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }.studioToolPanel(studio)
    }
}

struct SignalJournalView: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    @ObservedObject var journal: SignalJournal
    @ObservedObject var desk: SignalIDDesk
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    var bookmarksOnly = false
    @State var selected: UUID?
    var restrictedID: UUID? = nil
    var onOpen: (() -> Void)? = nil
    @State private var draft: SignalJournalDraft?
    @State private var deleting: SignalDiscovery?
    @State private var error = ""
    @State private var busy = false

    private var filtered: [SignalDiscovery] {
        journal.entries.filter { entry in
            if let restrictedID, entry.id != restrictedID { return false }
            if bookmarksOnly && entry.bookmark == nil { return false }
            let terms = [entry.monitorPlanName ?? "", entry.setup?.label ?? "", entry.title, entry.confirmedDX?.label ?? "", entry.status.rawValue, entry.notes, entry.observation.sourceLabel,
                         entry.observation.frequencyLabel, String(entry.frequency / 1e6)] + entry.suggestions
            return search.isEmpty || terms.contains { $0.localizedStandardContains(search) }
        }
    }

    private func journalHelp(hasResults: Bool) -> String? {
        if !error.isEmpty { return error }
        if !journal.warning.isEmpty { return journal.warning }
        if !hasResults && !search.isEmpty { return "No saved entries match. Clear the search to see the whole list." }
        if bookmarksOnly { return "This list includes bookmarks only. Open Journal in Signal ID to see all saved discoveries." }
        if !hasResults { return "Choose Save Discovery in Signal ID or Bookmark in Signal Discovery to add your first entry." }
        return nil
    }

    var body: some View {
        let records = filtered
        let title = bookmarksOnly ? "Signal Bookmarks" : "Signal Journal"
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if studio {
                    StudioToolHeading(title: title, symbol: bookmarksOnly ? "bookmark" : "book.closed",
                        subtitle: records.count == 1 ? "1 entry" : "\(records.count) entries")
                } else {
                    Label(title, systemImage: "book.closed").font(.title2.bold())
                }
                Spacer()
                SkywaveHelpButton(.idJournal, status: journalHelp(hasResults: !records.isEmpty))
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if restrictedID == nil {
                TextField("Find a signal, frequency, plan, status or note", text: $search).textFieldStyle(.roundedBorder)
            }
            HStack(spacing: 16) {
                List(records, selection: $selected) { entry in row(entry).tag(entry.id) }
                    .scrollContentBackground(studio ? .hidden : .automatic)
                    .studioToolPanel(studio, padding: 3)
                    .frame(width: 285)
                if let entry = records.first(where: { $0.id == selected }) ?? records.first {
                    detail(entry)
                } else if restrictedID != nil {
                    ContentUnavailableView("Capture unavailable", systemImage: "book.closed",
                        description: Text("This waterfall may have expired or been deleted."))
                } else {
                    ContentUnavailableView("No discoveries", systemImage: "book",
                        description: Text("Save a live observation or recording in Signal ID, or try another search."))
                }
            }
            if !journal.warning.isEmpty { Text(journal.warning).foregroundStyle(.orange) }
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
        }
        .frame(width: 770, height: 460).padding(20)
        .studioDetailCanvas(studio)
        .disabled(busy).interactiveDismissDisabled(busy)
        .sheet(item: $draft) { SignalDiscoveryEditor(journal: journal, draft: $0) }
        .alert("Delete this discovery and its saved media?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), presenting: deleting) { entry in
            Button("Delete", role: .destructive) {
                busy = true
                Task {
                    defer { busy = false }
                    do {
                        try await journal.store.remove(entry.id)
                        if desk.observation?.savedID == entry.id { desk.clear() }
                        await journal.refresh()
                        selected = nil
                        if restrictedID != nil { dismiss() }
                    } catch { self.error = error.localizedDescription }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { entry in Text(entry.title) }
    }

    private func row(_ entry: SignalDiscovery) -> some View {
        let target = entry.observation
        let label = "\(entry.status.rawValue) · \(target.frequencyLabel)"
        return VStack(alignment: .leading, spacing: 4) {
            Text(entry.title).bold().lineLimit(2)
            Text(label)
            Text(SignalDiscovery.utc(target.scheduleTime ?? entry.date)).foregroundStyle(.secondary)
        }.font(.callout).padding(.vertical, 4)
    }

    private func detail(_ entry: SignalDiscovery) -> some View {
        let target = entry.observation
        return VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    Text(entry.title).font(.title2.bold())
                    if studio {
                        StudioStatus(label: entry.status.rawValue, color: entry.status == .confirmed ? .green :
                            entry.status == .possible ? .orange : .secondary)
                    } else {
                        Text(entry.status.rawValue).foregroundStyle(.tint)
                    }
                    if let report = entry.confirmedDX { Text("DX · " + report.label).bold() }
                    if studio {
                        Text(target.frequencyLabel).font(.title3.bold().monospacedDigit())
                            .foregroundStyle(StudioDeskColors.highlight)
                        Text([entry.mode?.rawValue ?? target.mode, target.sourceLabel]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                    } else {
                        Text([target.frequencyLabel, entry.mode?.rawValue ?? target.mode, target.sourceLabel]
                            .filter { !$0.isEmpty }.joined(separator: " · "))
                    }
                    if let setup = entry.setup { Text(setup.label).foregroundStyle(.secondary) }
                    if let name = entry.monitorPlanName {
                        Label(name, systemImage: "waveform.badge.magnifyingglass").font(.headline)
                        if let margin = entry.monitorMargin {
                            Text(String(format: "%.1f dB above noise", margin)).font(.callout)
                        }
                        if let expiry = entry.monitorExpires {
                            Text("Expires " + expiry.formatted(date: .abbreviated, time: .shortened) +
                                 ". Saving an edit keeps this capture.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    JournalWaterfallPreview(store: journal.store, entry: entry)
                    if let bookmark = entry.bookmark {
                        HStack {
                            SignalTrailView(trail: bookmark.trail).frame(width: 110, height: 60)
                            VStack(alignment: .leading) {
                                Text("Reception · \(bookmark.trail.quality)/100").bold()
                                Text("\(bookmark.strengths.count) strength samples · Peak " +
                                    String(format: "%+.1f dB", bookmark.strengths.max() ?? 0)).font(.caption)
                            }
                        }
                    }
                    if let time = target.scheduleTime { Text(SignalDiscovery.utc(time)) }
                    else { Text("Imported " + SignalDiscovery.utc(entry.date)) }
                    if let filter = entry.filter { Text("Channel filter · " + SignalReference.hz(Double(filter))) }
                    if let width = entry.measurements.width {
                        let label = entry.measurements.waterfallBinHz != nil ? "Estimated RF width" :
                            (entry.recording == nil ? "Occupied RF" : "Audio width")
                        Text(label + String(format: " · %.1f Hz", width))
                    }
                    if !entry.notes.isEmpty { Divider(); Text(entry.notes) }
                    if !entry.suggestions.isEmpty {
                        Divider()
                        Text("Suggestions when saved").font(.headline)
                        Text(entry.suggestions.joined(separator: "\n")).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }.studioToolPanel(studio, padding: 12)
            HStack {
                Button("Delete…", role: .destructive) { deleting = entry }
                Button("Edit…") { draft = SignalJournalDraft(entry: entry, media: nil) }
                Button("Export…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    panel.canCreateDirectories = true
                    panel.prompt = "Export"
                    panel.message = "Save a new folder with notes, measurements and available audio and waterfall files."
                    guard panel.runModal() == .OK, let parent = panel.url else { return }
                    busy = true
                    error = ""
                    Task {
                        defer { busy = false }
                        do {
                            let folder = try await journal.store.export(entry, into: parent)
                            NSWorkspace.shared.activateFileViewerSelecting([folder])
                        } catch { self.error = error.localizedDescription }
                    }
                }
                Spacer()
                Button("Open & Compare") {
                    busy = true
                    Task {
                        defer { busy = false }
                        do {
                            let media = try await journal.store.media(entry.id)
                            desk.reopen(entry, media: media)
                            dismiss()
                            onOpen?()
                        } catch { self.error = error.localizedDescription }
                    }
                }.buttonStyle(.borderedProminent)
            }
        }.frame(maxWidth: .infinity)
    }
}

extension TrainingStore {
    // Background Monitoring can save the same capture in both libraries.
    // Resolve only its own sample, never a nearby frequency or timestamp.
    func inspectionDetail(for entry: SignalDiscovery) -> TrainingDetail? {
        guard !Task.isCancelled, entry.recording == nil,
              let sample = readSample(entry.id, at: folder(entry.id)),
              sample.entry.date == entry.date, sample.entry.frequency == entry.frequency,
              sample.entry.mode == entry.mode, sample.entry.monitorRunID == entry.monitorRunID else { return nil }
        return sample.detail
    }
}

struct JournalWaterfallCapture: Sendable {
    let id: UUID
    let media: SignalDiscoveryMedia
    let detail: TrainingDetail?

    init(_ entry: SignalDiscovery, in journal: SignalJournalStore) async throws {
        id = entry.id
        media = try await journal.media(entry.id)
        if entry.monitorRunID != nil {
            detail = await journal.training.inspectionDetail(for: entry)
        } else {
            detail = nil
        }
    }
}

struct SavedWaterfallControls: View {
    let entry: SignalDiscovery
    let rows: [[Float]]
    let detail: TrainingDetail?

    var body: some View {
        HStack {
            if entry.recording == nil { edge(entry.measurements.lower) }
            Spacer()
            WaterfallInspectorButton(entry: entry, rows: rows, detail: detail)
            Spacer()
            if entry.recording == nil { edge(entry.measurements.upper) }
        }.controlSize(.small)
    }

    private func edge(_ offset: Double) -> some View {
        Text(SignalReference.hz(entry.frequency + offset))
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    }
}

private struct JournalWaterfallPreview: View {
    let store: SignalJournalStore
    let entry: SignalDiscovery
    @State private var capture: JournalWaterfallCapture?

    var body: some View {
        VStack(spacing: 5) {
            if let capture, capture.id == entry.id, !capture.media.rows.isEmpty {
                let rows = capture.media.rows
                WaterfallView(rows: rows, historyDepth: rows.count).id(entry.id)
                    .frame(height: 86).clipShape(RoundedRectangle(cornerRadius: 6))
                SavedWaterfallControls(entry: entry, rows: rows, detail: capture.detail)
            }
        }
        .task(id: entry.id) {
            capture = nil
            let result = try? await JournalWaterfallCapture(entry, in: store)
            if !Task.isCancelled { capture = result }
        }
    }
}

struct SignalRecordingRequest: Identifiable {
    let id = UUID()
    let url: URL
    let reference: SignalReference?
}

struct SignalRecordingView: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let request: SignalRecordingRequest
    @ObservedObject var desk: SignalIDDesk
    @Environment(\.dismiss) private var dismiss
    @State private var mhz = ""
    @State private var mode = ""
    @State private var knownTime = false
    @State private var time = Date()
    private var frequency: Double? {
        if mhz.isEmpty { return 0 }
        guard let value = Double(mhz), (0.001...2000).contains(value) else { return nil }
        return (value * 1e6).rounded()
    }

    private var recordingHelp: String? {
        guard let frequency else { return "Enter the original dial in MHz from 0.001 to 2000 or leave it blank. For 9580 kHz, enter 9.580." }
        if request.reference != nil { return "This is a library example. A match with the same sample provides no independent evidence." }
        if frequency == 0 { return "Leave the dial blank if you don’t know it. You can still compare audio and timing." }
        if !knownTime && (1.7e6...30e6).contains(frequency) { return "For shortwave schedule suggestions, add the original recording date and time in UTC." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if studio {
                    StudioToolHeading(title: "Load Recording", symbol: "waveform.badge.plus",
                        subtitle: request.reference == nil ? "Audio file" : "Library example")
                } else {
                    Label("Load Recording", systemImage: "waveform").font(.title2.bold())
                }
                Spacer()
                SkywaveHelpButton(.idRecording, status: recordingHelp)
            }
            VStack(alignment: .leading, spacing: studio ? 6 : 12) {
                Text(request.reference?.name ?? request.url.lastPathComponent).bold().lineLimit(2)
                Text("Analyze up to 45 seconds and keep a 10-second audio preview. Add the original tuning if known.").foregroundStyle(.secondary)
            }.studioToolPanel(studio)
            TextField("Original frequency in MHz (optional)", text: $mhz).textFieldStyle(.roundedBorder)
            if frequency == nil { Text("Enter 0.001 to 2000 MHz or leave blank.").foregroundStyle(.orange) }
            Picker("Mode", selection: $mode) {
                Text("Unknown").tag("")
                ForEach(["AM", "USB", "LSB", "NFM", "WFM"], id: \.self) { Text($0).tag($0) }
            }
            Toggle("I know the recording time", isOn: $knownTime)
            if knownTime {
                DatePicker("Recorded in UTC", selection: $time, displayedComponents: [.date, .hourAndMinute])
                    .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
            }
            Text("Shortwave schedule matching needs both frequency and UTC time.").font(.caption)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Analyze") {
                    guard let frequency else { return }
                    let info = SignalRecordingInfo(name: request.reference?.name ?? request.url.lastPathComponent,
                        mode: mode, recordedAt: knownTime ? time : nil, referenceID: request.reference?.id)
                    dismiss()
                    Task { await desk.load(request.url, info: info, frequency: frequency) }
                }.keyboardShortcut(.defaultAction).disabled(frequency == nil)
            }
        }.padding(20).frame(width: 450).studioDetailCanvas(studio)
    }
}
