import MapKit
import SwiftUI

@MainActor struct RadtelAPRSMapView: View {
    @ObservedObject var session: RadioSession
    @ObservedObject private var hub: FerriteRadioHub
    private let packets: RadtelAPRSManager
    private let refresh: @MainActor () -> Void
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }

    init(session: RadioSession, hub: FerriteRadioHub? = nil, packets: RadtelAPRSManager? = nil,
         refresh: @escaping @MainActor () -> Void = { FerriteMacDiscovery.refresh() }) {
        self.session = session
        self.hub = hub ?? .shared
        self.packets = packets ?? .shared
        self.refresh = refresh
    }
    @AppStorage("radtelAPRSRadioID") private var selectedRadioID = ""
    @Environment(\.openWindow) private var openWindow
    private var otherMaps: some View {
        Group {
            Button("Kenwood APRS") { openWindow(id: "kenwood-aprs") }
            Button("Local APRS") { openWindow(id: "aprs-map") }
            Button("APRS-IS") { openWindow(id: "aprs-is-map") }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if studio {
                    StudioToolHeading(title: "Radtel APRS Map", symbol: "antenna.radiowaves.left.and.right",
                                      subtitle: "RT-950 Pro · USB or Bluetooth KISS")
                } else {
                    Label("Radtel APRS Map", systemImage: "antenna.radiowaves.left.and.right").font(.title2.bold())
                }
                Spacer()
                if studio {
                    Menu("Other maps", systemImage: "map") { otherMaps }.fixedSize()
                } else { otherMaps }
                Button("Receiver Setup") { openWindow(id: "receiver-setup") }
            }
            .studioMapPanel(studio)
            HStack {
                Picker("Radio", selection: $selectedRadioID) {
                    Text("Select a verified Radtel").tag("")
                    ForEach(hub.radios) { radio in
                        Text("\(radio.name) · \(radio.hardwareIdentity.suffix(6).uppercased())").tag(radio.id.uuidString)
                    }
                }
            }
            if let id = UUID(uuidString: selectedRadioID), let receiver = packets.receiver(for: id) {
                RadtelAPRSContent(session: session, receiver: receiver, refreshUSB: refresh).id(id)
            } else {
                ContentUnavailableView("Verify the Radtel first", systemImage: "cable.connector",
                    description: Text("Turn KISS off, then verify USB or Bluetooth with Connect & Read in Receiver Setup. Stop that endpoint's Link session before selecting it as the KISS port for APRS."))
            }
        }.padding(studio ? 14 : 18).frame(minWidth: 800, minHeight: 680)
        .onAppear {
            refresh()
            if !hub.radios.contains(where: { $0.id.uuidString == selectedRadioID }) {
                selectedRadioID = hub.radios.first?.id.uuidString ?? ""
            }
        }
        .studioMapWindow(studio)
    }
}

