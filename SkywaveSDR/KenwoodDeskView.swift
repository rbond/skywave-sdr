import AppKit
import SwiftUI

enum ReceiverDeskSource: String, CaseIterable, Identifiable {
    case sdr = "SDR receivers", kenwood = "Kenwood TH-D74"
    var id: Self { self }
}

struct KenwoodBatteryIndicator: View {
    let portID: String
    var current = false
    @ObservedObject private var monitor = KenwoodBatteryMonitor.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            let reading = monitor.readings[portID]
            let fresh = current && reading.map { context.date.timeIntervalSince($0.readAt) < 60 } == true
            HStack(spacing: 4) {
                Image(systemName: symbol(reading?.level))
                    .font(.system(size: 11))
                    .overlay {
                        if reading == nil { Text("?").font(.system(size: 5, weight: .bold)).padding(.trailing, 1.5) }
                    }
                    .foregroundStyle(color(reading?.level))
                if reading != nil && !fresh { Text("Last read").font(.caption2).foregroundStyle(.secondary) }
            }
            .fixedSize()
            .help(reading.map { "Kenwood battery: \($0.level.label). Read \($0.readAt.formatted(date: .abbreviated, time: .standard)).\(fresh ? "" : " Cached reading; current state may differ.")" }
                  ?? "Kenwood battery unknown. Updated when radio settings are read or Receiver Desk is receiving. KISS is not interrupted to check battery status.")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Kenwood battery: " + (reading?.level.label ?? "unknown") + (reading != nil && !fresh ? ", last read" : ""))
        }
    }

    private func symbol(_ level: KenwoodBatteryLevel?) -> String {
        switch level {
        case .empty, nil: "battery.0percent"
        case .low: "battery.25percent"
        case .green: "battery.50percent"
        case .full: "battery.100percent"
        case .charging: "battery.100percent.bolt"
        }
    }
    private func color(_ level: KenwoodBatteryLevel?) -> Color {
        switch level { case .empty: .red; case .low: .orange; case .green, .full, .charging: .green; case nil: .secondary }
    }
}

@MainActor
struct ReceiverDeskHostView: View {
    @ObservedObject var session: RadioSession
    let spaceWeatherAlerts: SpaceWeatherAlerts
    @StateObject private var kenwood = KenwoodDeskModel()
    @AppStorage("ReceiverDeskSource") private var source = ReceiverDeskSource.sdr
    @State private var switching = false
    @AppStorage("KenwoodDeskPort") private var portID = ""

    var body: some View {
        ReceiverView(session: session, spaceWeatherAlerts: spaceWeatherAlerts, kenwood: kenwood,
                     usesKenwood: source == .kenwood, receiverSelector: AnyView(receiverPicker))
            .onDisappear { kenwood.stop() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in kenwood.stop() }
    }

    private var receiverPicker: some View {
        HStack(spacing: 8) {
        Picker("Listening receiver", selection: Binding(
            get: { source == .kenwood ? "kenwood" : "sdr:\(session.selectedDevice)" },
            set: { value in Task { await select(value) } }
        )) {
            if session.availableReceivers.isEmpty {
                Text("No SDR receiver detected").tag("sdr:\(session.selectedDevice)").disabled(true)
            }
            ForEach(session.availableReceivers) { device in
                Text(device.name).tag("sdr:\(device.id)")
                    .disabled(device.id != session.selectedDevice &&
                              (session.scanning || session.radio.snapshot().running))
            }
            Text("Kenwood TH-D74").tag("kenwood")
        }
        .fixedSize().disabled(switching || kenwood.authorizing)
        if source == .kenwood {
            let activity = session.kenwoodDigitalActivities.first
            KenwoodBatteryIndicator(portID: activity?.portID ?? portID, current: activity?.receiving ?? kenwood.listening)
        }
        else if session.listeningReceiver != nil { ReceiverUSBPowerIndicator() }
        }
    }

    private func select(_ value: String) async {
        guard !switching else { return }
        let next: ReceiverDeskSource
        let id: UInt32?
        if value == "kenwood" { next = .kenwood; id = nil }
        else {
            guard value.hasPrefix("sdr:"), let deviceID = UInt32(value.dropFirst(4)),
                  session.availableReceivers.contains(where: { $0.id == deviceID }) else { return }
            guard deviceID == session.selectedDevice || (!session.scanning && !session.radio.snapshot().running) else { return }
            next = .sdr; id = deviceID
        }
        guard next != source || (next == .sdr && id != session.selectedDevice) else { return }
        switching = true
        defer { switching = false }
        if source == .kenwood { await kenwood.stopAndWait() }
        else if next == .kenwood { session.receiverDeskClosed() }
        if let id { session.selectReceiver(id) }
        source = next
        if next == .sdr { session.receiverDeskOpened() }
    }
}

