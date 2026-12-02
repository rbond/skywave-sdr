import SwiftUI

/// Shares the Mac receiver's existing gain settings; ranges come from the Mac's driver.
struct ReceiverGainControlView: View {
    @Binding var settings: ReceiverGainSettings
    let sdrplay: Bool
    let maximumLNA: Int
    let rtlTunerGains: [Int]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Receiver Gain").font(.headline)
            if sdrplay {
                Picker("LNA state", selection: $settings.rspLNA) {
                    Text("Default").tag(nil as Int?)
                    ForEach(0...maximumLNA, id: \.self) { state in
                        Text(state == 0 ? "0 · Max gain" : "\(state)").tag(Optional(state))
                    }
                }
                Toggle("Automatic IF gain", isOn: $settings.rspAutomaticIF)
                if !settings.rspAutomaticIF {
                    LabeledContent("IF gain reduction", value: "\(settings.rspIFReduction) dB")
                    Slider(value: Binding(get: { Double(settings.rspIFReduction) }, set: { settings.rspIFReduction = Int($0) }),
                        in: 20...59, step: 1) { Text("IF gain reduction") }
                        .labelsHidden()
                }
                Text("LNA state 0 gives maximum RF gain. Higher LNA states and more IF reduction lower gain to help prevent overload.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if rtlTunerGains.isEmpty {
                Text("Start reception to load this RTL-SDR tuner’s supported gain steps.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Picker("Tuner gain", selection: $settings.rtlManualGain) {
                    Text("Automatic").tag(nil as Int?)
                    if let selected = settings.rtlManualGain, !rtlTunerGains.contains(selected) {
                        Text("\(Self.gainLabel(selected)) (unavailable)").tag(Optional(selected))
                    }
                    ForEach(rtlTunerGains, id: \.self) { Text(Self.gainLabel($0)).tag(Optional($0)) }
                }
                Text("Choose Automatic or a gain step reported by the receiver. Excessive gain can cause clipping or unwanted signals.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private static func gainLabel(_ value: Int) -> String {
        "\((Double(value) / 10).formatted(.number.precision(.fractionLength(1)))) dB"
    }
}
