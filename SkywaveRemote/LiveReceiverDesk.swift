import SwiftUI

enum LiveDestination {
    case connect, savedPasses, radio, spectrum, radtel
    case aprs(PhoneAPRSSource)
}

struct LiveOfflineView: View {
    let title: String
    let route: (LiveDestination) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PhoneLive.title(title).frame(minHeight: 56)
                VStack(spacing: 13) {
                    PhoneLive.icon("desktopcomputer")
                    Text("Connect to your Mac").font(.headline)
                    Text("Enable iPhone Remote in Skywave on your Mac. Keep both devices on the same local network.")
                        .font(.subheadline).foregroundStyle(PhoneLive.secondary).multilineTextAlignment(.center)
                    Button { route(.connect) } label: {
                        Label("Choose a Mac", systemImage: "wifi").frame(maxWidth: .infinity)
                    }.buttonStyle(LiveActionStyle())
                }
                .livePanel(padding: 20)
                Text("Available without a Mac").font(.headline).frame(minHeight: 50)
                VStack(spacing: 0) {
                    Button { route(.savedPasses) } label: {
                        shortcut("Saved passes", "Plan from the offline catalog", "globe.americas")
                    }
                    Divider()
                    Button { route(.radtel) } label: {
                        shortcut("Radtel", "Direct Bluetooth", "dot.radiowaves.left.and.right")
                    }
                    Divider()
                    Menu {
                        ForEach([PhoneAPRSSource.bbLink, .radtel, .aprsIS]) { source in
                            Button(source.label, systemImage: source.symbol) { route(.aprs(source)) }
                        }
                    } label: {
                        shortcut("Direct APRS", "B.B. Link, Radtel or APRS-IS", "map")
                    }
                }.buttonStyle(.plain).livePanel()
                Label("Direct APRS-IS needs an internet connection.", systemImage: "globe")
                    .font(.footnote).foregroundStyle(PhoneLive.secondary).padding(.top, 14)
            }.padding(.horizontal, 14)
        }
    }

    private func shortcut(_ name: String, _ detail: String, _ symbol: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(PhoneLive.accent).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(PhoneLive.text)
                Text(detail).font(.footnote).foregroundStyle(PhoneLive.secondary)
            }.multilineTextAlignment(.leading)
            Spacer()
            Image(systemName: "chevron.right").font(.caption).foregroundStyle(PhoneLive.secondary)
        }.padding(.horizontal, 14).padding(.vertical, 9).frame(minHeight: 55).contentShape(Rectangle())
    }
}

struct LiveReceiverDesk: View {
    @ObservedObject var client: RemoteClient
    let spectrum: Bool
    let route: (LiveDestination) -> Void

    @Environment(\.dynamicTypeSize) private var type
    @AppStorage("remoteSelectedTab") private var tab = 5
    @AppStorage("liveSpectrumZoom") private var zoom = 1
    @State private var sheet: Sheet?
    private enum Sheet: String, Identifiable {
        case receiver, tuning, equalizer, audio, signal, song, display
        var id: String { rawValue }
    }

    private var title: String { spectrum ? "Spectrum" : "Receiver desk" }

    var body: some View {
        Group {
            if !client.connected {
                LiveOfflineView(title: spectrum ? title : "Radio", route: route)
            } else if let radio = client.radio {
                content(radio)
            } else {
                ProgressView("Waiting for receiver status…")
            }
        }
        .sheet(item: $sheet) { item in
            if let radio = client.radio { editor(item, radio) }
        }
        .onChange(of: client.radio?.selectedReceiverID) { _, _ in sheet = nil }
        .onChange(of: client.radio?.listeningBand) { _, _ in sheet = nil }
        .onChange(of: client.connected) { _, _ in sheet = nil }
        // A compact-height sheet can cover the entire desk during rotation.
        // Dismiss on a tab route, not when the sheet itself hides the desk.
        .onChange(of: tab) { _, _ in sheet = nil }
    }

