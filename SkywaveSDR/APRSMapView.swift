import AppKit
import MapKit
import SwiftUI

@MainActor
struct APRSMapView: View {
    let session: RadioSession
    var window: MacAPRSWindowKind = .local
    var body: some View {
        LocalAPRSMapView(session: session, window: window)
    }
}

@MainActor
private struct LocalAPRSMapView: View {
    let window: MacAPRSWindowKind
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @Environment(\.openWindow) private var openWindow
    @AppStorage private var inputSource: APRSInputSource
    @AppStorage private var serialPortID: String
    @AppStorage("aprsSerialBaud") private var serialBaud = 9_600
    @AppStorage(MacAPRSSelection.kissRadioKey) private var kissRadioSource = ""
    @AppStorage("aprsKenwoodSerialPortID") private var kenwoodSerialPortID = ""
    @AppStorage("aprsOtherKISSSerialPortID") private var otherSerialPortID = ""
    @AppStorage("aprsStationCallsign") private var stationCallsign = ""
    @AppStorage("aprsTransmitPath") private var transmitPath = ""
    @ObservedObject private var serialInput: APRSSerialInput
    @ObservedObject private var bluetooth: MacKenwoodBluetoothAPRS
    @ObservedObject private var bluetoothLink: BBLinkAPRSSession
    @ObservedObject private var inbox: APRSMessageInbox
    @ObservedObject private var beacon: APRSBeaconTransmitter
    @ObservedObject private var usbTools: APRSLocalToolsStore
    @ObservedObject private var sdrTools: APRSLocalToolsStore
    @StateObject private var internetOverlay: MacAPRSISMapOverlay
    @AppStorage("aprsKenwoodShowInternetOverlay") private var showAPRSIS = false
    @State private var showLocalTools = false
    @State private var localToolsPanel = APRSDirectTool.history
    @State private var localToolsSource = APRSInputSource.sdr
    @State private var localToolsStation: String?
    @State private var reception: APRSReceptionRecord?
    @StateObject private var kenwoodSetup = KenwoodSetupModel()
    @StateObject private var kenwoodGPS = KenwoodGPSModel()
    @State private var showKenwoodSetup = false
    @State private var showBluetoothSetup = false
    @State private var showBluetoothTools = false
    @State private var bluetoothRecipient = ""
    @State private var messageRecipient = ""
    @State private var setupTarget: KenwoodTNCMode?
    @State private var setupBusy = false
    @AppStorage("aprsAllowKISSTransmit") private var allowKISSTransmit = false
    @AppStorage("aprsAcknowledgeMessages") private var acknowledgeMessages = true
    @State private var configurationError: String?
    @AppStorage private var panel: APRSActivityPanel
    @State private var receiverChoice = ServiceReceiverChoice()
    @State private var antenna = ReceiverAntenna.a
    @ObservedObject var session: RadioSession
    @ObservedObject private var kenwoodUse = KenwoodUseMonitor.shared
    @State private var history = APRSStationHistory()
    private var localTools: APRSLocalToolsStore { inputSource == .sdr ? sdrTools : usbTools }
    private var displayHistory: APRSStationHistory {
        if sample { return history }
        return inputSource == .kenwoodBluetooth ? bluetoothLink.history : localTools.history
    }
    private var stations: [String: APRSStationHistory.Station] { displayHistory.stations }
    private var recent: [APRSPacket] { displayHistory.recent }
    private var overlayVisible: Bool { window == .kenwood && showAPRSIS && !sample }
    private var mapInspectionPackets: [APRSPacket] {
        (recent + (overlayVisible ? internetOverlay.history.recent : [])).sorted { $0.time > $1.time }
    }
    @State private var selection: String?
    @State private var camera: MapCameraPosition = .automatic
    @StateObject private var mapLocation = APRSMacMapLocation()
    @State private var mapNavigation = APRSMapNavigation()
    @State private var mapVisibleRegion: MKCoordinateRegion?
    @State private var sample = false
    @State private var run: UUID?
    @State private var mapFilter = APRSMapFilter()
    @State private var mapDate = Date.now

    init(session: RadioSession, window: MacAPRSWindowKind) {
        self.session = session; self.window = window
        _inputSource = AppStorage(wrappedValue: window.initialInput(), window.inputKey)
        _serialPortID = AppStorage(wrappedValue: window.initialPort(), window.portKey)
        _panel = AppStorage(wrappedValue: .packets, window.panelKey)
        _serialInput = ObservedObject(wrappedValue: session.kenwoodRemoteAPRS.serial)
        _bluetooth = ObservedObject(wrappedValue: session.kenwoodBluetoothAPRS)
        _bluetoothLink = ObservedObject(wrappedValue: session.kenwoodBluetoothAPRS.link)
        _inbox = ObservedObject(wrappedValue: session.kenwoodRemoteAPRS.inbox)
        _beacon = ObservedObject(wrappedValue: session.kenwoodRemoteAPRS.beacon)
        _usbTools = ObservedObject(wrappedValue: session.kenwoodRemoteAPRS.tools)
        _sdrTools = ObservedObject(wrappedValue: session.sdrAPRSTools)
        _internetOverlay = StateObject(wrappedValue: MacAPRSISMapOverlay(service: session.aprsIS))
    }

    private var selectedPanel: APRSActivityPanel { inputSource.supportedPanel(panel) }
    private var selectedSerialPort: SerialPacketPort? { serialInput.ports.first { $0.id == serialPortID } }
    private var radioSource: MacAPRSRadioSource {
        window == .kenwood ? .kenwood : inputSource == .sdr ? .sdr : .otherKISS
    }
    private var serialPorts: [SerialPacketPort] {
        serialInput.ports.filter { radioSource == .kenwood ? $0.isKenwood : !$0.isKenwood }
    }
    private var selectionBusy: Bool { listening || setupBusy || bluetoothLink.configuringRadio }

    private var packetSender: APRSPacketSender? {
        guard ownsSerial, inputSource.supportsTransmission, serialInput.canTransmit else { return nil }
        return serialInput.packetSender()
    }

    private var stationSettingsLocked: Bool {
        setupBusy || inbox.hasPending || beacon.isAutomatic || (serialInput.isRunning && serialInput.transmitEnabled)
    }

