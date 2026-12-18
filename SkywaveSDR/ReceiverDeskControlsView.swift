import Combine
import SwiftUI

struct ReceiverUSBPowerIndicator: View {
    var body: some View {
        Label("USB power", systemImage: "powerplug.fill")
            .font(.caption).foregroundStyle(.secondary).fixedSize()
            .help("This SDR receives its operating power through USB.")
            .accessibilityLabel("Powered by USB")
    }
}

struct ReceiverDeskControlsView: View {
    @ObservedObject var session: RadioSession
    let state: RadioSnapshot
    let mode: ReceiverMode
    let frequency: UInt32
    let docked: Bool

    @State private var showingHelp = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Group {
                    if docked {
                        HStack(alignment: .top, spacing: 20) { receiverControls; channelControls }
                    } else {
                        VStack(alignment: .leading, spacing: 12) { receiverControls; Divider(); channelControls }
                    }
                }
                .disabled(session.listeningBusy)
                Divider()
                ListeningFilterControls(settings: signalBinding(\.audio), voice: mode.supportsVoiceCleanup,
                    blankerSupported: mode.supportsListeningFilters)
                    .disabled(session.listeningBusy || !mode.supportsListeningFilters)
                if !mode.supportsListeningFilters {
                    Text("This decoder mode keeps its required filters. Select an analog listening mode for noise cleanup.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Divider()
                hardwareControls.disabled(session.listeningBusy || !mode.supportsListeningFilters)
                if let error = state.filterError {
                    Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
                Divider()
                Button("Reset Filters") {
                    session.setDeskSignalSettings(ReceiverSignalSettings())
                    session.setDeskBandwidth(nil, for: mode)
                }.disabled(session.listeningBusy)
                Button { showingHelp = true } label: {
                    Label("About Signal Controls", systemImage: "questionmark.circle")
                        .foregroundStyle(.tint)
                }.buttonStyle(.plain)
            }
            .padding(12)
        }
        .scrollIndicators(.visible)
        .font(.callout)
        .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel("Signal Controls")
        .sheet(isPresented: $showingHelp) { SignalControlsHelpView() }
    }

