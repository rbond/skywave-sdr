import MapKit
import SwiftUI

@MainActor struct RadtelAPRSMapView: View {
    let session: RadioSession
    var allowsSourceSelection = true
    @ObservedObject private var hub = FerriteRadioHub.shared
    @AppStorage("aprsInputSource") private var source = APRSInputSource.radtel
    @AppStorage("radtelAPRSRadioID") private var selectedRadioID = ""
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Local APRS Map · Radtel", systemImage: "antenna.radiowaves.left.and.right").font(.title2.bold())
                Spacer()
                Button("Receiver Setup") { openWindow(id: "receiver-setup") }
            }
            HStack {
                if allowsSourceSelection {
                    Picker("Source", selection: $source) {
                        ForEach(APRSInputSource.allCases) { Text($0.label).tag($0) }
                    }.fixedSize()
                }
                Picker("Radio", selection: $selectedRadioID) {
                    Text("Select a verified Radtel").tag("")
                    ForEach(hub.radios) { radio in
                        Text("\(radio.name) · \(radio.hardwareIdentity.suffix(6).uppercased())").tag(radio.id.uuidString)
                    }
                }
            }
            if let id = UUID(uuidString: selectedRadioID), let receiver = RadtelAPRSManager.shared.receiver(for: id) {
                RadtelAPRSContent(session: session, receiver: receiver).id(id)
            } else {
                ContentUnavailableView("Verify the Radtel first", systemImage: "cable.connector",
                    description: Text("Turn KISS off, then verify USB or Bluetooth with Connect & Read in Receiver Setup. Stop that endpoint's Link session before selecting it as the KISS port for APRS."))
            }
        }.padding(18).frame(minWidth: 800, minHeight: 680)
        .onAppear {
            if !allowsSourceSelection { source = .radtel }
            FerriteMacDiscovery.refresh()
            if !hub.radios.contains(where: { $0.id.uuidString == selectedRadioID }) {
                selectedRadioID = hub.radios.first?.id.uuidString ?? ""
            }
        }
    }
}