    private var ownsSerial: Bool {
        serialInput.isRunning && (window == .kenwood ? serialInput.isKenwoodSession : !serialInput.isKenwoodSession)
    }
    private var otherWindowOwnsSerial: Bool { serialInput.isRunning && !ownsSerial }
    private var listening: Bool {
        if inputSource == .kenwoodBluetooth { return bluetooth.active }
        return inputSource == .sdr ? session.receiverActivities.contains(.aprs) : ownsSerial
    }
    private var canStart: Bool {
        startBlocker == nil
    }
    private var startBlocker: String? {
        if inputSource == .kenwoodBluetooth { return bluetooth.startBlocker }
        if inputSource == .sdr { return device == nil ? "No SDR receiver is available for APRS." : nil }
        if serialInput.isRunning, !ownsSerial { return "The USB packet service is in use by the other APRS window. Stop that session before connecting here." }
        guard serialPorts.contains(where: { $0.id == serialPortID }) else {
            return "Select a connected USB radio, or use Refresh Ports to find it."
        }
        if selectedSerialPort?.supportsKenwoodSetup == true, let blocker = kenwoodUse.startBlocker(for: serialPortID) { return blocker }
        if inputSource.supportsTransmission && allowKISSTransmit {
            return APRSOutboundPacket.stationProblem(callsign: stationCallsign, path: transmitPath)
        }
        return nil
    }
    /// Bluetooth owns its connection warning/action in its controls. USB setup
    /// errors belong to the USB source and must not reappear after switching.
    private var displayedStatus: String? {
        if inputSource == .kenwoodBluetooth {
            guard bluetooth.connectionIssue == nil else { return nil }
            return sample ? "Sample packets · preview only" : bluetoothLink.status
        }
        return configurationError ?? (!listening ? startBlocker : nil)
            ?? (sample ? "Sample packets · preview only" : inputSource == .sdr ? session.aprsStatus : serialInput.status)
    }
    private var statusIsWarning: Bool {
        if inputSource == .kenwoodBluetooth { return sample }
        return configurationError != nil || (!listening && startBlocker != nil) || sample
    }

