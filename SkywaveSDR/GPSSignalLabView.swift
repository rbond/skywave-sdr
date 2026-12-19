import AppKit
import MapKit
import SwiftUI

@MainActor
struct GPSSignalLabView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }

    @Environment(\.openWindow) private var openWindow
    @State private var receiverChoice: ServiceReceiverChoice
    @State private var antenna = ReceiverAntenna.a
    @State private var biasT = false
    @ObservedObject var session: RadioSession
    @ObservedObject private var kenwoodUse = KenwoodUseMonitor.shared
    @StateObject private var receiver = GPSSignalReceiver()
    @ObservedObject private var ferrite: FerriteRadioHub
    @AppStorage("GPSSignalPocketSDRPath") private var decoderPath = ""
    @State private var receiverSetup = false
    @State private var constellationInfoExpanded = false
    @State private var unsupportedNavigationExpanded = false
    @State private var gain = 30.0
    @AppStorage("gnssSDRplayGains") private var savedSDRplayGains = Data()
    @State private var fileSampleRate = 2.4
    @State private var fileFormat: GPSSignalIQFormat = .cs8
    @State private var selected: Int?
    @State private var mapCamera: MapCameraPosition = .automatic
    @AppStorage("gnssLiveSource") private var liveSource = GNSSLiveSource.sdr
    @AppStorage("gnssKenwoodPortID") private var kenwoodPortID = ""
    @State private var kenwoodPorts: [SerialPacketPort] = []
    private let discoverPorts: () -> [SerialPacketPort]
    @AppStorage("gnssKenwoodBluetoothID") private var kenwoodBluetoothID = ""
    @AppStorage("gnssRadtelUSBEndpointID") private var radtelUSBEndpointID = ""
    @AppStorage("gnssRadtelBluetoothEndpointID") private var radtelBluetoothEndpointID = ""
    @State private var showSavedRadtelConnections = false
    private var usesBluetooth: Bool { liveSource == .kenwoodBluetooth }
    private var usesKenwood: Bool { liveSource.isKenwood }
    private var usesRadtel: Bool { liveSource.isRadtel }
    private var usesRadio: Bool { liveSource.isRadio }
    private var radtelKind: RadioEndpointKind { liveSource == .radtelBluetooth ? .bluetoothLE : .usbSerial }
    private var radtelChoices: [FerriteConnectionChoice] {
        let activeID = receiver.radtelGPS.active ? receiver.radtelGPS.endpoint?.id : nil
        return ferrite.radios.filter(\.hasFerriteHardwareIdentity).flatMap { radio in
            ferrite.connectionChoices(radio.endpoints, activeEndpointID: activeID).filter { $0.endpoint.kind == radtelKind }
        }
    }
    private var radtelSelection: Binding<String> {
        Binding(get: { radtelEndpoint?.id ?? "" }, set: { id in
            guard !receiver.busy else { return }
            if liveSource == .radtelBluetooth { radtelBluetoothEndpointID = id }
            else { radtelUSBEndpointID = id }
        })
    }
    private var radtelEndpoint: RadioEndpoint? {
        if receiver.radtelGPS.active { return receiver.radtelGPS.endpoint }
        let savedID = liveSource == .radtelBluetooth ? radtelBluetoothEndpointID : radtelUSBEndpointID
        let available = radtelChoices.filter { !$0.savedOnly }
        if let saved = available.first(where: { $0.id == savedID }) { return saved.endpoint }
        // Suggest a sole port only for the same handheld. Discovery never changes the stored selection.
        guard available.count == 1, let only = available.first,
              savedID.isEmpty || ferrite.radio(for: savedID)?.id == ferrite.radio(for: only.id)?.id else { return nil }
        return only.endpoint
    }
    private var radtelBlocker: String? { receiver.radtelGPS.blocker(for: radtelEndpoint) }
    private var bluetoothDevice: BBLinkDevice? { receiver.bluetoothGPS.devices.first { $0.id.uuidString == kenwoodBluetoothID } }
    private var kenwoodBlocker: String? {
        usesBluetooth ? receiver.bluetoothGPS.blocker(for: bluetoothDevice?.id) : kenwoodUse.startBlocker(for: kenwoodPortID)
    }

    init(session: RadioSession, receiver: GPSSignalReceiver? = nil,
         discoverPorts: @escaping () -> [SerialPacketPort] = { SerialPacketPort.discover() },
         receiverChoice: ServiceReceiverChoice = ServiceReceiverChoice()) {
        self.discoverPorts = discoverPorts
        self.session = session
        _receiverChoice = State(initialValue: receiverChoice)
        let input = receiver ?? GPSSignalReceiver()
        _receiver = StateObject(wrappedValue: input)
        _ferrite = ObservedObject(wrappedValue: input.radtelGPS.hub)
    }

    private var executable: URL? { GPSSignalPocketSDR.executable(preferredPath: decoderPath) }
    private var constellation: GNSSConstellation { receiver.constellation }
    private var device: RadioDevice? {
        session.receiverForExternalReception("GNSS Lab", requestedID: receiverChoice.requestedID, compatible: supports)
    }
    private func supports(_ device: RadioDevice) -> Bool {
        GPSSignalReceiver.supports(device, in: session, constellation: constellation)
    }
    private var reservation: ExternalReceiverReservation? { session.externalReservation(for: "GNSS Lab") }
    private var selectedReceiver: RadioDevice? { reservation?.device ?? device }
    private var showsSDRplayInput: Bool {
        receiverChoice.showsSDRplayInput(in: session, assigned: reservation?.device, candidate: device)
    }
    private var usesSDRplay: Bool { selectedReceiver?.family == .sdrplay }
    private var usesRTLWithBiasT: Bool {
        selectedReceiver?.family == .rtlSDR && selectedReceiver?.name == RTLReceiver.gpsBiasTProductName
    }
    private var canPowerAntenna: Bool { usesRTLWithBiasT || (usesSDRplay && antenna == .b) }
    private var sdrGain: Binding<ReceiverGainSettings> {
        Binding(get: {
            guard let receiver = selectedReceiver else { return ReceiverGainSettings() }
            return (try? JSONDecoder().decode([String: ReceiverGainSettings].self, from: savedSDRplayGains))?[receiver.identity] ?? ReceiverGainSettings()
        }, set: { gain in
            guard let device = selectedReceiver else { return }
            var gains = (try? JSONDecoder().decode([String: ReceiverGainSettings].self, from: savedSDRplayGains)) ?? [:]
            gains[device.identity] = gain
            if let data = try? JSONEncoder().encode(gains) { savedSDRplayGains = data }
            receiver.setSDRplayGain(gain)
        })
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header.studioToolPanel(studio)
                utcReadout
                HStack(spacing: 14) {
                    Picker("Source", selection: Binding(get: { liveSource }, set: { source in
                        liveSource = source
                        selected = nil
                        receiver.select(source.isRadio ? .gps : constellation)
                        if source == .kenwoodBluetooth { refreshKenwoodBluetooth() }
                        if source == .radtel { refreshRadtelUSB() }
                    })) {
                        ForEach(GNSSLiveSource.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .fixedSize().disabled(receiver.busy)
                    Spacer()
                }
                if !usesRadio { receiverControls }
                if usesKenwood {
                    kenwoodControls
                    if !receiver.busy, let blocker = kenwoodBlocker { Text(blocker).font(.callout).foregroundStyle(.orange) }
                }
                if usesRadtel { radtelControls }
                status.studioToolPanel(studio)
                if !usesRadio, usesSDRplay { sdrplayGainControls }
                if !usesRadio { setup }
                DisclosureGroup(isExpanded: $constellationInfoExpanded) {
                    GNSSConstellationInfoView(constellation: constellation)
                        .padding(.top, 9)
                } label: {
                    Label("Constellation Info", systemImage: "globe")
                        .font(.subheadline.weight(.semibold))
                }
                .font(.callout)
                .padding(10)
                .studioInsetBackground(studio, opacity: 0.25)
                HStack(alignment: .top, spacing: 14) {
                    skyPanel.frame(minWidth: 350, maxWidth: .infinity)
                    VStack(alignment: .leading, spacing: 12) {
                        fixPanel
                        satellitePanel
                    }
                    .frame(minWidth: 350, maxWidth: .infinity)
                }
                if !usesRadio, constellation == .gps { GPSNavigationView(data: receiver.navigation) }
                if usesRadtel { radtelNavigationPanel }
                positionMap
                if usesKenwood {
                    Text("Kenwood reports GPS fixes and NMEA satellite data. RF spectrum, Doppler and broadcast navigation subframes require an SDR source.")
                        .font(.callout).foregroundStyle(.secondary)
                } else { spectrumPanel }
            }
            .frame(idealWidth: usesRadtel ? 774 : nil, maxWidth: .infinity, alignment: .leading)
            .padding(18)
        }
        .frame(minWidth: 810, minHeight: 620)
        .onAppear {
            antenna = session.selectedAntenna == .highZ ? .a : session.selectedAntenna
            refreshKenwoodPorts()
            if usesBluetooth { refreshKenwoodBluetooth() }
            if usesRadio { receiver.select(.gps) }
            if liveSource == .radtel { refreshRadtelUSB() }
        }
        .onChange(of: antenna) { _, input in
            if usesSDRplay && input != .b { biasT = false }
        }
        .onChange(of: selectedReceiver?.identity) { _, _ in biasT = false }
        .onChange(of: constellation) { _, mode in
            selected = nil
            let preferSDRplay = mode == .glonass || usesSDRplay
            fileFormat = preferSDRplay ? .cs16 : .cs8
            fileSampleRate = Double(GPSSignalPocketSDR.sampleRate(for: mode, sdrplay: preferSDRplay)) / 1_000_000
        }
        .onChange(of: receiver.fix) { previous, fix in
            guard let fix, previous == nil || !mapCamera.positionedByUser else { return }
            if previous?.latitude != fix.latitude || previous?.longitude != fix.longitude { centerMap(on: fix) }
        }
        .onDisappear { receiver.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in receiver.stop() }
        .studioToolWindow()
    }

    private var receiverControls: some View {
        let assignment = reservation
        let locked = receiver.busy || assignment != nil
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                ServiceReceiverPicker(session: session, choice: $receiverChoice,
                                      assigned: assignment?.device, compatible: supports)
                if assignment == nil, receiverChoice.requestedID == nil, let device {
                    Label(device.name, systemImage: "cable.connector")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            if showsSDRplayInput || usesRTLWithBiasT {
                HStack(spacing: 18) {
                    if showsSDRplayInput {
                        // Show the active port without copying a live session's power setting into the next run.
                        SDRplayAntennaPicker(antenna: assignment?.activity?.antenna.map { .constant($0) } ?? $antenna)
                            .pickerStyle(.segmented)
                            .disabled(locked)
                    }
                    if usesSDRplay || usesRTLWithBiasT {
                        Toggle(usesSDRplay ? "Power active antenna (4.7 V)" : "Power active antenna (4.5 V)",
                               isOn: assignment?.activity?.biasT.map { .constant($0) } ?? $biasT)
                            .disabled(locked || !canPowerAntenna)
                            .help(usesSDRplay ? "Bias-T supplies power over the coax on Port B."
                                              : "Bias-T supplies power over the RTL-SDR Blog V4’s coax.")
                    } else {
                        Text("SDRplay is unavailable. Choose an input for the next session.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            let subtitle = usesRadtel ? "Native GPS position from Radtel / Ferrite Link"
                : usesKenwood ? "GPS positions and satellite reports from the TH-D74"
                : "\(constellation.rawValue) \(constellation.signalName) · \(constellation.centerLabel)"
            if studio {
                StudioToolHeading(title: "GNSS Lab", symbol: "location.circle.fill", subtitle: subtitle)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Label("GNSS Lab", systemImage: "location.circle.fill").font(.title2.bold())
                    Text(subtitle).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button("Diagnostics & Support…", systemImage: "stethoscope") {
                let input = receiver
                let connection: DiagnosticConnection = usesRadtel ? (radtelKind == .bluetoothLE ? .ferriteBluetooth : .ferriteUSB) : usesBluetooth ? .kenwoodBluetooth : usesKenwood ? .kenwoodUSB : usesSDRplay ? .sdrplay : .rtlSDR
                let endpoint = radtelEndpoint
                MacDiagnosticsContext.shared.gpsSnapshot = { [weak input] in
                    if usesRadtel, let input, let endpoint { return input.radtelGPS.hub.diagnosticSnapshot(endpoint) }
                    return input?.diagnosticSnapshot(fallback: connection)
                }
                MacDiagnosticsContext.shared.selectTarget("gnss-current")
                openWindow(id: "radio-diagnostics")
            }.labelStyle(.iconOnly).help("Diagnostics & Support")
            if !usesRadio {
                Picker("Constellation", selection: Binding(get: { constellation }, set: { receiver.select($0) })) {
                ForEach(GNSSConstellation.allCases) { system in Text(system.rawValue).tag(system) }
            }
            .fixedSize()
            .disabled(receiver.busy)
            }
            Menu("Explore", systemImage: "square.and.arrow.down") {
                Button("Load GPS Example") { liveSource = .sdr; receiver.loadExample() }
                Button("Open NMEA Log…") { chooseNMEA() }
                Button("Decode I/Q Recording…") { chooseIQ() }.disabled(executable == nil)
            }
            .disabled(receiver.busy)
            Button(receiver.busy ? "Stop" : "Start Listening",
                   systemImage: receiver.busy ? "stop.fill" : "dot.radiowaves.left.and.right") {
                if receiver.busy { receiver.stop() }
                else if usesRadtel, let endpoint = radtelEndpoint {
                    selected = nil
                    receiver.startRadtel(endpoint)
                }
                else if usesKenwood {
                    selected = nil
                    if usesBluetooth, let bluetoothDevice { receiver.startKenwoodBluetooth(bluetoothDevice.id) }
                    else { receiver.startKenwood(portID: kenwoodPortID) }
                }
                else if let executable, let device {
                    let input = antenna
                    let powerAntenna = canPowerAntenna && biasT
                    let settings = sdrGain.wrappedValue
                    receiverChoice.run(on: device, session: session) { id in
                        selected = nil
                        receiver.start(executable: executable, session: session, gain: Int(gain), receiverID: id,
                                       antenna: input, biasT: powerAntenna, sdrGain: settings)
                    }
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!receiver.busy && (usesRadtel ? radtelBlocker != nil : usesKenwood ? (kenwoodBlocker != nil || (usesBluetooth ? bluetoothDevice == nil : !kenwoodPorts.contains(where: { $0.id == kenwoodPortID }))) : executable == nil || device == nil))
        }
    }

    private var radtelControls: some View {
        let choices = radtelChoices
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("\(radtelKind == .usbSerial ? "USB" : "Bluetooth") radio", selection: radtelSelection) {
                    Text("Select Radtel").tag("").disabled(true)
                    ForEach(choices.filter { showSavedRadtelConnections || !$0.savedOnly }) { choice in
                        let radio = ferrite.radio(for: choice.id)
                        Text("\(radio?.name ?? "Radtel") · \(radio?.hardwareIdentity.suffix(6).uppercased() ?? "") · \(choice.title)")
                            .tag(choice.id).disabled(choice.savedOnly)
                    }
                }.disabled(receiver.busy)
                Button("Open Receiver Setup") { openWindow(id: "receiver-setup") }
            }
            if radtelKind == .usbSerial {
                HStack(spacing: 12) {
                    Button("Check USB", action: refreshRadtelUSB).disabled(receiver.busy)
                    if choices.contains(where: \.savedOnly) {
                        Toggle("Show saved connections", isOn: $showSavedRadtelConnections)
                    }
                }
            }
            Text(radtelKind == .usbSerial
                 ? "In Receiver Setup, open the Radtel USB Link. On the handheld select Cable Port → Link, and keep KISS off this cable. Bluetooth KISS may remain active on the other endpoint."
                 : "In Receiver Setup, scan and open the Radtel Bluetooth Link, completing its PIN if requested. Keep KISS off Bluetooth. USB KISS may remain active on the cable.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Start Listening reads the shared Link every five seconds. Stop ends GPS observation and leaves that Link and the other transport's APRS session running. GPS and port settings stay under your control on the handheld.")
                .font(.caption).foregroundStyle(.secondary)
            if !receiver.busy, let blocker = radtelBlocker { Text(blocker).font(.callout).foregroundStyle(.orange) }
        }
    }

    private func refreshRadtelUSB() {
        // A supplied test hub owns its own discovery and transport.
        if ferrite === FerriteRadioHub.shared { FerriteMacDiscovery.refresh(ferrite) }
    }

    private var radtelNavigationPanel: some View {
        DisclosureGroup(isExpanded: $unsupportedNavigationExpanded) {
            Text("Almanac, ephemeris and raw navigation subframes are not provided by Ferrite. Use an SDR source to decode broadcast navigation data.")
                .font(.callout).foregroundStyle(.secondary).padding(.top, 9)
        } label: {
            HStack {
                Label("Navigation Data", systemImage: "waveform.path").font(.headline)
                Spacer()
                Text("Not provided by Ferrite").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .studioInsetBackground(studio, opacity: 0.17)
    }

    private var kenwoodControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if usesBluetooth {
                HStack {
                    Picker("Bluetooth radio", selection: $kenwoodBluetoothID) {
                        Text("Select TH-D74").tag("")
                        ForEach(receiver.bluetoothGPS.devices) { Text($0.name).tag($0.id.uuidString) }
                    }
                    Button("Refresh Paired Radios", action: refreshKenwoodBluetooth)
                }.disabled(receiver.busy)
                Text("Pair the TH-D74 in macOS Bluetooth settings and power off B.B. Link. Stop APRS on this radio and leave KISS mode on the handheld. Enable built-in GPS (400), GPS PC output (405), and set PC Output GPS (981) to Bluetooth. Enable RMC/GGA for positions and GSA/GSV for satellite details in Menu 406. This connection only reads GPS reports; radio settings stay as you set them. Stop releases Bluetooth before APRS can reconnect.")
                    .font(.caption).foregroundStyle(.secondary)
                if !receiver.busy { Text(receiver.bluetoothGPS.status).font(.caption).foregroundStyle(.secondary) }
            } else {
                HStack {
                    Picker("USB radio", selection: $kenwoodPortID) {
                        Text("Select TH-D74").tag("")
                        ForEach(kenwoodPorts) { Text("\($0.name) · \(URL(fileURLWithPath: $0.path).lastPathComponent)").tag($0.id) }
                    }
                    KenwoodBatteryIndicator(portID: kenwoodPortID)
                    Button("Refresh Ports", action: refreshKenwoodPorts)
                }
                .disabled(receiver.busy)
                KenwoodBandStatusView(portID: kenwoodPortID)
                Text("Enable GPS (Menu 400), set USB function to COM + AF/IF Output (980) and GPS output to USB (981). Stop APRS listening on this Kenwood first. GNSS Lab holds its USB connection; KISS pauses until Stop restores the original mode. Both SDRs remain available.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func refreshKenwoodBluetooth() {
        receiver.bluetoothGPS.refresh()
        if !receiver.bluetoothGPS.devices.contains(where: { $0.id.uuidString == kenwoodBluetoothID }) {
            kenwoodBluetoothID = receiver.bluetoothGPS.devices.first?.id.uuidString ?? ""
        }
    }

    private func refreshKenwoodPorts() {
        kenwoodPorts = discoverPorts().filter(\.supportsKenwoodSetup)
        if !kenwoodPorts.contains(where: { $0.id == kenwoodPortID }) { kenwoodPortID = kenwoodPorts.first?.id ?? "" }
    }

    private var sdrplayGainControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("SDRplay Gain").font(.headline)
            SDRplayGainControls(tunerFrequency: constellation.centerFrequency,
                                antenna: reservation?.activity?.antenna ?? antenna, gain: sdrGain)
                .disabled(receiver.busy && receiver.source != .sdrplay)
            if receiver.busy, receiver.source == .sdrplay,
               session.externalReservation(for: "GNSS Lab")?.activity?.state == .receiving, let telemetry = receiver.inputTelemetry {
                HStack(spacing: 16) {
                    Label(telemetry.hardwareOverload.map { "RF overload: \($0 ? "Yes" : "No")" } ?? "RF overload: Unknown",
                          systemImage: telemetry.hardwareOverload == true ? "exclamationmark.triangle.fill" : "antenna.radiowaves.left.and.right")
                        .foregroundStyle(telemetry.hardwareOverload == true ? Color.orange : .secondary)
                }.font(.caption)
                if let error = telemetry.gainError { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.caption) }
            }
            Text("Changes apply to this GNSS receiver while listening. Higher LNA states and larger IF gain reduction reduce gain. GNSS settings are saved separately from Receiver Desk and digital modes.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(10).studioInsetBackground(studio, opacity: 0.25)
    }

    private var status: some View {
        HStack(spacing: 8) {
            if receiver.busy { ProgressView().controlSize(.small) }
            else {
                Image(systemName: receiver.problem ? "exclamationmark.circle" : "antenna.radiowaves.left.and.right")
                    .foregroundStyle(receiver.problem ? Color.orange : Color.secondary)
            }
            Text(usesRadtel && receiver.source == nil ? "Ready to read native Radtel GPS through the selected Link."
                 : usesKenwood && receiver.source == nil ? (usesBluetooth ? "Ready to read GPS from the paired TH-D74 over Bluetooth." : "Ready to read GPS from the selected TH-D74 USB port.")
                 : constellation == .glonass && !showsSDRplayInput && receiver.source == nil && !receiver.problem
                 ? "Connect an SDRplay receiver for the full GLONASS L1 band, or open an I/Q recording."
                 : receiver.status)
                .foregroundStyle(receiver.problem ? Color.orange : Color.secondary)
            Spacer()
            if let source = receiver.source {
                Text(receiver.busy ? source.rawValue : source.rawValue.replacingOccurrences(of: " · Live", with: " · Stopped"))
                    .font(.caption.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
            }
        }
        .font(.callout)
    }

    @ViewBuilder private var utcReadout: some View {
        if usesRadtel {
            utcRow(nil, detail: "Not provided by Ferrite · receiver UTC")
        } else if let clock = receiver.utcClock {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                let now = ContinuousClock.now
                let macTime = Date.now
                let source = clock.satellite.map { "\($0) · satellite time" } ?? "UTC from the position fix"
                let holdover = !receiver.busy || !clock.isFresh(at: now)
                utcRow(clock.text(at: now), detail: holdover ? "Running from last update · " + source : source,
                       macOffset: holdover ? nil : clock.offsetFromMac(at: now, macTime: macTime))
            }
        } else if usesKenwood {
            utcRow(receiver.fix?.utc, detail: receiver.fix == nil ? "Waiting for a current GPS fix from the radio" : "NMEA UTC reported by the TH-D74")
        } else {
            utcSnapshot
        }
    }

    private var utcSnapshot: some View {
        let offset = receiver.navigation.utcOffset
        let satellite = receiver.broadcastTime
        let transmittedUTC = satellite.flatMap { sample in offset.map { sample.utc(offset: $0) } }
        let fixUTC = receiver.fix?.utc
        let time = transmittedUTC ?? fixUTC.flatMap { $0.isEmpty ? nil : $0 }
        let detail: String
        if let satellite, transmittedUTC != nil {
            detail = "\(satellite.satellite) · last decoded subframe transmit time"
        } else {
            detail = time != nil ? "UTC from the position fix" : "Waiting for satellite time or a position fix"
        }
        return utcRow(time, detail: detail)
    }

    private func utcRow(_ time: String?, detail: String, macOffset: TimeInterval? = nil) -> some View {
        HStack(spacing: 14) {
            Label(usesRadio ? "Receiver UTC" : "Satellite UTC", systemImage: "clock").font(.headline)
            Text(time ?? "—").font(.title2.monospacedDigit().bold()).textSelection(.enabled)
                .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
            if let macOffset {
                let milliseconds = Int((macOffset * 1_000).rounded())
                HStack(spacing: 4) {
                    Text("≈ \(milliseconds > 0 ? "+" : "")\(milliseconds) ms vs Mac")
                        .font(.callout.monospacedDigit())
                    Image(systemName: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .fixedSize()
                .help("""
                    Skywave starts counting from the decoded satellite timestamp when it reads the decoder output. \
                    Receiver buffering and decoding add delay, and Skywave checks for new output about every 350 ms. \
                    A reading of −200 ms could come entirely from those delays, even if the Mac is right on UTC. \
                    A positive value means Skywave’s satellite time estimate is ahead of the Mac’s clock.
                    """)
            }
            Text(detail).font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(11)
        .studioInsetBackground(studio, opacity: 1, radius: 8)
    }

    private var setup: some View {
        DisclosureGroup(isExpanded: $receiverSetup) {
            VStack(alignment: .leading, spacing: 9) {
                Text("Use a GNSS antenna rated for \(constellation.centerLabel) with a clear view of the sky. For a compatible active antenna, use the receiver’s Bias-T or an external bias tee.")
                    .foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Button("Choose Pocket SDR Decoder…", action: chooseDecoder).disabled(receiver.busy)
                    if executable != nil { Label("Decoder ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                    else if let url = URL(string: "https://github.com/tomojitakasu/PocketSDR") {
                        Link("Pocket SDR", destination: url)
                    }
                    Spacer()
                    if !showsSDRplayInput {
                        Slider(value: $gain, in: 10...49, step: 1) { Text("RF Gain") }
                            .frame(width: 180).disabled(receiver.busy)
                        Text("\(Int(gain)) dB").monospacedDigit()
                    }
                }
                HStack(spacing: 10) {
                    Picker("Recording format", selection: $fileFormat) {
                        ForEach(GPSSignalIQFormat.allCases) { format in Text(format.label).tag(format) }
                    }
                    .fixedSize()
                    TextField("Rate", value: $fileSampleRate, format: .number)
                        .frame(width: 75).textFieldStyle(.roundedBorder)
                    Text("MS/s · recordings centered at \(constellation.centerLabel)").foregroundStyle(.secondary)
                }
                .disabled(receiver.busy)
            }
            .padding(.top, 7)
        } label: {
            Label("Antenna and receiver setup", systemImage: "antenna.radiowaves.left.and.right")
                .font(.subheadline.weight(.semibold))
        }
        .font(.callout)
        .padding(10)
        .studioInsetBackground(studio, opacity: 0.25)
    }

    private var skyPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Satellite Sky Plot", systemImage: "scope").font(.headline)
                if studio && !usesRadtel {
                    Spacer()
                    StudioMapMetric(title: "satellites", value: receiver.satellites.count, symbol: "antenna.radiowaves.left.and.right")
                }
            }
            if usesRadtel {
                ContentUnavailableView("Not provided by Ferrite", systemImage: "scope",
                                       description: Text("Individual satellite azimuth and elevation are unavailable through this Link reader."))
                    .frame(minHeight: 300, idealHeight: 356)
            } else {
                GPSSignalSkyPlot(satellites: receiver.satellites, selected: selected)
                    .frame(minHeight: 300, idealHeight: 356)
                    .accessibilityLabel("Polar chart of satellite azimuth and elevation")
            }
            Text(usesRadtel ? "The radio's satellite count cannot supply sky positions."
                 : receiver.satellites.contains(where: { $0.azimuth != nil })
                 ? "The center is directly overhead. Orange satellites are used in the fix."
                 : usesKenwood ? "Sky positions appear when the radio reports satellite angles in GSV sentences." : "Satellite positions appear when the decoder can calculate their angles.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .studioInsetBackground(studio, opacity: 0.17)
    }

    private var fixPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Receiver Position", systemImage: "mappin.and.ellipse").font(.headline)
            if let fix = receiver.fix {
                Text(coordinates(fix)).font(.title3.monospacedDigit()).textSelection(.enabled)
                HStack(spacing: 12) {
                    if let altitude = fix.altitude { Text("\(altitude, format: .number.precision(.fractionLength(1))) m elevation") }
                    if let hdop = fix.hdop { Text("HDOP \(hdop, format: .number.precision(.fractionLength(1)))") }
                    if usesKenwood && fix.satellitesUsed == 0 { Text("Used count not reported") }
                    else if !usesRadtel { Text("\(fix.satellitesUsed) used") }
                }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if !fix.utc.isEmpty { Text(fix.utc).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                if usesRadtel, let position = receiver.radtelGPS.fix {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(position.summary(at: .now))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("No position fix yet").font(.title3)
                Text(usesRadtel ? "Enable GPS on the handheld and wait for a fresh native 2D or 3D fix. Fixed and phone-supplied positions are excluded." : "A fix needs usable timing and navigation data from at least four satellites.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if usesRadtel {
                Text("Altitude, accuracy, HDOP and used-satellite count: Not provided by Ferrite")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .studioInsetBackground(studio, opacity: 0.17)
    }

    private var positionMap: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Position Map", systemImage: "map").font(.headline)
                Spacer()
                if let fix = receiver.fix {
                    Button("Center on Fix", systemImage: "scope") { centerMap(on: fix) }
                }
            }
            if let fix = receiver.fix {
                Map(position: $mapCamera, interactionModes: [.pan, .zoom]) {
                    Marker(receiver.source == .example ? "Example position" : "Receiver position", coordinate: coordinate(fix))
                        .tint(.orange)
                }
                .mapStyle(.standard(pointsOfInterest: .excludingAll))
                .mapControls { MapScaleView() }
                .frame(height: 320)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("Receiver position map")
            } else {
                ContentUnavailableView("Waiting for a Position Fix", systemImage: "mappin.and.ellipse",
                                       description: Text("The map appears when the receiver reports a valid position."))
                    .frame(height: 145)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .studioInsetBackground(studio, opacity: 0.17)
    }

    private func coordinate(_ fix: GPSSignalFix) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: fix.latitude, longitude: fix.longitude)
    }

    private func centerMap(on fix: GPSSignalFix) {
        mapCamera = .region(MKCoordinateRegion(center: coordinate(fix), latitudinalMeters: 2_000, longitudinalMeters: 2_000))
    }

    private var spectrumPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("\(constellation.rawValue) Spectrum", systemImage: "waveform").font(.headline)
                Spacer()
                if let spectrum = receiver.spectrum, !spectrum.rows.isEmpty {
                    Text(receiver.busy ? "Relative dBFS" : "Last capture · Relative dBFS")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if usesRadtel {
                ContentUnavailableView("Not provided by Ferrite", systemImage: "waveform",
                                       description: Text("Raw I/Q and RF spectrum samples are unavailable through this Link reader."))
                    .frame(height: 135)
                Label("Waterfall", systemImage: "chart.bar.xaxis")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Not provided by Ferrite").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 100)
            } else if let spectrum = receiver.spectrum, let bins = spectrum.rows.first {
                SpectrumView(bins: bins, tuningPosition: 0.5)
                    .frame(height: 135)
                    .accessibilityLabel("Signal spectrum")
                HStack {
                    let center = Double(spectrum.centerFrequency)
                    let halfSpan = Double(spectrum.sampleRate) / 2
                    Text(String(format: "%.3f MHz", (center - halfSpan) / 1_000_000))
                    Spacer()
                    Text(String(format: "%.3f MHz", center / 1_000_000))
                    Spacer()
                    Text(String(format: "%.3f MHz", (center + halfSpan) / 1_000_000))
                }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Label("Waterfall · newest at the top", systemImage: "chart.bar.xaxis")
                    .font(.caption).foregroundStyle(.secondary)
                WaterfallView(rows: spectrum.rows, historyDepth: GPSSignalSpectrum.historyDepth)
                    .frame(height: 100)
                    .accessibilityLabel("Signal waterfall")
            } else {
                Text(receiver.spectrum == nil ? "Start listening to see the live spectrum and waterfall."
                     : "Waiting for I/Q samples from the receiver.")
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 6)
            }
            Text(usesRadtel ? "Select an SDR source for RF spectrum and waterfall samples."
                 : "These plots show interference and changes in the noise floor. Check satellite strength in dB-Hz above.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .studioInsetBackground(studio, opacity: 0.17)
    }

    private var satellitePanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("\(constellation.rawValue) Satellites", systemImage: studio ? "antenna.radiowaves.left.and.right" : "satellite").font(.headline)
                Spacer()
                if usesRadtel {
                    Text(receiver.radtelGPS.observation.map { "\($0.satellites) reported by radio" } ?? "Count not read")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                } else {
                    Text("\(receiver.satellites.count) detected").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            if usesRadtel {
                ContentUnavailableView("Not provided by Ferrite", systemImage: studio ? "antenna.radiowaves.left.and.right" : "satellite",
                                       description: Text("Individual satellite IDs, signal strengths and used markers are unavailable through this Link reader."))
                    .frame(height: 205)
                if let observation = receiver.radtelGPS.observation {
                    Text("Last read · \(observation.detail)")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("\(receiver.radtelGPS.readCount) GPS records read")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            } else if receiver.satellites.isEmpty {
                ContentUnavailableView("No Satellites Yet", systemImage: "dot.radiowaves.left.and.right",
                                       description: Text("Start listening or load the example."))
                    .frame(height: 205)
            } else {
                HStack(spacing: 8) {
                    Text(constellation == .glonass ? "Slot / FCN" : "PRN").frame(width: 62, alignment: .leading)
                    Text("Strength · dB-Hz").frame(maxWidth: .infinity, alignment: .leading)
                    if !usesKenwood {
                        Text("Doppler").frame(width: 70, alignment: .trailing)
                        Text("Closing Speed").frame(width: 95, alignment: .trailing)
                    }
                }
                .padding(.horizontal, 3)
                .font(.caption).foregroundStyle(.secondary)
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(receiver.satellites) { satellite in
                            Button { selected = selected == satellite.id ? nil : satellite.id } label: {
                                satelliteRow(satellite)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: 192)
                Text(usesKenwood ? "Sky position and strength are reported by the radio’s GPS receiver." : "Estimated from raw Doppler · + closing · − moving away")
                    .font(.caption).foregroundStyle(.secondary)
                    .help("The SDR’s frequency error can shift the estimated line-of-sight speed.")
            }
        }
        .padding(12)
        .studioInsetBackground(studio, opacity: 0.17)
    }

    private func satelliteRow(_ satellite: GPSSignalSatellite) -> some View {
        let closingSpeed = satellite.carrierFrequency.flatMap { carrier in
            satellite.doppler.map { Int(($0 * 299_792_458 / carrier).rounded()) }
        }
        return HStack(spacing: 8) {
            Text(constellation.satelliteLabel(satellite.id))
                .foregroundStyle(satellite.used ? Color.orange : Color.primary)
                .frame(width: 62, alignment: .leading)
            if let strength = satellite.strength {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary)
                        Capsule().fill(satellite.used ? Color.orange : Color.cyan)
                            .frame(width: proxy.size.width * min(1, max(0, strength / 60)))
                    }
                }
                .frame(height: 5)
                Text(strength, format: .number.precision(.fractionLength(1))).frame(width: 34, alignment: .trailing)
            } else { Text("—").frame(maxWidth: .infinity, alignment: .leading) }
            if !usesKenwood {
                Text(satellite.doppler.map { "\(Int($0.rounded())) Hz" } ?? "—")
                    .frame(width: 70, alignment: .trailing).foregroundStyle(.secondary)
                Text(closingSpeed.map { "\($0.formatted(.number.sign(strategy: .always(includingZero: false)))) m/s" } ?? "—")
                    .frame(width: 95, alignment: .trailing).foregroundStyle(.secondary)
            }
        }
        .font(.caption.monospacedDigit()).padding(.vertical, 5).padding(.horizontal, 3)
        .contentShape(Rectangle())
        .background(selected == satellite.id ? Color.cyan.opacity(0.16) : .clear,
                    in: RoundedRectangle(cornerRadius: 4))
    }

    private func coordinates(_ fix: GPSSignalFix) -> String {
        String(format: "%.6f°, %.6f°", fix.latitude, fix.longitude)
    }

    private func chooseDecoder() {
        guard let url = pick(title: "Choose the Pocket SDR pocket_trk executable") else { return }
        guard url.lastPathComponent == "pocket_trk", FileManager.default.isExecutableFile(atPath: url.path) else {
            receiver.showError("Select the executable named pocket_trk.")
            return
        }
        decoderPath = url.path
    }

    private func chooseNMEA() {
        if let url = pick(title: "Open a GNSS NMEA log") {
            liveSource = .sdr
            selected = nil
            receiver.importNMEA(url)
        }
    }

    private func chooseIQ() {
        guard let executable, let url = pick(title: "Open a \(constellation.rawValue) I/Q recording") else { return }
        liveSource = .sdr
        selected = nil
        receiver.start(executable: executable, session: session, input: url, format: fileFormat, rate: fileSampleRate)
    }

    private func pick(title: String) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }
}

private struct GNSSConstellationInfoView: View {
    let constellation: GNSSConstellation

    private struct Info {
        let satellites: String
        let orbit: String
        let bands: [(signal: String, frequency: String)]
        let ground: String
        let specification: String
        let groundReference: String
    }

    private var info: Info {
        switch constellation {
        case .gps:
            Info(satellites: "24 operating satellites in the baseline design",
                 orbit: "About 20,200 km · medium Earth orbit · 6 orbital planes",
                 bands: [("L1", "1,575.42"), ("L2", "1,227.60"), ("L5", "1,176.45")],
                 ground: "GPS.gov lists 16 monitoring sites and 11 command and control antennas. The master and alternate control stations are at Schriever, Colorado, and Vandenberg, California. Remote sites include Cape Canaveral, Ascension Island, Diego Garcia, and Kwajalein.",
                 specification: "https://www.gps.gov/interface-control-documents-icds-interface-specifications-iss",
                 groundReference: "https://www.gps.gov/control-segment")
        case .glonass:
            Info(satellites: "24 satellites in the baseline design",
                 orbit: "About 19,100 km · medium Earth orbit · 3 orbital planes",
                 bands: [("L1 FDMA", "1,598.0625–1,605.375"), ("L2 FDMA", "1,242.9375–1,248.625"),
                         ("L1 CDMA", "1,600.995"), ("L2 CDMA", "1,248.06"), ("L3 CDMA", "1,202.025")],
                 ground: "ESA describes a control center in Krasnoznamensk and a central clock in Shchyolkovo, both near Moscow. Its reference lists five main tracking and control stations in Russia: St Petersburg, Shchyolkovo, Yeniseysk, Komsomolsk-on-Amur, and Ussuriysk.",
                 specification: "https://www.unavco.org/help/glossary/docs/ICD_GLONASS_5.1_%282008%29_en.pdf",
                 groundReference: "https://gssc.esa.int/navipedia/index.php/GLONASS_Ground_Segment")
        case .galileo:
            Info(satellites: "24 operating satellites plus up to 6 spares in the design",
                 orbit: "About 23,222 km · medium Earth orbit · 3 orbital planes",
                 bands: [("E1", "1,575.42"), ("E5a", "1,176.45"), ("E5b", "1,207.14"),
                         ("E5 (combined)", "1,191.795"), ("E6", "1,278.75")],
                 ground: "Two control centers in Fucino, Italy, and Oberpfaffenhofen, Germany. ESA describes six tracking and control stations, plus a worldwide network of sensor and uplink sites. Sites include Kiruna, Sweden, and Kourou, French Guiana.",
                 specification: "https://www.gsc-europa.eu/electronic-library/programme-reference-documents/galileo-in-force/open-service",
                 groundReference: "https://www.esa.int/ESA_Multimedia/Images/2018/03/Galileo_s_global_ground_segment")
        case .beidou:
            Info(satellites: "30 in the BeiDou-3 design · 24 MEO, 3 GEO, and 3 inclined geosynchronous",
                 orbit: "About 21,528 km in medium Earth orbit and 35,786 km in geosynchronous orbit",
                 bands: [("B1I", "1,561.098"), ("B1C", "1,575.42"), ("B2a", "1,176.45"),
                         ("B2b", "1,207.14"), ("B3I", "1,268.52")],
                 ground: "The Xi’an Satellite Control Center in China helps monitor the constellation. China’s public system overview describes master control, monitoring, and time synchronization and uplink stations without giving a total or a complete site list.",
                 specification: "https://www.beidou.gov.cn/xt/gfxz/201812/P020181227529449178798.pdf",
                 groundReference: "https://www.cnsa.gov.cn/english/n6465715/n6465716/c6480954/content.html")
        }
    }

    var body: some View {
        let details = info
        VStack(alignment: .leading, spacing: 12) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 5) {
                GridRow {
                    Text("Nominal satellites").foregroundStyle(.secondary)
                    Text(details.satellites)
                }
                GridRow {
                    Text("Orbit altitude").foregroundStyle(.secondary)
                    Text(details.orbit)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Navigation signals").font(.subheadline.weight(.semibold))
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                    ForEach(details.bands, id: \.signal) { band in
                        GridRow {
                            Text(band.signal)
                            Text("\(band.frequency) MHz").monospacedDigit()
                        }
                    }
                }
                Label("GNSS Lab decodes \(constellation.signalName) · tuner center \(constellation.centerLabel)",
                      systemImage: "antenna.radiowaves.left.and.right")
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("Ground network").font(.subheadline.weight(.semibold))
                Text(details.ground).foregroundStyle(.secondary)
                HStack(spacing: 16) {
                    if let url = URL(string: details.specification) { Link("Signal specifications", destination: url) }
                    if let url = URL(string: details.groundReference) { Link("Ground network reference", destination: url) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct GPSSignalSkyPlot: View {
    let satellites: [GPSSignalSatellite]
    let selected: Int?

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = max(0, min(size.width, size.height) / 2 - 25)
            for ring in [1.0 / 3.0, 2.0 / 3.0, 1] {
                let r = radius * ring
                let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                context.stroke(Path(ellipseIn: rect), with: .color(.secondary.opacity(0.45)), lineWidth: 1)
            }
            var axes = Path()
            axes.move(to: CGPoint(x: center.x - radius, y: center.y))
            axes.addLine(to: CGPoint(x: center.x + radius, y: center.y))
            axes.move(to: CGPoint(x: center.x, y: center.y - radius))
            axes.addLine(to: CGPoint(x: center.x, y: center.y + radius))
            context.stroke(axes, with: .color(.secondary.opacity(0.28)), lineWidth: 1)
            for (label, x, y) in [("N", 0.0, -1.0), ("E", 1, 0), ("S", 0, 1), ("W", -1, 0)] {
                let point = CGPoint(x: center.x + x * (radius + 13), y: center.y + y * (radius + 13))
                context.draw(Text(label).font(.caption.weight(.semibold)).foregroundColor(.secondary), at: point)
            }
            for satellite in satellites {
                guard let azimuth = satellite.azimuth, let elevation = satellite.elevation else { continue }
                let angle = azimuth * .pi / 180
                let r = radius * (1 - elevation / 90)
                let point = CGPoint(x: center.x + r * sin(angle), y: center.y - r * cos(angle))
                let size = satellite.id == selected ? 22.0 : 17.0
                let rect = CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)
                context.fill(Path(ellipseIn: rect), with: .color(satellite.used ? .orange : .cyan))
                context.draw(Text("\(satellite.id)").font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(.black), at: point)
            }
        }
    }
}