@MainActor struct RadtelAPRSContent: View {
    let session: RadioSession
    @ObservedObject var receiver: RadtelAPRS
    @ObservedObject private var tools: APRSLocalToolsStore
    @ObservedObject private var hub: FerriteRadioHub
    @State private var endpointID = ""
    @State private var confirmsKISS = false
    @State private var allowBeaconTransmit = false
    @State private var allowMessageTransmit = false
    @State private var camera: MapCameraPosition = .automatic
    @State private var mapSelection: String?
    @State private var showTools = false
    @State private var toolsPanel = APRSDirectTool.history
    @State private var selectedStation: String?
    @State private var reception: APRSReceptionRecord?
    @State private var setup = false
    @State private var panel = APRSActivityPanel.packets
    @AppStorage("aprsStationCallsign") private var callsign = ""
    @Environment(\.openWindow) private var openWindow
    init(session: RadioSession, receiver: RadtelAPRS) {
        self.session = session; self.receiver = receiver; tools = receiver.tools; hub = receiver.hub
    }
    private var mapped: [APRSStationHistory.Station] {
        tools.history.stations.values.filter { $0.position != nil }.sorted { $0.packet.time > $1.packet.time }
    }
    private var selectedBluetooth: Bool { receiver.packetEndpoints.first { $0.id == endpointID }?.kind == .bluetoothLE }
    private var selectedTransport: String { selectedBluetooth ? "Bluetooth" : "USB" }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                APRSMovementStatusView(navigation: receiver.navigation)
                DisclosureGroup("Connection health") { APRSConnectionHealthView { receiver.connectionHealth } }
                DisclosureGroup("Packet setup summary") { APRSSetupSummaryView { receiver.packetSetupSummary } }
                HStack {
                    Picker("Connection", selection: $endpointID) {
                        Text("Select a verified connection").tag("")
                        ForEach(receiver.packetEndpoints) { Text("\($0.kind == .bluetoothLE ? "Bluetooth" : "USB") · \($0.label)").tag($0.id) }
                    }.disabled(receiver.active)
                    if selectedBluetooth { Button("Scan Bluetooth") { hub.scanBluetooth() }.disabled(receiver.active) }
                    else { Button("Check USB") { FerriteMacDiscovery.refresh() }.disabled(receiver.active) }
                    Button(receiver.active ? "Stop Listening" : "Start \(selectedTransport) KISS", systemImage: receiver.active ? "stop.fill" : "dot.radiowaves.left.and.right") {
                        if receiver.active { receiver.stop() }
                        else { receiver.start(endpointID: endpointID, confirmsCableAndKISS: confirmsKISS,
                            allowBeaconTransmit: allowBeaconTransmit, allowMessageTransmit: allowMessageTransmit) }
                    }.buttonStyle(.borderedProminent)
                    .disabled(receiver.phase == .stopping || (!receiver.active && (endpointID.isEmpty || !confirmsKISS)))
                }
                if !receiver.active {
                    Toggle("This is the selected Radtel, with KISS / \(selectedBluetooth ? "Bluetooth" : "Cable") enabled on that radio", isOn: $confirmsKISS)
                    Toggle("Enable reviewed beacons for this connection", isOn: $allowBeaconTransmit)
                        .disabled(receiver.beaconRecoveryRequired)
                    Toggle("Enable messages for this connection", isOn: $allowMessageTransmit)
                        .disabled(receiver.beaconRecoveryRequired)
                    if hub.sessions[endpointID]?.active == true {
                        HStack {
                            Text("\(selectedTransport) Link owns this endpoint. Stop it before changing to KISS.").font(.caption)
                            Button("Stop \(selectedTransport) State Session") { hub.stop(endpointID); confirmsKISS = false }
                        }
                    }
                }
                Text("\(selectedBluetooth ? "Direct Bluetooth LE" : "USB · 115200 baud") · \(receiver.accessLabel) · Radio identity last verified during Link setup; KISS cannot verify identity or read frequency.")
                    .font(.caption).foregroundStyle(.secondary)
                Text(receiver.status).font(.callout).foregroundStyle(receiver.phase == .attention ? Color.orange : .secondary)
                HStack {
                    Text("\(receiver.packetCount) packets this session · \(tools.history.stations.count) retained stations").monospacedDigit()
                    Spacer()
                    Button("APRS Tools…") { selectedStation = nil; toolsPanel = .history; showTools = true }
                    Button("APRS Setup…") { setup = true }
                    Button("Diagnostics…") {
                        MacDiagnosticsContext.shared.selectTarget(receiver.endpointID.map { "ferrite:\($0)" })
                        openWindow(id: "radio-diagnostics")
                    }
                }.font(.caption)
                DisclosureGroup("Ferrite \(selectedTransport) KISS setup") {
                    Text(selectedBluetooth ? RadtelAPRS.bluetoothSetupGuide : RadtelAPRS.setupGuide).font(.callout).foregroundStyle(.secondary).padding(.top, 6)
                }
                HSplitView {
                    Map(position: $camera, selection: $mapSelection) {
                        ForEach(mapped.prefix(350)) { station in
                            if station.trail.count > 1 {
                                MapPolyline(coordinates: station.trail.map { coordinate($0.position) }).stroke(.cyan.opacity(0.65), lineWidth: 2)
                            }
                            if let position = station.position {
                                Marker(station.packet.station,
                                    systemImage: station.weather == nil ? "antenna.radiowaves.left.and.right" : "cloud.sun.fill",
                                    coordinate: coordinate(position))
                                    .tint(station.weather == nil ? .cyan : .orange)
                                    .tag(station.id)
                            }
                        }
                    }
                    .mapStyle(.standard(pointsOfInterest: .excludingAll))
                    .mapControls { MapCompass(); MapScaleView() }
                    .frame(minWidth: 410).clipShape(RoundedRectangle(cornerRadius: 8))
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("Activity", selection: $panel) {
                            Text("Packets").tag(APRSActivityPanel.packets)
                            Text("Messages").tag(APRSActivityPanel.messages)
                            Text("Beacon").tag(APRSActivityPanel.beacon)
                        }.pickerStyle(.segmented)
                        if panel == .beacon {
                            RadtelBeaconView(receiver: receiver)
                        } else if panel == .messages {
                            ScrollView { RadtelMessagesView(receiver: receiver) }
                        } else {
                            Text("Recent Packets").font(.headline)
                            List(tools.history.recent) { packet in
                                Button {
                                    reception = .init(packet: packet, recent: tools.history.recent)
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(packet.station).font(.callout.bold())
                                        Text(packet.body).font(.caption.monospaced()).lineLimit(2).foregroundStyle(.secondary)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }.buttonStyle(.plain)
                            }.overlay {
                                if tools.history.recent.isEmpty { Text("Waiting for valid APRS packets.").foregroundStyle(.secondary) }
                            }
                        }
                    }.frame(minWidth: 280, idealWidth: 320)
                }.frame(height: 390)
                HStack {
                    Text("\(mapped.count) mapped · \(tools.isReceiving ? "Current session + saved history" : "Saved history · reception stopped")")
                    Spacer()
                    Button("Fit Stations") { camera = .automatic }.disabled(mapped.isEmpty)
                }.font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { endpointID = receiver.endpointID ?? receiver.radio?.preferredEndpointID ?? receiver.packetEndpoints.first?.id ?? "" }
        .onChange(of: endpointID) { _, _ in confirmsKISS = false; allowBeaconTransmit = false; allowMessageTransmit = false }
        .onChange(of: receiver.endpointID) { _, value in if receiver.active, let value { endpointID = value } }
        .onChange(of: receiver.active) { _, active in if !active { confirmsKISS = false; allowBeaconTransmit = false; allowMessageTransmit = false } }
        .onDisappear { receiver.setBeaconAccess(false); receiver.cancelBeaconOperation(); receiver.setMessageAccess(false) }
        .onChange(of: mapSelection) { _, station in
            guard let station, tools.history.stations[station]?.position != nil else { return }
            selectedStation = station; toolsPanel = .stations; showTools = true
        }
        .sheet(isPresented: $showTools, onDismiss: { mapSelection = nil }) {
            APRSLocalToolsView(session: session, source: .radtel, panel: toolsPanel,
                initialStationID: selectedStation, radtel: receiver)
        }
        .sheet(item: $reception) { APRSReceptionInspectorView(record: $0) }
        .sheet(isPresented: $setup) { FerriteAPRSSetupView(hub: hub, radioID: receiver.radioID) }
    }
    private func coordinate(_ position: APRSPosition) -> CLLocationCoordinate2D {
        .init(latitude: position.latitude, longitude: position.longitude)
    }
}