    private func content(_ radio: RemoteRadioStatus) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    PhoneLive.title(title)
                    Spacer()
                    if spectrum && radio.supportsRFPlot && client.spectrumSupported {
                        Button("Display", systemImage: "slider.horizontal.3") { sheet = .display }
                            .frame(minHeight: 44)
                    } else if !spectrum && client.signalControlsSupported && radio.signalControls != nil {
                        Button("Signal", systemImage: "slider.horizontal.3") { sheet = .signal }
                            .frame(minHeight: 44).accessibilityLabel("Signal controls")
                    }
                }
                .font(.subheadline.weight(.semibold)).frame(minHeight: 56)
                VStack(spacing: 0) {
                    receiver(radio)
                    if radio.dstarAudio != nil {
                        Label("D-STAR · USB speaker audio", systemImage: "waveform")
                            .font(.headline).padding(.vertical, 10)
                    } else {
                        LiveSpectrum(model: client.spectrum, radio: radio, expanded: spectrum,
                                     supported: client.spectrumSupported, zoom: zoom,
                                     edit: { sheet = .tuning }, expand: { route(.spectrum) }) { hz, mode in
                            guard let current = client.radio, current.selectedReceiverID == radio.selectedReceiverID,
                                  current.frequency == radio.frequency, current.mode == mode, current.receiving,
                                  current.supportsRFPlot, client.spectrum.frame?.frequency == radio.frequency else { return }
                            client.tune(frequency: hz, mode: mode)
                        }
                        Divider()
                        if !spectrum {
                            tuning(radio)
                        } else if radio.supportsRFPlot && client.spectrumSupported {
                            zoomRow
                        }
                    }
                    Divider()
                    playback(radio)
                    if client.listening {
                        Divider()
                        LiveAudioDiagnostics(client: client)
                    }
                }
                .livePanel()
                if spectrum {
                    if radio.supportsRFPlot && client.spectrumSupported && radio.canControl && radio.receiving {
                        Label("Tap the spectrum or waterfall to tune.", systemImage: "hand.tap")
                            .font(.footnote).foregroundStyle(PhoneLive.secondary).padding(.top, 12)
                    } else {
                        Button("Open Radio", systemImage: "antenna.radiowaves.left.and.right") { route(.radio) }
                            .frame(minHeight: 44)
                    }
                } else {
                    if !radio.canControl || !radio.receiving || radio.dstarAudio != nil {
                        Text(radio.detail).font(.footnote).foregroundStyle(PhoneLive.secondary).padding(.top, 12)
                    }
                    if radio.listeningBand != nil || radio.dstarAudio != nil || radio.kenwoodBands != nil || radio.packetConnection != nil {
                        kenwood(radio)
                    }
                    if radio.dstarAudio == nil { pins(radio) }
                }
            }
            .padding(.horizontal, 14).padding(.bottom, 18)
        }
    }

    private func receiver(_ radio: RemoteRadioStatus) -> some View {
        let layout = type >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                                     : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Button { sheet = .receiver } label: {
                HStack(spacing: 10) {
                    PhoneLive.icon("antenna.radiowaves.left.and.right")
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            Text(radio.receiver).font(.headline)
                            Image(systemName: "chevron.down").font(.caption2.bold())
                        }
                        Text(radio.dstarAudio?.phase.rawValue ?? radio.mode)
                            .font(.footnote).foregroundStyle(PhoneLive.secondary)
                    }.multilineTextAlignment(.leading)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint("Choose a receiver or stop the selected receiver")
            if type < .xxLarge { Spacer(minLength: 0) }
            if let audio = radio.dstarAudio {
                PhoneLive.badge("USB audio", active: audio.canListen)
            } else {
                PhoneLive.badge(radio.receiving ? "Live" : radio.running ? "Starting" : "Stopped", active: radio.receiving)
            }
        }
        .padding(.horizontal, 14).padding(.top, 11).padding(.bottom, 7)
    }

    private func tuning(_ radio: RemoteRadioStatus) -> some View {
        let layout = type >= .xxLarge ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            HStack(spacing: 0) {
                stepButton(-1, radio)
                Spacer(minLength: 0)
                Text(radio.step.isMultiple(of: 1_000) ? "\(radio.step / 1_000) kHz" : "\(radio.step.formatted()) Hz")
                    .font(.subheadline.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.65)
                Spacer(minLength: 0)
                stepButton(1, radio)
            }
            .background(PhoneLive.canvas, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(PhoneLive.border).allowsHitTesting(false) }
            Button { sheet = .tuning } label: {
                Label(radio.running ? "Tune" : "Start", systemImage: "square.grid.2x2")
                    .frame(minWidth: 78)
            }.buttonStyle(LiveActionStyle())
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .disabled(!radio.canControl)
    }

    private func stepButton(_ direction: Int, _ radio: RemoteRadioStatus) -> some View {
        let next = radio.liveStep(direction)
        return Button {
            if let next { client.tune(frequency: next, mode: radio.mode) }
        } label: {
            Image(systemName: direction == 1 ? "plus" : "minus").frame(width: 44, height: 44)
        }
        .accessibilityLabel(direction == 1 ? "Tune up" : "Tune down")
        .disabled(next == nil)
    }

    private var zoomRow: some View {
        HStack {
            Label("32 s · newest at top", systemImage: "water.waves")
                .font(.footnote).foregroundStyle(PhoneLive.secondary)
            Spacer(minLength: 5)
            HStack(spacing: 0) {
                Button { zoom /= 2 } label: { Image(systemName: "minus").frame(width: 44, height: 44) }
                    .disabled(zoom <= 1).accessibilityLabel("Zoom out")
                Text("\(zoom)×").font(.subheadline.bold()).fixedSize()
                Button { zoom *= 2 } label: { Image(systemName: "plus").frame(width: 44, height: 44) }
                    .disabled(zoom >= 4).accessibilityLabel("Zoom in")
            }.background(PhoneLive.canvas, in: RoundedRectangle(cornerRadius: 10))
        }.padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func playback(_ radio: RemoteRadioStatus) -> some View {
        let layout = type >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                                     : AnyLayout(HStackLayout(spacing: 6))
        return layout {
            HStack(spacing: 9) {
                Button { client.setListening(!client.listening) } label: {
                    Label(client.listening ? "Mute" : "Listen", systemImage: client.listening ? "speaker.slash" : "speaker.wave.2")
                        .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(LiveActionStyle(foreground: client.listening ? PhoneLive.mint : PhoneLive.accent,
                                             background: client.listening ? PhoneLive.mint.opacity(0.13) : PhoneLive.selection))
                .disabled(!radio.running || !radio.canControl)
                .accessibilityLabel(client.listening ? "Mute iPhone" : "Listen on iPhone")
                Button { sheet = .audio } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("iPhone audio").font(.subheadline.weight(.semibold))
                        Text(client.listening ? "Listening" : "Off").font(.footnote).foregroundStyle(PhoneLive.secondary)
                    }
                    .multilineTextAlignment(.leading).frame(minHeight: 44)
                }.buttonStyle(.plain).accessibilityHint("Open playback details")
            }
            if type < .xxLarge { Spacer(minLength: 0) }
            HStack(spacing: 5) {
                if client.songIdentificationSupported, radio.selectedReceiverID?.hasPrefix("sdr:") == true,
                   radio.dstarAudio == nil, ["Broadcast FM", "Broadcast AM", "HD Radio / IBOC"].contains(radio.mode) {
                    Button {
                        sheet = .song
                    } label: {
                        Image(systemName: "music.note").frame(width: 44, height: 44)
                    }.accessibilityLabel("Song identification")
                }
                Button { sheet = .equalizer } label: {
                    Label("EQ", systemImage: "slider.vertical.3").fixedSize()
                }
                .buttonStyle(LiveActionStyle(foreground: PhoneLive.accent, background: PhoneLive.selection))
                .accessibilityLabel("Playback equalizer")
            }
        }.padding(.horizontal, 12).padding(.vertical, 9)
    }

    @ViewBuilder private func pins(_ radio: RemoteRadioStatus) -> some View {
        HStack {
            Text("Pinned stations").font(.headline).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            Text("\(radio.profile) · \(radio.pinCount)").font(.footnote).foregroundStyle(PhoneLive.secondary)
        }.frame(minHeight: 48)
        if let filter = radio.pinFilter, filter.hidden > 0 {
            Text(filter.summary).font(.footnote).foregroundStyle(PhoneLive.secondary).padding(.bottom, 8)
        }
        if radio.pins.isEmpty {
            Text((radio.pinFilter?.total ?? 0) > 0 ? "No compatible pins. Choose another band or receiver." : "Pin stations on the Mac to see them here.")
                .font(.subheadline).foregroundStyle(PhoneLive.secondary).livePanel(padding: 14)
        } else {
            let station = PhoneTuningReadout.matchingStation(radio)
            LazyVStack(spacing: 0) {
                ForEach(radio.pins) { pin in
                    let selected = radio.frequency == pin.frequency && station == pin.name &&
                        (radio.mode == pin.mode || !radio.pins.contains { $0.frequency == radio.frequency && $0.mode == radio.mode })
                    Button { client.tune(frequency: pin.frequency, mode: pin.mode) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: selected ? "waveform" : "pin").foregroundStyle(PhoneLive.accent).frame(width: 20)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(pin.name).font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading)
                                if pin.mode != radio.mode { Text(pin.mode).font(.caption).foregroundStyle(PhoneLive.secondary) }
                            }
                            Spacer(minLength: 4)
                            Text("\(PhoneTuningReadout.digits(pin.frequency)) MHz")
                                .font(.system(.footnote, design: .monospaced)).foregroundStyle(selected ? PhoneLive.accent : PhoneLive.secondary)
                        }
                        .padding(.horizontal, 14).padding(.vertical, 8).frame(minHeight: 52)
                        .foregroundStyle(selected ? PhoneLive.accent : PhoneLive.text)
                        .background(selected ? PhoneLive.selection : PhoneLive.surface)
                        .overlay(alignment: .leading) { if selected { PhoneLive.accent.frame(width: 3) } }
                        .overlay(alignment: .bottom) { PhoneLive.border.frame(height: 1) }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(!radio.canControl)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.livePanel()
        }
        if radio.pinCount > radio.pins.count {
            Text("Showing the first \(radio.pins.count) of \(radio.pinCount) pins. Select another profile on the Mac to browse its stations.")
                .font(.footnote).foregroundStyle(PhoneLive.secondary).padding(.top, 8)
        }
    }

    private func kenwood(_ radio: RemoteRadioStatus) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let band = radio.listeningBand {
                if client.kenwoodListeningSupported {
                    Picker("Listening band", selection: Binding(get: { band }, set: client.selectKenwoodListeningBand)) {
                        Text("Band A").tag(0)
                        Text("Band B").tag(1)
                    }.pickerStyle(.segmented).disabled(radio.running || !radio.canControl)
                    if !radio.running {
                        Button("Start Current Tuning", action: client.startKenwoodListening).disabled(!radio.canControl)
                        Text("Listen at the current settings or use Start & Tune to select VFO. Stop restores the previous setup.")
                    } else {
                        Text("Stop the receiver before changing bands.")
                    }
                } else { Text(band == 0 ? "Band A" : "Band B") }
            }
            if radio.dstarAudio != nil {
                Text("The handheld controls D-STAR. Listening uses the Mac’s USB speaker audio. Silence does not confirm reception or voice activity.")
            }
            if let connection = radio.packetConnection { RemoteAPRSPacketConnectionView(connection: connection) }
            if let bands = radio.kenwoodBands, !bands.isEmpty {
                Text("Kenwood · Last-read settings").font(.headline)
                RemoteKenwoodBandRows(bands: bands)
            }
        }
        .font(.footnote).livePanel(padding: 14).padding(.top, 12)
    }

    @ViewBuilder private func editor(_ item: Sheet, _ radio: RemoteRadioStatus) -> some View {
        switch item {
        case .tuning:
            LiveTuneSheet(radio: radio) { draft in
                guard let current = client.radio, let hz = draft.frequency(for: current) else { return }
                client.tune(frequency: hz, mode: draft.mode)
            }
        case .receiver:
            LiveReceiverPicker(client: client, radio: radio) { route(.radtel) }
        case .display:
            LiveDisplaySheet(zoom: $zoom)
        case .song:
            RemoteSongIdentificationView(client: client)
                .onAppear { client.openSongIdentification() }
                .onDisappear { client.closeSongIdentification() }
        case .equalizer:
            LiveEqualizerSheet(equalizer: client.playbackEqualizer, receiver: radio.receiver)
        case .signal, .audio:
            ScrollView {
                VStack(alignment: .leading, spacing: 15) {
                    HStack {
                        PhoneLive.title(item == .signal ? "Signal controls" : "iPhone audio")
                        Spacer()
                        Button("Done") { sheet = nil }.frame(minHeight: 44)
                    }
                    if item == .signal {
                        if let controls = radio.signalControls {
                            RemoteSignalControlsView(client: client, controls: controls).disabled(!radio.canControl)
                        } else { Text("Signal controls are unavailable for this receiver.") }
                    } else {
                        Text(radio.receiver).font(.headline)
                        Toggle("Listen on iPhone", isOn: Binding(get: { client.listening }, set: client.setListening))
                            .disabled(!radio.running || !radio.canControl)
                        if client.listening { LiveAudioDiagnostics(client: client, inSheet: true).livePanel() }
                        Text("Use the iPhone volume buttons to adjust playback. Mac volume and mute are separate.")
                            .font(.footnote).foregroundStyle(PhoneLive.secondary)
                    }
                }.padding(16)
            }
            .background(PhoneLive.surface.ignoresSafeArea())
            .presentationDetents([.height(item == .audio ? (client.listening ? 730 : 325) : 570), .large])
            .presentationDragIndicator(.visible)
        }
    }
}

extension RemoteRadioStatus {
    func liveStep(_ direction: Int) -> UInt32? {
        guard step > 0, step <= Int(UInt32.max), canControl, dstarAudio == nil,
              direction == 1 || direction == -1 else { return nil }
        let next = Int(frequency) + direction * step
        guard next >= minimumFrequency, next <= maximumFrequency else { return nil }
        return UInt32(next)
    }
}
