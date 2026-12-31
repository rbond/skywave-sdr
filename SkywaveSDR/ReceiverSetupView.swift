import Combine
import SwiftUI

/// Metadata discovery only: never connects a radio, opens serial control or captures audio.
@MainActor final class KenwoodSetupHardware: ObservableObject {
    @Published private(set) var ports: [SerialPacketPort] = []
    @Published private(set) var audio: [KenwoodAudioDevice] = []
    @Published private(set) var bluetooth: [KenwoodBluetoothPeer] = []
    private let serialDiscovery: () -> [SerialPacketPort]
    private let audioDiscovery: () -> [KenwoodAudioDevice]
    private let bluetoothDiscovery: @MainActor () -> [KenwoodBluetoothPeer]
    init(serialDiscovery: @escaping () -> [SerialPacketPort] = { SerialPacketPort.discover() },
         audioDiscovery: @escaping () -> [KenwoodAudioDevice] = { KenwoodAudioDevice.discover() },
         bluetoothDiscovery: @escaping @MainActor () -> [KenwoodBluetoothPeer] = { (try? NativeKenwoodRFCOMMDriver().pairedRadios()) ?? [] }) {
        self.serialDiscovery = serialDiscovery; self.audioDiscovery = audioDiscovery
        self.bluetoothDiscovery = bluetoothDiscovery
    }
    func refresh(includeBluetooth: Bool = true) {
        ports = serialDiscovery().filter(\.supportsKenwoodSetup)
        audio = audioDiscovery()
        bluetooth = includeBluetooth ? bluetoothDiscovery() : []
    }
}