    private var transmitBlocker: String? {
        guard inputSource.supportsTransmission else { return "This source supports reception only." }
        guard ownsSerial || !serialInput.isRunning else { return "The other APRS window owns the USB packet connection." }
        guard allowKISSTransmit else { return "Select Enable APRS transmit before starting the connection." }
        if let problem = APRSOutboundPacket.stationProblem(callsign: stationCallsign, path: transmitPath) { return problem }
        guard serialInput.isRunning else { return "Start Listening to connect the KISS TNC before sending." }
        guard serialInput.isConnected else { return "Wait for the KISS TNC USB connection to open." }
        return nil
    }
    private var device: RadioDevice? {
        session.receiverForDigitalReception(.aprs, frequency: APRSDecoder.frequency, mode: .amateurFM,
                                            requestedID: receiverChoice.requestedID, antenna: antenna)
    }
    private var mapped: [APRSStationHistory.Station] {
        APRSMapOverlay.mappedStations(radio: displayHistory, internet: overlayVisible ? internetOverlay.history : nil,
            filter: mapFilter, at: mapDate)
    }
    private var submitted: APRSSubmittedBeacon? {
        overlayVisible ? internetOverlay.mappedSubmittedBeacon(radio: displayHistory, filter: mapFilter, at: .now) : nil
    }
    private var offlineMapItems: [APRSOfflineMapItem] {
        mapped.prefix(350).map { APRSOfflineMapItem(station: $0, isOld: mapFilter.isOld($0, at: mapDate)) }
            + (submitted.map { [APRSOfflineMapItem(submitted: $0, isOld: mapFilter.isOld(positionAt: $0.submittedAt, at: .now))] } ?? [])
    }
    private var mapTargets: [APRSMapTarget] {
        mapped.prefix(350).compactMap { station in
            station.position.map { APRSMapTarget(id: station.id, position: $0) }
        } + (submitted.map { [APRSMapTarget(id: $0.id, position: $0.position)] } ?? [])
    }
    private var mapSessionID: UUID? {
        if inputSource == .sdr { return run }
        if inputSource == .kenwoodBluetooth { return bluetoothLink.activitySessionID }
        return ownsSerial ? serialInput.transmissionIdentity : nil
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView(.vertical) {
                content(mapHeight: max(360, geometry.size.height * 0.58),
                        narrow: studio && geometry.size.width < 920)
                    .frame(minHeight: geometry.size.height, alignment: .top)
            }
        }
        .frame(minWidth: 800, minHeight: 680)
        .onAppear {
            internetOverlay.setEnabled(overlayVisible)
            if !window.accepts(inputSource) { inputSource = window.initialInput() }
            if window == .kenwood, bluetooth.active { inputSource = .kenwoodBluetooth }
            if serialInput.isRunning { sample = false }
            antenna = session.selectedAntenna == .highZ ? .a : session.selectedAntenna
            if inputSource != .kenwoodBluetooth { refreshSerialPorts() }
            followActiveUSBSelection()
            selectSerialPortForRadio()
            panel = selectedPanel
        }
        .onChange(of: serialInput.isRunning) { _, running in if running { followActiveUSBSelection() } }
        .onChange(of: serialInput.activity?.kenwoodPortID) { _, _ in followActiveUSBSelection() }
        .onChange(of: mapSessionID) { _, _ in resetMapNavigation() }
        .onChange(of: listening) { _, listening in
            if !listening {
                if inputSource == .sdr { run = nil; sdrTools.endSession() }
                if inputSource == .kenwoodBluetooth { bluetoothLink.inbox.cancelPending() }
                else if !otherWindowOwnsSerial { localTools.inbox.cancelPending() }
            }
        }
        .onChange(of: serialInput.isConnected) { _, connected in
            if !connected { inbox.cancelPending(reason: "USB disconnected; further transmissions cancelled.") }
        }
        .onReceive(session.kenwoodRemoteAPRS.packets) { packet in
            guard inputSource != .kenwoodBluetooth, inputSource != .sdr else { return }
            if sample { clear(); sample = false }
            if packet.isObjectRemoval, selection == packet.station { selection = nil }
        }
        .onChange(of: inputSource) { _, _ in
            resetMapNavigation()
            if inputSource != .sdr, run != nil { session.stopAPRSListening(); run = nil }
            // Following the app-owned active connection when opening a window
            // must preserve that session's reviews and transmit permission.
            if ownsSerial, serialInput.activity?.source == inputSource { return }
            if window == .kenwood, inputSource == .kenwoodBluetooth, bluetooth.active { return }
            if window == .kenwood {
                bluetoothLink.cancelReview()
                bluetoothLink.navigation.stop("APRS source changed; movement session stopped.")
            }
            if ownsSerial || !serialInput.isRunning {
                beacon.stop(reason: "Beaconing stopped because the APRS source changed.")
                inbox.cancelPending()
                allowKISSTransmit = false
            }
            configurationError = nil
            panel = selectedPanel
        }
        .onChange(of: stationCallsign) { _, _ in
            beacon.stop(reason: "Beaconing stopped because the station callsign changed.")
            configurationError = nil
        }
        .onChange(of: transmitPath) { _, _ in
            beacon.stop(reason: "Beaconing stopped because the digipeater path changed.")
            configurationError = nil
        }
        .onChange(of: allowKISSTransmit) { _, enabled in
            if !enabled { beacon.stop(reason: "Beaconing stopped because KISS transmit was disabled.") }
            configurationError = nil
        }
        .onChange(of: bluetoothLink.running) { _, running in
            if running, inputSource == .kenwoodBluetooth { sample = false }
        }
        .onChange(of: bluetooth.active) { _, active in
            if active, window == .kenwood { inputSource = .kenwoodBluetooth }
        }
        .onChange(of: serialPortID) { _, _ in
            if inputSource != .sdr && inputSource != .kenwoodBluetooth { resetMapNavigation() }
            if ownsSerial, serialInput.activePortID == serialPortID { rememberSerialPort(); return }
            if ownsSerial || !serialInput.isRunning { beacon.stop(reason: "Beaconing stopped because the USB radio changed.") }
            configurationError = nil; kenwoodSetup.reset(); kenwoodGPS.reset()
            rememberSerialPort()
        }
        .onChange(of: showKenwoodSetup) { _, shown in
            guard !otherWindowOwnsSerial else { return }
            session.kenwoodRemoteAPRS.setPaused(shown || setupBusy)
            if shown { beacon.stop(reason: "Beaconing stopped for radio setup. Start it again when ready.") }
        }
        .onChange(of: setupBusy) { _, busy in
            if !otherWindowOwnsSerial { session.kenwoodRemoteAPRS.setPaused(busy || showKenwoodSetup) }
        }
        .onChange(of: selection) { _, station in
            if let station, mapped.contains(where: { $0.id == station }) { panel = .packets }
            if let station, let location = mapTargets.first(where: { $0.id == station })?.position {
                camera = .region(MKCoordinateRegion(center: coordinate(location),
                                                     latitudinalMeters: 18_000, longitudinalMeters: 18_000))
            }
        }
        .onChange(of: !mapTargets.contains(where: { $0.id == selection })) { _, missing in
            if missing { selection = nil }
        }
        .onChange(of: showAPRSIS) { _, _ in internetOverlay.setEnabled(overlayVisible) }
        .onChange(of: sample) { _, _ in internetOverlay.setEnabled(overlayVisible) }
        .onDisappear {
            internetOverlay.setEnabled(false)
            if window == .kenwood { bluetoothLink.navigation.stop("APRS window closed; movement session stopped.") }
            kenwoodSetup.cancel(); kenwoodGPS.cancel()
            if run != nil { session.stopAPRSListening(); run = nil }
            if inputSource == .sdr { stop() }
            else if ownsSerial {
                beacon.stop(reason: "Automatic beaconing stopped because the APRS window closed.")
                inbox.cancelPending(); run = nil
            }
            if !otherWindowOwnsSerial, inputSource != .kenwoodBluetooth { session.kenwoodRemoteAPRS.setPaused(false) }
        }
        .task {
            while !Task.isCancelled {
                mapDate = .now
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
        .sheet(isPresented: $showLocalTools) {
            APRSLocalToolsView(session: session, source: localToolsSource, panel: localToolsPanel,
                initialStationID: localToolsStation, window: window)
        }
        .sheet(isPresented: $showBluetoothTools) {
            APRSDirectToolsView(link: bluetoothLink, onDiagnostics: { MacDiagnosticsContext.shared.selectTarget("kenwood-bluetooth") })
        }
        .sheet(isPresented: $showBluetoothSetup) { BBLinkPacketSetupView(session: bluetoothLink) }
        .sheet(item: $reception) { APRSReceptionInspectorView(record: $0) }
        .sheet(isPresented: $showKenwoodSetup) {
            if let port = selectedSerialPort {
                KenwoodSetupView(model: kenwoodSetup, port: port, operationInProgress: setupBusy,
                                 read: { await performKenwoodSetup(apply: false) },
                                 apply: { await performKenwoodSetup(apply: true) }, guidedMode: setupTarget)
            }
        }
        // The environment belongs outside the presentations, so sheet content
        // (including sheets opened from Tools) inherits the map's layout.
        .studioMapWindow(studio)
    }

    // Keep the same source controls, map and activity views mounted across
    // layout changes. Reopening a source can reset navigation or stop reception.
    private func content(mapHeight: CGFloat, narrow: Bool) -> some View {
        VStack(alignment: .leading, spacing: studio ? 10 : 12) {
            if inputSource == .kenwoodBluetooth { APRSMovementStatusView(navigation: bluetoothLink.navigation) }
            else if inputSource == .kiss, ownsSerial { APRSMovementStatusView(navigation: beacon.navigation) }
            header(narrow: narrow)
            sourceControls(narrow: narrow)
                .studioMapPanel(studio, padding: 10)
            mapToolbar
            HSplitView {
                map.frame(minWidth: 430)
                    .studioMapCanvas(studio)
                activityPanel
                    .frame(minWidth: 290, idealWidth: studio ? 300 : 320)
                    .studioMapPanel(studio, padding: 10)
                    .padding(.leading, studio ? 10 : 12)
            }
            // Fill the space below the current source controls. Keep the
            // enclosing scroll view for taller USB setup and message panels.
            .frame(minHeight: studio ? 320 : mapHeight, maxHeight: studio ? .infinity : mapHeight)
            mapSummary
            if !studio || inputSource != .sdr {
                DisclosureGroup(inputSource == .sdr ? "Antenna and reception guide" : inputSource == .kenwoodBluetooth ? "Bluetooth radio setup" : "USB radio setup") {
                    Text(setupGuide)
                        .font(.callout).foregroundStyle(.secondary).padding(.top, 7)
                }
                .studioMapPanel(studio)
            }
        }
        .padding(studio ? 14 : 18)
    }

    private var mapSubtitle: String {
        if inputSource == .sdr { return "144.390 MHz · North American VHF packet radio" }
        if inputSource == .kenwoodBluetooth {
            return "Kenwood Bluetooth · Direct · \(bluetoothLink.transmitEnabled ? "Reviewed beacons enabled" : "Receive only")"
        }
        if otherWindowOwnsSerial { return "USB packet radio · connection owned by the other APRS window" }
        return serialInput.packetConnection?.summary ?? (allowKISSTransmit ? "USB packet radio · KISS transmit enabled" : "USB packet radio · receive only")
    }

    private var otherMaps: some View {
        Group {
            Button(window == .kenwood ? "Local APRS" : "Kenwood APRS") { openWindow(id: window == .kenwood ? "aprs-map" : "kenwood-aprs") }
            Button("Radtel APRS") { openWindow(id: "radtel-aprs") }
            Button("APRS-IS") { openWindow(id: "aprs-is-map") }
        }
    }

    private func header(narrow: Bool) -> some View {
        let arrangement = narrow && window == .kenwood && inputSource != .kenwoodBluetooth
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout())
        return arrangement {
            if studio {
                let connecting = listening && inputSource != .sdr &&
                    (inputSource == .kenwoodBluetooth ? !bluetoothLink.radioConnected : !serialInput.isConnected)
                StudioMapTitle(title: window == .kenwood ? "Kenwood APRS Map" : "Local APRS Map", symbol: "antenna.radiowaves.left.and.right",
                               subtitle: mapSubtitle, status: sample ? "Preview" : connecting ? "Connecting" : listening ? "Listening" : "Idle",
                               active: listening && !connecting)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Label(window == .kenwood ? "Kenwood APRS Map" : "Local APRS Map", systemImage: "antenna.radiowaves.left.and.right").font(.title2.bold())
                    Text(mapSubtitle).foregroundStyle(.secondary)
                }
            }
            headerActions
        }
    }

    private var headerActions: some View {
        HStack {
            Spacer(minLength: 0)
            if studio {
                Menu("Other Maps", systemImage: "map") { otherMaps }
                    .fixedSize()
                    .help(window == .kenwood ? "Open Local APRS, Radtel APRS or APRS-IS" : "Open Kenwood APRS, Radtel APRS or APRS-IS")
            } else {
                otherMaps
            }
            Button("Load Sample Packets", action: loadSamples).disabled(listening || setupBusy)
            // Bluetooth already owns Refresh, Connect and Disconnect in its
            // section, including the ability to stop an in-progress scan.
            if !studio || inputSource != .kenwoodBluetooth {
                Button(listening ? (window == .kenwood ? "Stop Kenwood" : "Stop Listening") : inputSource == .kenwoodBluetooth ? "Refresh Paired Kenwoods" : "Start Listening",
                       systemImage: listening ? "stop.fill" : "dot.radiowaves.left.and.right") {
                    if listening { stop() }
                    else if inputSource == .kenwoodBluetooth { bluetooth.scan() }
                    else if inputSource == .sdr {
                        let input = antenna
                        receiverChoice.run(on: device, session: session) { id in start(receiverID: id, antenna: input) }
                    } else {
                        startSerial()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(setupBusy || (!listening && !canStart))
                .help(listening ? "Stop this APRS input." : startBlocker ?? "Connect the selected APRS input.")
            }
        }
    }

    private func sourceControls(narrow: Bool) -> some View {
        let arrangement = narrow && (inputSource == .sdr || window == .kenwood)
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 14))
        return VStack(alignment: .leading, spacing: studio ? 7 : 12) {
            arrangement {
                MacAPRSSourcePicker(input: $inputSource, isKenwoodPort: selectedSerialPort?.isKenwood,
                    disabled: selectionBusy, activeUSB: serialInput.isRunning ? serialInput.activity?.source : nil,
                    activeUSBIsKenwood: serialInput.isKenwoodSession,
                    bluetoothActive: bluetooth.active, didSelect: selectionChanged, sources: window.sources)
                if inputSource == .sdr {
                    let assigned = session.assignedReceiver(for: .aprs)
                    HStack(spacing: 14) {
                        ServiceReceiverPicker(session: session, choice: $receiverChoice, assigned: assigned)
                        if receiverChoice.showsSDRplayInput(in: session, assigned: assigned, candidate: device) {
                            SDRplayAntennaPicker(antenna: $antenna).disabled(listening)
                        }
                    }
                } else if inputSource != .kenwoodBluetooth, selectedSerialPort?.supportsKenwoodSetup == true {
                    KenwoodBatteryIndicator(portID: serialPortID)
                }
            }
            if inputSource != .sdr {
                DisclosureGroup("Connection health") {
                    if inputSource == .kenwoodBluetooth {
                        APRSConnectionHealthView { bluetoothLink.connectionHealth }
                    } else if otherWindowOwnsSerial {
                        Text("The other APRS window owns the USB connection. Open that window to view its connection health.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        APRSConnectionHealthView { serialInput.connectionHealth(inbox: inbox) }
                    }
                }
                DisclosureGroup("Packet setup summary") {
                    if inputSource == .kenwoodBluetooth {
                        APRSSetupSummaryView { bluetoothLink.packetSetupSummary }
                    } else if otherWindowOwnsSerial {
                        Text("The other APRS window owns the USB connection and its verified settings.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        APRSSetupSummaryView { serialInput.packetSetupSummary(callsign: stationCallsign, path: transmitPath) }
                    }
                }
            }
            if inputSource == .sdr, let receiver = session.assignedReceiver(for: .aprs) ?? device {
                ServiceReceiverGainControls(session: session, band: .aprs, receiver: receiver,
                    tunerFrequency: APRSDecoder.frequency + ReceiverMode.amateurFM.tunerOffset, antenna: antenna,
                    gain: Binding(get: { session.aprsGain(for: receiver) }, set: { session.setAPRSGain($0, for: receiver) }))
            }
            if inputSource == .kenwoodBluetooth {
                MacKenwoodBluetoothConnectionControls(service: bluetooth, isLocalMap: true)
            } else if inputSource != .sdr {
                serialControls
                if selectedSerialPort?.supportsKenwoodSetup == true {
                    HStack {
                        Button("Configure radio for \(inputSource == .kiss ? "KISS" : "APRS")…") { offerKenwoodConfiguration() }
                            .disabled(serialInput.isRunning || setupBusy)
                        Text("Reads settings and previews changes before applying.").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if let status = displayedStatus {
                Text(status).font(.callout).foregroundStyle(statusIsWarning ? Color.orange : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if inputSource != .sdr, inputSource != .kenwoodBluetooth, selectedSerialPort?.supportsKenwoodSetup == true {
                KenwoodControlRecoveryView()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var mapToolbar: some View {
        VStack(alignment: .leading, spacing: studio ? 7 : 12) {
            mapActions
            if window == .kenwood {
                MacAPRSISOverlayControls(isOn: $showAPRSIS, overlay: internetOverlay, sample: sample)
            }
            APRSMapFilterControls(filter: $mapFilter)
            APRSMapNavigationControls(navigation: $mapNavigation, camera: $camera,
                selection: $selection, targets: mapTargets, visibleRegion: mapVisibleRegion)
            if let submitted {
                APRSSubmittedBeaconSummary(beacon: submitted, showOnMap: {
                    selection = submitted.id
                    camera = .region(.init(center: coordinate(submitted.position), latitudinalMeters: 30_000, longitudinalMeters: 30_000))
                })
            }
            if sample { Text("Tools show saved reception; samples are preview-only.").font(.caption).foregroundStyle(.secondary) }
        }
    }

    private var activityPanel: some View {
        VStack(alignment: .leading, spacing: 9) {
            Picker("Activity", selection: Binding(get: { selectedPanel }, set: { panel = $0 })) {
                ForEach(inputSource.activityPanels) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(setupBusy)
            if ownsSerial, beacon.isAutomatic {
                HStack {
                    Label("Auto beacon · every \(beacon.intervalMinutes ?? 0) min", systemImage: "repeat")
                    Spacer()
                    Button("Stop", action: { beacon.stop() })
                }
                .font(.caption)
            }
            if otherWindowOwnsSerial, inputSource != .sdr, inputSource != .kenwoodBluetooth {
                ContentUnavailableView("USB packet service in use", systemImage: "cable.connector",
                    description: Text("The other APRS window owns this USB service. Its messages, beacons and setup controls stay in that window."))
            } else {
                switch selectedPanel {
                case .messages:
                    if inputSource == .kenwoodBluetooth {
                        APRSDirectMessagesView(link: bluetoothLink, recipient: $bluetoothRecipient)
                            .formStyle(.grouped)
                    } else {
                        ScrollView {
                            APRSMessageView(inbox: inputSource == .sdr ? sdrTools.inbox : inbox, callsign: $stationCallsign, path: $transmitPath,
                                            source: inputSource, settingsLocked: stationSettingsLocked,
                                            transmitBlocker: transmitBlocker, send: packetSender, connection: inputSource == .sdr ? nil : serialInput.packetConnection,
                                            transmitRoute: inputSource == .sdr ? nil : serialInput.transmitRoute(callsign: stationCallsign, path: transmitPath), initialRecipient: messageRecipient,
                                            conversationScope: .input(inputSource,
                                                route: inputSource == .sdr ? nil : serialInput.transmitRoute(callsign: stationCallsign, path: transmitPath),
                                                kenwoodConnection: window == .kenwood))
                                .padding(.trailing, 4)
                        }
                    }
                case .beacon:
                    if inputSource == .kenwoodBluetooth {
                        MacKenwoodBluetoothBeaconView(link: bluetoothLink)
                    } else {
                        APRSBeaconView(beacon: beacon, callsign: $stationCallsign, path: $transmitPath,
                                       settingsLocked: stationSettingsLocked, transmitBlocker: transmitBlocker, send: packetSender,
                                       connection: serialInput.packetConnection, transmitRoute: serialInput.transmitRoute(callsign: stationCallsign, path: transmitPath),
                                       readRadioGPS: selectedSerialPort?.supportsKenwoodSetup == true ? { await readBeaconGPS() } : nil,
                                       transmissionID: { ownsSerial && inputSource == .kiss && serialInput.canTransmit ? serialInput.transmissionIdentity : nil },
                                       positionSend: ownsSerial ? serialInput.positionBeaconSender() : nil,
                                       radioGPSStatus: kenwoodGPS.status,
                                       historyStore: session.kenwoodRemoteAPRS.sentHistory(portID: serialPortID,
                                           source: inputSource, isKenwood: window == .kenwood))
                    }
                case .packets:
                    if let selection, let station = mapped.first(where: { $0.id == selection }) {
                        if studio {
                            StudioMapDetails { details(station) }
                        } else {
                            details(station)
                        }
                    }
                    if studio {
                        StudioMapListHeader(title: "Recent Packets", count: recent.count, symbol: "waveform.path")
                    } else {
                        Text("Recent Packets").font(.headline)
                    }
                    List(APRSPacketGroup.grouped(recent)) { group in
                        let packet = group.packet
                        VStack(alignment: .leading, spacing: 6) {
                            Button { selection = APRSMapSelection.toggled(current: selection, selecting: packet.station) } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 8) {
                                        APRSActivitySymbol(symbol: APRSActivitySymbolSource.symbol(for: packet), packet: true)
                                        Text(packet.station).font(.callout.weight(.semibold))
                                    }
                                    APRSReceiveGroupLabel(group: group)
                                    Text(packet.body).font(.caption.monospaced()).lineLimit(2)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            APRSInspectReceptionButton {
                                reception = .init(packet: packet, recent: recent, isSample: sample)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        .listRowBackground(studio && selection == packet.station ? StudioDeskColors.accent.opacity(0.15) : nil)
                    }
                    .scrollContentBackground(studio ? .hidden : .automatic)
                    .overlay {
                        if recent.isEmpty {
                            ContentUnavailableView("No Packets Yet", systemImage: "dot.radiowaves.left.and.right",
                                                   description: Text("Listen for nearby amateur radio stations."))
                        }
                    }
                }
            }
        }
    }

    private var mapSummary: some View {
        HStack(spacing: studio ? 16 : nil) {
            if studio {
                let positionCount = mapped.count
                StudioMapMetric(title: "stations", value: stations.count, symbol: "antenna.radiowaves.left.and.right")
                StudioMapMetric(title: "mapped", value: min(positionCount, 350), symbol: "mappin.and.ellipse")
                if positionCount > 350 { Text("of \(positionCount) matching positions") }
                if submitted != nil { Text("Submitted beacon") }
                if sample { Text("Sample packets").foregroundStyle(.orange) }
            } else {
                Text("\(stations.count) radio stations · \(min(mapped.count, 350)) of \(mapped.count) received positions shown\(overlayVisible ? " · APRS-IS overlay" : "")\(submitted == nil ? "" : " + submitted beacon")").monospacedDigit()
            }
            Spacer()
            if studio && inputSource == .sdr {
                StudioMapGuide { Text(setupGuide) }
            }
        }
        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
    }

    private var mapActions: some View {
        let packetCount = inputSource == .kenwoodBluetooth ? bluetoothLink.packetCount
            : inputSource == .sdr ? sdrTools.packetCount : serialInput.packetCount
        let setupDisabled = inputSource == .kenwoodBluetooth
            ? bluetooth.ending || bluetoothLink.stopping || bluetoothLink.sending
            : otherWindowOwnsSerial || setupBusy || selectedSerialPort?.supportsKenwoodSetup != true
        return APRSMapActionsView(summary: studio && sample ? "\(recent.count) sample packets · \(stations.count) stations"
                : otherWindowOwnsSerial && inputSource != .sdr && inputSource != .kenwoodBluetooth
                ? "Saved USB history · \(stations.count) retained stations"
                : "\(packetCount) packets · \(stations.count) retained stations",
                showsSetup: inputSource != .sdr,
                setupDisabled: setupDisabled,
                openTools: {
                    if inputSource == .kenwoodBluetooth { showBluetoothTools = true }
                    else { localToolsSource = inputSource; localToolsPanel = .history; localToolsStation = nil; showLocalTools = true }
                }, openSetup: {
                    if inputSource == .kenwoodBluetooth { showBluetoothSetup = true }
                    else { setupTarget = nil; kenwoodSetup.useManualSetup(); showKenwoodSetup = true }
                }, openDiagnostics: {
                    MacDiagnosticsContext.shared.selectTarget(inputSource == .kenwoodBluetooth ? "kenwood-bluetooth"
                        : inputSource == .sdr ? device.map { "sdr:\($0.id)" } : "kenwood-usb:\(serialPortID)")
                    openWindow(id: "radio-diagnostics")
                })
    }

    private var serialControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 12) {
                Picker("Port", selection: Binding(get: { serialPortID }, set: { port in
                    serialPortID = port
                    offerKenwoodConfiguration()
                })) {
                    Text("Select a USB radio").tag("")
                    if !serialPortID.isEmpty, !serialPorts.contains(where: { $0.id == serialPortID }) {
                        Text("Saved USB connection (unavailable)").tag(serialPortID)
                    }
                    ForEach(serialPorts) { port in
                        Text("\(port.name) · \(URL(fileURLWithPath: port.path).lastPathComponent)").tag(port.id)
                    }
                }
                .disabled(serialInput.isRunning || setupBusy)
                Picker("Baud", selection: $serialBaud) {
                    ForEach([9_600, 19_200, 38_400, 57_600, 115_200], id: \.self) { rate in
                        Text(String(rate)).tag(rate)
                    }
                }
                .frame(width: 150)
                .disabled(serialInput.isRunning || setupBusy)
                Button("Refresh Ports", action: refreshSerialPorts).disabled(serialInput.isRunning || setupBusy)
            }
            HStack(spacing: 14) {
                Label("SDR receivers stay available", systemImage: "radio")
                if listening {
                    Label(serialInput.isConnected ? "Connected" : "Reconnecting",
                          systemImage: serialInput.isConnected ? "cable.connector" : "arrow.clockwise")
                }
                if ownsSerial {
                    Text("\(serialInput.packetCount) packets").monospacedDigit()
                    if let time = serialInput.lastPacketAt {
                        Text("Last packet \(time.formatted(date: .omitted, time: .standard))")
                    }
                }
                if ownsSerial, serialInput.transmitEnabled { Text("\(serialInput.transmittedPackets) to TNC").monospacedDigit() }
            }
            .font(.caption).foregroundStyle(.secondary)
            if ownsSerial, let connection = serialInput.packetConnection { APRSPacketConnectionView(connection: connection) }
            if selectedSerialPort?.supportsKenwoodSetup == true {
                KenwoodBandStatusView(portID: serialPortID)
            }
            if inputSource == .kiss {
                HStack(spacing: 14) {
                    Toggle("Enable APRS transmit", isOn: $allowKISSTransmit)
                    Toggle("Auto-ack messages to my callsign", isOn: $acknowledgeMessages)
                        .disabled(!allowKISSTransmit)
                }
                .font(.callout).disabled(serialInput.isRunning || setupBusy)
                if allowKISSTransmit {
                    Text("Configure your callsign and path in Messages or Beacon before starting. Enables RF messages, acknowledgements and beacons. Automatic beaconing requires its own Start button on Beacon.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var setupGuide: String {
        switch inputSource {
        case .sdr:
            "Use a vertically polarized 2-meter antenna. Your attic VHF antenna is a good first test if it covers 144 MHz. A station can send its position and weather readings in separate packets."
        case .kenwood:
            "TH-D74: use Configure radio for APRS to read the radio and review the mode, 1200 bps and 144.390 MHz settings before applying them. Kenwood Setup remains available for manual adjustments. Select VFO on the handheld first if a frequency change is needed. Set Menu 980 to COM + AF/IF Output, Menu 982 (PC Output APRS) to USB, and Menu 580 (PC Output) to Raw Packets on the handheld. For the TH-D74 USB connection, leave Baud at 9600."
        case .kiss:
            "TH-D74: use Configure radio for KISS to read and preview settings for local North American APRS, then Apply to Radio. Kenwood Setup remains available for manual adjustments. Select VFO first if the data-band frequency needs changing. Set Menu 980 to COM + AF/IF Output and Menu 983 (KISS TNC) to USB on the handheld. KISS is receive-only unless Enable APRS transmit is selected before starting. Messages, acknowledgements and beacons use KISS; start automatic beaconing separately on the Beacon tab. The inbox also works with Kenwood APRS output and SDR reception. Normal GPS/APRS PC output is suspended in KISS mode. Other USB KISS TNCs must already be in KISS mode; choose their configured serial baud rate."
        case .kenwoodBluetooth:
            "Pair the TH-D74 directly with the Mac in System Settings → Bluetooth. Power off B.B. Link so it does not hold the radio's Bluetooth connection. Keep Menu 983 (KISS) on Bluetooth. Refresh paired radios and explicitly connect here or in Receiver Desk; both windows share one native RFCOMM connection. Select KISS 12/96 on the handheld before connecting; Read Packet Settings verifies tuning and returns to KISS. Packet Setup applies reviewed FM VFO presets, including Call/memory-to-VFO with recovery. There is no audio or I/Q on this packet connection. Closing a window keeps reception running; Stop, link loss, Mac sleep or quitting ends it without automatic reconnect or packet retries."
        case .radtel: RadtelAPRS.setupGuide
        }
    }

    private func refreshSerialPorts() {
        serialInput.refreshPorts()
        if serialPortID.isEmpty {
            if inputSource == .kiss, kissRadioSource.isEmpty {
                serialPortID = (serialInput.ports.first(where: \.isKenwood) ?? serialInput.ports.first)?.id ?? ""
            } else { serialPortID = serialPorts.first?.id ?? "" }
        }
        rememberSerialPort()
    }

    private func followActiveUSBSelection() {
        if ownsSerial, let activity = serialInput.activity {
            if window == .kenwood {
                kissRadioSource = MacAPRSRadioSource.kenwood.rawValue
                inputSource = activity.source
            }
            serialPortID = serialInput.activePortID ?? serialPortID
        }
    }

    private func rememberSerialPort() {
        guard let port = selectedSerialPort else { return }
        if port.isKenwood { kenwoodSerialPortID = port.id }
        else { otherSerialPortID = port.id }
    }

    private func selectSerialPortForRadio() {
        guard inputSource == .kiss || inputSource == .kenwood, !serialInput.isRunning else { return }
        if serialPorts.contains(where: { $0.id == serialPortID }) { rememberSerialPort(); return }
        let saved = radioSource == .kenwood ? kenwoodSerialPortID : otherSerialPortID
        // Preserve a disconnected saved port instead of silently choosing another radio.
        if !saved.isEmpty { serialPortID = saved }
        else if selectedSerialPort != nil || serialPortID.isEmpty { serialPortID = serialPorts.first?.id ?? "" }
    }

    private func selectionChanged() {
        guard !serialInput.isRunning, !bluetooth.active, !setupBusy else { return }
        allowKISSTransmit = false
        bluetoothLink.setBeaconAccess(false)
        bluetoothLink.navigation.stop("APRS connection selection changed; movement session stopped.")
        beacon.stop(reason: "APRS connection selection changed; review beaconing again.")
        inbox.cancelPending(); configurationError = nil; sample = false
        if inputSource == .kiss || inputSource == .kenwood {
            serialInput.refreshPorts()
            selectSerialPortForRadio()
        }
        panel = selectedPanel
    }

    private func startSerial() {
        configurationError = nil
        if inputSource == .kiss && allowKISSTransmit {
            do {
                _ = try APRSAddress(stationCallsign)
                _ = try APRSOutboundPacket.route(transmitPath)
            } catch {
                configurationError = "Configure Messages or Beacon first: \(error.localizedDescription)"
                panel = .messages
                return
            }
        }
        session.kenwoodRemoteAPRS.start(portID: serialPortID, source: inputSource, baud: serialBaud,
                                      allowTransmit: allowKISSTransmit, acknowledge: acknowledgeMessages)
        if serialInput.isRunning {
            if sample { clear() }
            sample = false
        } else {
            run = nil
        }
    }

    private func performKenwoodSetup(apply: Bool) async {
        guard !otherWindowOwnsSerial, !setupBusy, selectedSerialPort?.supportsKenwoodSetup == true else { return }
        setupBusy = true
        defer { setupBusy = false }
        beacon.stop(reason: "Beaconing stopped for radio setup. Start it again when ready.")
        let resumeReception = serialInput.isRunning
        run = nil
        allowKISSTransmit = false
        inbox.cancelPending(reason: "Kenwood setup paused reception; outstanding transmissions were cancelled.")
        // This releases only the USB packet connection, never either RadioSession SDR.
        await serialInput.stopAndWait()
        guard let result = await kenwoodSetup.execute(portID: serialPortID, baud: serialBaud, apply: apply) else {
            serialInput.rememberFrequency(nil, for: serialPortID)
            // Ownership/data-mode blockers are live state, not persistent
            // connection failures. Do not freeze one after it has cleared.
            configurationError = kenwoodSetup.blockedByOwnership ? nil : kenwoodSetup.status
            return
        }
        configurationError = nil
        rememberRadioFrequency(result)
        // A guided read previews the user's chosen source without replacing it with the old mode.
        if apply || resumeReception {
            if result.mode == .kiss, result.kissOnUSB { inputSource = .kiss }
            else if result.mode == .aprs { inputSource = .kenwood }
        }
        if resumeReception && (result.mode == .aprs || (result.mode == .kiss && result.kissOnUSB)) { startSerial() }
    }

    private func offerKenwoodConfiguration() {
        guard inputSource != .sdr, inputSource != .kenwoodBluetooth, selectedSerialPort?.supportsKenwoodSetup == true,
              !serialInput.isRunning, !setupBusy else { return }
        kenwoodSetup.reset()
        setupTarget = inputSource == .kiss ? .kiss : .aprs
        showKenwoodSetup = true
    }

    private func readBeaconGPS() async -> KenwoodGPSFix? {
        guard !otherWindowOwnsSerial, !setupBusy, selectedSerialPort?.supportsKenwoodSetup == true else { return nil }
        setupBusy = true
        defer { setupBusy = false }
        beacon.stop(reason: "Beaconing stopped while reading radio GPS. Review the new position before starting it again.")
        let resumeReception = serialInput.isRunning
        let source = inputSource
        run = nil
        inbox.cancelPending(reason: "Reading radio GPS; outstanding transmissions were cancelled.")
        await serialInput.stopAndWait()
        guard let result = await kenwoodGPS.read(portID: serialPortID, baud: serialBaud) else {
            serialInput.rememberFrequency(nil, for: serialPortID)
            configurationError = kenwoodGPS.status
            return nil
        }
        configurationError = nil
        rememberRadioFrequency(result.settings)
        // Preserve the user's existing transmit opt-in, but never replay pending packets.
        // A GPS read restores the radio's original mode rather than applying a new setup.
        if resumeReception && ((source == .kiss && result.settings.mode == .kiss && result.settings.kissOnUSB)
                               || (source == .kenwood && result.settings.mode == .aprs)) { startSerial() }
        return result.fix
    }

    private func rememberRadioFrequency(_ settings: KenwoodSettings) {
        let readback = settings.bands[settings.band]?.frequency.map {
            APRSRadioFrequency(hertz: $0, bandLabel: settings.band.label, readAt: .now)
        }
        serialInput.rememberFrequency(readback, for: serialPortID)
    }

    private func stop() {
        if inputSource == .sdr {
            sdrTools.inbox.cancelPending(); run = nil; session.stopAPRSListening(); return
        }
        if inputSource == .kenwoodBluetooth { bluetooth.stop(); return }
        guard ownsSerial else { return }
        beacon.stop(reason: "Beaconing stopped with APRS reception.")
        inbox.cancelPending()
        run = nil
        session.kenwoodRemoteAPRS.stop()
    }

    private var map: some View {
        APRSOfflineMapContainer(camera: $camera, selection: $selection,
            items: offlineMapItems,
            onUserGesture: { mapNavigation.followingID = nil; mapLocation.cancel() },
            onVisibleRegionChange: { mapVisibleRegion = $0 }) {
            Map(position: $camera) {
                if let submitted {
                    Annotation(submitted.label, coordinate: coordinate(submitted.position)) {
                        APRSMapSelectionButton(selection: $selection, id: submitted.id, title: submitted.label) {
                            APRSSubmittedBeaconMapIcon(beacon: submitted, isSelected: selection == submitted.id)
                                .opacity(mapFilter.isOld(positionAt: submitted.submittedAt, at: .now) ? 0.35 : 1)
                        }
                    }.annotationTitles(.hidden)
                }
                ForEach(mapped.prefix(350), id: \.packet.station) { station in
                    if station.trail.count > 1 {
                        MapPolyline(coordinates: station.trail.map { coordinate($0.position) })
                            .stroke(.cyan.opacity(mapFilter.isOld(station, at: mapDate) ? 0.2 : 0.65), lineWidth: 2)
                    }
                    if let location = station.position {
                        Annotation(station.packet.station, coordinate: coordinate(location)) {
                            APRSMapSelectionButton(selection: $selection, id: station.packet.station) {
                                MacAPRSOverlayMapIcon(station: station, isSelected: selection == station.packet.station)
                                    .opacity(mapFilter.isOld(station, at: mapDate) ? 0.35 : 1)
                            }
                        }.annotationTitles(.hidden)
                    }
                }
            }
            .onMapCameraChange(frequency: .onEnd) { context in
                mapVisibleRegion = context.region
                if camera.positionedByUser { mapNavigation.followingID = nil }
            }
            .mapStyle(.standard(pointsOfInterest: .excludingAll))
            .mapControls { MapCompass(); MapScaleView() }
        }
        .overlay(alignment: .bottomTrailing) {
            APRSMacMapControls(camera: $camera, navigation: $mapNavigation,
                visibleRegion: mapVisibleRegion, location: mapLocation)
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .topLeading) {
            if mapped.isEmpty && submitted == nil {
                Text(stations.isEmpty && !overlayVisible ? "Received coordinates appear on the map." : "No positions match the map filters.").font(.caption).padding(8)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6)).padding(8)
                    .allowsHitTesting(false)
            }
        }
    }

    private func details(_ station: APRSStationHistory.Station) -> some View {
        MacAPRSStationSelectionView(station: station,
            isFavorite: inputSource == .kenwoodBluetooth ? bluetoothLink.favorites.contains(station.id) : localTools.favorites.contains(station.id),
            actionsEnabled: !sample,
            showsMessage: inputSource != .sdr && stations[station.id] != nil,
            showsFavorite: stations[station.id] != nil,
            inspect: {
                reception = .init(packet: station.packet, recent: mapInspectionPackets, isSample: sample)
            }, toggleFavorite: {
                if inputSource == .kenwoodBluetooth { bluetoothLink.toggleFavorite(station.id) }
                else { localTools.toggleFavorite(station.id) }
            }, message: {
                guard stations[station.id] != nil else { return }
                if inputSource == .kenwoodBluetooth { bluetoothRecipient = station.packet.source }
                else { messageRecipient = station.packet.source }
                panel = .messages
            })
    }

    private func coordinate(_ position: APRSPosition) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: position.latitude, longitude: position.longitude)
    }

    private func start(receiverID: UInt32?, antenna: ReceiverAntenna) {
        guard session.startLocalSDRAPRS(receiverID: receiverID, antenna: antenna) else { return }
        if sample { clear() }
        sample = false
        run = UUID()
    }

    private func receive(_ packet: APRSPacket) {
        // Only the preview uses this transient history. Live inputs record in
        // their app-owned stores; samples never persist or notify.
        history.receive(packet)
        if packet.isObjectRemoval, selection == packet.station { selection = nil }
    }

    private func clear() {
        history = APRSStationHistory()
        resetMapNavigation()
    }

    private func resetMapNavigation() {
        selection = nil
        camera = .automatic
        mapNavigation = APRSMapNavigation()
    }

    private func loadSamples() {
        clear()
        sample = true
        for line in [
            "N0CALL>APRS,WIDE1-1:!3939.38N/10459.00W>Sample mobile position",
            "N0WX>APRS,K0DIGI*,WIDE2-1:!3941.50N/10452.75W_220/004g005t068h45",
            "N0TEST>APRS,WIDE1-1:!3944.70N/10505.50W-Sample fixed station"
        ] {
            if let packet = APRSPacket(tnc2: line) { receive(packet) }
        }
    }
}
