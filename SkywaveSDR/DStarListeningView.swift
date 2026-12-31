import SwiftUI

struct DStarListeningView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    @Environment(\.kenwoodDeskInventory) private var inventory
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    @StateObject private var model: DStarListeningModel
    @ObservedObject private var ownership = KenwoodUseMonitor.shared
    @AppStorage("DStarListeningPort") private var portID = ""
    @AppStorage("DStarListeningAudio") private var audioID = ""
    @State private var ports: [SerialPacketPort] = []
    @State private var devices: [KenwoodAudioDevice] = []

    init(session: RadioSession, model: DStarListeningModel? = nil) {
        self.session = session
        _model = StateObject(wrappedValue: model ?? DStarListeningModel())
    }

    private var blocker: String? { model.active ? nil : ownership.startBlocker(for: portID) }
    private var ready: Bool {
        ports.contains { $0.id == portID } && devices.contains { $0.id == audioID && $0.sampleRate == 48_000 } && blocker == nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: studio ? 12 : 18) {
                if studio {
                    HStack {
                        StudioToolHeading(title: "D-STAR Listening", symbol: "waveform",
                                          subtitle: "TH-D74 · Decoded voice over USB · 48 kHz")
                        Spacer()
                        StudioStatus(label: model.phase.rawValue, color: phaseColor)
                    }
                    .studioToolPanel(true)
                } else {
                    Label("D-STAR Listening", systemImage: "waveform").font(.title2.bold())
                    Text("Hear the TH-D74’s decoded voice on your Mac. Tune DV below, or choose DR and its repeater on the handheld.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                GroupBox("Kenwood USB audio") {
                    VStack(alignment: .leading, spacing: 12) {
                        if studio {
                            Text("Tune DV below, or select DR and its repeater on the handheld.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Picker("USB radio", selection: $portID) {
                            Text("Select TH-D74").tag("")
                            ForEach(ports) { Text($0.pickerName(in: ports)).tag($0.id) }
                            if !portID.isEmpty && !ports.contains(where: { $0.id == portID }) {
                                Text("Saved radio unavailable").tag(portID)
                            }
                        }.disabled(model.active)
                        Picker("Audio input", selection: $audioID) {
                            Text("Select Kenwood audio").tag("")
                            ForEach(devices) { Text("\($0.pickerName(in: devices)) · \(Int($0.sampleRate)) Hz").tag($0.id) }
                            if !audioID.isEmpty && !devices.contains(where: { $0.id == audioID }) {
                                Text("Saved audio input unavailable").tag(audioID)
                            }
                        }.disabled(model.active)
                        HStack {
                            Button("Refresh Devices", action: refresh).disabled(model.active)
                            Spacer()
                            Button(model.active ? "Stop Listening" : "Start Listening") {
                                if model.active { model.stop() }
                                else { Task { await model.start(session: session, portID: portID, audioID: audioID) } }
                            }
                            .buttonStyle(.borderedProminent).disabled(!model.active && !ready)
                        }
                    }.padding(8)
                }
                // Reserve status space so permission, input and ownership messages
                // do not move playback controls. Longer text wraps inside the scroll view.
                VStack(alignment: .leading, spacing: 6) {
                    if !studio {
                        Label(model.phase.rawValue, systemImage: model.phase == .failed ? "exclamationmark.triangle" : "circle.fill")
                            .font(.headline).foregroundStyle(phaseColor)
                    }
                    Text(blocker ?? model.status).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, minHeight: studio ? 36 : 84, alignment: .topLeading)
                .studioToolPanel(studio)
                GroupBox("Mac playback") {
                    DStarPlaybackControls(model: model, signal: session.kenwoodDigitalSignal)
                        .padding(8)
                }
                DStarReceiveControlsView(model: model, controls: model.controls, portID: portID)
                GroupBox("On the handheld") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("1. Select the D-STAR channel in DV or DR and confirm voice is audible at the radio.")
                        Text("2. Set Menu 980 to COM + AF/IF Output and Menu 102 to normal AF output. Disconnect any Bluetooth headset that takes over USB audio.")
                        Text("3. Select the matching USB devices above, then Start Listening. For one channel’s audio, use single-band reception on the handheld.")
                        Text("Audio Start leaves radio settings alone. Use the separate Read Radio and receive controls for explicit tuning. USB samples confirm the audio connection, not a D-STAR signal or voice activity.")
                            .foregroundStyle(.secondary)
                        Text("Stop other Kenwood sessions first. To listen on iPhone, enable iPhone Remote on the Mac, pair SkywaveRemote on the same local network, then choose the Kenwood · D-STAR source in Radio and turn on Live Audio. Keep this Mac session running and the Mac awake. Phone volume/pause are independent; tuning and replay stay here or on the handheld. APRS and analog Radio cannot take over this session.")
                            .foregroundStyle(.secondary)
                        Link("Kenwood USB audio operating tips", destination: URL(string: "https://www.kenwood.com/i/products/info/amateur/pdf/TH-D74AE_IDM.pdf")!)
                    }.font(.callout).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
            }
            .groupBoxStyle(StudioRadioSectionStyle(studio: studio))
            .padding(studio ? 14 : 20).frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 600, minHeight: 500)
        .onAppear(perform: refresh)
        .onDisappear { model.stop() }
        .studioToolWindow()
    }

    private var phaseColor: Color {
        model.phase == .failed ? .orange : model.phase == .listening ? .green : .secondary
    }

    private func refresh() {
        ports = (inventory?.ports ?? SerialPacketPort.discover()).filter(\.supportsKenwoodSetup)
        devices = inventory?.audioDevices ?? KenwoodAudioDevice.discover()
        if portID.isEmpty, ports.count == 1 { portID = ports[0].id }
        if audioID.isEmpty, devices.count == 1 { audioID = devices[0].id }
    }
}

/// Only this small view observes sample/replay updates; device and status layout
/// do not redraw at the audio preview cadence.
private struct DStarPlaybackControls: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var model: DStarListeningModel
    @ObservedObject var signal: KenwoodDigitalSignal
    private var audio: KenwoodDeskAudioState { model.active ? signal.audio : KenwoodDeskAudioState() }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Toggle("Mac Mute", isOn: $model.muted).toggleStyle(.button)
                Button(audio.replaying ? "Go Live" : "Replay", systemImage: audio.replaying ? "forward.end" : "gobackward") {
                    model.replay(!audio.replaying)
                }.disabled(model.phase != .listening || audio.replaySeconds == 0)
                Spacer()
                if studio {
                    StudioStatus(label: audio.replaying ? "Playing replay" : model.phase == .listening ? "Live audio" : "No audio",
                                 color: audio.replaying ? .orange : model.phase == .listening ? .green : .secondary)
                } else {
                    Text(audio.replaying ? "Playing replay" : "Live audio").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack {
                Slider(value: $model.volume, in: 0...1) { Text("Mac volume") }
                Text("\(Int(model.volume * 100))%").monospacedDigit().frame(width: 42)
                PlaybackEqualizerButton(equalizer: model.playbackEqualizer)
            }
            Text(model.phase == .listening
                 ? String(format: "USB audio %.1f dBFS · %.0f seconds available for replay", audio.level, Double(audio.replaySeconds))
                 : "Replay keeps up to 60 seconds of this listening session.")
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
            Text("Mac volume, mute and EQ affect only this Mac. Choose Go Live to end replay.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