@MainActor struct RadtelDeskPanel: View {
    @ObservedObject var hub: FerriteRadioHub = .shared
    var radioID: UUID?
    @ObservedObject var aprs: RadtelAPRSManager = .shared
    @Environment(\.openWindow) private var openWindow
    @State private var cableAudio: RadtelCableAudio?
    @State private var scopedAudioManager: RadtelAudioManager?
    var audioManager: RadtelAudioManager? = nil
    private var selectedID: UUID? { radioID ?? hub.radios.first?.id }
    private var controlLink: FerriteRadioSession? {
        if let link = cableAudio?.link, link.phase == .live { return link }
        return hub.sessions.values.filter { $0.phase == .live && hub.radio(for: $0.endpoint.id)?.id == selectedID }
            .sorted { $0.endpoint.kind == .usbSerial && $1.endpoint.kind != .usbSerial }.first
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let id = radioID ?? hub.radios.first?.id, let receiver = aprs.receiver(for: id) {
                RadtelDeskAPRSCard(receiver: receiver)
            }
            if let audio = cableAudio, audio.radioID == selectedID, let link = controlLink {
                RadtelCableAudioView(model: audio, session: link).id(link.id)
            } else {
            FerriteRadioPanel(hub: hub, radioID: radioID, allowsSetup: false, allowsTuning: true,
                openSetup: { openWindow(id: "receiver-setup") }, openAPRS: { id in
                    UserDefaults.standard.set(id.uuidString, forKey: "radtelAPRSRadioID")
                    openWindow(id: "radtel-aprs")
                })
            Text("USB cable audio is available after opening this radio's USB Link in Receiver Setup. Bluetooth Link supplies state/tuning; it does not carry audio.")
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: selectedID) {
            let manager: RadtelAudioManager
            if let audioManager { manager = audioManager }
            else if hub === FerriteRadioHub.shared { manager = .shared }
            else {
                if scopedAudioManager?.hub !== hub { scopedAudioManager = RadtelAudioManager(hub: hub) }
                manager = scopedAudioManager!
            }
            cableAudio = selectedID.map { manager.receiver(for: $0) }
        }
    }
}