struct ReceiverSetupView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    private let refreshFerrite: @MainActor () -> Void
    @ObservedObject var session: RadioSession
    @ObservedObject private var externalTelemetry: ExternalReceiverTelemetry
    @StateObject private var kenwoodHardware: KenwoodSetupHardware
    @StateObject private var kenwoodSetup: KenwoodSetupModel
    @ObservedObject private var kenwoodUse = KenwoodUseMonitor.shared
    @ObservedObject private var ferrite: FerriteRadioHub
    @State private var configurationsPort: SerialPacketPort?
    @AppStorage("ReceiverSetupSource") private var source = ReceiverDeskSource.sdr
    @AppStorage("ReceiverSetupKenwoodPort") private var kenwoodPortID = ""
    @State private var setupPort: SerialPacketPort?
    @State private var inspectedSDRID: UInt32?
    @State private var inspectingBluetooth = false

    init(session: RadioSession, kenwoodHardware: KenwoodSetupHardware? = nil, kenwoodSetup: KenwoodSetupModel? = nil,
         ferrite: FerriteRadioHub? = nil, refreshFerrite: @escaping @MainActor () -> Void = { FerriteMacDiscovery.refresh() }) {
        self.ferrite = ferrite ?? .shared
        self.refreshFerrite = refreshFerrite
        self.session = session
        self._externalTelemetry = ObservedObject(wrappedValue: session.externalReceiverTelemetry)
        _kenwoodHardware = StateObject(wrappedValue: kenwoodHardware ?? KenwoodSetupHardware())
        _kenwoodSetup = StateObject(wrappedValue: kenwoodSetup ?? KenwoodSetupModel())
    }
    private var usesKenwood: Bool { source == .kenwood }
    private var supportRadios: [RadioSetupRadio] {
        if source == .radtel { return [.radtel] }
        if usesKenwood { return [.kenwood] }
        guard let device = inspectedSDR else { return [.rtlSDR, .sdrplay] }
        return [device.family == .sdrplay ? .sdrplay : .rtlSDR]
    }
    private var inspectedSDR: RadioDevice? {
        receiver.devices.first { $0.id == inspectedSDRID } ?? receiver.devices.first { $0.id == session.selectedDevice } ?? receiver.devices.first
    }
    private var inspectedStream: RadioSnapshot? { inspectedSDR.flatMap { session.snapshot(forReceiver: $0.id) } }
    private var inspectedExternal: ExternalReceiverReservation? {
        inspectedSDR.flatMap { device in session.externalReceiverReservations.first { $0.device.id == device.id } }
    }
    private var canUseInspectedReceiver: Bool {
        guard let device = inspectedSDR, !session.scanning, !session.listeningBusy else { return false }
        return device.id == session.selectedDevice || !receiver.running
    }
    private var kenwoodPort: SerialPacketPort? { kenwoodHardware.ports.first { $0.id == kenwoodPortID } }
    private var currentKenwoodUse: KenwoodPortUse? { kenwoodUse.use(for: kenwoodPortID) }
    private var canConfigureKenwood: Bool { kenwoodPort != nil && kenwoodUse.startBlocker(for: kenwoodPortID) == nil && !kenwoodSetup.isBusy }
    @State private var receiver = RadioSnapshot()
    @State private var discoveredRTLReceiverCount = 0
    @State private var checking = false
    @State private var lastDiscovery = Date.distantPast
    @State private var showDemo = false
    @Environment(\.openWindow) private var openWindow

    private var sweeping: Bool { session.activeBand == .fullFM && session.assignedReceiver(for: .fullFM)?.id == inspectedSDR?.id }
    private var candidates: [SetupFMCandidate] {
        guard let sweep = session.fullFMSpectrum else { return [] }
        return SetupFMCandidate.from(sweep)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: studio ? 12 : 18) {
                HStack {
                    if studio {
                        StudioToolHeading(title: "Receiver Setup", symbol: "cable.connector",
                                          subtitle: "Inspect a connection or open a radio feature.")
                    } else {
                        Label("Receiver Setup", systemImage: "cable.connector").font(.largeTitle.bold())
                    }
                    Spacer()
                    Button("Diagnostics & Support…", systemImage: "stethoscope") {
                        MacDiagnosticsContext.shared.selectTarget(source == .radtel ? ferrite.diagnosticTargets.first?.id : usesKenwood
                            ? inspectingBluetooth ? "kenwood-bluetooth" : kenwoodPortID.isEmpty ? "kenwood-usb" : "kenwood-usb:\(kenwoodPortID)"
                            : inspectedSDR.map { "sdr:\($0.id)" })
                        openWindow(id: "radio-diagnostics")
                    }
                }
                .studioToolPanel(studio, padding: 12)
                if studio {
                    studioInventory
                } else {
                    Text("Connect your receiver and choose how you want to use it.")
                        .foregroundStyle(.secondary)
                    receiverOverview
                }
                if source == .radtel {
                    FerriteRadioPanel(hub: ferrite, refreshUSB: { refreshFerrite() }, openAPRS: { radioID in
                        UserDefaults.standard.set(radioID.uuidString, forKey: "radtelAPRSRadioID")
                        openWindow(id: "radtel-aprs")
                    })
                    RadtelSetupFeaturesView { openWindow(id: $0) }
                } else {
                    hardware.groupBoxStyle(StudioRadioSectionStyle(studio: studio))
                    if usesKenwood { kenwoodFeatures.groupBoxStyle(StudioRadioSectionStyle(studio: studio)) }
                    else {
                        findStation.groupBoxStyle(StudioRadioSectionStyle(studio: studio))
                        sdrFeatures.groupBoxStyle(StudioRadioSectionStyle(studio: studio))
                    }
                }
                RadioConnectionsSetupView(registry: session.registry, ferrite: ferrite)
                DisclosureGroup("Try a demo without hardware", isExpanded: $showDemo) {
                    if showDemo { ReceiverDemoView() }
                }
                .studioToolPanel(studio, padding: 12)
                ReceiverSupportView(radios: supportRadios)
                    .id(supportRadios)
                    .studioToolPanel(studio, padding: 12)
            }
            .padding(studio ? 16 : 24)
        }
        .frame(minWidth: 690, minHeight: 590)
        .task {
            receiver = session.radio.snapshot()
            discoveredRTLReceiverCount = receiver.devices.filter { $0.family == .rtlSDR }.count
            receiver.devices = session.receiverDevices
            inspectedSDRID = session.selectedDevice
            refreshKenwood()
            refreshFerrite()
            if session.kenwoodBluetoothActivity != nil {
                if usesKenwood { inspectingBluetooth = true }
            } else if source != .radtel && receiver.devices.isEmpty && kenwoodHardware.ports.isEmpty && !kenwoodHardware.bluetooth.isEmpty {
                source = .kenwood; inspectingBluetooth = true
            } else if source != .radtel && receiver.devices.isEmpty && !kenwoodHardware.ports.isEmpty { source = .kenwood }
            if !receiver.running && receiver.devices.isEmpty { checkHardware() }
        }
        .sheet(item: $setupPort) { port in
            KenwoodSetupView(model: kenwoodSetup, port: port,
                operationInProgress: currentKenwoodUse != nil && !kenwoodSetup.isBusy,
                read: { _ = await kenwoodSetup.execute(portID: port.id, baud: 9_600, apply: false) },
                apply: { _ = await kenwoodSetup.execute(portID: port.id, baud: 9_600, apply: true) }, pausesReception: false)
        }
        .sheet(item: $configurationsPort) { RadioConfigurationsView(port: $0) }
        .onChange(of: kenwoodPortID) { _, _ in kenwoodSetup.reset() }
        .onDisappear { kenwoodSetup.cancel() }
        .onReceive(Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()) { _ in
            receiver = session.radio.snapshot()
            discoveredRTLReceiverCount = receiver.devices.filter { $0.family == .rtlSDR }.count
            receiver.devices = session.receiverDevices
            session.updateReceiverSelection(receiver.devices)
            if Date().timeIntervalSince(lastDiscovery) >= 3 {
                refreshKenwood()
                if !receiver.running, !session.scanning, receiver.devices.isEmpty { checkHardware() }
                else { lastDiscovery = .now }
            }
        }
        .studioToolWindow()
    }

    private var studioInventory: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                StudioSectionHeader(title: "Receiver availability", symbol: "antenna.radiowaves.left.and.right")
                Spacer()
                receiverPicker.labelsHidden().frame(maxWidth: 330)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 194), spacing: 8)], alignment: .leading, spacing: 8) {
                ForEach(receiver.devices) { device in
                    receiverTile("sdr:\(device.id)", title: device.name, symbol: "radio", detail: receiverRole(device))
                }
                ForEach(kenwoodHardware.ports) { port in
                    receiverTile("kenwood:\(port.id)", title: port.pickerName(in: kenwoodHardware.ports), symbol: "cable.connector",
                                 detail: kenwoodUse.use(for: port.id).map { "\($0.owner.rawValue) · \($0.phase.rawValue)" } ?? "USB detected")
                }
                if kenwoodHardware.ports.isEmpty {
                    receiverTile("kenwood:\(kenwoodPortID)", title: "Kenwood TH-D74", symbol: "cable.connector", detail: "USB not detected")
                }
                receiverTile("kenwood-bluetooth", title: "Kenwood Bluetooth", symbol: "antenna.radiowaves.left.and.right",
                             detail: session.kenwoodBluetoothActivity?.phase ?? (kenwoodHardware.bluetooth.isEmpty ? "No paired radio found" : "Paired"))
                receiverTile("ferrite", title: "Radtel RT-950 Pro", symbol: "dot.radiowaves.left.and.right", detail: "Ferrite · USB / Bluetooth")
            }
            .disabled(kenwoodSetup.isBusy || setupPort != nil)
            Text("Selecting a receiver here keeps active sessions on their current radios.")
                .font(.caption).foregroundStyle(StudioDeskColors.secondary)
        }
        .studioToolPanel(true, padding: 14)
    }

    private func receiverTile(_ id: String, title: String, symbol: String, detail: String) -> some View {
        let selected = inspection.wrappedValue == id
        return Button { inspection.wrappedValue = id } label: {
            HStack(spacing: 9) {
                Image(systemName: symbol).frame(width: 22)
                    .foregroundStyle(selected ? StudioDeskColors.highlight : StudioDeskColors.secondary)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.callout.weight(.semibold))
                    Text(detail).font(.caption).foregroundStyle(StudioDeskColors.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(StudioDeskColors.highlight) }
            }
            .padding(10).frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .background(selected ? StudioDeskColors.accent.opacity(0.13) : StudioDeskColors.workArea,
                        in: RoundedRectangle(cornerRadius: 9))
            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(selected ? StudioDeskColors.accent : StudioDeskColors.border) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("Inspect \(title) · \(detail)")
    }

    private var receiverOverview: some View {
        GroupBox("Receiver availability") {
            VStack(alignment: .leading, spacing: 9) {
                receiverPicker
                Text("Select any receiver to inspect its status. Active sessions keep their tuner assignments.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(receiver.devices) { device in
                    HStack { Text(device.name); Spacer(); Text(receiverRole(device)).foregroundStyle(.secondary) }
                        .font(.callout)
                }
                ForEach(kenwoodHardware.ports) { port in
                    HStack {
                        Text(port.pickerName(in: kenwoodHardware.ports))
                        Spacer()
                        Text(kenwoodUse.use(for: port.id).map { "\($0.owner.rawValue) · \($0.phase.rawValue)" } ?? "USB detected")
                            .foregroundStyle(.secondary)
                    }.font(.callout)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(5)
        }
    }

    private var hardware: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("1. Check your receiver", systemImage: "checkmark.circle").font(.headline)
                    Spacer()
                    Button("Check Again") { checkHardware() }
                        .disabled(checking || kenwoodSetup.isBusy)
                }
                if usesKenwood { kenwoodDetails }
                else if receiver.devices.isEmpty {
                    Text(checking ? "Looking for USB receivers…" : "No SDR receiver detected")
                        .font(.subheadline.weight(.medium))
                    Text("Plug in an RTL-SDR or SDRplay RSP2pro, then check again.")
                        .foregroundStyle(.secondary).font(.callout)
                } else {
                    if inspectedSDR?.family == .sdrplay && canUseInspectedReceiver {
                        Picker("Antenna input", selection: Binding(get: { session.selectedAntenna }, set: { input in
                            if prepareInspectedReceiver() { session.selectAntenna(input) }
                        })) {
                            ForEach(ReceiverAntenna.allCases, id: \.self) { Text($0.label).tag($0) }
                        }
                        .disabled(receiver.running || session.scanning)
                    }
                    if let activity = inspectedExternal?.activity {
                        Label(activity.state.label, systemImage: "circle.fill")
                            .foregroundStyle(activity.state.isReceiving ? Color.green : activity.state == .failed ? .red : .orange)
                        Text(activity.detail).font(.callout).foregroundStyle(.secondary)
                        if let frequency = activity.frequencies.first, activity.frequencies.count == 1 {
                            Text(String(format: "%.3f MHz", Double(frequency) / 1_000_000)).font(.callout.monospacedDigit())
                        }
                    } else if let stream = inspectedStream, stream.running {
                        Label(stream.receiving ? "Receiving" : "Starting", systemImage: "circle.fill")
                            .foregroundStyle(stream.receiving ? Color.green : .orange)
                        Text(String(format: "%.3f MHz · %@", Double(stream.tunedFrequency) / 1_000_000, stream.mode.rawValue))
                            .font(.callout.monospacedDigit())
                    } else {
                        Text(inspectedSDR.map { "\($0.name) · \(receiverRole($0))" } ?? "Receiver detected.")
                            .foregroundStyle(.secondary).font(.callout)
                    }
                }
                if !usesKenwood, let stream = inspectedStream { Text(stream.status).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(5)
        }
    }

    // The inventory and picker inspect the same connection. Tuning still requires
    // an explicit action and the availability checks in prepareInspectedReceiver().
    private var inspection: Binding<String> {
        Binding(
            get: { source == .radtel ? "ferrite" : usesKenwood ? (inspectingBluetooth ? "kenwood-bluetooth" : "kenwood:\(kenwoodPortID)") : "sdr:\(inspectedSDR?.id ?? session.selectedDevice)" },
            set: { value in
                if value == "ferrite" { source = .radtel }
                else if value == "kenwood-bluetooth" {
                    inspectingBluetooth = true; source = .kenwood
                } else if value.hasPrefix("kenwood:") {
                    kenwoodPortID = String(value.dropFirst(8)); inspectingBluetooth = false; source = .kenwood
                } else if value.hasPrefix("sdr:"), let id = UInt32(value.dropFirst(4)),
                          receiver.devices.contains(where: { $0.id == id }) {
                    inspectedSDRID = id
                    source = .sdr
                }
            })
    }

    private var receiverPicker: some View {
        Picker("Receiver", selection: inspection) {
                if receiver.devices.isEmpty { Text("SDR receiver · not detected").tag("sdr:\(session.selectedDevice)") }
                ForEach(receiver.devices) { device in
                    Text(device.name).tag("sdr:\(device.id)")
                }
                if kenwoodHardware.ports.isEmpty { Text("Kenwood TH-D74 · USB not detected").tag("kenwood:\(kenwoodPortID)") }
                else if kenwoodPort == nil { Text("Select Kenwood TH-D74").tag("kenwood:") }
                ForEach(kenwoodHardware.ports) { port in Text(port.pickerName(in: kenwoodHardware.ports)).tag("kenwood:\(port.id)") }
                Text("Kenwood TH-D74 · Bluetooth").tag("kenwood-bluetooth")
                Text("Radtel RT-950 Pro · Ferrite · USB / Bluetooth").tag("ferrite")
        }
        .disabled(kenwoodSetup.isBusy || setupPort != nil)
    }

    private var kenwoodDetails: some View {
        Group {
            if inspectingBluetooth { kenwoodBluetoothDetails }
            else { kenwoodUSBDetails }
        }
    }

    private var kenwoodBluetoothDetails: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let activity = session.kenwoodBluetoothActivity {
                Label("\(activity.name) · \(activity.phase)", systemImage: "antenna.radiowaves.left.and.right")
                    .foregroundStyle(activity.connected ? Color.green : Color.secondary)
                Text(activity.status).font(.callout)
                Text("\(activity.stations) stations · \(activity.packets) packets").font(.callout.monospacedDigit())
                if let settings = activity.settings {
                    Text("Last read · \(settings.model) · Band \(settings.band == 0 ? "A" : "B") · \(String(format: "%.3f MHz", Double(settings.selected.frequency) / 1_000_000))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if kenwoodHardware.bluetooth.isEmpty {
                Label("Pair the TH-D74 with this Mac", systemImage: "antenna.radiowaves.left.and.right")
                Text("Use System Settings → Bluetooth, then Check Again. A paired radio can connect directly using the Mac's built-in Bluetooth.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(kenwoodHardware.bluetooth, id: \.id) { radio in
                    Label("\(radio.name) · paired", systemImage: "antenna.radiowaves.left.and.right")
                }
                Text("Paired does not mean connected. Open Receiver Desk or Kenwood APRS Map to connect.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Power off B.B. Link for direct Mac use. Set Menu 983 to Bluetooth and select KISS 12/96. B.B. Link remains the iPhone connection.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("Open Receiver Desk") { openWindow(id: "receiver") }
                Button("Open APRS Map") {
                    session.selectKenwoodAPRSForDisplay(preferred: .kenwoodBluetooth)
                    openWindow(id: "kenwood-aprs")
                }
            }
            Text("Choose Kenwood Bluetooth in Receiver Desk, or Connection → Bluetooth in Kenwood APRS Map. APRS Setup reads and applies packet settings. Audio and full saved radio configurations use USB.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var kenwoodUSBDetails: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label(kenwoodPort == nil ? "USB serial not detected" : "USB serial detected", systemImage: "cable.connector")
                Spacer()
                KenwoodBatteryIndicator(portID: kenwoodPortID,
                    current: currentKenwoodUse?.owner != .dstarData && (currentKenwoodUse?.phase == .receiving || currentKenwoodUse?.phase == .connected))
            }
            if kenwoodHardware.audio.isEmpty {
                Text("Kenwood USB audio not detected. Set Menu 980 to COM + AF/IF Output for audio reception.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(kenwoodHardware.audio) { device in
                    Label("USB audio detected · \(device.pickerName(in: kenwoodHardware.audio)) · \(Int(device.sampleRate / 1_000)) kHz", systemImage: "waveform")
                        .font(.callout)
                }
            }
            Text("USB detection does not open the radio or verify reception. Serial control and audio are checked separately.")
                .font(.caption).foregroundStyle(.secondary)
            KenwoodBandStatusView(portID: kenwoodPortID, expanded: true)
            if let use = currentKenwoodUse {
                HStack {
                    Text("\(use.owner.rawValue)\(use.listeningBand.map { " · \($0.label)" } ?? "") · \(use.phase.rawValue)").font(.callout.weight(.medium))
                    Spacer()
                    if use.owner != .setup {
                        Button("Open \(use.owner.rawValue)") {
                            if use.owner.windowID == "kenwood-aprs" {
                                session.selectKenwoodAPRSForDisplay(preferred: use.owner == .bluetoothAPRS ? .kenwoodBluetooth : use.owner == .aprs ? .kenwood : .kiss)
                            }
                            openWindow(id: use.owner.windowID)
                        }
                    }
                }
                if use.owner != .setup {
                    Text("Stop that Kenwood session before reading or changing settings here. Both SDRs can keep running.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if currentKenwoodUse == nil, kenwoodUse.dataModeNeedsAcknowledgement {
                KenwoodControlRecoveryView()
            }
            if let activity = session.usbAPRSActivity, activity.kenwoodPortID == kenwoodPortID,
               let connection = activity.packetConnection { APRSPacketConnectionView(connection: connection) }
            if let settings = kenwoodSetup.settings {
                Text("Verified: \(settings.model) · Firmware \(settings.firmware ?? "not reported") · \(settings.mode.label) · \(settings.band.label) · Last read")
                    .font(.callout)
            }
            HStack {
                Button("Read Settings") {
                    Task { _ = await kenwoodSetup.execute(portID: kenwoodPortID, baud: 9_600, apply: false) }
                }.disabled(!canConfigureKenwood)
                Button("Configure Radio…") { setupPort = kenwoodPort }.disabled(!canConfigureKenwood)
                if kenwoodSetup.isBusy { ProgressView().controlSize(.small) }
            }
            HStack {
                Button("Save Current Radio Setup…") { configurationsPort = kenwoodPort }.disabled(kenwoodPort == nil)
                Button("Saved Radio Configurations…") { configurationsPort = kenwoodPort }.disabled(kenwoodPort == nil)
            }
            Text(kenwoodSetup.statusForDisplay(ownershipBlocker: kenwoodUse.startBlocker(for: kenwoodPortID)))
                .font(.caption).foregroundStyle(kenwoodSetup.failed ? Color.orange : Color.secondary)
        }
    }

    @ViewBuilder private var sdrFeatures: some View {
        if let device = inspectedSDR {
            let kind: SDRSetupReceiverKind = device.family == .sdrplay ? .sdrplay
                : device.name.hasPrefix(RTLReceiver.gpsBiasTProductName) ? .rtlSDRBlogV4 : .rtlSDR
            SDRSetupFeaturesView(receiverName: device.name, kind: kind,
                features: SDRSetupFeature.available(for: kind, rtlReceiverCount: discoveredRTLReceiverCount)) { feature in
                openWindow(id: feature.windowID)
            }
            .id(device.physicalIdentity)
        } else {
            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Label("3. Features for this receiver", systemImage: "radio").font(.headline)
                    Text("Connect and select an SDR above to see its compatible features.")
                        .font(.callout).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(5)
            }
        }
    }

    private var kenwoodFeatures: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                Label("2. Choose a Kenwood feature", systemImage: "radio").font(.headline)
                kenwoodFeature("Receiver Desk", detail: "Choose USB for Band A/B audio and tuning, or Kenwood Bluetooth for direct APRS packets and reviewed packet setup. The Mac uses built-in Bluetooth; B.B. Link stays on iPhone.", window: "receiver")
                kenwoodFeature("Kenwood APRS Map", detail: "Choose Connection → USB or Bluetooth. For Bluetooth, pair the TH-D74 and set Menu 983 → Bluetooth / KISS 12/96. USB mode offers KISS (Menu 983 → USB) or receive-only APRS output (Menu 982 → USB and 580 → Raw Packets).", window: "kenwood-aprs")
                kenwoodFeature("GNSS Lab", detail: "Choose Kenwood USB GPS or Kenwood Bluetooth GPS. For Bluetooth, stop APRS, leave KISS mode, enable GPS (400) and PC output (405), and set PC Output GPS (981) to Bluetooth. USB uses Menu 981 → USB. A position requires a GPS fix.", window: "gps-lab")
                kenwoodFeature("D-STAR Listening", detail: "Listen to decoded USB speaker audio, read both bands and apply verified DV tuning/squelch. Select DR and its repeater on the handheld. Audio Start leaves tuning alone.", window: "dstar-listening")
                kenwoodFeature("D-STAR Text/Data", detail: "Separate normal/fast digital-data stream, receive-only by default, with reviewed text/hex sends. Configure Menu 984 and the data mode on the handheld; APRS/KISS is separate.", window: "dstar-data")
                kenwoodFeature("Digital Modes", detail: "Choose Kenwood USB audio for FT8 and other supported audio decoders. Menu 980 → COM + AF/IF Output.", window: "ft-activity")
                kenwoodFeature("WSPR Map", detail: "Choose Kenwood USB audio to capture and decode WSPR. The two SDRs remain available.", window: "wspr")
                Text("Opening a feature leaves running sessions and radio settings alone. Use one Kenwood control session at a time across USB and Bluetooth. The radio uses battery or external DC power; USB carries control and audio, while Bluetooth carries APRS packets and packet setup.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(5)
        }
    }
    private func kenwoodFeature(_ title: String, detail: String, window: String) -> some View {
        ReceiverSetupFeatureRow(title: title, detail: detail, window: window) {
            if window == "kenwood-aprs" {
                session.selectKenwoodAPRSForDisplay(preferred: inspectingBluetooth ? .kenwoodBluetooth : MacAPRSSelection.preferredUSBInput(preferences: .standard),
                    preferredUSBPort: inspectingBluetooth ? nil : kenwoodPort?.id)
            }
            openWindow(id: window)
        }
    }
    private func refreshKenwood() {
        guard !kenwoodSetup.isBusy else { return }
        kenwoodHardware.refresh()
        MacRadioConnectionDiscovery.register(ports: kenwoodHardware.ports, audio: kenwoodHardware.audio,
            bluetooth: kenwoodHardware.bluetooth, registry: session.registry)
        if !kenwoodHardware.ports.contains(where: { $0.id == kenwoodPortID }) {
            kenwoodPortID = kenwoodHardware.ports.count == 1 ? kenwoodHardware.ports[0].id : ""
        }
    }

    private func receiverRole(_ device: RadioDevice) -> String {
        if let use = session.externalReceiverReservations.first(where: { $0.device.id == device.id }) { return use.name }
        if let band = session.receiverActivities.first(where: { session.assignedReceiver(for: $0)?.id == device.id }) {
            switch band {
            case .aircraft: return "Aircraft tracking"
            case .ftDigital: return "Digital Modes"
            case .wspr: return "WSPR"
            case .aprs: return "SDR APRS"
            default: return "In use"
            }
        }
        if session.backgroundScanReceiver?.id == device.id { return "Background scan" }
        if session.selectedDevice == device.id { return receiver.running ? "Listening" : "Selected for listening" }
        return "Available"
    }

    private var findStation: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label("2. Find your first station", systemImage: "dot.radiowaves.left.and.right").font(.headline)
                    Spacer()
                    if sweeping {
                        Button("Stop Sweep", action: session.cancelScan)
                    } else {
                        Button("Find FM Stations") { if prepareInspectedReceiver() { session.refreshFullFMSpectrum() } }
                            .buttonStyle(.borderedProminent)
                            .disabled(!canUseInspectedReceiver ||
                                      (inspectedSDR?.family == .sdrplay && session.selectedAntenna == .highZ))
                    }
                }
                Text("Skywave measures the FM band once. Listening pauses during the sweep.")
                    .foregroundStyle(.secondary).font(.callout)
                if !canUseInspectedReceiver && !sweeping {
                    Text("Stop the active SDR sessions before using Receiver Setup to sweep or retune. Selecting a receiver above only changes this inspection view.")
                        .foregroundStyle(.secondary).font(.callout)
                }
                if inspectedSDR?.family == .sdrplay && session.selectedAntenna == .highZ && canUseInspectedReceiver {
                    Text("Choose Antenna A or B to scan broadcast FM.").font(.callout).foregroundStyle(.secondary)
                }
                if sweeping {
                    ProgressView(value: session.fullFMProgress)
                    Text(session.fullFMStatus).font(.caption)
                } else if let sweep = session.fullFMSpectrum {
                    if candidates.isEmpty {
                        Text("No strong candidates in the last sweep. Try a different antenna position and scan again.")
                            .foregroundStyle(.secondary).font(.callout)
                    }
                    ForEach(candidates) { candidate in
                        HStack {
                            Text(String(format: "%.1f MHz", Double(candidate.id) / 1_000_000))
                                .font(.headline.monospacedDigit())
                            Text(String(format: "+%.0f dB above nearby noise", candidate.margin))
                                .font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button("Listen") {
                                guard prepareInspectedReceiver() else { return }
                                session.listen(candidate.id)
                                openWindow(id: "receiver")
                            }
                            .disabled(!canUseInspectedReceiver)
                        }
                        .padding(.vertical, 3)
                    }
                    Text("Last sweep at \(sweep.capturedAt.formatted(date: .omitted, time: .standard)). Peaks are candidates until you listen.")
                        .foregroundStyle(.secondary).font(.caption)
                    Text(session.fullFMStatus).foregroundStyle(.secondary).font(.caption)
                } else {
                    Text(session.fullFMStatus).foregroundStyle(.secondary).font(.caption)
                }
            }
            .padding(5)
        }
    }

    private func checkHardware() {
        lastDiscovery = Date()
        refreshKenwood()
        checking = true
        session.refreshReceiverDiscovery()
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            checking = false
        }
    }

    private func prepareInspectedReceiver() -> Bool {
        guard canUseInspectedReceiver, let device = inspectedSDR else { return false }
        if device.id != session.selectedDevice { session.selectReceiver(device.id) }
        return session.selectedDevice == device.id
    }
}

