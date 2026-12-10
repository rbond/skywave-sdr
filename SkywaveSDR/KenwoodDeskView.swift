import AppKit
import Combine
import SwiftUI

enum ReceiverDeskSource: String, CaseIterable, Identifiable {
    case sdr = "SDR receivers", kenwood = "Kenwood TH-D74", radtel = "Radtel RT-950 Pro · Ferrite"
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
    @ObservedObject private var kenwoodUse = KenwoodUseMonitor.shared
    @ObservedObject private var ferrite = FerriteRadioHub.shared
    @AppStorage("ReceiverDeskPhysicalRadio") private var physicalRadioID = ""
    @Environment(\.openWindow) private var openWindow
    @AppStorage("ReceiverDeskSource") private var source = ReceiverDeskSource.sdr
    @State private var switching = false
    @State private var selection = ReceiverDeskSelection()
    @AppStorage("KenwoodDeskListeningBand") private var listeningBandRaw = 1
    @AppStorage("KenwoodDeskPort") private var portID = ""
    @AppStorage("KenwoodDeskConnection") private var deskConnection = KenwoodDeskConnection.usb

    var body: some View {
        ReceiverView(session: session, spaceWeatherAlerts: spaceWeatherAlerts, kenwood: kenwood,
                     usesKenwood: source == .kenwood, receiverSelector: AnyView(receiverPicker),
                     compactReceiverSelector: AnyView(makeReceiverPicker(compact: true)),
                     readOnlyRadioPanel: source == .radtel ? AnyView(RadtelDeskPanel(hub: ferrite, radioID: UUID(uuidString: physicalRadioID))) : nil,
                     radioStatusBar: source == .radtel ? AnyView(RadtelDeskStatusBar(radioID: UUID(uuidString: physicalRadioID))) : nil,
                     inspectedReceiverID: selection.device(in: session)?.id)
            .task {
                FerriteMacDiscovery.refresh()
                if source == .radtel, !ferrite.radios.contains(where: { $0.id.uuidString == physicalRadioID }) {
                    if let radio = ferrite.radios.first { physicalRadioID = radio.id.uuidString }
                    else { source = .sdr }
                }
            }
            .onDisappear { kenwood.stop(); RadtelAudioManager.shared.stopAll() }
            .onAppear { updateSongSource() }
            .onChange(of: selection.device(in: session)?.id) { _, _ in updateSongSource() }
            .onChange(of: source) { _, _ in updateSongSource() }
            .onDisappear { SongIdentificationStore.shared.unbindSource() }
            .onChange(of: session.selectedDevice) { _, id in selection.receiverID = id }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in kenwood.stop() }
    }

    private var receiverPicker: some View { makeReceiverPicker(compact: false) }

    private func updateSongSource() {
        SongIdentificationStore.shared.observeDesk(session: session, receiverID: selection.device(in: session)?.id,
                                                   enabled: source == .sdr)
    }

    private func makeReceiverPicker(compact: Bool) -> some View {
        HStack(spacing: 8) {
        let activity = KenwoodDeskActivity.current(portID: portID, digital: session.kenwoodDigitalActivities,
                                                   aprs: session.usbAPRSActivity, uses: kenwoodUse.uses)
        let picker = Picker("Listening receiver", selection: Binding(
            get: { source == .radtel ? "ferrite:\(physicalRadioID)" : source == .kenwood ? "kenwood" : "sdr:\(selection.device(in: session)?.id ?? session.selectedDevice)" },
            set: { value in Task { await select(value) } }
        )) {
            if session.availableReceivers.isEmpty {
                Text("No SDR receiver detected").tag("sdr:\(session.selectedDevice)").disabled(true)
            }
            ForEach(session.availableReceivers) { device in
                Text(device.name).tag("sdr:\(device.id)")
            }
            Text("Kenwood TH-D74").tag("kenwood")
            ForEach(ferrite.radios) { radio in
                Text("\(radio.name) · \(radio.hardwareIdentity.suffix(6).uppercased())").tag("ferrite:\(radio.id.uuidString)")
            }
        }
        .disabled(switching || kenwood.authorizing)
        .help("Select any receiver to view its current activity. Running sessions keep their receiver assignments.")
        VStack(alignment: .leading, spacing: 3) {
            if compact { picker.labelsHidden().frame(maxWidth: 150) }
            else { picker.fixedSize() }
            if source == .kenwood {
                if session.kenwoodBluetoothAPRS.active || (deskConnection == .bluetooth && activity == nil && !kenwood.busy) {
                    Text(session.kenwoodBluetoothAPRS.link.packetSettings.map { "Band \($0.band == 0 ? "A" : "B") · Last read · Bluetooth" } ?? "Packet band · Bluetooth")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                } else {
                if activity == nil {
                    let bandPicker = Picker("Listening band", selection: Binding(get: { kenwood.busy ? kenwood.listeningBand.rawValue : listeningBandRaw }, set: { listeningBandRaw = $0 })) {
                        Text("Band A").tag(0)
                        Text("Band B").tag(1)
                    }.pickerStyle(.segmented).disabled(kenwood.busy || switching)
                        .fixedSize(horizontal: false, vertical: true)
                        .help("Listening band only; does not change the packet data band. Stop before switching bands.")
                    if compact { bandPicker.labelsHidden() }
                    else { bandPicker }
                }
                Text(bandLabel(activity))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .help("Shows the band used by this Skywave session. This label does not switch bands or tune the radio. Packet settings are verified at connection start.")
                }
            }
        }
        .frame(maxWidth: compact ? 150 : nil, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        if !compact, source == .kenwood, !(session.kenwoodBluetoothAPRS.active || (deskConnection == .bluetooth && activity == nil && !kenwood.busy)) {
            KenwoodBatteryIndicator(portID: activity?.portID ?? portID, current: activity?.audioActivity.map { $0.receiving && $0.owner != .dstar } ?? kenwood.listening)
                .frame(height: 16)
        }
        else if !compact, source == .sdr, session.listeningReceiver != nil { ReceiverUSBPowerIndicator() }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func bandLabel(_ activity: KenwoodDeskActivity?) -> String {
        if let activity, activity.isGPS { return "\(activity.usesBluetooth ? "Bluetooth" : "USB") GPS · GNSS Lab" }
        if let packet = activity?.packetActivity {
            if let connection = packet.packetConnection {
                return "\(connection.band.label) · \(connection.mode == .kiss ? "KISS" : "APRS") · Verified at Start"
            }
            return "Packet band · Awaiting verification"
        }
        if let band = activity?.listeningBand { return "\(band.label)\(activity?.audioActivity?.tuningReadAt == nil ? "" : " · Last read") · USB audio" }
        if activity?.audioActivity?.owner == .dstar { return "Band set on radio · USB audio" }
        if kenwood.busy { return "\(kenwood.listeningBand.label) · USB audio" }
        if let activity { return "Band unavailable · \(activity.title)" }
        return "\((KenwoodBand(rawValue: listeningBandRaw) ?? .b).label) · Desk audio on Start"
    }

    private func select(_ value: String) async {
        guard !switching else { return }
        let next: ReceiverDeskSource
        let id: UInt32?
        if value == "kenwood" { next = .kenwood; id = nil }
        else if value.hasPrefix("ferrite:") {
            next = .radtel; id = nil
            physicalRadioID = String(value.dropFirst(8))
        }
        else {
            guard value.hasPrefix("sdr:"), let deviceID = UInt32(value.dropFirst(4)),
                  session.availableReceivers.contains(where: { $0.id == deviceID }) else { return }
            next = .sdr; id = deviceID
        }
        guard next != source || next == .radtel || (next == .sdr && id != selection.device(in: session)?.id) else { return }
        switching = true
        defer { switching = false }
        if let id { guard selection.select(id, in: session) else { return } }
        source = next
        if next == .sdr { session.receiverDeskOpened() }
    }
}

@MainActor
struct KenwoodDeskView: View {
    @ObservedObject var model: KenwoodDeskModel
    @ObservedObject var session: RadioSession
    @ObservedObject var sharedSignal: KenwoodDigitalSignal
    @Binding var signalControlsExpanded: Bool
    var externalActivity: KenwoodDeskActivity? = nil
    var receiverSelector: AnyView = AnyView(EmptyView())
    @AppStorage("KenwoodDeskListeningBand") private var listeningBandRaw = 1
    @AppStorage("KenwoodDeskConnection") private var deskConnection = KenwoodDeskConnection.usb
    @AppStorage("KenwoodDeskPort") private var portID = ""
    @AppStorage("KenwoodDeskAudio") private var audioID = ""
    @AppStorage("ReceiverDeskSpectrumSmoothing") private var smoothing = SpectrumSmoothing.raw
    @AppStorage("KenwoodDeskAudioSpectrumRange") private var range = SpectrumLevelRange.automatic
    @State private var ports: [SerialPacketPort] = []
    @State private var audioDevices: [KenwoodAudioDevice] = []
    @State private var frequency = "146.520000"
    @State private var mode = KenwoodReceiveMode.fm
    @State private var frequencyEdited = false
    @State private var modeEdited = false
    @State private var step: UInt32 = 12_500
    @State private var rows: [[Float]] = []
    @State private var lastFrames = 0
    @State private var expanded = true
    @State private var trace = ReceiverSpectrumTrace()
    // SDR activity can redraw this view faster than 100 ms. Preserve the
    // publisher so those redraws cannot restart its countdown and starve audio.
    @State private var refreshTimer = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()
    @Environment(\.openWindow) private var openWindow

    private var displayedAudio: KenwoodDeskAudioState {
        guard let externalActivity else { return model.listening ? model.audioState : KenwoodDeskAudioState() }
        guard let activity = externalActivity.audioActivity else { return KenwoodDeskAudioState() }
        return sharedSignal.activityID == activity.id ? sharedSignal.audio : KenwoodDeskAudioState()
    }
    private var usesBluetooth: Bool { session.kenwoodBluetoothAPRS.active || (deskConnection == .bluetooth && externalActivity == nil && !model.busy) }
    private var selectedBand: KenwoodBand { model.busy ? model.listeningBand : KenwoodBand(rawValue: listeningBandRaw) ?? .b }
    private var canTune: Bool { externalActivity == nil && model.listening }
    private var canChangeMode: Bool { externalActivity == nil && (!model.busy || model.listening) }
    private var modeHelp: String {
        if let activity = externalActivity { return "Stop \(activity.title) in its window before changing the Kenwood mode here." }
        if model.listening, model.receiverState?.memoryMode != 0 { return "Switch to VFO at this frequency and apply the selected mode. Saved memories are left intact; Stop restores the original memory selection." }
        if model.busy, !model.listening { return "Wait for the Kenwood to finish starting or restoring its settings." }
        return model.listening ? "Apply this mode at the radio’s current frequency." : "Choose a mode, then Start to tune the displayed frequency and listen."
    }
    private var pin: PinnedStation? {
        var draft = KenwoodSetupDraft(); draft.frequencyMHz = frequency
        guard let hz = try? draft.frequency(), let pinMode = mode.pinMode else { return nil }
        return PinnedStation(frequency: hz, mode: pinMode, name: mode.label)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if usesBluetooth {
                MacKenwoodBluetoothDeskContent(session: session, service: session.kenwoodBluetoothAPRS, receiverSelector: receiverSelector, connectionSelector: AnyView(connectionPicker))
            } else {
            tuningControls.fixedSize(horizontal: false, vertical: true)
            if let activity = externalActivity, activity.audioActivity == nil {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 16) {
                        Label(activity.title, systemImage: "antenna.radiowaves.left.and.right").font(.title2)
                        Label(activity.phase, systemImage: "circle.fill")
                            .foregroundStyle(activity.connected ? Color.green : Color.orange)
                        if let packets = activity.packetActivity {
                            Text("\(packets.packetCount) packets").font(.title.monospacedDigit())
                            Text("Packets and decoded stations are available in Kenwood APRS Map.")
                            Text("This packet connection does not provide USB audio or a spectrum.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Text(activity.status).font(.callout).foregroundStyle(.secondary)
                        Spacer()
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
                    receiverControls.frame(width: 255)
                }.frame(maxHeight: .infinity)
            } else {
            HStack {
                Text("Live Spectrum & Waterfall").frame(width: 250, alignment: .leading)
                Spacer()
                Toggle("Signal Controls", systemImage: "slider.horizontal.3", isOn: $signalControlsExpanded)
                    .toggleStyle(.button).disabled(!expanded)
            }
            SpectrumToolbar(title: "USB \(externalActivity?.audioActivity?.output.label ?? "AF") · 0–24 kHz", expanded: $expanded, spectrumRange: $range, spectrumSmoothing: $smoothing) {
                Text(String(format: "Audio %.1f dBFS · 48 kHz mono", displayedAudio.level))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            if expanded && signalControlsExpanded {
                GeometryReader { geometry in
                    if geometry.size.width >= 820 {
                        HStack(alignment: .top, spacing: 12) {
                            signalDisplays(compact: geometry.size.height < 180)
                            receiverControls.frame(width: 255)
                        }
                    } else {
                        VStack(spacing: 8) {
                            signalDisplays(compact: true)
                            receiverControls.frame(height: min(126, max(0, geometry.size.height * 0.4)))
                        }
                    }
                }
            } else if expanded {
                GeometryReader { geometry in
                    signalDisplays(compact: geometry.size.height < 180)
                }
            }
            else { Spacer(minLength: 0) }
            }
            }
        }
        .onAppear {
            if !usesBluetooth { prepareUSBDisplay() }
        }
        .onChange(of: usesBluetooth) { _, bluetooth in if !bluetooth { prepareUSBDisplay() } }
        .onChange(of: listeningBandRaw) { _, _ in
            guard !model.busy else { return }
            frequency = "146.520000"; mode = .fm; frequencyEdited = false; modeEdited = false
            rows = []; trace = ReceiverSpectrumTrace(); lastFrames = 0
        }
        .onChange(of: model.receiverState?.frequency) { _, _ in
            if let state = model.receiverState { frequency = KenwoodSetupDraft.mhz(state.frequency); frequencyEdited = false }
        }
        .onChange(of: model.receiverState?.mode) { _, value in
            if let value, let selected = KenwoodReceiveMode(rawValue: value) { mode = selected; modeEdited = false }
        }
        .onChange(of: externalActivity?.id) { _, _ in
            rows = []; trace = ReceiverSpectrumTrace(); lastFrames = 0
            refreshDisplay()
        }
        .onChange(of: sharedSignal.audio.frames) { _, _ in refreshDisplay() }
        .onChange(of: smoothing) { _, _ in trace = ReceiverSpectrumTrace() }
        .onReceive(refreshTimer) { _ in
            if !usesBluetooth { model.refreshAudio(); refreshDisplay() }
        }
    }

    private func prepareUSBDisplay() {
        refresh()
        if portID.isEmpty || audioID.isEmpty { signalControlsExpanded = true }
        if let state = model.receiverState { updateTuning(state) }
        else if !selectedBand.listeningModes.contains(mode) { mode = .fm }
        refreshDisplay()
    }

    private func refreshDisplay() {
        let audio = displayedAudio
        guard audio.frames != lastFrames, !audio.spectrum.isEmpty else { return }
        lastFrames = audio.frames
        trace.update(audio.spectrum, smoothing: smoothing)
        rows.insert(audio.spectrum, at: 0)
        if rows.count > 100 { rows.removeLast() }
    }

    @ViewBuilder private var connectionPicker: some View {
        if let activity = externalActivity, activity.isGPS {
            Label("\(activity.usesBluetooth ? "Bluetooth" : "USB") GPS",
                  systemImage: activity.usesBluetooth ? "antenna.radiowaves.left.and.right" : "cable.connector")
                .foregroundStyle(.secondary)
        } else {
        Picker("Connection", selection: Binding(get: { usesBluetooth ? .bluetooth : .usb }, set: { deskConnection = $0 })) {
            ForEach(KenwoodDeskConnection.allCases) { Text($0.rawValue).tag($0) }
        }.frame(width: 220)
            .disabled(model.busy || externalActivity != nil || session.kenwoodBluetoothAPRS.active)
        }
    }

    private var tuningControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(externalActivity?.packetActivity?.packetConnection != nil ? "FREQUENCY · VERIFIED AT START" : externalActivity?.packetActivity?.lastReadFrequency != nil || externalActivity?.audioActivity?.tuningReadAt != nil ? "FREQUENCY · LAST READ" : externalActivity == nil && !model.listening ? "FREQUENCY · DRAFT" : "FREQUENCY")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    TextField("Frequency in MHz", text: Binding(
                        get: { externalActivity.map { ($0.audioActivity?.frequency ?? $0.packetActivity?.packetConnection?.frequency ?? $0.packetActivity?.lastReadFrequency?.hertz).map(KenwoodSetupDraft.mhz) ?? "—" } ?? frequency },
                        set: { frequency = $0; frequencyEdited = true }))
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
                connectionPicker.padding(.bottom, 3)
                if let activity = externalActivity {
                    Button(activity.openLabel) {
                        if let packets = activity.packetActivity { session.selectKenwoodAPRSForDisplay(preferred: packets.source) }
                        openWindow(id: activity.windowID)
                    }
                        .buttonStyle(.borderedProminent).padding(.bottom, 3)
                } else {
                Button(model.busy ? "Stop" : "Start") {
                    if model.busy { model.stop() }
                    else {
                        let pendingTuning = frequencyEdited || modeEdited
                        let frequency = frequency, mode = mode
                        Task {
                            if pendingTuning { await model.start(portID: portID, audioID: audioID, frequency: frequency, mode: mode, listeningBand: selectedBand) }
                            else { await model.start(portID: portID, audioID: audioID, listeningBand: selectedBand) }
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(externalActivity != nil || (!model.busy && (portID.isEmpty || audioID.isEmpty))).padding(.bottom, 3)
                }
            }
            HStack(spacing: 10) {
                Group {
                if let activity = externalActivity, activity.audioActivity == nil || activity.audioActivity?.modulation == nil {
                    LabeledContent("Mode", value: activity.audioActivity?.radioModeLabel.map { "\($0) · Last read" } ?? (activity.audioActivity?.owner == .dstar ? "DV/DR · set on radio" : activity.title)).frame(width: 248)
                } else {
                Picker("Mode", selection: Binding(get: { externalActivity?.audioActivity?.modulation ?? mode }, set: { selected in
                    mode = selected
                    if model.listening { model.changeMode(selected) }
                    else { modeEdited = true }
                })) {
                    ForEach((externalActivity != nil ? KenwoodBand.b : selectedBand).listeningModes) { Text($0.label).tag($0) }
                }.frame(width: 248).disabled(!canChangeMode).help(modeHelp)
                }
                Spacer()
                Button(model.audioState.replaying ? "Go Live" : "Replay", systemImage: model.audioState.replaying ? "forward.end" : "gobackward") {
                    model.replay(!model.audioState.replaying)
                }.disabled(!model.listening || model.audioState.replaySeconds == 0)
                Toggle("Mac Mute", isOn: $model.muted).toggleStyle(.button)
                    .help("Mutes Mac playback. The handheld speaker uses its own volume control.")
                Slider(value: $model.volume, in: 0...1) { Text("Volume") }.frame(maxWidth: 160)
                Text("\(Int(model.volume * 100))%").monospacedDigit().frame(width: 38)
                }.disabled(externalActivity != nil)
                receiverSelector
            }
            if let activity = externalActivity {
                Text(activity.audioActivity != nil
                     ? "\(activity.title) · \(activity.phase). USB \(activity.audioActivity?.output.label ?? "AF") shared from \(activity.title); tuning and playback stay in that window."
                     : "\(activity.title) · \(activity.phase). Manage this connection in its own window; stop it there before tuning here.")
                    .font(.caption).foregroundStyle(.secondary)
                if let connection = activity.packetActivity?.packetConnection {
                    APRSPacketConnectionView(connection: connection)
                } else if let readback = activity.packetActivity?.lastReadFrequency {
                    Text("\(readback.bandLabel) frequency · Last read \(readback.readAt.formatted(date: .abbreviated, time: .standard)); not monitored live.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if let readAt = activity.audioActivity?.tuningReadAt {
                    Text("Radio tuning last read \(readAt.formatted(date: .abbreviated, time: .standard)); use Read Radio in D-STAR to refresh.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if activity.audioActivity == nil || activity.audioActivity?.owner == .dstar {
                    Text("Tuned frequency is not reported by this connection.").font(.caption).foregroundStyle(.secondary)
                }
            } else if let state = model.receiverState {
                Text("\(state.band.label) · Read-back: \(KenwoodSetupDraft.mhz(state.frequency)) MHz · \(KenwoodReceiveMode(rawValue: state.mode)?.label ?? "Radio mode \(state.mode)")\(state.memoryMode == 0 ? "" : " · Tune switches to VFO; saved channels stay intact")")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("\(selectedBand.label): with no edits, Start reads this band’s current tuning. Explicit Tune or edited Start switches Call/memory to VFO without editing saved channels; Stop restores the previous setup.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if externalActivity == nil, selectedBand == .a {
                Text("Band A: FM/NFM in supported VHF/UHF ranges. Stop and choose Band B for HF, broadcast radio, aviation AM, SSB/CW or incompatible pins.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if externalActivity == nil, model.problem { Text(model.status).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func signalDisplays(compact: Bool = false) -> some View {
        let limits = range.limits(noiseFloor: trace.noiseFloor, peak: trace.bins.max())
        return VStack(spacing: 8) {
            SpectrumView(bins: trace.bins, levels: limits).frame(minHeight: compact ? 0 : 30, maxHeight: .infinity)
            HStack { Text("0 Hz"); Spacer(); Text("12 kHz"); Spacer(); Text("24 kHz") }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            WaterfallView(rows: rows).frame(minHeight: compact ? 0 : 30, maxHeight: .infinity)
            Text(externalActivity?.audioActivity?.output == .detect ? "Detect baseband from the handheld; not an RF I/Q spectrum." : "Audio frequencies from the handheld, not an RF spectrum.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var receiverControls: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Receiver").font(.headline)
                KenwoodBandStatusView(portID: externalActivity?.portID ?? portID)
                if let activity = externalActivity {
                    LabeledContent(activity.usesBluetooth ? "Bluetooth radio" : "USB radio", value: ports.first(where: { $0.id == activity.portID })?.name ?? "Kenwood TH-D74")
                    LabeledContent("Activity", value: activity.title)
                    LabeledContent("Status", value: activity.phase)
                    if let packets = activity.packetActivity { LabeledContent("Packets", value: "\(packets.packetCount)") }
                    if activity.audioActivity != nil {
                    LabeledContent("USB audio", value: audioDevices.first(where: { $0.id == sharedSignal.audioID })?.name ?? "Kenwood USB AF")
                    }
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
                if externalActivity == nil || externalActivity?.audioActivity != nil {
                Text(externalActivity?.audioActivity?.owner == .dstar ? "Speaker audio · band last read or set on radio" : "\((externalActivity != nil ? KenwoodBand.b : selectedBand).label) · single-band \(externalActivity?.audioActivity?.output.label ?? "AF")").foregroundStyle(.secondary)
                if let activity = externalActivity, activity.audioActivity != nil {
                    Text("\(activity.title) owns this receiver. Its live USB \(activity.audioActivity?.output.label ?? "AF") signal is displayed here.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(activity.audioActivity?.owner == .dstar ? "Use D-STAR for verified receive controls. Last-read tuning is historical; USB samples do not establish D-STAR lock." : "Mode: \(activity.audioActivity?.modulation?.label ?? "Not reported") · Squelch: Open").font(.caption).foregroundStyle(.secondary)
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
                Text("USB \(externalActivity?.audioActivity?.output.label ?? "AF") · 48 kHz mono").font(.caption).foregroundStyle(.secondary)
                Text(externalActivity?.audioActivity?.owner == .dstar ? "D-STAR owns this input. Use Open D-STAR for receive controls and playback. Stop closes audio; explicit tuning changes stay on the radio." : "Stop APRS or GNSS listening on this Kenwood first. Menu 980 must be COM + AF/IF Output. Stop restores the radio settings changed by this session.")
                    .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Stop this session in its window before starting USB audio or changing radio settings here.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
        }
        .font(.callout).background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityLabel("Signal Controls")
    }
    private func refresh() {
        ports = SerialPacketPort.discover().filter(\.supportsKenwoodSetup)
        audioDevices = KenwoodAudioDevice.discover()
        // An owning feature supplies the connection identity. Metadata refresh must
        // not replace that selection with a different detected port or audio input.
        guard externalActivity == nil else { return }
        if !ports.contains(where: { $0.id == portID }) { portID = ports.count == 1 ? ports[0].id : "" }
        if !audioDevices.contains(where: { $0.id == audioID }) { audioID = audioDevices.count == 1 ? audioDevices[0].id : "" }
    }
    private func updateTuning(_ state: KenwoodDeskState) {
        frequency = KenwoodSetupDraft.mhz(state.frequency)
        if let selected = KenwoodReceiveMode(rawValue: state.mode) { mode = selected }
        frequencyEdited = false; modeEdited = false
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
