import SwiftUI

struct ListeningFilterControls: View {
    @Binding var settings: ListeningFilterSettings
    let voice: Bool
    let blankerSupported: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Noise Reduction").font(.headline)
            Picker("Strength", selection: $settings.noiseReduction) {
                ForEach(ListeningFilterSettings.NoiseReduction.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .disabled(!voice)
            Text(voice ? "Reduces steady hiss in voice audio. Stronger settings can affect speech." : "Voice noise reduction is available in AM, SSB and narrow FM modes.")
                .font(.caption).foregroundStyle(.secondary)

            Divider()
            Text("Noise Blanker").font(.headline)
            Toggle("Suppress impulse noise", isOn: $settings.blanker).disabled(!blankerSupported)
            if settings.blanker && blankerSupported {
                valueSlider("Threshold", value: $settings.blankerThreshold, range: 6...30, step: 1, unit: "dB")
                valueSlider("Pulse duration", value: Binding(get: { Double(settings.blankerMicroseconds) }, set: { settings.blankerMicroseconds = Int($0) }), range: 10...500, step: 10, unit: "µs")
            }
            Text("Targets clicks and electrical pulses before demodulation. Lower thresholds blank more pulses.")
                .font(.caption).foregroundStyle(.secondary)

            Divider()
            Text("Notch Filters").font(.headline)
            Toggle("Automatic tone notch", isOn: $settings.autoNotch).disabled(!voice)
            if settings.autoNotch && voice {
                valueSlider("Depth", value: $settings.autoNotchDepth, range: 6...30, step: 1, unit: "dB")
            }
            Toggle("Manual audio notch", isOn: $settings.manualNotch)
            if settings.manualNotch {
                valueSlider("Frequency", value: $settings.notchFrequency, range: 100...10_000, step: 10, unit: "Hz")
                valueSlider("Width", value: $settings.notchWidth, range: 10...500, step: 10, unit: "Hz")
            }
            Text("Removes narrow whistles or tones. Auto notch follows a persistent tone in voice modes; it may also remove a wanted tone.")
                .font(.caption).foregroundStyle(.secondary)

            Divider()
            Text("Audio Passband").font(.headline)
            Picker("High-pass", selection: $settings.highPass) {
                Text("Off").tag(0.0)
                ForEach([50.0, 100, 200, 300, 500, 1_000], id: \.self) { Text("\(Int($0)) Hz").tag($0) }
            }
            Picker("Low-pass", selection: $settings.lowPass) {
                Text("Off").tag(0.0)
                ForEach([1_500.0, 2_000, 2_500, 3_200, 4_000, 6_000, 10_000, 15_000], id: \.self) { Text("\(Int($0)) Hz").tag($0) }
            }
            HStack {
                Button("Voice Preset") { settings.highPass = 300; settings.lowPass = 3_200 }
                Button("Full Audio") { settings.highPass = 0; settings.lowPass = 0 }
            }
            Text("High-pass removes rumble; low-pass reduces high-frequency hiss. The voice preset narrows music too.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func valueSlider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double, unit: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            LabeledContent(title) { Text("\(Int(value.wrappedValue)) \(unit)").monospacedDigit() }
            Slider(value: value, in: range, step: step) { Text(title) }.labelsHidden()
        }
    }
}
