import SwiftUI

struct APRSMapFilterControls: View {
    @Binding var filter: APRSMapFilter

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { inputPicker; agePicker; oldPicker }
            VStack(alignment: .leading) {
                HStack { inputPicker; agePicker }
                oldPicker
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
}
