import CoreLocation
import MapKit
import SwiftUI

enum PhoneAPRSSource: String, CaseIterable, Identifiable {
    case mac, bbLink, radtel, aprsIS
    var id: Self { self }
    var label: String { switch self { case .mac: "Through Mac"; case .bbLink: "B.B. Link"; case .radtel: "Radtel"; case .aprsIS: "APRS-IS" } }
    var symbol: String {
        switch self {
        case .mac: "desktopcomputer"
        case .bbLink: "dot.radiowaves.left.and.right"
        case .radtel: "radio"
        case .aprsIS: "globe"
        }
    }
}

@MainActor struct RadtelPhoneRadioSetupView: View {
    @Environment(\.studioMapDetail) private var studio
    var body: some View {
        ScrollView {
            VStack(alignment: .leading) {
                NavigationLink {
                    RadtelPhoneAPRSView().studioDetailPage("Radtel APRS", symbol: "radio", subtitle: "Direct Bluetooth KISS")
                } label: {
                    if studio {
                        HStack {
                            PhoneStudio.heading("Open Radtel APRS", symbol: "map", subtitle: "Direct Bluetooth KISS")
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).accessibilityHidden(true)
                        }
                        .studioDetailPanel(true, padding: 12)
                    } else { Label("Open Radtel APRS", systemImage: "map") }
                }
                .padding(.horizontal).padding(.vertical, studio ? 8 : nil)
                FerriteRadioPanel(allowsTuning: true).padding()
            }
        }
        .studioDetailCanvas(studio)
    }
}

@MainActor struct RadtelPhoneAPRSView: View {
    @Environment(\.studioMapDetail) private var studio
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var height
    @ObservedObject private var hub = FerriteRadioHub.shared
    @ObservedObject private var manager = RadtelAPRSManager.shared
    @ObservedObject private var route = APRSMessageRoute.shared
    @AppStorage("radtelAPRSRadioID") private var radioID = ""
    @State private var setup = false
    var body: some View {
        VStack(spacing: 0) {
            let layout = studio && typeSize >= .xxLarge && height != .compact
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout())
            layout {
                Picker("Radio", selection: $radioID) {
                    Text("Select Radtel").tag("")
                    ForEach(hub.radios) { Text("\($0.name) · \($0.hardwareIdentity.suffix(6).uppercased())").tag($0.id.uuidString) }
                }.disabled(!manager.activeReceivers.isEmpty)
                Button("Setup", systemImage: "slider.horizontal.3") { setup = true }
                    .layoutPriority(studio ? 1 : 0)
            }
            .padding(.horizontal, studio ? 6 : 0)
            .studioDetailPanel(studio, padding: 4)
            .padding(.horizontal).padding(.bottom, studio ? 8 : 0)
            if let id = UUID(uuidString: radioID), let receiver = manager.receiver(for: id) {
                RadtelPhoneContent(receiver: receiver).id(id)
            } else {
                ContentUnavailableView("Verify the Radtel first", systemImage: "antenna.radiowaves.left.and.right",
                    description: Text("With KISS off, use Setup → Scan Bluetooth → Connect & Read to identify this radio. Stop that Link session before selecting KISS / Bluetooth."))
            }
        }
        .studioDetailCanvas(studio)
        .sheet(isPresented: $setup) {
            NavigationStack {
                ScrollView { FerriteRadioPanel(openAPRS: { id in radioID = id.uuidString; setup = false }).padding() }
                    .studioDetailPage("Radtel Setup", symbol: "slider.horizontal.3", subtitle: "Verify your handheld over Bluetooth")
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { setup = false } } }
            }
        }
        .onAppear { selectRadio() }
        .onChange(of: route.event) { _, _ in selectRadio() }
    }
    private func selectRadio() {
        if route.origin == .radtel, let id = route.radioID, hub.radios.contains(where: { $0.id == id }) { radioID = id.uuidString }
        else if let active = manager.activeReceivers.first { radioID = active.radioID.uuidString }
        else if !hub.radios.contains(where: { $0.id.uuidString == radioID }) { radioID = hub.radios.first?.id.uuidString ?? "" }
    }
}

