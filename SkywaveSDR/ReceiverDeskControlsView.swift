import SwiftUI

struct ReceiverDeskControlsView: View {
    @ObservedObject var session: RadioSession
    let state: RadioSnapshot
    let mode: ReceiverMode
    let frequency: UInt32
    let docked: Bool

    var body: some View {
        ScrollView {
            Group {
                if docked {
                    HStack(alignment: .top, spacing: 20) {
                        receiverControls
                        channelControls
                    }
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        receiverControls
                        Divider()
                        channelControls
                    }
                }
            }
            .padding(12)
        }
        .font(.callout)
        .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 8))
        .disabled(session.listeningBusy)
        .accessibilityLabel("Signal Controls")
    }

    private var receiverControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Receiver").font(.headline)
            if let receiver = session.listeningReceiver {
                switch receiver.family {
                case .rtlSDR: rtlControls(receiver)
                case .sdrplay: rspControls
                }
                if state.running && state.rfOverload {
                    Label(receiver.family == .sdrplay ? "Receiver overload" : "I/Q samples clipping",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                if state.running, let error = state.gainError {
                    Text(error).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Connect a receiver to adjust gain.").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func rtlControls(_ receiver: RadioDevice) -> some View {
        let gains = state.deskGainDevice == receiver.id ? state.rtlTunerGains : []
        if gains.isEmpty {
            Text(state.running ? "Waiting for supported gain steps." : "Start reception to load the tuner’s gain steps.")
                .foregroundStyle(.secondary)
        } else {
            RTLTunerGainPicker(gains: gains, selection: gainBinding(\.rtlManualGain))
        }
    }

    private var rspControls: some View {
        let maximum = ReceiverGainSettings.rspMaximumLNA(at: frequency + mode.tunerOffset, antenna: session.selectedAntenna)
        return VStack(alignment: .leading, spacing: 7) {
            Picker("Input", selection: Binding(get: { session.selectedAntenna }, set: session.selectAntenna)) {
                ForEach(ReceiverAntenna.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .disabled(state.running || session.scanning)
            .help("Stop reception to switch antenna inputs.")
            Picker("LNA state", selection: Binding(
                get: { session.deskGain.rspLNA.map { max(0, min(maximum, $0)) } },
                set: { gainBinding(\.rspLNA).wrappedValue = $0 }
            )) {
                Text("Default").tag(nil as Int?)
                ForEach(0...maximum, id: \.self) { state in
                    Text(state == 0 ? "0 · Max gain" : "\(state)").tag(Optional(state))
                }
            }
            Toggle("Automatic IF gain", isOn: gainBinding(\.rspAutomaticIF))
            if !session.deskGain.rspAutomaticIF {
                LabeledContent("IF gain reduction") {
                    Text("\(session.deskGain.rspIFReduction) dB").monospacedDigit()
                }
                Slider(value: Binding(
                    get: { Double(session.deskGain.rspIFReduction) },
                    set: { gainBinding(\.rspIFReduction).wrappedValue = Int($0) }
                ), in: 20...59, step: 1) { Text("IF gain reduction") }
                    .labelsHidden()
            }
        }
    }

    private var channelControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Channel Filter").font(.headline)
            if let range = mode.deskFilterRange, let preset = mode.defaultDeskBandwidth(at: frequency) {
                let setting = session.deskBandwidth(for: mode)
                LabeledContent("Width") {
                    Text(Self.kilohertz(setting ?? preset)).monospacedDigit()
                }
                Slider(value: Binding(
                    get: { Double(setting ?? preset) },
                    set: { session.setDeskBandwidth(Int($0), for: mode) }
                ), in: Double(range.lowerBound)...Double(range.upperBound), step: mode.sideband != nil ? 100 : 500) {
                    Text("Channel filter width")
                }
                .labelsHidden()
                Button("Use Mode Default") { session.setDeskBandwidth(nil, for: mode) }
                    .disabled(setting == nil)
            } else {
                Text("This mode uses a fixed decoder filter.").foregroundStyle(.secondary)
            }
            if mode.isPersonalFM || mode == .cbAM {
                let squelch = mode == .cbAM ? $session.cbSquelch : $session.personalSquelch
                LabeledContent("Squelch") {
                    Text(squelch.wrappedValue == 0 ? "Off" : "\(Int(squelch.wrappedValue)) dB").monospacedDigit()
                }
                Slider(value: squelch, in: 0...35, step: 1) { Text("Squelch threshold") }
                    .labelsHidden()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func gainBinding<Value>(_ keyPath: WritableKeyPath<ReceiverGainSettings, Value>) -> Binding<Value> {
        Binding(get: { session.deskGain[keyPath: keyPath] }, set: { value in
            var gain = session.deskGain
            gain[keyPath: keyPath] = value
            session.setDeskGain(gain)
        })
    }

    static func kilohertz(_ hertz: Int) -> String {
        "\((Double(hertz) / 1_000).formatted(.number.precision(.fractionLength(0...3)))) kHz"
    }
}

struct RTLTunerGainPicker: View {
    let gains: [Int]
    @Binding var selection: Int?

    var body: some View {
        Picker("Tuner gain", selection: $selection) {
            Text("Automatic").tag(nil as Int?)
            if let selection, !gains.contains(selection) {
                Text("\(Self.label(selection)) (unavailable)").tag(Optional(selection))
            }
            ForEach(gains, id: \.self) { gain in
                Text(Self.label(gain)).tag(Optional(gain))
            }
        }
    }

    static func label(_ gain: Int) -> String {
        "\((Double(gain) / 10).formatted(.number.precision(.fractionLength(1)))) dB"
    }
}
