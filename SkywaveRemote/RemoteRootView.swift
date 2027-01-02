import SwiftUI
import UIKit

struct RemoteRootView: View {
    @ObservedObject var client: RemoteClient
    @ObservedObject private var passAlerts = SatellitePassAlerts.shared
    @ObservedObject private var aprsRoute = APRSMessageRoute.shared
    @ObservedObject private var internetRoute = APRSISActivityRoute.shared
    @AppStorage("remoteSelectedTab") private var tab = 5
    @AppStorage(PhoneLayout.key) private var layout = PhoneLayout.classic
    @AppStorage("remoteRadioDirectRadtel") private var directRadtel = false
    @AppStorage("liveWaterfallPalette") private var waterfallPalette = LivePalette.ocean
    @AppStorage(PhoneAppearance.key) private var appearance = PhoneAppearance.system
    @State private var showingAppearance = false
    private var studio: Bool { layout == .studio }
    private var live: Bool { layout == .live }
    @State private var showingConnection = false
    @State private var showingRadioSetup = false
    @State private var showingWidgetHelp = false
    @State private var showingSpaceWeather = false
    @State private var showingSSTV = false
    @State private var pairingMac: RemoteMac?
    @State private var pairingKey = ""
    @AppStorage("remotePhoneName") private var phoneName = UIDevice.current.name
    var body: some View {
        TabView(selection: $tab) {
            screen("Satellites") {
                SatellitePlannerView(store: .shared, macConnected: client.connected,
                    canDownload: client.satelliteSupported, downloading: client.satelliteDownloading,
                    download: client.downloadSatellites)
            }
                .id(passAlerts.route?.event)
                .tabItem { Label("Satellites", image: "SatelliteIcon") }.tag(5)
            screen("Radio") {
                if live && !directRadtel {
                    LiveReceiverDesk(client: client, spectrum: false, route: routeLive)
                } else {
                    RemoteRadioView(client: client) { showingConnection = true }
                }
            }
                .tabItem { Label("Radio", systemImage: "antenna.radiowaves.left.and.right") }.tag(1)
            screen("Spectrum") {
                if live {
                    LiveReceiverDesk(client: client, spectrum: true, route: routeLive)
                } else {
                    RemoteSpectrumView(client: client)
                }
            }
                .tabItem { Label("Spectrum", systemImage: "waveform.path") }.tag(2)
            screen("Digital") {
                if live && !client.connected {
                    LiveOfflineView(title: "Digital modes", route: routeLive)
                } else {
                    RemoteDigitalView(client: client)
                }
            }
                .tabItem { Label("Digital", systemImage: "waveform.path.ecg") }.tag(4)
            screen("APRS") { RemoteAPRSView(client: client) }
                .tabItem { Label("APRS", systemImage: "map") }.tag(3)
        }
        // One owner for both displays. A disappearing tab must never cancel
        // the incoming tab's subscription, including on a layout change.
        .onChange(of: spectrumDemand, initial: true) { _, value in
            client.setSpectrumVisible(value.visible)
            client.spectrum.configure(palette: value.palette, previewOnly: value.preview)
        }
        .onDisappear { client.setSpectrumVisible(false) }
        .onAppear { client.setSpectrumVisible(spectrumDemand.visible) }
        .onOpenURL { url in
            if url.scheme == "skywave-remote", url.host == "radio" {
                directRadtel = false
                dismissReferenceGuides()
                tab = 1; showingConnection = false; pairingMac = nil
            } else if url.scheme == "skywave-remote", url.host == "aprs" {
                UserDefaults.standard.set(true, forKey: "remoteAPRSDirect")
                UserDefaults.standard.set(RadtelAPRSManager.shared.activeReceivers.isEmpty ? PhoneAPRSSource.bbLink.rawValue : PhoneAPRSSource.radtel.rawValue, forKey: "remoteAPRSSource")
                dismissReferenceGuides()
                tab = 3; showingConnection = false; pairingMac = nil
            } else if let destination = SatelliteWidgetLink.parse(url) {
                dismissReferenceGuides()
                tab = 5; showingConnection = false; pairingMac = nil
                switch destination {
                case .savedPass(let id): SatellitePassAlerts.shared.openSavedPass(id, source: "widget")
                case .savedPasses: SatellitePassAlerts.shared.openSavedPass(nil, source: "widget")
                }
            }
        }
        .onChange(of: passAlerts.route) { _, route in
            if route != nil { dismissReferenceGuides(); tab = 5; showingConnection = false; pairingMac = nil }
        }
        .onChange(of: aprsRoute.event) { _, event in
            if event != nil { dismissReferenceGuides(); routeAPRS(); tab = 3; showingConnection = false; pairingMac = nil }
        }
        .onChange(of: internetRoute.event) { _, event in
            if event != nil { routeInternetStation() }
        }
        .onAppear {
            if internetRoute.event != nil { routeInternetStation() }
            else if aprsRoute.event != nil { routeAPRS(); tab = 3 }
            else if passAlerts.route != nil { tab = 5 }
        }
        .onChange(of: showingConnection) { _, showing in if showing { client.activate() } }
        .onChange(of: client.connected) { _, connected in
            if connected { showingConnection = false; pairingMac = nil }
        }
        .sheet(isPresented: $showingConnection) {
            NavigationStack {
                connectionView.studioDetailPage("Connection", symbol: "desktopcomputer",
                    subtitle: client.connected ? "Connected to your Mac" : "Connect on your local network")
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingConnection = false } } }
            }
            .sheet(item: $pairingMac) { mac in pairingView(mac) }
        }
        .sheet(isPresented: $showingAppearance) {
            PhoneAppearanceView(layout: $layout, appearance: $appearance)
        }
        .sheet(isPresented: $showingWidgetHelp) { SatelliteWidgetHelpView() }
        .sheet(isPresented: $showingSpaceWeather) { PhoneSpaceWeatherView(client: client) }
        .sheet(isPresented: $showingSSTV) { PhoneSSTVView(client: client, receiver: client.sstv) }
        .sheet(isPresented: $showingRadioSetup) {
            NavigationStack {
                RadioSetupGuideView()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showingRadioSetup = false } } }
            }
        }
        .alert("Skywave Remote", isPresented: Binding(get: { client.problem != nil }, set: { if !$0 { client.problem = nil } })) {
            Button("OK") { client.problem = nil }
        } message: { Text(client.problem ?? "") }
        .modifier(PhoneStudioWindow(layout: layout, appearance: appearance))
    }

    private var spectrumDemand: PhoneSpectrumDemand {
        PhoneSpectrumDemand(tab: tab, live: live, direct: directRadtel, radio: client.radio,
                            palette: waterfallPalette)
    }

    private func routeLive(_ destination: LiveDestination) {
        switch destination {
        case .connect: showingConnection = true
        case .radio: directRadtel = false; tab = 1
        case .radtel: directRadtel = true; tab = 1
        case .spectrum: tab = 2
        case .savedPasses:
            tab = 5
            passAlerts.openSavedPass(nil, source: "Radio")
        case .aprs(let source):
            UserDefaults.standard.set(true, forKey: "remoteAPRSDirect")
            UserDefaults.standard.set(source.rawValue, forKey: "remoteAPRSSource")
            tab = 3
        }
    }

    private func dismissReferenceGuides() {
        showingSpaceWeather = false
        showingSSTV = false
        showingRadioSetup = false
        showingWidgetHelp = false
        showingAppearance = false
    }
    private func routeInternetStation() {
        dismissReferenceGuides()
        UserDefaults.standard.set(true, forKey: "remoteAPRSDirect")
        UserDefaults.standard.set(PhoneAPRSSource.aprsIS.rawValue, forKey: "remoteAPRSSource")
        tab = 3; showingConnection = false; pairingMac = nil
    }
    private func routeAPRS() {
        UserDefaults.standard.set(true, forKey: "remoteAPRSDirect")
        let source: PhoneAPRSSource = switch aprsRoute.origin {
        case .aprsIS: .aprsIS
        case .radtel: .radtel
        default: .bbLink
        }
        UserDefaults.standard.set(source.rawValue, forKey: "remoteAPRSSource")
        if aprsRoute.origin == .radtel, let id = aprsRoute.radioID { UserDefaults.standard.set(id.uuidString, forKey: "radtelAPRSRadioID") }
    }
    @ViewBuilder private var tools: some View {
        Button("Space Weather", systemImage: "sun.max") { showingSpaceWeather = true }
        Button("SSTV Decode", systemImage: "photo.on.rectangle") { showingSSTV = true }
        Button("Radio Setup", systemImage: "antenna.radiowaves.left.and.right") { showingRadioSetup = true }
        Button("Home Screen Widget", systemImage: "square.grid.2x2") { showingWidgetHelp = true }
    }

    private var liveHeader: some View {
        PhoneLiveHeader(client: client, connect: { showingConnection = true }) {
            Button("Mac connection", systemImage: "desktopcomputer") { showingConnection = true }
            Button("Appearance", systemImage: "circle.lefthalf.filled") { showingAppearance = true }
            Divider()
            tools
        }
    }

    private func screen<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        NavigationStack {
            content().navigationTitle(title)
                .navigationBarTitleDisplayMode(studio ? .inline : .automatic)
                .studioDetailCanvas(studio)
                .background { if live { PhoneLive.canvas.ignoresSafeArea() } }
                .safeAreaInset(edge: .top, spacing: 0) { if live { liveHeader } }
                .toolbar(live ? .hidden : .automatic, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Menu {
                            tools
                        } label: {
                            Label("Menu", systemImage: "line.3.horizontal").labelStyle(.iconOnly)
                                .foregroundStyle(studio ? PhoneStudio.accent : Color(uiColor: .secondaryLabel))
                        }.accessibilityLabel("Menu")
                            .accessibilityHint("Opens Space Weather, SSTV Decode, Radio Setup and Home Screen Widget help.")
                    }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if studio {
                            Button { showingConnection = true } label: {
                                Image(systemName: client.connected ? "wifi" : client.connecting ? "ellipsis.circle" : "wifi.slash")
                                    .foregroundStyle(client.connected ? PhoneStudio.accent : PhoneStudio.secondary)
                            }
                            .accessibilityLabel("Mac connection")
                            .accessibilityValue(client.connectionStatus)
                        } else {
                            Label(client.connected ? "Mac connected" : client.connecting ? "Mac connecting" : "Mac offline",
                                  systemImage: client.connected ? "wifi" : "wifi.slash")
                                .font(.caption).foregroundStyle(client.connected ? .cyan : .secondary)
                                .labelStyle(.titleAndIcon)
                                .accessibilityLabel(client.connectionStatus)
                        }
                        Menu {
                            Button("Connect to Mac…", systemImage: "desktopcomputer") { showingConnection = true }
                            Button("Appearance", systemImage: "circle.lefthalf.filled") { showingAppearance = true }
                        } label: {
                            Label("Settings", systemImage: "gearshape").labelStyle(.iconOnly)
                                .foregroundStyle(studio ? PhoneStudio.accent : Color(uiColor: .secondaryLabel))
                        }
                        .accessibilityLabel("Settings")
                        .accessibilityHint("Opens Mac connection and appearance options.")
                    }
                }
        }
    }

    private func pairingView(_ mac: RemoteMac) -> some View {
            NavigationStack {
                Form {
                    Section("Connect to \(mac.name)") {
                        Text("On the Mac, open iPhone Remote in Skywave and turn on remote access. Choose Show pairing key, then enter or paste it here.")
                        TextField("Pairing key (leave blank if saved)", text: $pairingKey)
                            .textInputAutocapitalization(.characters).autocorrectionDisabled()
                            .font(.system(.body, design: .monospaced))
                            .accessibilityLabel("Pairing key")
                        Button("Connect") {
                            client.connect(to: mac, key: pairingKey)
                            pairingKey = ""; pairingMac = nil
                        }.buttonStyle(.borderedProminent)
                    }
                    Section {
                        Button("Forget Saved Pairing", role: .destructive) { client.forget(mac) }
                        Text("Pairing allows this phone to control the listening SDR, receive audio and APRS, and request reviewed beacons or supported Radtel messages when the corresponding transmit permission is enabled on the Mac. The key is saved in this phone’s Keychain after connecting.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .studioDetailPage("Pair with Mac", symbol: "key", subtitle: "Enter the key shown in iPhone Remote on the Mac.")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { pairingKey = ""; pairingMac = nil } } }
            }
    }

    private var connectionView: some View {
        List {
            Section("This iPhone") {
                TextField("Name shown on Mac", text: $phoneName).autocorrectionDisabled()
                Text("Receiver Desk uses this name to identify this phone. Name changes take effect when you reconnect.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Dynamic Island & Lock Screen") {
                Toggle("Show Radio Live Activity", isOn: $client.showLiveActivity)
                RemoteLiveActivityNotice(activity: client.liveActivity)
                Text("Shows the receiver, frequency and mode while Live Audio plays. Pause affects this phone’s audio. Tap the activity to open Radio.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Label(client.connectionStatus, systemImage: client.connected ? "checkmark.circle.fill" : "wifi")
                if client.connecting { ProgressView() }
                if client.connected || client.connecting {
                    Button("Disconnect", role: .destructive) { client.disconnect() }
                }
            }
            Section("Macs on your network") {
                ForEach(client.macs) { mac in
                    Button { pairingKey = ""; pairingMac = mac } label: {
                        Label(mac.name, systemImage: "desktopcomputer")
                    }.disabled(client.connecting)
                }
                if client.macs.isEmpty {
                    Text("Enable iPhone Remote in Skywave on your Mac. Both devices need the same local network, with Local Network access allowed for Skywave.")
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                Text("Satellite planning, saved passes and direct APRS work without a Mac. In APRS, choose B.B. Link for Kenwood, Radtel for Bluetooth, or APRS-IS for a direct Internet connection. The Internet feed through a Mac is receive-only. Connect to the Mac for satellite downloads, receiver controls and live audio. Direct Bluetooth APRS can receive while locked or using another app; Radtel transmit access resets when leaving the foreground. Direct APRS-IS stops when Skywave enters the background.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
}

private struct RemoteRadioView: View {
    @ObservedObject var client: RemoteClient
    let connect: () -> Void
    @Environment(\.studioMapDetail) private var studio
    @AppStorage("remoteRadioDirectRadtel") private var directRadtel = false
    @State private var frequency = ""
    @State private var mode = "Broadcast FM"
    @State private var inputProblem: String?
    @State private var showingSongIdentification = false
    @FocusState private var editingFrequency: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if studio {
                    Label("Receiver", systemImage: "radio").font(.subheadline.weight(.semibold))
                        .foregroundStyle(PhoneStudio.accent)
                } else {
                    Text("Receiver")
                }
                Spacer()
                Picker("Receiver", selection: Binding(get: {
                    directRadtel ? "local:radtel" : (client.connected ? client.radio?.selectedReceiverID ?? "mac" : "mac")
                }, set: { value in
                    editingFrequency = false
                    directRadtel = value == "local:radtel"
                    if !directRadtel, value != "mac" { client.selectReceiver(value) }
                })) {
                    if let receivers = client.radio?.receivers, client.connected, !receivers.isEmpty {
                        ForEach(receivers) { receiver in
                            Text(receiver.available ? receiver.name : "\(receiver.name) · Unavailable")
                                .tag(receiver.id).disabled(!receiver.available)
                        }
                    } else { Text("Through Mac").tag("mac") }
                    Text("Radtel · Direct Bluetooth").tag("local:radtel")
                }.labelsHidden()
            }.padding(.horizontal).padding(.vertical, 10)
                .background { if studio { PhoneStudio.surface } }
            Divider()
            if directRadtel {
                RadtelPhoneRadioSetupView()
            } else if let radio = client.radio, client.connected {
                Form {
                    Section {
                        if let receivers = radio.receivers {
                            ForEach(receivers.filter { !$0.available }) { receiver in
                                Text("\(receiver.name): \(receiver.detail)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        HStack(spacing: 12) {
                            if studio {
                                PhoneStudio.heading(radio.receiver, symbol: "antenna.radiowaves.left.and.right",
                                                    subtitle: radio.dstarAudio?.phase.rawValue ??
                                                    (radio.receiving ? "Receiving" : radio.running ? "Starting" : "Stopped"))
                            } else {
                                Label(radio.receiver, systemImage: "antenna.radiowaves.left.and.right")
                                    .font(.headline)
                            }
                            Spacer(minLength: 0)
                            if showsSongIdentification(radio) {
                                Button {
                                    editingFrequency = false
                                    client.openSongIdentification()
                                    showingSongIdentification = true
                                } label: {
                                    Image(systemName: "music.note")
                                        .font(.body.weight(.medium))
                                        .frame(minWidth: 44, minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Song Identification")
                                .accessibilityHint("Opens song recognition for this receiver through your Mac.")
                            }
                        }
                        if let band = radio.listeningBand {
                            if client.kenwoodListeningSupported {
                                Picker("Listening band", selection: Binding(get: { band }, set: client.selectKenwoodListeningBand)) {
                                    Text("Band A").tag(0)
                                    Text("Band B").tag(1)
                                }.disabled(radio.running || !radio.canControl)
                                Text(radio.running ? "Stop the receiver before changing bands." : "Band A: FM/NFM in supported VHF/UHF ranges. Band B: wider frequency and mode coverage. Selecting a band does not tune or change the packet data band.")
                                    .font(.caption).foregroundStyle(.secondary)
                            } else { LabeledContent("Listening band", value: band == 0 ? "Band A" : "Band B") }
                        }
                        if radio.dstarAudio != nil {
                            Text("D-STAR · USB speaker audio").font(.title3.bold())
                            Text("Channel and DV/DR are set on the handheld. Any band settings below are last-read values.")
                                .font(.caption).foregroundStyle(.secondary)
                        } else if studio {
                            PhoneTuningReadout(frequency: radio.frequency, mode: radio.mode,
                                               station: PhoneTuningReadout.matchingStation(radio))
                        } else {
                            Text(String(format: "%.6f MHz", Double(radio.frequency) / 1_000_000))
                                .font(.system(.title2, design: .monospaced).bold())
                                .minimumScaleFactor(0.65).lineLimit(1)
                        }
                        if !studio {
                            Label(radio.dstarAudio?.phase.rawValue ?? (radio.receiving ? "Receiving" : radio.running ? "Starting" : "Stopped"),
                                  systemImage: radio.receiving ? "circle.fill" : "circle")
                                .foregroundStyle(radio.receiving ? .green : .secondary)
                        }
                        Text(radio.detail).font(.footnote).foregroundStyle(.secondary)
                    }
                    .listRowBackground(studio ? PhoneStudio.surface : nil)
                    if let connection = radio.packetConnection {
                        Section("Kenwood packet connection") { RemoteAPRSPacketConnectionView(connection: connection) }
                    }
                    if let bands = radio.kenwoodBands, !bands.isEmpty {
                        Section("Kenwood · Last-read settings") { RemoteKenwoodBandRows(bands: bands) }
                    }
                    if radio.dstarAudio == nil {
                      Section("Tune") {
                        TextField("Frequency in MHz", text: $frequency)
                            .keyboardType(.decimalPad).focused($editingFrequency)
                            .accessibilityLabel("Frequency in megahertz")
                        Picker("Mode", selection: $mode) {
                            ForEach(radio.modes, id: \.self) { Text($0).tag($0) }
                        }
                        if !radio.running, radio.listeningBand != nil, client.kenwoodListeningSupported {
                            Button("Start Current Tuning") { client.startKenwoodListening() }
                                .buttonStyle(.borderedProminent)
                            Text("Listen at this band's current radio settings, including Call or memory. Start & Tune below applies the entered frequency/mode and selects VFO; saved channels stay intact. Stop restores the previous setup.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Button(radio.running ? "Tune" : radio.listeningBand != nil && client.kenwoodListeningSupported ? "Start & Tune" : "Start Receiver") { tune(radio) }
                            .buttonStyle(.borderedProminent)
                        HStack {
                            Button { step(-1, radio) } label: { Label("Down", systemImage: "minus") }
                            Spacer()
                            Text("\(radio.step.formatted()) Hz").font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button { step(1, radio) } label: { Label("Up", systemImage: "plus") }
                        }.buttonStyle(.bordered)
                        if let inputProblem { Text(inputProblem).foregroundStyle(.red).font(.footnote) }
                      }.disabled(!radio.canControl)
                    }
                    Section("Listen on iPhone") {
                        Toggle("Live Audio", isOn: Binding(get: { client.listening }, set: client.setListening))
                            .disabled(!radio.running || !radio.canControl)
                        PlaybackEqualizerButton(equalizer: client.playbackEqualizer)
                        Text("Use the iPhone’s volume buttons to adjust listening volume. Mac volume and mute are separate.")
                            .font(.footnote).foregroundStyle(.secondary)
                        if client.listening {
                            Text(client.audioDiagnostics).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        if radio.dstarAudio != nil {
                            Text("Live Audio shares the D-STAR session started on the Mac. Turning it off pauses only this phone. Mac volume, mute and replay are separate; stopping or closing D-STAR on the Mac ends this stream. USB samples can include silence and do not confirm a D-STAR signal or voice.")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else {
                            Button("Stop Selected Receiver", role: .destructive) { client.stopRadio() }
                                .disabled(!radio.running || !radio.canControl)
                        }
                    }
                    if client.signalControlsSupported, let controls = radio.signalControls {
                        Section("Signal Controls") {
                            RemoteSignalControlsView(client: client, controls: controls)
                                .disabled(!radio.canControl)
                        }
                    }
                    if radio.dstarAudio == nil {
                      Section("Pins · \(radio.profile)") {
                        if let filter = radio.pinFilter {
                            Text(filter.summary).font(.footnote).foregroundStyle(.secondary)
                        }
                        ForEach(radio.pins) { pin in
                            Button {
                                frequency = text(pin.frequency); mode = pin.mode
                                editingFrequency = false
                                client.tune(frequency: pin.frequency, mode: pin.mode)
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(pin.name)
                                    Text("\(text(pin.frequency)) MHz · \(pin.mode)").font(.caption).foregroundStyle(.secondary)
                                }
                            }.disabled(!radio.canControl)
                        }
                        if radio.pins.isEmpty {
                            Text((radio.pinFilter?.total ?? 0) > 0
                                 ? "No pins in this profile work with the selected receiver and listening band. Choose another band or receiver."
                                 : "Pin stations on the Mac to see them here.").foregroundStyle(.secondary)
                        }
                        if radio.pinCount > radio.pins.count {
                            Text("Showing the first \(radio.pins.count) of \(radio.pinCount) pins. Select another profile on the Mac to browse its stations.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                      }
                    }
                }
                .studioDetailList(studio)
                .onAppear { sync(radio) }
                .onChange(of: radio.frequency) { _, _ in if !editingFrequency { sync(radio) } }
                .onChange(of: radio.mode) { _, _ in if !editingFrequency { sync(radio) } }
                .onChange(of: radio.selectedReceiverID) { _, _ in editingFrequency = false; sync(radio) }
                .onChange(of: radio.listeningBand) { _, _ in editingFrequency = false; sync(radio) }
                .toolbar {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("Done") { editingFrequency = false }
                    }
                }
            } else if studio {
                ContentUnavailableView {
                    Label("Connect to your Mac", systemImage: "desktopcomputer")
                } description: {
                    Text("Listen through a receiver on your Mac, or choose Radtel above for direct Bluetooth.")
                } actions: {
                    Button("Connect to Mac", action: connect).buttonStyle(.borderedProminent)
                }
            } else {
                ContentUnavailableView("Connect to your Mac", systemImage: "desktopcomputer",
                    description: Text("Choose Settings → Connect to Mac at the top right to choose your Mac."))
            }
        }
        .sheet(isPresented: $showingSongIdentification, onDismiss: client.closeSongIdentification) {
            RemoteSongIdentificationView(client: client)
        }
        .onChange(of: directRadtel) { _, direct in
            if direct { showingSongIdentification = false }
        }
    }

    private func showsSongIdentification(_ radio: RemoteRadioStatus) -> Bool {
        client.songIdentificationSupported
            && radio.selectedReceiverID?.hasPrefix("sdr:") == true
            && radio.dstarAudio == nil
            && ["Broadcast FM", "Broadcast AM", "HD Radio / IBOC"].contains(radio.mode)
    }

    private func text(_ hz: UInt32) -> String { String(format: "%.6f", Double(hz) / 1_000_000) }
    private func sync(_ radio: RemoteRadioStatus) { frequency = text(radio.frequency); mode = radio.mode }
    private func tune(_ radio: RemoteRadioStatus) {
        let input = frequency.replacingOccurrences(of: ",", with: ".")
        guard let mhz = Double(input), mhz.isFinite,
              (Double(radio.minimumFrequency)...Double(radio.maximumFrequency)).contains(mhz * 1_000_000) else {
            inputProblem = "Enter a frequency from \(text(radio.minimumFrequency)) to \(text(radio.maximumFrequency)) MHz."
            return
        }
        inputProblem = nil; editingFrequency = false
        client.tune(frequency: UInt32((mhz * 1_000_000).rounded()), mode: mode)
    }
    private func step(_ direction: Int, _ radio: RemoteRadioStatus) {
        let next = Int64(radio.frequency) + Int64(direction) * Int64(radio.step)
        guard next >= radio.minimumFrequency, next <= radio.maximumFrequency else { return }
        frequency = text(UInt32(next)); mode = radio.mode
        inputProblem = nil; editingFrequency = false
        client.tune(frequency: UInt32(next), mode: mode)
    }
}

/// Read-only snapshots relayed by the Mac; this view never opens a radio connection.
struct RemoteKenwoodBandRows: View {
    @Environment(\.studioMapDetail) private var studio
    let bands: [RemoteKenwoodBandStatus]
    var body: some View {
        ForEach(bands) { band in
            VStack(alignment: .leading, spacing: 4) {
                Text(band.title).font(.subheadline.bold())
                    .foregroundStyle(studio ? PhoneStudio.accent : .primary)
                Text(band.detail).font(.caption)
                Text("Last read \(band.readAt.formatted(date: .abbreviated, time: .standard))")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        if let configuration = bands.first?.configuration { Text(configuration).font(.caption).foregroundStyle(.secondary) }
        Text("Save, edit power, and restore configurations in Receiver Setup on the Mac.")
            .font(.caption).foregroundStyle(.secondary)
        Text("Cached settings may differ from the handheld. Configured power is not measured RF output.")
            .font(.caption).foregroundStyle(.secondary)
    }
}