@MainActor struct RadtelPhoneContent: View {
    @Environment(\.phoneLive) private var live
    @State private var liveTools = false
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var receiver: RadtelAPRS
    @ObservedObject private var tools: APRSLocalToolsStore
    @ObservedObject private var hub: FerriteRadioHub
    @ObservedObject private var activity = RemoteAPRSLiveActivity.shared
    @ObservedObject private var route = APRSMessageRoute.shared
    @StateObject private var internetOverlay: PhoneAPRSISMapOverlay
    @AppStorage("phoneRadtelAPRSShowInternetOverlay") private var showAPRSIS = false
    @State private var endpoint = ""
    @State private var confirmsKISS = false
    @State private var allowBeacons = false
    @State private var allowMessages = false
    @State private var panel = Panel.map
    @State private var showTools = false
    @State private var tool = APRSDirectTool.history
    @State private var recipient = ""
    @State private var station: String?
    @State private var camera: MapCameraPosition = .automatic
    @State private var mapNavigation = APRSMapNavigation()
    @State private var mapVisibleRegion: MKCoordinateRegion?
    @State private var mapFilter = APRSMapFilter()
    @State private var selectedStation: String?
    @State private var reception: APRSReceptionRecord?
    @State private var diagnostics = false
    @State private var aprsSetup = false
    @State private var showInternetSettings = false
    @State private var showCarPlay = false
    @State private var isVisible = false
    @State private var mapInspection: MapInspection?
    private enum Panel: String, CaseIterable { case map = "Map", stations = "Stations", packets = "Packets", beacon = "Beacon" }
    private struct MapInspection: Identifiable {
        let station: APRSStationHistory.Station
        let recent: [APRSPacket]
        var id: String { station.id }
    }
    init(receiver: RadtelAPRS) {
        self.receiver = receiver
        tools = receiver.tools; hub = receiver.hub
        _internetOverlay = StateObject(wrappedValue: PhoneAPRSISMapOverlay())
    }
    private var stations: [APRSStationHistory.Station] { Array(tools.history.stations.values.sorted { $0.packet.time > $1.packet.time }.prefix(80)) }
    private func mappedStations(at date: Date) -> [APRSStationHistory.Station] {
        APRSMapOverlay.mappedStations(radio: tools.history,
            internet: showAPRSIS ? internetOverlay.history : nil, filter: mapFilter, at: date)
    }
    private var mapInspectionPackets: [APRSPacket] {
        (tools.history.recent + (showAPRSIS ? internetOverlay.history.recent : [])).sorted { $0.time > $1.time }
    }
    var body: some View {
        List {
            if live {
                LiveAPRSControls(showTools: $liveTools, panel: $panel, map: .map, panels: Panel.allCases)
            }
            if live && !liveTools { APRSMovementStatusView(navigation: receiver.navigation) }
            if !live || liveTools { connectionControls }
            switch panel {
            case .map: mapSection
            case .stations:
                Section("Heard stations") {
                    ForEach(stations) { station in
                        Button { self.station = station.id; tool = .stations; showTools = true } label: {
                            HStack(alignment: .top, spacing: 8) {
                                APRSActivitySymbol(symbol: station.positionSymbol)
                                VStack(alignment: .leading) {
                                    if studio { PhoneAPRSCallsign(value: station.id) } else { Text(station.id).bold() }
                                    Text(station.packet.body).font(.caption).lineLimit(2).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            case .packets:
                Section("Recent packets") {
                    ForEach(APRSPacketGroup.grouped(tools.history.recent).prefix(60)) { group in
                        let packet = group.packet
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                APRSActivitySymbol(symbol: APRSActivitySymbolSource.symbol(for: packet), packet: true)
                                if studio { PhoneAPRSCallsign(value: packet.source) } else { Text(packet.source).bold() }
                            }
                            APRSReceiveGroupLabel(group: group)
                            Text(packet.body).font(.caption.monospaced()).foregroundStyle(.secondary)
                            APRSInspectReceptionButton {
                                reception = .init(packet: packet, recent: tools.history.recent)
                            }
                        }
                    }
                }
            case .beacon: RadtelPhoneBeaconFields(receiver: receiver)
            }
        }
        .listStyle(.inset)
        .phoneAPRSList(live: live, studio: studio)
        .onAppear {
            if live, !receiver.active, stations.isEmpty { liveTools = true }
            isVisible = true
            endpoint = receiver.endpointID ?? receiver.packetEndpoints.first { $0.kind == .bluetoothLE }?.id ?? ""
            internetOverlay.setEnabled(showAPRSIS && panel == .map); openRoute()
        }
        .onChange(of: showAPRSIS) { _, enabled in
            internetOverlay.setEnabled(isVisible && enabled && panel == .map)
            if !enabled {
                mapInspection = nil
                if let selectedStation, tools.history.stations[selectedStation] == nil { self.selectedStation = nil }
            }
        }
        .onChange(of: panel) { _, value in internetOverlay.setEnabled(isVisible && showAPRSIS && value == .map) }
        .onChange(of: endpoint) { _, _ in confirmsKISS = false; allowBeacons = false; allowMessages = false }
        .onChange(of: receiver.connected) { _, connected in if connected { liveTools = false } }
        .onChange(of: receiver.connectionID) { _, _ in
            mapNavigation = APRSMapNavigation(); selectedStation = nil; camera = .automatic
        }
        .onChange(of: receiver.active) { _, active in if !active { confirmsKISS = false; allowBeacons = false; allowMessages = false } }
        .onChange(of: route.event) { _, _ in openRoute() }
        .onDisappear { isVisible = false; internetOverlay.setEnabled(false); receiver.cancelBeaconOperation() }
        .sheet(isPresented: $showInternetSettings) { PhoneAPRSISOverlayConnectionSheet() }
        .sheet(isPresented: $showCarPlay) { APRSCarPlayPreview() }
        .sheet(item: $mapInspection) { selection in
            NavigationStack { PhoneAPRSOverlayStationDetail(station: selection.station, recent: selection.recent) }
        }
        .sheet(item: $reception) { APRSReceptionInspectorView(record: $0) }
        .sheet(isPresented: $showTools, onDismiss: { selectedStation = nil; route.clear() }) { RadtelPhoneToolsView(receiver: receiver, panel: tool, recipient: recipient, initialStation: station).id(route.event) }
        .sheet(isPresented: $diagnostics) { RadioDiagnosticsView(targets: hub.diagnosticTargets, showsDone: true) }
        .sheet(isPresented: $aprsSetup) { FerriteAPRSSetupView(hub: hub, radioID: receiver.radioID) }
        .sheet(item: Binding(get: { receiver.beaconPreview }, set: { if $0 == nil { receiver.cancelBeaconReview() } })) { RadtelBeaconReviewView(receiver: receiver, preview: $0) }
    }
    private var mapSection: some View {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            let matching = mappedStations(at: timeline.date)
            let mapped = Array(matching.prefix(80))
            let submitted = showAPRSIS ? internetOverlay.mappedSubmittedBeacon(radio: tools.history, filter: mapFilter, at: .now) : nil
            let submittedItems = submitted.map { [APRSOfflineMapItem(submitted: $0, isOld: mapFilter.isOld(positionAt: $0.submittedAt, at: .now))] } ?? []
            let targets = mapped.compactMap { station in station.position.map { APRSMapTarget(id: station.id, position: $0) } }
                + (submitted.map { [APRSMapTarget(id: $0.id, position: $0.position)] } ?? [])
            let mapView = APRSOfflineMapContainer(camera: $camera, selection: $selectedStation,
                items: mapped.map { APRSOfflineMapItem(station: $0, isOld: mapFilter.isOld($0, at: timeline.date)) } + submittedItems,
                onUserGesture: { mapNavigation.followingID = nil },
                onVisibleRegionChange: { mapVisibleRegion = $0 }) {
                Map(position: $camera) {
                    if let submitted {
                        Annotation(submitted.label, coordinate: .init(latitude: submitted.position.latitude, longitude: submitted.position.longitude)) {
                            APRSMapSelectionButton(selection: $selectedStation, id: submitted.id, title: submitted.label) {
                                APRSSubmittedBeaconMapIcon(beacon: submitted, isSelected: selectedStation == submitted.id)
                                    .opacity(mapFilter.isOld(positionAt: submitted.submittedAt, at: .now) ? 0.4 : 1)
                            }
                        }.annotationTitles(.hidden)
                    }
                    ForEach(mapped) { station in
                        if let position = station.position {
                            Annotation(station.id, coordinate: .init(latitude: position.latitude, longitude: position.longitude)) {
                                APRSMapSelectionButton(selection: $selectedStation, id: station.id) {
                                    PhoneAPRSOverlayMapIcon(station: station, isSelected: selectedStation == station.id)
                                        .opacity(mapFilter.isOld(station, at: timeline.date) ? 0.4 : 1)
                                }
                            }.annotationTitles(.hidden)
                            if station.trail.count > 1 {
                                MapPolyline(coordinates: station.trail.map { .init(latitude: $0.position.latitude, longitude: $0.position.longitude) })
                                    .stroke((station.positionReceivedVia?.isRF == false ? Color.purple : .cyan)
                                        .opacity(mapFilter.isOld(station, at: timeline.date) ? 0.25 : 0.7), lineWidth: 2)
                            }
                        }
                    }
                }
                .onMapCameraChange(frequency: .onEnd) { context in
                    mapVisibleRegion = context.region
                    if camera.positionedByUser { mapNavigation.followingID = nil }
                }
            }
            Group {
                if live && !liveTools {
                    LiveAPRSMap(
                        source: showAPRSIS ? "Radtel + IS" : "Radtel", connected: receiver.connected,
                        access: receiver.connected ? receiver.accessLabel : "Radio offline",
                        reports: mapped.map(LiveAPRSReport.init), submitted: submitted,
                        unpositioned: stations.filter { $0.position == nil }.map(LiveAPRSReport.init),
                        recentPackets: { tools.history.recent.prefix(8).map(LiveAPRSPacket.init) },
                        targets: targets, navigation: $mapNavigation, camera: $camera, selected: $selectedStation,
                        visibleRegion: mapVisibleRegion, tools: { liveTools = true },
                        stations: { panel = .stations }, packets: { panel = .packets },
                        inspect: { id in
                            if let found = mapped.first(where: { $0.id == id }) ?? tools.history.stations[id] {
                                mapInspection = .init(station: found, recent: mapInspectionPackets)
                            }
                        }) { mapView }
                } else {
                    Section {
                        PhoneAPRSISOverlayControls(isOn: $showAPRSIS, overlay: internetOverlay,
                            openInternet: { showInternetSettings = true })
                        APRSMapFilterControls(filter: $mapFilter)
                        mapView
                            .frame(height: 310).mapControls { MapCompass(); MapScaleView() }
                            .phoneAPRSMapBorder(studio)
                        Text("\(mapped.count) of \(matching.count) received positions shown\(showAPRSIS ? " · APRS-IS overlay" : "")\(submitted == nil ? "" : " + submitted beacon")")
                            .font(.caption).foregroundStyle(.secondary)
                        APRSMapNavigationControls(navigation: $mapNavigation, camera: $camera, selection: $selectedStation,
                            targets: targets, visibleRegion: mapVisibleRegion)
                        if let submitted {
                            APRSSubmittedBeaconSummary(beacon: submitted, showOnMap: {
                                selectedStation = submitted.id
                                camera = .region(.init(center: .init(latitude: submitted.position.latitude, longitude: submitted.position.longitude),
                                    latitudinalMeters: 30_000, longitudinalMeters: 30_000))
                            })
                        }
                        if let station = mapped.first(where: { $0.id == selectedStation }) {
                            PhoneAPRSCallsign(value: station.id)
                            APRSMapSymbolSummary(symbol: station.positionSymbol)
                            APRSMapPositionSummary(positionAt: station.positionAt, lastPacketAt: station.packet.time,
                                receivedVia: station.positionReceivedVia, at: timeline.date)
                            Button("Inspect station", systemImage: "info.circle") {
                                mapInspection = .init(station: station, recent: mapInspectionPackets)
                            }
                            if tools.history.stations[station.id] != nil {
                                Button("Radio station tools", systemImage: "radio") {
                                    guard tools.history.stations[station.id] != nil else { return }
                                    self.station = station.id; tool = .stations; showTools = true
                                }
                            } else {
                                Text("Internet-only station · read-only overlay details.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } else if mapped.isEmpty {
                            Text("No positions match these input and age filters.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .onChange(of: targets.map(\.id)) { _, ids in
                if let selectedStation, !ids.contains(selectedStation) { self.selectedStation = nil }
            }
        }
    }

    @ViewBuilder private var connectionControls: some View {
        Section {
            Text(receiver.status).foregroundStyle(receiver.phase == .attention ? Color.orange : .secondary)
            DisclosureGroup("Connection health") { APRSConnectionHealthView { receiver.connectionHealth } }
            DisclosureGroup("Packet setup summary") { APRSSetupSummaryView { receiver.packetSetupSummary } }
            APRSMovementStatusView(navigation: receiver.navigation)
            if receiver.active {
                Button(receiver.phase == .stopping ? "Closing Bluetooth…" : "Stop Radtel APRS", role: .destructive) { receiver.stop() }.disabled(receiver.phase == .stopping)
                Text(receiver.accessLabel).font(.caption)
            } else {
                Picker("Bluetooth radio", selection: $endpoint) {
                    Text("Select verified Bluetooth").tag("")
                    ForEach(receiver.packetEndpoints.filter { $0.kind == .bluetoothLE }) { Text($0.label).tag($0.id) }
                }
                if hub.sessions[endpoint]?.active == true {
                    Text("Bluetooth Link owns this endpoint. Stop it, then select KISS / Bluetooth on the handheld.").font(.caption)
                    Button("Stop Bluetooth State Session") { hub.stop(endpoint); confirmsKISS = false }
                }
                Toggle("This is my selected radio with KISS / Bluetooth enabled", isOn: $confirmsKISS)
                Toggle("Enable reviewed beacons for this connection", isOn: $allowBeacons).disabled(receiver.beaconRecoveryRequired)
                Toggle("Enable messages for this connection", isOn: $allowMessages).disabled(receiver.beaconRecoveryRequired)
                Button("Start Bluetooth KISS") {
                    UserDefaults.standard.set(PhoneAPRSSource.radtel.rawValue, forKey: "remoteAPRSSource")
                    receiver.start(endpointID: endpoint, confirmsCableAndKISS: confirmsKISS, allowBeaconTransmit: allowBeacons, allowMessageTransmit: allowMessages)
                }.disabled(endpoint.isEmpty || !confirmsKISS || receiver.startBlocker(endpointID: endpoint) != nil)
                if !endpoint.isEmpty, let blocker = receiver.startBlocker(endpointID: endpoint) { Text(blocker).font(.caption).foregroundStyle(.orange) }
            }
            Text("\(receiver.packetCount) packets this connection · \(tools.history.stations.count) saved stations").font(.caption)
            Text("No Mac or B.B. Link required. Reception can continue while locked or using another app. Sending and automatic ACKs require the foreground; transmit access resets in the background. KISS cannot verify current radio settings.").font(.caption).foregroundStyle(.secondary)
            Toggle("Show APRS Live Activity", isOn: $activity.enabled)
            if let notice = activity.notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
            Button("CarPlay Map & Options", systemImage: "car.fill") { showCarPlay = true }
            Button("APRS Tools · History, Messages & Health", systemImage: "tray.full") { tool = .history; station = nil; showTools = true }
            Button("Messages & Contacts", systemImage: "text.bubble") { tool = .messages; station = nil; showTools = true }
            Button("Reviewed APRS Setup & Handoff", systemImage: "slider.horizontal.3") { aprsSetup = true }
            Button("Diagnostics & Support", systemImage: "stethoscope") { diagnostics = true }
            DisclosureGroup("Radio setup") { Text(RadtelAPRS.bluetoothSetupGuide).font(.caption) }
        } header: {
            if studio {
                PhoneStudio.heading("Direct Radtel", symbol: PhoneAPRSSource.radtel.symbol, subtitle: "Bluetooth KISS")
                    .textCase(nil)
            } else { Text("Direct Radtel · Bluetooth KISS") }
        }
        .listRowBackground(studio ? PhoneStudio.surface : nil)
        if !live {
            Section {
                PhoneAPRSPanelPicker(items: Panel.allCases, selection: $panel)
                if !receiver.connected { Text("Saved history · reception is not active.").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    private func openRoute() {
        guard route.event != nil, route.origin == .radtel, route.radioID == receiver.radioID else { return }
        tool = route.destination == .messages ? .messages : .stations
        recipient = route.source; station = tool == .stations ? route.source : nil; showTools = true
    }
}

@MainActor private struct RadtelPhoneBeaconFields: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var receiver: RadtelAPRS
    @StateObject private var location = RemoteBeaconLocation()
    @Environment(\.scenePhase) private var scenePhase
    @State private var locationProblem: String?
    var body: some View {
        Section("Reviewed position beacon") {
            APRSTransmitRouteView(route: receiver.transmitRoute)
            Toggle("Enable reviewed beacons", isOn: Binding(get: { receiver.beaconTransmitEnabled }, set: { receiver.setBeaconAccess($0) }))
                .disabled(!receiver.connected || !receiver.beaconWriteCapable || receiver.beaconRecoveryRequired)
            TextField("My callsign / SSID", text: $receiver.beaconDraft.callsign).autocorrectionDisabled().textInputAutocapitalization(.characters).disabled(receiver.messageStationLocked)
            TextField("Path · blank for direct RF", text: $receiver.beaconDraft.path).autocorrectionDisabled().textInputAutocapitalization(.characters).disabled(receiver.messageStationLocked)
            TextField("Latitude · north + / south −", text: $receiver.beaconDraft.latitude).keyboardType(.numbersAndPunctuation)
                .disabled(location.locating)
            TextField("Longitude · east + / west −", text: $receiver.beaconDraft.longitude).keyboardType(.numbersAndPunctuation)
                .disabled(location.locating)
            Button(location.locating ? "Getting iPhone GPS…" : "Use iPhone GPS", systemImage: "location") {
                receiver.cancelBeaconOperation()
                locationProblem = nil
                location.request()
            }.disabled(location.locating || receiver.beaconSending || receiver.navigation.armed)
            if let locationProblem { Text(locationProblem).font(.caption).foregroundStyle(.orange) }
            else if !location.status.isEmpty { Text(location.status).font(.caption).foregroundStyle(.secondary) }
            Text("Use iPhone GPS gets one foreground fix for this beacon. For continuing updates, choose This device → Start Position Updates below. Review and confirm before sending.")
                .font(.caption).foregroundStyle(.secondary)
            APRSBeaconSymbolPicker(symbol: $receiver.beaconDraft.symbol)
            TextField("Comment · up to 43 ASCII characters", text: $receiver.beaconDraft.comment)
            APRSBeaconNavigationView(navigation: receiver.navigation,
                latitude: $receiver.beaconDraft.latitude, longitude: $receiver.beaconDraft.longitude,
                review: receiver.reviewMovementSession)
                .disabled(location.locating)
            if let blocker = receiver.beaconBlocker { Text(blocker).font(.caption).foregroundStyle(.orange) }
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Button("Review Beacon…") { receiver.reviewBeacon() }.disabled(location.locating || receiver.beaconBlocker != nil)
            }
            Text("Check the position and radio settings before sending. Automatic movement beacons need the separate reviewed arm and remain foreground-only on iPhone.").font(.caption).foregroundStyle(.secondary)
            if let result = receiver.beaconResult { Text(result).font(.callout).textSelection(.enabled) }
            RadtelPhoneRecoveryView(receiver: receiver)
            APRSSentBeaconHistoryButton(store: receiver.sentBeaconHistory, currentCallsign: receiver.beaconDraft.callsign)
        }
        .listRowBackground(studio ? PhoneStudio.surface : nil)
        .onChange(of: location.fix) { _, fix in
            guard scenePhase != .background, let fix else { return }
            do {
                let position = try APRSPositionFix(source: .device, provider: "this-device",
                    latitude: fix.coordinate.latitude, longitude: fix.coordinate.longitude,
                    timestamp: fix.timestamp, receivedAt: .now, accuracy: fix.horizontalAccuracy)
                receiver.navigation.importSnapshot(position)
            } catch { locationProblem = "Unable to use this iPhone GPS fix. Try again or enter coordinates." }
        }
        // The system permission prompt can briefly make the scene inactive.
        // Keep that explicit request alive; actual backgrounding cancels it.
        .onChange(of: scenePhase) { _, phase in if phase == .background { location.cancel() } }
        .onDisappear { location.cancel(); receiver.cancelBeaconOperation(preserveMovement: true) }
    }
}

@MainActor struct RadtelPhoneToolsView: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var receiver: RadtelAPRS
    @State var panel = APRSDirectTool.history
    @State var recipient = ""
    var initialStation: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                PhoneAPRSPanelPicker(items: APRSDirectTool.allCases, selection: $panel, title: "APRS tools")
                    .padding(.horizontal).padding(.vertical, studio ? 10 : nil)
                APRSDataToolsButtons(link: receiver.tools).padding(.bottom, 8)
                switch panel {
                case .history: APRSDirectHistoryView(link: receiver.tools)
                case .stations: APRSDirectStationsView(link: receiver.tools, initialStationID: initialStation) { recipient = $0; panel = .messages }
                case .messages: RadtelPhoneMessagesView(receiver: receiver, recipient: $recipient)
                case .health: RadtelAPRSHealthView(receiver: receiver)
                }
            }
            .studioDetailPage("Radtel APRS Tools", symbol: "tray.full", subtitle: "Direct Bluetooth KISS")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

@MainActor struct RadtelPhoneRecoveryView: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var receiver: RadtelAPRS
    var body: some View {
        if receiver.beaconRecoveryRequired {
            let warning: LocalizedStringKey = "An earlier packet write failed or was interrupted. Stop reception, restart the radio and restore KISS / Bluetooth before acknowledging recovery."
            if studio {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            } else { Text(warning).font(.caption).foregroundStyle(.orange) }
            Button("I Restarted the Radio and Restored KISS / Bluetooth") { receiver.acknowledgeBeaconRecovery() }.disabled(receiver.active)
        }
    }
}