extension KenwoodReceiveMode {
    static func matching(_ mode: ReceiverMode, frequency: UInt32) -> Self? {
        if mode == .broadcastFM { return .wfm }
        if mode.isAM { return .am }
        if mode == .amateurUSB { return .usb }
        if mode == .amateurLSB { return .lsb }
        if mode == .weather { return .nfm }
        if mode.isPersonalFM { return mode.narrowVoice(at: frequency) ? .nfm : .fm }
        return nil
    }
    var pinMode: ReceiverMode? {
        switch self {
        case .fm: .amateurFM
        case .nfm: .publicSafetyFM
        case .am: .amateurAM
        case .usb: .amateurUSB
        case .lsb: .amateurLSB
        case .wfm: .broadcastFM
        case .cw, .reverseCW: nil
        }
    }
}

@MainActor
struct KenwoodDeskView: View {
    @ObservedObject var model: KenwoodDeskModel
    @ObservedObject var session: RadioSession
    @ObservedObject var sharedSignal: KenwoodDigitalSignal
    @Binding var signalControlsExpanded: Bool
    var externalActivity: KenwoodDigitalActivity? = nil
    @AppStorage("KenwoodDeskPort") private var portID = ""
    @AppStorage("KenwoodDeskAudio") private var audioID = ""
    @AppStorage("ReceiverDeskSpectrumSmoothing") private var smoothing = SpectrumSmoothing.raw
    @AppStorage("KenwoodDeskAudioSpectrumRange") private var range = SpectrumLevelRange.automatic
    @State private var ports: [SerialPacketPort] = []
    @State private var audioDevices: [KenwoodAudioDevice] = []
    @State private var frequency = "146.520000"
    @State private var mode = KenwoodReceiveMode.fm
    @State private var step: UInt32 = 12_500
    @State private var rows: [[Float]] = []
    @State private var lastFrames = 0
    @State private var expanded = true
    @State private var trace = ReceiverSpectrumTrace()

    private var displayedAudio: KenwoodDeskAudioState {
        guard let activity = externalActivity else { return model.listening ? model.audioState : KenwoodDeskAudioState() }
        return sharedSignal.activityID == activity.id ? sharedSignal.audio : KenwoodDeskAudioState()
    }
    private var canTune: Bool { externalActivity == nil && model.listening && model.receiverState?.memoryMode == 0 }
    private var pin: PinnedStation? {
        var draft = KenwoodSetupDraft(); draft.frequencyMHz = frequency
        guard let hz = try? draft.frequency(), let pinMode = mode.pinMode else { return nil }
        return PinnedStation(frequency: hz, mode: pinMode, name: mode.label)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            tuningControls
            HStack {
                Text("Live Spectrum & Waterfall").frame(width: 250, alignment: .leading)
                Spacer()
                Toggle("Signal Controls", systemImage: "slider.horizontal.3", isOn: $signalControlsExpanded)
                    .toggleStyle(.button).disabled(!expanded)
            }
            SpectrumToolbar(title: "USB Audio · 0–24 kHz", expanded: $expanded, spectrumRange: $range, spectrumSmoothing: $smoothing) {
                Text(String(format: "Audio %.1f dBFS · 48 kHz mono", displayedAudio.level))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            if expanded && signalControlsExpanded {
                GeometryReader { geometry in
                    if geometry.size.width >= 820 {
                        HStack(alignment: .top, spacing: 12) {
                            signalDisplays()
                            receiverControls.frame(width: 255)
                        }
                    } else {
                        VStack(spacing: 8) {
                            signalDisplays(compact: true)
                            receiverControls.frame(height: 126)
                        }
                    }
                }
            } else if expanded { signalDisplays() }
            else { Spacer(minLength: 0) }
        }
        .onAppear {
            refresh()
            if portID.isEmpty || audioID.isEmpty { signalControlsExpanded = true }
            if let state = model.receiverState { updateTuning(state) }
            refreshDisplay()
        }
        .onChange(of: model.receiverState?.frequency) { _, _ in
            if let state = model.receiverState { frequency = KenwoodSetupDraft.mhz(state.frequency) }
        }
        .onChange(of: model.receiverState?.mode) { _, value in
            if let value, let selected = KenwoodReceiveMode(rawValue: value) { mode = selected }
        }
        .onChange(of: externalActivity?.id) { _, _ in
            rows = []; trace = ReceiverSpectrumTrace(); lastFrames = 0
            refreshDisplay()
        }
        .onChange(of: sharedSignal.audio.frames) { _, _ in refreshDisplay() }
        .onChange(of: smoothing) { _, _ in trace = ReceiverSpectrumTrace() }
        .onReceive(Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()) { _ in
            model.refreshAudio()
            refreshDisplay()
        }
    }

