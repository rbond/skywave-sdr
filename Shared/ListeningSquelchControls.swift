import SwiftUI

struct ListeningSquelchControls: View {
    @Binding var settings: ReceiverSquelchSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Squelch").font(.headline)
            Picker("Squelch", selection: $settings.mode) {
                Text("Off").tag(ReceiverSquelchSettings.Mode.off)
                Text("Manual").tag(ReceiverSquelchSettings.Mode.manual)
                Text("Adaptive").tag(ReceiverSquelchSettings.Mode.adaptive)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            #if os(macOS)
            .controlSize(.small)
            #endif

            switch settings.mode {
            case .off:
                Text("Mute noise between transmissions with Manual or Adaptive squelch.")
                    .font(.caption).foregroundStyle(.secondary)
            case .manual:
                levelSlider("Threshold", value: $settings.threshold, range: ReceiverSquelchSettings.thresholdRange)
                Text("Sets how far above nearby noise a signal must rise to open audio.")
                    .font(.caption).foregroundStyle(.secondary)
            case .adaptive:
                levelSlider("Margin", value: $settings.margin, range: ReceiverSquelchSettings.marginRange)
                Text("Tracks background noise. Lower the margin to hear weaker signals.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func levelSlider(_ title: String, value: Binding<Int>, range: ClosedRange<Int>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            LabeledContent(title) { Text("\(value.wrappedValue) dB").monospacedDigit() }
            Slider(value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) }),
                   in: Double(range.lowerBound)...Double(range.upperBound), step: 1) { Text(title) }
                .labelsHidden()
                .accessibilityValue("\(value.wrappedValue) dB")
        }
    }
}