@MainActor private struct RadtelDeskAPRSCard: View {
    @ObservedObject var receiver: RadtelAPRS
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("APRS · \(receiver.transportLabel) KISS", systemImage: "dot.radiowaves.left.and.right").font(.headline)
                    Spacer()
                    Button("Open APRS Map") {
                        UserDefaults.standard.set(receiver.radioID.uuidString, forKey: "radtelAPRSRadioID")
                        openWindow(id: "radtel-aprs")
                    }
                    if receiver.active { Button("Stop") { receiver.stop() }.disabled(receiver.phase == .stopping) }
                }
                Text(receiver.active ? receiver.status : "No APRS reception running · Radio state and tuning are shown below.")
                    .font(.callout).foregroundStyle(.secondary)
                if receiver.active || receiver.packetCount > 0 {
                    HStack {
                        Text("\(receiver.packetCount) packets this session").monospacedDigit()
                        if let time = receiver.lastPacketAt { Text("Last packet \(time.formatted(date: .omitted, time: .standard))") }
                    }.font(.caption).foregroundStyle(.secondary)
                }
            }.padding(4).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

@MainActor struct RadtelDeskStatusBar: View {
    var radioID: UUID?
    @ObservedObject var hub: FerriteRadioHub = .shared
    @ObservedObject var aprs: RadtelAPRSManager = .shared
    @ObservedObject var audio: RadtelAudioManager = .shared
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let radio = hub.radios.first { $0.id == radioID } ?? hub.radios.first
            let receiver = radio.flatMap { aprs.receivers[$0.id] }
            let cableAudio = radio.flatMap { audio.receivers[$0.id] }
            let live = radio?.endpoints.compactMap { hub.sessions[$0.id] }.first {
                $0.phase == .live && $0.state?.isFresh(at: timeline.date) == true
            }
            HStack(spacing: 8) {
                Label(receiver?.active == true ? "\(receiver?.transportLabel ?? "") KISS · \(receiver?.phase.rawValue ?? "")" : "APRS idle", systemImage: receiver?.usesBluetooth == true ? "antenna.radiowaves.left.and.right" : "cable.connector")
                if let receiver, receiver.active { Text("\(receiver.packetCount) packets · \(receiver.messageTransmitEnabled ? "Messages enabled" : receiver.beaconTransmitEnabled ? "Beacon enabled" : "RX only")") }
                Spacer(minLength: 4)
                if let cableAudio, cableAudio.active || cableAudio.saving {
                    Text(cableAudio.stopping ? "Audio stopping" : cableAudio.saving ? "Saving recording" : cableAudio.starting ? "Audio starting" : cableAudio.source.map { "Audio · \($0.label)" } ?? "Audio · Waiting")
                }
                Text(live.map { "Live state · \($0.endpoint.kind == .bluetoothLE ? "Bluetooth" : "USB")" } ?? "Live state unavailable")
            }.font(.caption).foregroundStyle(.secondary).lineLimit(1).padding(10)
        }
    }
}

@MainActor struct RadtelAPRSActivityBanner: View {
    @ObservedObject var receiver: RadtelAPRS
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Label("Radtel · \(receiver.transportLabel) KISS APRS · \(receiver.radio?.hardwareIdentity.suffix(6).uppercased() ?? "")", systemImage: "dot.radiowaves.left.and.right").font(.headline)
                Text(receiver.status).font(.caption).lineLimit(1).help(receiver.status)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text("\(receiver.packetCount) packets · \(receiver.messageTransmitEnabled ? "Messages enabled" : receiver.beaconTransmitEnabled ? "Beacon enabled" : "RX only")").font(.caption).monospacedDigit()
            Button("Open") {
                UserDefaults.standard.set(receiver.radioID.uuidString, forKey: "radtelAPRSRadioID")
                openWindow(id: "radtel-aprs")
            }
            Button("Stop") { receiver.stop() }.disabled(receiver.phase == .stopping)
        }.padding(10).background(.cyan.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}
