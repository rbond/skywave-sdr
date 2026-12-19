import SwiftUI

struct EmergencyFrequenciesView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @StateObject private var store: EmergencyFrequencyStore
    @State private var chart = EmergencyFrequencyChart.emergency
    @State private var search = ""
    @State private var edit: EmergencyFrequencyEdit?

    init(store: EmergencyFrequencyStore? = nil, chart: EmergencyFrequencyChart = .emergency) {
        _store = StateObject(wrappedValue: store ?? EmergencyFrequencyStore())
        _chart = State(initialValue: chart)
    }

    private var entries: [EmergencyFrequencyEntry] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.entries(for: chart).filter { query.isEmpty || $0.matches(query) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 10 : 14) {
            HStack {
                if studio {
                    StudioToolHeading(title: "Emergency Frequencies", symbol: "cross.case",
                                      subtitle: "Emcom · Offline frequency reference")
                    Spacer()
                    StudioMapMetric(title: entries.count == 1 ? "entry" : "entries", value: entries.count, symbol: "list.bullet")
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Emergency Frequencies", systemImage: "cross.case").font(.title.bold())
                        Text("Emcom · Frequency reference available offline")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            .studioToolPanel(studio)

            Text("This reference includes historical and location-specific entries and is not a verified current emergency channel plan. Check current local plans before relying on a frequency.")
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let error = store.loadError {
                HStack {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    Button("Retry Loading", action: store.reload)
                }
                .font(.callout)
            }

            if studio {
                StudioToolTabs("Reference chart", selection: $chart, items: EmergencyFrequencyChart.allCases,
                               title: { $0.rawValue }, symbol: {
                    switch $0 {
                    case .emergency: "cross.case"
                    case .listening: "headphones"
                    case .hf: "waveform"
                    }
                })
            } else {
                Picker("Reference chart", selection: $chart) {
                    ForEach(EmergencyFrequencyChart.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
            }

            HStack {
                TextField("Search this chart by frequency or service", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Search frequencies and services in the selected chart")
                if !search.isEmpty {
                    Button("Clear") { search = "" }
                }
                if !studio {
                    Text(entries.count == 1 ? "1 entry" : "\(entries.count) entries")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            HStack {
                Text(chart.title).font(.headline)
                Spacer()
                Button {
                    edit = EmergencyFrequencyEdit(chart: chart, entry: nil)
                } label: {
                    Label("Add Entry", systemImage: "plus")
                }
                .disabled(store.loadError != nil)
            }

            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 18) {
                    Text("Frequency").frame(width: 190, alignment: .leading)
                    Text("Common Usage").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Actions").frame(width: 50, alignment: .trailing)
                }
                .font(.headline)
                .padding(12)
                .background { if studio { StudioDeskColors.accent.opacity(0.08) } }
                Divider()
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                            HStack(alignment: .top, spacing: 18) {
                                HStack(alignment: .top, spacing: 18) {
                                    Text(entry.frequency)
                                        .monospacedDigit()
                                        .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
                                        .fontWeight(studio ? .semibold : nil)
                                        .frame(width: 190, alignment: .leading)
                                    Text(entry.usage)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("\(entry.frequency). \(entry.usage)")
                                Button("Edit") {
                                    edit = EmergencyFrequencyEdit(chart: chart, entry: entry)
                                }
                                .frame(width: 50)
                                .accessibilityLabel("Edit \(entry.frequency)")
                                .disabled(store.loadError != nil)
                            }
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(12)
                            .background(index.isMultiple(of: 2) ? Color.clear : Color.primary.opacity(0.04))
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)
            .studioInsetBackground(studio, opacity: 0.1, radius: 8)
            .overlay {
                if entries.isEmpty {
                    if search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        ContentUnavailableView("No Frequencies", systemImage: "list.bullet",
                                               description: Text("Use Add Entry to create a frequency in this chart."))
                    } else {
                        ContentUnavailableView.search(text: search)
                    }
                }
            }

            Text("Includes amateur, public safety, aviation, marine, weather, business, and federal services. Band ranges describe coverage, not a single emergency frequency.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(studio ? 14 : 20)
        .frame(minWidth: 780, minHeight: 560)
        .sheet(item: $edit) { edit in
            EmergencyFrequencyEditor(edit: edit, store: store) {
                search = ""
            }
        }
        .studioToolWindow()
    }
}

struct EmergencyFrequencyEdit: Identifiable {
    let id = UUID()
    let chart: EmergencyFrequencyChart
    let entry: EmergencyFrequencyEntry?
}

struct EmergencyFrequencyEditor: View {
    let edit: EmergencyFrequencyEdit
    let store: EmergencyFrequencyStore
    let didSave: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.studioMapDetail) private var studio
    @FocusState private var editingFrequency: Bool
    @State private var frequency: String
    @State private var usage: String
    @State private var error: String?
    @State private var confirmingDelete = false

    init(edit: EmergencyFrequencyEdit, store: EmergencyFrequencyStore, didSave: @escaping () -> Void) {
        self.edit = edit
        self.store = store
        self.didSave = didSave
        _frequency = State(initialValue: edit.entry?.frequency ?? "")
        _usage = State(initialValue: edit.entry?.usage ?? "")
    }

    private var canSave: Bool {
        !frequency.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !usage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 10 : 14) {
            if studio {
                StudioToolHeading(title: edit.entry == nil ? "Add Frequency" : "Edit Frequency",
                                  symbol: edit.entry == nil ? "plus.circle" : "pencil",
                                  subtitle: edit.chart.rawValue)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .studioToolPanel(true)
            } else {
                Text(edit.entry == nil ? "Add Frequency" : "Edit Frequency").font(.title2.bold())
                Text(edit.chart.rawValue).font(.callout).foregroundStyle(.secondary)
            }
            Text("Frequency").font(.headline)
            TextField("e.g. 146.520 MHz or 3.5–4.0 MHz", text: $frequency)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Frequency")
                .focused($editingFrequency)
            Text("Common Usage").font(.headline)
            TextEditor(text: $usage)
                .font(.body)
                .frame(height: 110)
                .studioDetailList(studio)
                .border(.secondary.opacity(0.3))
                .accessibilityLabel("Common Usage")
            Text("Include units such as MHz. Single frequencies, ranges, and multiple frequencies are supported.")
                .font(.caption).foregroundStyle(.secondary)
            if let error {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
            }
            HStack {
                if edit.entry != nil {
                    Button("Delete Entry", role: .destructive) { confirmingDelete = true }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
        }
        .padding(22)
        .frame(width: 490)
        .studioDetailCanvas(studio)
        .onAppear { editingFrequency = true }
        .alert("Delete this frequency?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive, action: delete)
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Remove \(edit.entry?.frequency ?? "this entry") from \(edit.chart.rawValue)?")
        }
    }

    private func save() {
        do {
            let entry = EmergencyFrequencyEntry(frequency, usage, id: edit.entry?.id ?? UUID())
            try store.save(entry, in: edit.chart)
            didSave()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func delete() {
        guard let entry = edit.entry else { return }
        do {
            try store.delete(entry, from: edit.chart)
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
