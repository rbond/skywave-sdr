import SwiftUI

struct RemoteSignalControlsView: View {
    @ObservedObject var client: RemoteClient
    let controls: RemoteSignalControls
    @State private var showingHelp = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let gain = controls.gain {
                ReceiverGainControlView(settings: gainBinding, sdrplay: controls.sdrplay,
                    maximumLNA: gain.maximumLNA, rtlTunerGains: gain.rtlTunerGains)
                if gain.overload == true {
                    Label(controls.sdrplay ? "Receiver overload" : "I/Q samples clipping", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                }
                if let error = gain.error { Text(error).font(.caption).foregroundStyle(.orange) }
            } else {
                Text("Update the Mac app to adjust receiver gain from this phone.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            if let minimum = controls.channelMinimum, let maximum = controls.channelMaximum,
               let fallback = controls.channelDefault {
                Text("Channel Filter").font(.headline)
                LabeledContent("Width", value: "\(controls.channelBandwidth ?? fallback) Hz")
                Slider(value: Binding(get: { Double(controls.channelBandwidth ?? fallback) }, set: { value in
                    var next = controls; next.channelBandwidth = Int(value); client.setSignalControls(next)
                }), in: Double(minimum)...Double(maximum), step: maximum < 4_000 ? 100 : 500) { Text("Channel filter width") }
                Button("Use Mode Default") { var next = controls; next.channelBandwidth = nil; client.setSignalControls(next) }
                Divider()
            }
            if controls.squelch != nil {
                ListeningSquelchControls(settings: squelchBinding)
                Divider()
            } else if controls.blankerSupported {
                Text("Update the Mac app to adjust squelch from this phone.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ListeningFilterControls(settings: binding(\.audio), voice: controls.voice, blankerSupported: controls.blankerSupported)
                .disabled(!controls.blankerSupported)
            Divider()
            Text("Receiver Filters").font(.headline)
            Group {
                if controls.sdrplay {
                    Toggle("MW/FM broadcast notch", isOn: binding(\.hardware.broadcastNotch))
                    if controls.highZ || (500_000...1_800_000).contains(controls.frequency) || (80_000_000...110_000_000).contains(controls.frequency) {
                        Text("Broadcast notch is bypassed on this input or frequency.").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Picker(controls.sdrplay ? "Hardware IF width" : "Tuner bandwidth", selection: binding(\.hardware.bandwidth)) {
                    Text("Automatic").tag(0)
                    ForEach(controls.hardwareBandwidths, id: \.self) { Text("\($0 / 1_000) kHz").tag($0) }
                    let selected = controls.settings.hardware.bandwidth
                    if selected != 0 && !controls.hardwareBandwidths.contains(selected) { Text("\(selected / 1_000) kHz (bypassed)").tag(selected) }
                }
                .disabled(!controls.hardwareBandwidthSupported)
                Text(controls.sdrplay ? "RF preselection follows tuning automatically." : "Start reception to identify tuner support. The driver selects the nearest supported width.")
                    .font(.caption).foregroundStyle(.secondary)
                if controls.sdrplay {
                    Toggle("DC-offset correction", isOn: binding(\.hardware.dcCorrection))
                    Toggle("I/Q balance correction", isOn: binding(\.hardware.iqCorrection))
                    Text("SDRplay API software corrections; normally leave enabled.").font(.caption).foregroundStyle(.secondary)
                }
            }.disabled(!controls.blankerSupported)
            if let error = controls.error { Text(error).font(.caption).foregroundStyle(.orange) }
            Text("Processing runs on the Mac and is shared by everyone listening to this receiver.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Reset Filters") {
                var next = controls; next.settings = ReceiverSignalSettings(); next.channelBandwidth = nil
                client.setSignalControls(next)
            }.disabled(!controls.blankerSupported)
            Button { showingHelp = true } label: { Label("About Signal Controls", systemImage: "questionmark.circle") }
        }
        .sheet(isPresented: $showingHelp) { SignalControlsHelpView() }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<ReceiverSignalSettings, Value>) -> Binding<Value> {
        Binding(get: { controls.settings[keyPath: keyPath] }, set: { value in
            var next = controls; next.settings[keyPath: keyPath] = value; client.setSignalControls(next)
        })
    }

    private var gainBinding: Binding<ReceiverGainSettings> {
        Binding(get: { controls.gain?.settings ?? ReceiverGainSettings() }, set: { settings in
            var next = controls
            next.gain?.settings = settings
            client.setSignalControls(next, updateGain: true)
        })
    }

    private var squelchBinding: Binding<ReceiverSquelchSettings> {
        Binding(get: { controls.squelch ?? ReceiverSquelchSettings() }, set: { settings in
            var next = controls
            next.squelch = settings
            client.setSignalControls(next, updateSquelch: true)
        })
    }
}
