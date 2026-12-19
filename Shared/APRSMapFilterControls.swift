import SwiftUI

struct APRSMapFilterControls: View {
    @Binding var filter: APRSMapFilter
    #if os(iOS)
    @State private var showingFilters = false
    #endif

    var body: some View {
        #if os(iOS)
        Button {
            showingFilters = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "line.3.horizontal.decrease.circle")
                    .font(.title3)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Map Filters").font(.subheadline.weight(.semibold))
                    Text(summary).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Map Filters")
        .accessibilityValue(accessibilitySummary)
        .accessibilityHint("Choose position inputs, age and station types")
        .sheet(isPresented: $showingFilters) {
            NavigationStack {
                Form {
                    Section("Position reports") {
                        inputPicker
                        agePicker
                        oldPicker
                    }
                    Section {
                        Button("Show All Station Types") { filter.stationKinds.removeAll() }
                        ForEach(APRSMapFilter.StationKind.allCases) { kind in
                            Toggle(kind.label, isOn: includes(kind))
                        }
                    } header: {
                        Text("Station types")
                    } footer: {
                        Text("No selected types shows all station types. Filters affect this map only; they do not change the received feed.")
                    }
                }
                .pickerStyle(.navigationLink)
                .studioDetailPage("Map Filters", symbol: "line.3.horizontal.decrease.circle",
                                  subtitle: "Position sources, age and station types")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showingFilters = false }
                    }
                }
            }
        }
        #else
        ViewThatFits(in: .horizontal) {
            HStack { inputPicker; agePicker; oldPicker; typePicker }
                .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading) {
                HStack { inputPicker; agePicker }
                HStack { oldPicker; typePicker }
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading) {
                inputPicker; agePicker; oldPicker; typePicker
            }
        }
        .pickerStyle(.menu)
        .font(.caption)
        #endif
    }

    private var summary: String {
        let age = filter.maxAge == .any ? "Any age"
            : "\(filter.oldPresentation == .fade ? "Fade" : "Hide") after \(filter.maxAge.label)"
        let types = filter.stationKinds.isEmpty ? "All types" : "\(filter.stationKinds.count) types"
        return "\(filter.input.label) · \(age) · \(types)"
    }

    private var accessibilitySummary: String {
        let types = filter.stationKinds.isEmpty ? "All station types"
            : filter.stationKinds.map(\.label).sorted().joined(separator: ", ")
        return "\(summary). \(types)"
    }

    private func includes(_ kind: APRSMapFilter.StationKind) -> Binding<Bool> {
        Binding(
            get: { filter.stationKinds.contains(kind) },
            set: { enabled in
                if enabled { filter.stationKinds.insert(kind) }
                else { filter.stationKinds.remove(kind) }
            })
    }

    private var inputPicker: some View {
        Picker("Input", selection: $filter.input) {
            ForEach(APRSMapFilter.Input.allCases) { Text($0.label).tag($0) }
        }.accessibilityLabel("Map input")
    }
    private var agePicker: some View {
        Picker("Position age", selection: $filter.maxAge) {
            ForEach(APRSMapFilter.MaximumAge.allCases) { Text($0.label).tag($0) }
        }.accessibilityLabel("Maximum position reception age")
    }
    private var oldPicker: some View {
        Picker("Old positions", selection: $filter.oldPresentation) {
            ForEach(APRSMapFilter.OldPresentation.allCases) { Text($0.label).tag($0) }
        }.disabled(filter.maxAge == .any)
    }

    private var typePicker: some View {
        Menu {
            Button("All station types") { filter.stationKinds.removeAll() }
            Divider()
            ForEach(APRSMapFilter.StationKind.allCases) { kind in
                Toggle(kind.label, isOn: includes(kind))
            }
        } label: {
            Label(filter.stationKinds.isEmpty ? "Types: All" : "Types: \(filter.stationKinds.count)",
                systemImage: "line.3.horizontal.decrease.circle")
        }
        .accessibilityLabel("Map station types, \(filter.stationKinds.isEmpty ? "all" : filter.stationKinds.map(\.label).sorted().joined(separator: ", "))")
        .help("Filter the symbols reported with the displayed positions. No selection shows all station types.")
    }
}