@MainActor struct RadtelAPRSContent: View {
    @Environment(\.studioMapDetail) private var studio
    let session: RadioSession
    @ObservedObject var receiver: RadtelAPRS
    @ObservedObject private var tools: APRSLocalToolsStore
    @ObservedObject private var hub: FerriteRadioHub
    @StateObject private var internetOverlay: MacAPRSISMapOverlay
    @AppStorage("radtelAPRSShowInternetOverlay") private var showAPRSIS = false
    @State private var endpointID = ""
    @State private var showSavedConnections = false
    private let refreshUSB: @MainActor () -> Void
    @State private var confirmsKISS = false
    @State private var allowTransmit = false
    @State private var camera: MapCameraPosition = .automatic
    @StateObject private var mapLocation = APRSMacMapLocation()
    @State private var mapNavigation = APRSMapNavigation()
    @State private var mapVisibleRegion: MKCoordinateRegion?
    @State private var mapSelection: String?
    @State private var showTools = false
    @State private var toolsPanel = APRSDirectTool.history
    @State private var messageRecipient = ""
    @State private var reception: APRSReceptionRecord?
    @State private var setup = false
    @State private var panel = APRSActivityPanel.packets
    @State private var mapFilter = APRSMapFilter()
    @State private var mapDate = Date.now
    @AppStorage("aprsStationCallsign") private var callsign = ""
    @Environment(\.openWindow) private var openWindow
    init(session: RadioSession, receiver: RadtelAPRS, refreshUSB: @escaping @MainActor () -> Void = {}) {
        self.session = session; self.receiver = receiver; tools = receiver.tools; hub = receiver.hub
        self.refreshUSB = refreshUSB
        _internetOverlay = StateObject(wrappedValue: MacAPRSISMapOverlay(service: session.aprsIS))
    }
    private var mapped: [APRSStationHistory.Station] {
        APRSMapOverlay.mappedStations(radio: tools.history, internet: showAPRSIS ? internetOverlay.history : nil,
            filter: mapFilter, at: mapDate)
    }
    private var submitted: APRSSubmittedBeacon? {
        showAPRSIS ? internetOverlay.mappedSubmittedBeacon(radio: tools.history, filter: mapFilter, at: .now) : nil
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
    private var mapInspectionPackets: [APRSPacket] {
        (tools.history.recent + (showAPRSIS ? internetOverlay.history.recent : [])).sorted { $0.time > $1.time }
    }
    private var choices: [FerriteConnectionChoice] {
        hub.connectionChoices(receiver.packetEndpoints, activeEndpointID: receiver.active ? receiver.endpointID : nil)
    }
    private var selectedBluetooth: Bool { receiver.packetEndpoints.first { $0.id == endpointID }?.kind == .bluetoothLE }
    private var selectedTransport: String { selectedBluetooth ? "Bluetooth" : "USB" }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: studio ? 9 : 12) {
                APRSMovementStatusView(navigation: receiver.navigation)
                connection.studioMapPanel(studio)
                mapControls
                HSplitView {
                    APRSOfflineMapContainer(camera: $camera, selection: $mapSelection,
                        items: offlineMapItems,
                        onUserGesture: { mapNavigation.followingID = nil; mapLocation.cancel() },
                        onVisibleRegionChange: { mapVisibleRegion = $0 }) {
                        Map(position: $camera) {
                            if let submitted {
                                Annotation(submitted.label, coordinate: coordinate(submitted.position)) {
                                    APRSMapSelectionButton(selection: $mapSelection, id: submitted.id, title: submitted.label) {
                                        APRSSubmittedBeaconMapIcon(beacon: submitted, isSelected: mapSelection == submitted.id)
                                            .opacity(mapFilter.isOld(positionAt: submitted.submittedAt, at: .now) ? 0.35 : 1)
                                    }
                                }.annotationTitles(.hidden)
                            }
                            ForEach(mapped.prefix(350)) { station in
                                if station.trail.count > 1 {
                                    MapPolyline(coordinates: station.trail.map { coordinate($0.position) })
                                        .stroke(.cyan.opacity(mapFilter.isOld(station, at: mapDate) ? 0.2 : 0.65), lineWidth: 2)
                                }
                                if let position = station.position {
                                    Annotation(station.packet.station, coordinate: coordinate(position)) {
                                        APRSMapSelectionButton(selection: $mapSelection, id: station.id) {
                                            MacAPRSOverlayMapIcon(station: station, isSelected: mapSelection == station.id)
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
                    .frame(minWidth: 410).clipShape(RoundedRectangle(cornerRadius: studio ? 10 : 8))
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("Activity", selection: $panel) {
                            Text("Packets").tag(APRSActivityPanel.packets)
                            Text("Messages").tag(APRSActivityPanel.messages)
                            Text("Beacon").tag(APRSActivityPanel.beacon)
                        }.pickerStyle(.segmented)
                        if panel == .beacon {
                            RadtelBeaconView(receiver: receiver)
                        } else if panel == .messages {
                            ScrollView { RadtelMessagesView(receiver: receiver, initialRecipient: messageRecipient) }
                        } else {
                            if let selected = mapSelection, let station = mapped.first(where: { $0.id == selected }) {
                                MacAPRSStationSelectionView(station: station, isFavorite: tools.favorites.contains(station.id),
                                    showsMessage: tools.history.stations[station.id] != nil,
                                    showsFavorite: tools.history.stations[station.id] != nil,
                                    inspect: { reception = .init(packet: station.packet, recent: mapInspectionPackets) },
                                    toggleFavorite: { tools.toggleFavorite(station.id) },
                                    message: {
                                        guard tools.history.stations[station.id] != nil else { return }
                                        messageRecipient = station.packet.source; panel = .messages
                                    })
                            }
                            if studio {
                                HStack {
                                    MapSelectionTitle(title: "Recent Packets", symbol: "tray.full")
                                    Spacer()
                                    Text(tools.history.recent.count, format: .number)
                                        .font(.caption.monospacedDigit()).foregroundStyle(StudioDeskColors.highlight)
                                }
                            } else { Text("Recent Packets").font(.headline) }
                            List(APRSPacketGroup.grouped(tools.history.recent)) { group in
                                let packet = group.packet
                                VStack(alignment: .leading, spacing: 6) {
                                    Button { mapSelection = APRSMapSelection.toggled(current: mapSelection, selecting: packet.station) } label: {
                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 8) {
                                                APRSActivitySymbol(symbol: APRSActivitySymbolSource.symbol(for: packet), packet: true)
                                                Text(packet.station).font(.callout.weight(.semibold))
                                            }
                                            APRSReceiveGroupLabel(group: group)
                                            Text(packet.body).font(.caption.monospaced()).lineLimit(2).foregroundStyle(.secondary)
                                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                    APRSInspectReceptionButton {
                                        reception = .init(packet: packet, recent: tools.history.recent)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }.studioDetailList(studio).overlay {
                                if tools.history.recent.isEmpty { Text("Waiting for valid APRS packets.").foregroundStyle(.secondary) }
                            }
                        }
                    }.frame(minWidth: 280, idealWidth: 320)
                        .studioMapPanel(studio, padding: 9)
                        .padding(.leading, studio ? 9 : 12)
                }.frame(height: studio ? 430 : 390)
                HStack {
                    Text("\(min(mapped.count, 350)) of \(mapped.count) received positions shown\(submitted == nil ? "" : " + submitted beacon") · \(tools.isReceiving ? "Radio receiving + saved history" : "Saved radio history")\(showAPRSIS ? " · APRS-IS overlay" : "")")
                    Spacer()
                }.font(.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear {
            internetOverlay.setEnabled(showAPRSIS)
        }
        .onChange(of: choices.filter { !$0.savedOnly }.map(\.id), initial: true) { old, current in
            if receiver.active {
                endpointID = receiver.endpointID ?? ""
            } else if !current.contains(endpointID) {
                // Never carry KISS confirmation or transmit permission over to a different port.
                confirmsKISS = false
                allowTransmit = false
                let preferred = receiver.endpointID ?? receiver.radio?.preferredEndpointID
                if let preferred, current.contains(preferred) { endpointID = preferred }
                else if old.isEmpty && preferred == nil { endpointID = current.first ?? "" }
                else { endpointID = "" }
            }
        }
        .onChange(of: showAPRSIS) { _, enabled in internetOverlay.setEnabled(enabled) }
        .onChange(of: receiver.connectionID) { _, _ in
            mapNavigation = APRSMapNavigation(); mapSelection = nil; camera = .automatic
        }
        .task {
            while !Task.isCancelled {
                mapDate = .now
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
        .onChange(of: endpointID) { _, _ in confirmsKISS = false; allowTransmit = false }
        .onChange(of: receiver.endpointID) { _, value in if receiver.active, let value { endpointID = value } }
        .onChange(of: receiver.active) { _, active in if !active { confirmsKISS = false; allowTransmit = false } }
        .onDisappear {
            internetOverlay.setEnabled(false)
            receiver.setBeaconAccess(false); receiver.cancelBeaconOperation(); receiver.setMessageAccess(false)
        }
        .onChange(of: mapSelection) { _, station in
            guard let station, mapped.contains(where: { $0.id == station }) else { return }
            panel = .packets
        }
        .onChange(of: !mapTargets.contains(where: { $0.id == mapSelection })) { _, missing in
            if missing { mapSelection = nil }
        }
        .sheet(isPresented: $showTools) {
            APRSLocalToolsView(session: session, source: .radtel, panel: toolsPanel, radtel: receiver)
        }
        .sheet(item: $reception) { APRSReceptionInspectorView(record: $0) }
        .sheet(isPresented: $setup) { FerriteAPRSSetupView(hub: hub, radioID: receiver.radioID) }
    }
    private var connection: some View {
        VStack(alignment: .leading, spacing: studio ? 7 : 12) {
            if studio {
                HStack {
                    Label("Packet connection", systemImage: selectedBluetooth ? "antenna.radiowaves.left.and.right" : "cable.connector")
                        .font(.headline)
                    StudioStatus(label: receiver.phase.rawValue, color: receiver.connected ? .green : .secondary)
                    Spacer(minLength: 6)
                    StudioMapMetric(title: "packets", value: receiver.packetCount, symbol: "waveform")
                    StudioMapMetric(title: "stations", value: tools.history.stations.count, symbol: "mappin")
                }
            }
            DisclosureGroup("Connection health") { APRSConnectionHealthView { receiver.connectionHealth } }
            DisclosureGroup("Packet setup summary") { APRSSetupSummaryView { receiver.packetSetupSummary } }
            let options = choices
            let current = options.first { !$0.savedOnly && $0.id == endpointID }
            HStack {
                Picker("Connection", selection: Binding(get: { current?.id ?? "" }, set: { endpointID = $0 })) {
                    Text("Select a verified connection").tag("")
                    ForEach(options.filter { showSavedConnections || !$0.savedOnly }) { choice in
                        Text(choice.title).tag(choice.id).disabled(choice.savedOnly)
                    }
                }.disabled(receiver.active)
                Button("Check USB", action: refreshUSB).disabled(receiver.active)
                if selectedBluetooth { Button("Scan Bluetooth") { hub.scanBluetooth() }.disabled(receiver.active) }
                Button(receiver.active ? "Stop Radtel" : current == nil ? "Start KISS" : "Start \(selectedTransport) KISS", systemImage: receiver.active ? "stop.fill" : "dot.radiowaves.left.and.right") {
                    if receiver.active { receiver.stop() }
                    else if let current { receiver.start(endpointID: current.id, confirmsCableAndKISS: confirmsKISS,
                        allowBeaconTransmit: allowTransmit, allowMessageTransmit: allowTransmit) }
                }.buttonStyle(.borderedProminent)
                .tint(studio ? (receiver.active ? Color.red : StudioDeskColors.accent) : nil)
                .disabled(receiver.phase == .stopping || (!receiver.active && (current == nil || !confirmsKISS)))
            }
            if options.contains(where: \.savedOnly) {
                Toggle("Show saved connections", isOn: $showSavedConnections)
                    .help("Also list disconnected programming cables. Connect the cable and choose Check USB to use it.")
            }
            if current == nil && !receiver.active {
                Text(options.allSatisfy(\.savedOnly)
                     ? "No verified cable detected. Connect the cable and choose Check USB, or verify a new port in Receiver Setup."
                     : "Select a connection to review the KISS settings. To find a reconnected cable, choose Check USB.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if !receiver.active && current != nil {
                Toggle("This is the selected Radtel, with KISS / \(selectedBluetooth ? "Bluetooth" : "Cable") enabled on that radio", isOn: $confirmsKISS)
                if hub.sessions[endpointID]?.active == true {
                    HStack {
                        Text("\(selectedTransport) Link owns this endpoint. Stop it before changing to KISS.").font(.caption)
                        Button("Stop \(selectedTransport) State Session") { hub.stop(endpointID); confirmsKISS = false }
                    }
                }
            }
            Toggle("Enable APRS transmit", sources: transmitPermissions, isOn: \.self)
                .disabled(current == nil || receiver.beaconRecoveryRequired || (receiver.active && (!receiver.connected || !receiver.beaconWriteCapable || receiver.beaconSending)))
            if receiver.active, !receiver.beaconWriteCapable {
                Text("Stop and reconnect with Enable APRS transmit selected to allow beacons and messages.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if current != nil {
                Text("\(selectedBluetooth ? "Direct Bluetooth LE" : "USB · 115200 baud") · \(receiver.accessLabel) · Radio identity last verified during Link setup; KISS cannot verify identity or read frequency.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text(receiver.status).font(.callout).foregroundStyle(receiver.phase == .attention ? Color.orange : .secondary)
            if current != nil {
                DisclosureGroup("Ferrite \(selectedTransport) KISS setup") {
                    Text(selectedBluetooth ? RadtelAPRS.bluetoothSetupGuide : RadtelAPRS.setupGuide).font(.callout).foregroundStyle(.secondary).padding(.top, 6)
                }
            }
        }
    }

    private var mapControls: some View {
        VStack(alignment: .leading, spacing: studio ? 7 : 12) {
            APRSMapActionsView(summary: "\(receiver.packetCount) packets this session · \(tools.history.stations.count) retained stations",
                openTools: { toolsPanel = .history; showTools = true },
                openSetup: { setup = true }, openDiagnostics: {
                    MacDiagnosticsContext.shared.selectTarget(receiver.endpointID.map { "ferrite:\($0)" })
                    openWindow(id: "radio-diagnostics")
                })
            MacAPRSISOverlayControls(isOn: $showAPRSIS, overlay: internetOverlay)
            APRSMapFilterControls(filter: $mapFilter)
            APRSMapNavigationControls(navigation: $mapNavigation, camera: $camera,
                selection: $mapSelection, targets: mapTargets, visibleRegion: mapVisibleRegion)
            if let submitted {
                APRSSubmittedBeaconSummary(beacon: submitted, showOnMap: {
                    mapSelection = submitted.id
                    camera = .region(.init(center: coordinate(submitted.position), latitudinalMeters: 30_000, longitudinalMeters: 30_000))
                })
            }
        }
    }

    private func coordinate(_ position: APRSPosition) -> CLLocationCoordinate2D {
        .init(latitude: position.latitude, longitude: position.longitude)
    }
    private var transmitPermissions: [Binding<Bool>] {
        guard receiver.active else { return [$allowTransmit] }
        // A phone can still grant beacon/message access separately. The single
        // Mac checkbox shows a mixed state for that connection and sets both.
        return [Binding(get: { receiver.beaconTransmitEnabled }, set: { receiver.setBeaconAccess($0) }),
                Binding(get: { receiver.messageTransmitEnabled }, set: { receiver.setMessageAccess($0) })]
    }
}

@MainActor struct RadtelDeskPanel: View {
    @ObservedObject var hub: FerriteRadioHub = .shared
    var radioID: UUID?
    @ObservedObject var aprs: RadtelAPRSManager = .shared
    @Environment(\.openWindow) private var openWindow
    @Environment(\.receiverDeskLayout) private var layout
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
        let receiver = selectedID.flatMap { aprs.receiver(for: $0) }
        let link = controlLink
        let audio = cableAudio.flatMap { $0.radioID == selectedID ? $0 : nil }
        VStack(alignment: .leading, spacing: 14) {
            if let receiver, layout == .classic || audio == nil || link == nil {
                RadtelDeskAPRSCard(receiver: receiver)
            }
            if let audio, let link {
                RadtelCableAudioView(model: audio, session: link, aprs: receiver).id(link.id)
            } else {
                FerriteRadioPanel(hub: hub, radioID: radioID, allowsSetup: false, allowsTuning: true,
                    openSetup: { openWindow(id: "receiver-setup") }, openAPRS: { id in
                        UserDefaults.standard.set(id.uuidString, forKey: "radtelAPRSRadioID")
                        openWindow(id: "radtel-aprs")
                    })
                    .padding(layout == .studio ? 12 : 0)
                    .background {
                        if layout == .studio {
                            RoundedRectangle(cornerRadius: StudioMetrics.radius).fill(StudioDeskColors.surface)
                        }
                    }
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
        .environment(\.studioMapDetail, layout == .studio)
    }
}

@MainActor private struct RadtelDeskAPRSCard: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var receiver: RadtelAPRS
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    if studio {
                        MapSelectionTitle(title: "APRS · \(receiver.transportLabel) KISS", symbol: "dot.radiowaves.left.and.right")
                        StudioStatus(label: receiver.phase.rawValue, color: receiver.connected ? .green : .secondary)
                    } else {
                        Label("APRS · \(receiver.transportLabel) KISS", systemImage: "dot.radiowaves.left.and.right").font(.headline)
                    }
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
