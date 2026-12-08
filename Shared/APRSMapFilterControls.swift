import SwiftUI

struct APRSMapFilterControls: View {
    @Binding var filter: APRSMapFilter

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { inputPicker; agePicker; oldPicker; typePicker }
            VStack(alignment: .leading) {
                HStack { inputPicker; agePicker }
                HStack { oldPicker; typePicker }
            }
            VStack(alignment: .leading) {
                inputPicker; agePicker; oldPicker; typePicker
            }
        }
        .font(.caption)
    }

    private var inputPicker: some View {
        Picker("Input", selection: $filter.input) {
            ForEach(APRSMapFilter.Input.allCases) { Text($0.label).tag($0) }
        }.pickerStyle(.menu).accessibilityLabel("Map input")
    }
    private var agePicker: some View {
        Picker("Position age", selection: $filter.maxAge) {
            ForEach(APRSMapFilter.MaximumAge.allCases) { Text($0.label).tag($0) }
        }.pickerStyle(.menu).accessibilityLabel("Maximum position reception age")
    }
    private var oldPicker: some View {
        Picker("Old positions", selection: $filter.oldPresentation) {
            ForEach(APRSMapFilter.OldPresentation.allCases) { Text($0.label).tag($0) }
        }.pickerStyle(.menu).disabled(filter.maxAge == .any)
    }

    private var typePicker: some View {
        Menu {
            Button("All station types") { filter.stationKinds.removeAll() }
            Divider()
            ForEach(APRSMapFilter.StationKind.allCases) { kind in
                Toggle(kind.label, isOn: Binding(
                    get: { filter.stationKinds.contains(kind) },
                    set: { enabled in
                        if enabled { filter.stationKinds.insert(kind) }
                        else { filter.stationKinds.remove(kind) }
                    }))
            }
        } label: {
            Label(filter.stationKinds.isEmpty ? "Types: All" : "Types: \(filter.stationKinds.count)",
                systemImage: "line.3.horizontal.decrease.circle")
        }
        .accessibilityLabel("Map station types, \(filter.stationKinds.isEmpty ? "all" : filter.stationKinds.map(\.label).sorted().joined(separator: ", "))")
        .help("Filter the symbols reported with the displayed positions. No selection shows all station types.")
    }
}