struct ReceiverDemoView: View {
    @Environment(\.studioMapDetail) private var studio
    @State private var frequency = 94.9
    @StateObject private var equalizer = PlaybackEqualizer()
    @State private var playback: RadioAudio?
    @State private var sampleIndex = 0
    @State private var stats = AudioBufferStats()
    @State private var error: String?
    private let demoStations = [88.7, 94.9, 101.3]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Simulated FM stations · sample audio generated in the app")
                .font(.caption).foregroundStyle(.secondary)
            SpectrumView(bins: demoSpectrum).frame(height: 104).studioMapCanvas(studio)
                .accessibilityLabel("Simulated FM signal")
            HStack {
                Picker("Demo frequency", selection: $frequency) {
                    ForEach(demoStations, id: \.self) { Text(String(format: "%.1f MHz", $0)).tag($0) }
                }
                .onChange(of: frequency) {
                    playback?.flush()
                    sampleIndex = 0
                    stats = AudioBufferStats()
                }
                Spacer()
                PlaybackEqualizerButton(equalizer: equalizer)
                Button(playback == nil ? "Play Demo" : "Stop Demo") {
                    if playback == nil { start() }
                    else { stop() }
                }
                Button(stats.replaying ? "Go Live" : "Replay") {
                    if stats.replaying { playback?.goLive() }
                    else { playback?.startReplay() }
                }
                .disabled(stats.historySeconds == 0 || playback == nil)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.orange) }
        }
        .padding(.top, 8)
        .onReceive(Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()) { _ in feedAudio() }
        .onDisappear { stop() }
    }

    private var demoSpectrum: [Float] {
        let station = demoStations.firstIndex(of: frequency) ?? 0
        return (0..<256).map { bin in
            let distance = Double(bin - 128)
            let peak = 55 * exp(-distance * distance / Double(70 + station * 35))
            return Float(-84 + peak + 3 * sin(Double(bin) * 2.7))
        }
    }

    private func start() {
        let audio = RadioAudio(replaySeconds: 60, equalizer: equalizer.controls)
        do {
            try audio.start()
            playback = audio
            sampleIndex = 0
            error = nil
            feedAudio()
        } catch { self.error = error.localizedDescription }
    }

    private func stop() {
        playback?.stop()
        playback = nil
        stats = AudioBufferStats()
    }

    private func feedAudio() {
        guard let playback else { return }
        stats = playback.stats()
        let frames = max(0, 14_400 - stats.queuedFrames)
        guard frames > 0 else { return }
        let base = [220.0, 330.0, 440.0][demoStations.firstIndex(of: frequency) ?? 0]
        var samples: [Float] = []
        samples.reserveCapacity(frames * 2)
        for frame in sampleIndex..<(sampleIndex + frames) {
            let time = Double(frame) / 48_000
            let envelope = 0.25 + 0.75 * pow(sin(time * .pi * 0.8), 2)
            let phase = 2 * .pi * base * time
            samples.append(Float(envelope * (sin(phase) + 0.2 * sin(phase * 1.5))))
            samples.append(Float(envelope * (sin(phase) + 0.2 * sin(phase * 2))))
        }
        sampleIndex += frames
        playback.write(samples, volume: 0.14)
    }
}