    private var hardwareControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Receiver Filters").font(.headline)
            if let receiver = session.listeningReceiver {
                let rsp = receiver.family == .sdrplay
                let choices = mode.hardwareBandwidths(sdrplay: rsp)
                let selected = session.deskSignalSettings.hardware.bandwidth
                if rsp {
                    Toggle("MW/FM broadcast notch", isOn: signalBinding(\.hardware.broadcastNotch))
                    let bypass = session.selectedAntenna == .highZ || (500_000...1_800_000).contains(frequency) || (80_000_000...110_000_000).contains(frequency)
                    Text(bypass ? "Broadcast notch is bypassed on this input or frequency." : "Hardware rejection of strong broadcast signals on antenna A/B.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Picker(rsp ? "Hardware IF width" : "Tuner bandwidth", selection: signalBinding(\.hardware.bandwidth)) {
                    Text("Automatic").tag(0)
                    ForEach(choices, id: \.self) { Text(Self.kilohertz($0)).tag($0) }
                    if selected != 0 && !choices.contains(selected) { Text("\(Self.kilohertz(selected)) (bypassed)").tag(selected) }
                }
                .disabled(!rsp && (!state.running || !state.tunerBandwidthSupported))
                Text(rsp ? "RF preselection follows tuning automatically." : "Start reception to identify tuner support. The driver selects the nearest supported width.")
                    .font(.caption).foregroundStyle(.secondary)
                if rsp {
                    Text("SDRplay API Corrections").font(.subheadline.weight(.semibold))
                    Toggle("DC-offset correction", isOn: signalBinding(\.hardware.dcCorrection))
                    Toggle("I/Q balance correction", isOn: signalBinding(\.hardware.iqCorrection))
                    Text("Vendor software corrections; normally leave both enabled.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func signalBinding<Value>(_ keyPath: WritableKeyPath<ReceiverSignalSettings, Value>) -> Binding<Value> {
        Binding(get: { session.deskSignalSettings[keyPath: keyPath] }, set: { value in
            var settings = session.deskSignalSettings
            settings[keyPath: keyPath] = value
            session.setDeskSignalSettings(settings)
        })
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
            Text("Gain").font(.subheadline.weight(.semibold))
                .padding(.top, 3)
            Picker("LNA", selection: Binding(
                get: { session.deskGain.rspLNA.map { max(0, min(maximum, $0)) } },
                set: { gainBinding(\.rspLNA).wrappedValue = $0 }
            )) {
                Text("Default").tag(nil as Int?)
                ForEach(0...maximum, id: \.self) { state in
                    Text(state == 0 ? "0 · Max gain" : "\(state)").tag(Optional(state))
                }
            }
            .pickerStyle(.menu)
            .accessibilityLabel("SDRplay LNA state")
            .help("Controls the internal low-noise amplifier on the selected antenna input. State 0 gives maximum RF gain; higher states reduce gain.")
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
            if mode.supportsListeningFilters {
                ReceiverSquelchView(session: session, device: session.listeningReceiver, mode: mode, state: state)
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

/// Compact entry point for service windows that already have a volume row.
struct ReceiverSquelchButton: View {
    @ObservedObject var session: RadioSession
    let device: RadioDevice?
    let mode: ReceiverMode
    @State private var showing = false

    var body: some View {
        let setting = device.map { session.squelchSettings(for: $0, mode: mode) } ?? ReceiverSquelchSettings()
        Button("Squelch") { showing = true }
            .disabled(device == nil)
            .foregroundStyle(setting.mode == .off ? Color.primary : Color.accentColor)
            .help("Squelch · " + setting.mode.rawValue.capitalized)
            .popover(isPresented: $showing) {
                ReceiverSquelchView(session: session, device: device, mode: mode)
                    .frame(width: 270).padding()
            }
    }
}

struct ReceiverSquelchView: View {
    @ObservedObject var session: RadioSession
    let device: RadioDevice?
    let mode: ReceiverMode
    var state: RadioSnapshot? = nil

    private var settings: Binding<ReceiverSquelchSettings> {
        Binding(get: {
            device.map { session.squelchSettings(for: $0, mode: mode) } ?? ReceiverSquelchSettings()
        }, set: { value in
            if let device { session.setSquelchSettings(value, for: device, mode: mode) }
        })
    }

    var body: some View {
        ListeningSquelchControls(settings: settings)
            .disabled(device == nil)
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 4) {
                    if let state, state.running, state.mode == mode, settings.wrappedValue.mode != .off {
                        Text(state.squelchOpen ? "Open" : "Closed")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(state.squelchOpen ? Color.green : Color.secondary)
                    }
                    SkywaveHelpButton(.squelch, status: mode.rawValue, compact: true)
                }
            }
    }
}

@MainActor
struct ServiceReceiverGainControls: View {
    @ObservedObject var session: RadioSession
    let band: ScanBand
    let receiver: RadioDevice
    let tunerFrequency: UInt32
    let antenna: ReceiverAntenna
    @Binding var gain: ReceiverGainSettings
    @State private var snapshot = RadioSnapshot()
    @State private var tunerGainSteps: [String: [Int]] = [:]
    private let timer = Timer.publish(every: 0.2, on: .main, in: .common).autoconnect()

    private var running: Bool { session.receiverActivities.contains(band) }
    private var hasLiveSnapshot: Bool { running && snapshot.running && snapshot.deskGainDevice == receiver.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .top, spacing: 12) {
                switch receiver.family {
                case .rtlSDR: rtlControls
                case .sdrplay: rspControls
                }
                if hasLiveSnapshot {
                    let label = receiver.family == .rtlSDR ? "I/Q clipping" : "RF overload"
                    Label("\(label): \(snapshot.rfOverload ? "Yes" : "No")",
                          systemImage: snapshot.rfOverload ? "exclamationmark.triangle.fill" : "checkmark.circle")
                        .foregroundStyle(snapshot.rfOverload ? Color.orange : Color.secondary)
                        .font(.caption)
                }
                Spacer(minLength: 0)
            }
            if hasLiveSnapshot, let error = snapshot.gainError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
        }
        .font(.callout)
        .onAppear(perform: refresh)
        .onChange(of: receiver) { _, _ in refresh() }
        .onChange(of: running) { _, _ in refresh() }
        .onReceive(timer) { _ in refresh() }
    }

    @ViewBuilder private var rtlControls: some View {
        if let gains = tunerGainSteps[receiver.identity] {
            RTLTunerGainPicker(gains: gains, selection: $gain.rtlManualGain).fixedSize()
        } else {
            Text("Tuner gain: \(gain.rtlManualGain.map(RTLTunerGainPicker.label) ?? "Automatic")")
                .foregroundStyle(.secondary)
                .help("Start listening to load this receiver’s supported gain steps")
        }
    }

    private var rspControls: some View {
        SDRplayGainControls(tunerFrequency: tunerFrequency, antenna: antenna, gain: $gain)
    }

    private func refresh() {
        snapshot = running ? session.snapshot(for: band) : session.radio.snapshot()
        if snapshot.deskGainDevice == receiver.id, !snapshot.rtlTunerGains.isEmpty {
            tunerGainSteps[receiver.identity] = snapshot.rtlTunerGains
        }
    }
}

struct SDRplayGainControls: View {
    let tunerFrequency: UInt32
    let antenna: ReceiverAntenna
    @Binding var gain: ReceiverGainSettings

    var body: some View {
        let maximum = ReceiverGainSettings.rspMaximumLNA(at: tunerFrequency, antenna: antenna)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 12) {
                Picker("LNA state", selection: Binding(
                    get: { gain.rspLNA.map { max(0, min(maximum, $0)) } },
                    set: { gain.rspLNA = $0 }
                )) {
                    Text("Default").tag(nil as Int?)
                    ForEach(0...maximum, id: \.self) { state in
                        Text(state == 0 ? "0 · Max gain" : "\(state)").tag(Optional(state))
                    }
                }
                .pickerStyle(.menu)
                .fixedSize()
                .help("Higher LNA states reduce RF gain to help prevent receiver overload.")
                Toggle("Automatic IF gain", isOn: $gain.rspAutomaticIF).fixedSize()
            }
            if !gain.rspAutomaticIF {
                HStack(spacing: 12) {
                    Text("IF gain reduction")
                    Slider(value: Binding(get: { Double(gain.rspIFReduction) }, set: { gain.rspIFReduction = Int($0) }),
                           in: 20...59, step: 1) { Text("IF gain reduction") }
                        .labelsHidden()
                        .frame(width: 150)
                    Text("\(gain.rspIFReduction) dB").monospacedDigit()
                }
            }
        }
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