    private func refreshDisplay() {
        let audio = displayedAudio
        guard audio.frames != lastFrames, !audio.spectrum.isEmpty else { return }
        lastFrames = audio.frames
        trace.update(audio.spectrum, smoothing: smoothing)
        rows.insert(audio.spectrum, at: 0)
        if rows.count > 100 { rows.removeLast() }
    }

    private var tuningControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("FREQUENCY").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    TextField("Frequency in MHz", text: Binding(
                        get: { externalActivity.map { $0.frequency.map(KenwoodSetupDraft.mhz) ?? "—" } ?? frequency },
                        set: { frequency = $0 }))
                        .disabled(externalActivity != nil)
                        .font(.system(size: 32, weight: .medium, design: .monospaced))
                        .textFieldStyle(.roundedBorder).frame(width: 224).onSubmit { tune() }
                }
                Text("MHz").foregroundStyle(.secondary).padding(.bottom, 6)
                Button("Tune", action: tune).disabled(!canTune).padding(.bottom, 3)
                Button("Add to Pinned", systemImage: "pin") {
                    if let pin, !session.isPinned(pin) { session.togglePin(pin) }
                }
                .disabled(externalActivity != nil || pin == nil || pin.map(session.isPinned) == true).padding(.bottom, 3)
                Spacer()
                Button(model.busy ? "Stop" : "Start") {
                    if model.busy { model.stop() }
                    else { Task { await model.start(portID: portID, audioID: audioID) } }
                }
                .buttonStyle(.borderedProminent)
                .disabled(externalActivity != nil || (!model.busy && (portID.isEmpty || audioID.isEmpty))).padding(.bottom, 3)
            }
            HStack(spacing: 10) {
                Picker("Mode", selection: Binding(get: { externalActivity == nil ? mode : .usb }, set: { mode = $0 })) {
                    ForEach(KenwoodReceiveMode.allCases) { Text($0.label).tag($0) }
                }.frame(width: 248).disabled(!canTune)
                Spacer()
                Button(model.audioState.replaying ? "Go Live" : "Replay", systemImage: model.audioState.replaying ? "forward.end" : "gobackward") {
                    model.replay(!model.audioState.replaying)
                }.disabled(!model.listening || model.audioState.replaySeconds == 0)
                Toggle("Mac Mute", isOn: $model.muted).toggleStyle(.button)
                    .help("Mutes Mac playback. The handheld speaker uses its own volume control.")
                Slider(value: $model.volume, in: 0...1) { Text("Volume") }.frame(maxWidth: 160)
                Text("\(Int(model.volume * 100))%").monospacedDigit().frame(width: 38)
            }.disabled(externalActivity != nil)
            if let activity = externalActivity {
                Text("\(activity.title) · \(activity.phase). Audio shared from \(activity.owner.title); tuning and playback stay in that window.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let state = model.receiverState {
                Text("Band B · Read-back: \(KenwoodSetupDraft.mhz(state.frequency)) MHz · \(KenwoodReceiveMode(rawValue: state.mode)?.label ?? "Radio mode \(state.mode)")\(state.memoryMode == 0 ? "" : " · Select VFO in Signal Controls to tune")")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if model.problem { Text(model.status).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func signalDisplays(compact: Bool = false) -> some View {
        let limits = range.limits(noiseFloor: trace.noiseFloor, peak: trace.bins.max())
        return VStack(spacing: 8) {
            SpectrumView(bins: trace.bins, levels: limits).frame(minHeight: compact ? 0 : 30, maxHeight: .infinity)
            HStack { Text("0 Hz"); Spacer(); Text("12 kHz"); Spacer(); Text("24 kHz") }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            WaterfallView(rows: rows).frame(minHeight: compact ? 0 : 30, maxHeight: .infinity)
            Text("Audio frequencies from the handheld, not an RF spectrum.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var receiverControls: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Receiver").font(.headline)
                if let activity = externalActivity {
                    LabeledContent("USB radio", value: ports.first(where: { $0.id == activity.portID })?.name ?? "Kenwood TH-D74")
                    LabeledContent("USB audio", value: audioDevices.first(where: { $0.id == sharedSignal.audioID })?.name ?? "Kenwood USB AF")
                } else {
                Picker("USB radio", selection: Binding(get: { externalActivity?.portID ?? portID }, set: { portID = $0 })) {
                    Text("Select TH-D74").tag("")
                    ForEach(ports) { Text("\($0.name) · \(URL(fileURLWithPath: $0.path).lastPathComponent)").tag($0.id) }
                }.disabled(model.busy || externalActivity != nil)
                Picker("USB audio", selection: Binding(get: { externalActivity != nil ? sharedSignal.audioID : audioID }, set: { audioID = $0 })) {
                    Text("Select Kenwood audio").tag("")
                    ForEach(audioDevices) { Text($0.name).tag($0.id) }
                }.disabled(model.busy || externalActivity != nil)
                }
                Button("Refresh", action: refresh).disabled(model.busy || externalActivity != nil)
                Text("Band B · single-band AF").foregroundStyle(.secondary)
                if let activity = externalActivity {
                    Text("\(activity.owner.title) owns this receiver. Its live USB audio is displayed here.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Mode: USB · Squelch: Open").font(.caption).foregroundStyle(.secondary)
                }
                if let state = model.receiverState {
                    if state.memoryMode != 0 {
                        Button("Use VFO") { model.useVFO() }.disabled(!model.listening)
                        Text("Memory channels are left intact.").font(.caption).foregroundStyle(.secondary)
                    }
                    if let squelch = state.squelch {
                        Divider()
                        Picker("Radio squelch", selection: Binding(get: { squelch }, set: { model.squelch($0) })) {
                            ForEach(0...5, id: \.self) { Text($0 == 0 ? "Open" : "\($0)").tag($0) }
                        }.disabled(!model.listening)
                    }
                }
                Divider()
                Text("Tuning").font(.headline)
                Picker("Step", selection: $step) {
                    ForEach([UInt32(100), 1_000, 5_000, 6_250, 12_500, 25_000, 100_000], id: \.self) {
                        Text("\($0) Hz").tag($0)
                    }
                }.disabled(externalActivity != nil)
                HStack {
                    Button("Tune Down", systemImage: "minus") { changeFrequency(-1) }.labelStyle(.iconOnly)
                    Button("Tune Up", systemImage: "plus") { changeFrequency(1) }.labelStyle(.iconOnly)
                }.disabled(!canTune)
                Divider()
                Text("USB AF audio · 48 kHz mono").font(.caption).foregroundStyle(.secondary)
                Text("Stop APRS or GNSS listening on this Kenwood first. Menu 980 must be COM + AF/IF Output. Stop restores the radio settings changed by this session.")
                    .font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
        }
        .font(.callout).background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel("Signal Controls")
    }
    private func refresh() {
        ports = SerialPacketPort.discover().filter(\.supportsKenwoodSetup)
        audioDevices = KenwoodAudioDevice.discover()
        if !ports.contains(where: { $0.id == portID }) { portID = ports.count == 1 ? ports[0].id : "" }
        if !audioDevices.contains(where: { $0.id == audioID }) { audioID = audioDevices.count == 1 ? audioDevices[0].id : "" }
    }
    private func updateTuning(_ state: KenwoodDeskState) {
        frequency = KenwoodSetupDraft.mhz(state.frequency)
        if let selected = KenwoodReceiveMode(rawValue: state.mode) { mode = selected }
    }
    private func tune() { model.tune(frequency: frequency, mode: mode) }
    private func changeFrequency(_ direction: Int) {
        var draft = KenwoodSetupDraft(); draft.frequencyMHz = frequency
        guard let current = try? draft.frequency() else { return }
        let next = Int64(current) + Int64(step) * Int64(direction)
        guard (100_000...524_000_000).contains(next) else { return }
        frequency = KenwoodSetupDraft.mhz(UInt32(next)); tune()
    }
}
