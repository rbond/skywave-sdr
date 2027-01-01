import CoreLocation
import MapKit
import SwiftUI

/// The same direct packet workflow on Mac and iPhone. It never controls USB audio.
@MainActor
struct BBLinkAPRSView: View {
    @Environment(\.phoneLive) private var live
    @State private var liveTools = false
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var model: BBLinkAPRSSession
    @ObservedObject private var liveActivity = RemoteAPRSLiveActivity.shared
    @StateObject private var internetOverlay = PhoneAPRSISMapOverlay()
    @AppStorage("phoneBBLinkAPRSShowInternetOverlay") private var showInternetOverlay = false
    @State private var showInternetSettings = false
    @State private var inspectedMapStation: APRSStationHistory.Station?
    @State private var isVisible = false
    @State private var showCarPlay = false
    @State private var showPacketSetup = false
    @State private var reception: APRSReceptionRecord?
    @State private var showTools = false
    @State private var toolsPanel = APRSDirectTool.stations
    @State private var toolsStation: String?
    @State private var toolsRecipient = ""
    @ObservedObject private var messageRoute = APRSMessageRoute.shared
    @State private var allowTransmit = false
    @State private var panel = Panel.map
    @State private var messagesOnly = false
    @AppStorage("phoneBBLinkBeaconLatitude") private var latitude = ""
    @AppStorage("phoneBBLinkBeaconLongitude") private var longitude = ""
    @AppStorage("phoneBBLinkBeaconSymbol") private var symbol = "["
    @AppStorage("phoneBBLinkBeaconComment") private var comment = ""
    @State private var camera: MapCameraPosition = .automatic
    @State private var mapNavigation = APRSMapNavigation()
    @State private var mapVisibleRegion: MKCoordinateRegion?
    @State private var mapFilter = APRSMapFilter()
    @State private var selectedMapStation: String?

    private enum Panel: String, CaseIterable { case map = "Map", stations = "Stations", packets = "Packets", beacon = "Beacon" }
    private var stations: [APRSStationHistory.Station] {
        Array(model.history.stations.values.sorted { $0.packet.time > $1.packet.time }.prefix(80))
    }
    private var coordinates: (Double, Double)? {
        guard let lat = Double(latitude), let lon = Double(longitude), lat.isFinite, lon.isFinite,
              (-90...90).contains(lat), (-180...180).contains(lon) else { return nil }
        return (lat, lon)
    }

    var body: some View {
        List {
            if live {
                LiveAPRSControls(showTools: $liveTools, panel: $panel, map: .map, panels: Panel.allCases)
            }
            if live && !liveTools { APRSMovementStatusView(navigation: model.navigation) }
            if !live || liveTools { connectionControls }
            switch panel {
            case .map: mapSection
            case .stations: stationSection
            case .packets: packetSection
            case .beacon: beaconSection
            }
            if let result = model.result {
                Section("Beacon result") { Text(result).font(.callout).textSelection(.enabled) }
            }
        }
        .listStyle(.inset)
        .phoneAPRSList(live: live, studio: studio)
        .sheet(isPresented: $showCarPlay) { APRSCarPlayPreview() }
        .sheet(isPresented: $showPacketSetup) { BBLinkPacketSetupView(session: model) }
        .sheet(item: $reception) { APRSReceptionInspectorView(record: $0) }
        .sheet(isPresented: $showInternetSettings) { PhoneAPRSISOverlayConnectionSheet() }
        .sheet(item: $inspectedMapStation) { station in
            NavigationStack { PhoneAPRSOverlayStationDetail(station: station, recent: mapReceptionPackets) }
        }
        .sheet(isPresented: $showTools, onDismiss: { messageRoute.clear() }) {
            APRSDirectToolsView(link: model, panel: toolsPanel, recipient: toolsRecipient, initialStationID: toolsStation)
                .id(messageRoute.event)
        }
        .onChange(of: messageRoute.event) { _, event in if event != nil { openMessageNotification() } }
        .onAppear {
            if live, !model.running, stations.isEmpty { liveTools = true }
            isVisible = true
            internetOverlay.setEnabled(showInternetOverlay && panel == .map)
            if messageRoute.event != nil { openMessageNotification() }
        }
        .onChange(of: showInternetOverlay) { _, enabled in
            selectedMapStation = nil; inspectedMapStation = nil
            mapNavigation = APRSMapNavigation()
            internetOverlay.setEnabled(isVisible && enabled && panel == .map)
        }
        .onChange(of: panel) { _, panel in
            internetOverlay.setEnabled(isVisible && showInternetOverlay && panel == .map)
        }
        .sheet(item: Binding(get: { model.preview }, set: { if $0 == nil { model.cancelReview() } })) { preview in
            NavigationStack {
                Form {
                    Section("Review RF beacon") {
                        Text(model.adapterName).font(.headline)
                        Text(preview.packet.tnc2).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: studio)
                        if let route = preview.route { APRSTransmitRouteView(route: route) }
                        if let position = preview.position {
                            TimelineView(.periodic(from: .now, by: 1)) { timeline in Text(position.summary(at: timeline.date)).font(.caption) }
                        } else { Text("Manual / saved position · GPS freshness is not known.").font(.caption) }
                        Text("This packet will be sent through B.B. Link and its paired Kenwood. Confirm the callsign, position, path and the packet band set on the radio.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    TimelineView(.periodic(from: .now, by: 1)) { timeline in
                        Section {
                            Button("Transmit Beacon Once") { model.transmit() }
                                .disabled(timeline.date >= preview.expiresAt || model.beaconBlocker != nil)
                            Text(timeline.date >= preview.expiresAt ? "Preview expired. Cancel and review again." : "Expires in \(max(0, Int(preview.expiresAt.timeIntervalSince(timeline.date)))) seconds.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .studioDetailPage("Beacon Preview", symbol: "location", subtitle: "Kenwood transmission through B.B. Link")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.cancelReview() } } }
            }
            .frame(minWidth: 300, minHeight: 300)
        }
        .onChange(of: model.radioConnected) { _, connected in if connected { liveTools = false } }
        .onChange(of: model.running) { _, _ in allowTransmit = false }
        .onChange(of: model.activitySessionID) { _, _ in
            mapNavigation = APRSMapNavigation(); selectedMapStation = nil; camera = .automatic
        }
        .onChange(of: comment) { _, _ in model.navigation.disarm("Beacon comment changed; review movement again."); model.cancelReview() }
        .onChange(of: symbol) { _, _ in model.navigation.disarm("Beacon symbol changed; review movement again."); model.cancelReview() }
        .onDisappear {
            isVisible = false
            internetOverlay.setEnabled(false)
            model.navigation.stop("APRS page closed; movement session stopped."); model.cancelReview()
            if model.scanning { model.stop(reason: "Scan stopped. Scan again when ready.") }
        }
    }

    @ViewBuilder private var connectionControls: some View {
        connectionSection
        if !live {
            Section {
                PhoneAPRSPanelPicker(items: Panel.allCases, selection: $panel)
                if !model.running, model.packetCount > 0 {
                    Text("Saved APRS history · reception is stopped.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }

    private var connectionSection: some View {
        Section {
            APRSMovementStatusView(navigation: model.navigation)
            Label(model.status, systemImage: model.radioConnected ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
            DisclosureGroup("Connection health") { APRSConnectionHealthView { model.connectionHealth } }
            DisclosureGroup("Packet setup summary") { APRSSetupSummaryView { model.packetSetupSummary } }
            if model.stopping {
                ProgressView("Disconnecting B.B. Link…")
            } else if model.running || model.reconnecting {
                LabeledContent("Adapter", value: model.adapterConnected ? "Connected" : "Connecting")
                LabeledContent("Paired radio", value: model.radioConnected ? "Connected" : "Unconfirmed")
                Text("\(model.packetCount) packets · \(model.transmitEnabled ? "Reviewed beacons enabled" : "Receive only")")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Stop B.B. Link APRS", role: .destructive) { model.stop() }
                Toggle("Enable APRS transmit", isOn: Binding(get: { model.transmitEnabled }, set: { model.setBeaconAccess($0) }))
                    .disabled(model.configuringRadio || model.sending)
            } else {
                TextField("My callsign / SSID", text: $model.callsign).autocorrectionDisabled().textInputAutocapitalization(.characters)
                TextField("Digipeater path (blank = direct RF)", text: $model.path).autocorrectionDisabled().textInputAutocapitalization(.characters)
                Toggle("Enable APRS transmit", isOn: $allowTransmit)
                Button(model.scanning ? "Scanning…" : "Scan for B.B. Link") { model.scan() }.disabled(model.scanning)
                ForEach(model.devices) { device in
                    Button { model.connect(device, allowTransmit: allowTransmit) } label: {
                        Label("Connect \(device.name)", systemImage: "dot.radiowaves.left.and.right")
                    }
                }
            }
            Text("No Mac required. Reception continues while locked or using another app. Review and send in the foreground. Optional listening recovery is in APRS Tools → Health; Stop cancels it.")
                .font(.caption).foregroundStyle(.secondary)
            Button("CarPlay Map & Options", systemImage: "car.fill") { showCarPlay = true }
            Toggle("Show APRS Live Activity", isOn: $liveActivity.enabled)
            Button("Packet Setup & Presets", systemImage: "slider.horizontal.3") { showPacketSetup = true }
                .disabled(model.sending || model.stopping)
            Button("APRS Tools · History, Messages & Health", systemImage: "tray.full") { toolsPanel = .history; toolsStation = nil; showTools = true }
            if let settings = model.packetSettings {
                Text("Last read · Band \(settings.band == 0 ? "A" : "B") · \(PacketRadioSettings.mhz(settings.selected.frequency)) MHz · \(settings.bitsPerSecond) bps")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let notice = liveActivity.notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
            DisclosureGroup("Radio setup and capabilities") {
                Text("Pair the adapter to your Kenwood using B.B. Link Configurator first, then close the configurator and other packet apps. Stop existing USB packet or audio sessions. Set Menu 983 (KISS) to Bluetooth and confirm the packet band, frequency and speed on the radio.")
                Text("Packet Setup can read and review supported TH-D74 packet settings through B.B. Link. The adapter may enable KISS according to its Control Frequency setting. Broader configuration snapshots remain USB-only on the Mac; B.B. Link provides no audio or I/Q.")
            }.font(.caption).foregroundStyle(.secondary)
        } header: {
            if studio {
                PhoneStudio.heading("Kenwood", symbol: PhoneAPRSSource.bbLink.symbol, subtitle: "B.B. Link Bluetooth adapter")
                    .textCase(nil)
            } else { Text("Kenwood · B.B. Link") }
        }
        .listRowBackground(studio ? PhoneStudio.surface : nil)
    }

    private func openMessageNotification() {
        toolsPanel = messageRoute.destination == .stations ? .stations : .messages
        toolsStation = messageRoute.destination == .stations ? messageRoute.source : nil
        toolsRecipient = messageRoute.destination == .messages ? messageRoute.source : ""
        showTools = true
    }

    private var mapSection: some View {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            let matching = APRSMapOverlay.mappedStations(radio: model.history,
                internet: showInternetOverlay ? internetOverlay.history : nil,
                filter: mapFilter, at: timeline.date)
            let mapped = Array(matching.prefix(80))
            let submitted = showInternetOverlay ? internetOverlay.mappedSubmittedBeacon(radio: model.history, filter: mapFilter, at: .now) : nil
            let submittedItems = submitted.map { [APRSOfflineMapItem(submitted: $0, isOld: mapFilter.isOld(positionAt: $0.submittedAt, at: .now))] } ?? []
            let targets = mapped.compactMap { station in station.position.map { APRSMapTarget(id: station.id, position: $0) } }
                + (submitted.map { [APRSMapTarget(id: $0.id, position: $0.position)] } ?? [])
            let mapView = APRSOfflineMapContainer(camera: $camera, selection: $selectedMapStation,
                items: mapped.map { APRSOfflineMapItem(station: $0, isOld: mapFilter.isOld($0, at: timeline.date)) } + submittedItems,
                onUserGesture: { mapNavigation.followingID = nil },
                onVisibleRegionChange: { mapVisibleRegion = $0 }) {
                Map(position: $camera) {
                    if let submitted {
                        Annotation(submitted.label, coordinate: .init(latitude: submitted.position.latitude, longitude: submitted.position.longitude)) {
                            APRSMapSelectionButton(selection: $selectedMapStation, id: submitted.id, title: submitted.label) {
                                APRSSubmittedBeaconMapIcon(beacon: submitted, isSelected: selectedMapStation == submitted.id)
                                    .opacity(mapFilter.isOld(positionAt: submitted.submittedAt, at: .now) ? 0.4 : 1)
                            }
                        }.annotationTitles(.hidden)
                    }
                    ForEach(mapped, id: \.packet.station) { station in
                        if station.trail.count > 1 {
                            MapPolyline(coordinates: station.trail.map { .init(latitude: $0.position.latitude, longitude: $0.position.longitude) })
                                .stroke((station.positionReceivedVia?.isRF == false ? Color.purple : .cyan)
                                    .opacity(mapFilter.isOld(station, at: timeline.date) ? 0.25 : 0.65), lineWidth: 2)
                        }
                        if let position = station.position {
                            Annotation(station.packet.station, coordinate: CLLocationCoordinate2D(latitude: position.latitude, longitude: position.longitude)) {
                                APRSMapSelectionButton(selection: $selectedMapStation, id: station.id) {
                                    PhoneAPRSOverlayMapIcon(station: station, isSelected: selectedMapStation == station.id)
                                        .opacity(mapFilter.isOld(station, at: timeline.date) ? 0.4 : 1)
                                }
                            }.annotationTitles(.hidden)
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
                        source: showInternetOverlay ? "B.B. Link + IS" : "B.B. Link", connected: model.radioConnected,
                        access: model.radioConnected ? (model.transmitEnabled ? "Reviewed beacons enabled" : "Receive only") : "Radio unconfirmed",
                        reports: mapped.map(LiveAPRSReport.init), submitted: submitted,
                        unpositioned: stations.filter { $0.position == nil }.map(LiveAPRSReport.init),
                        recentPackets: { model.history.recent.prefix(8).map(LiveAPRSPacket.init) },
                        targets: targets, navigation: $mapNavigation, camera: $camera, selected: $selectedMapStation,
                        visibleRegion: mapVisibleRegion, tools: { liveTools = true },
                        stations: { panel = .stations }, packets: { panel = .packets },
                        inspect: { id in
                            inspectedMapStation = mapped.first { $0.id == id } ?? model.history.stations[id]
                        }) { mapView }
                } else {
                    Section("Map positions · up to 80") {
                        PhoneAPRSISOverlayControls(isOn: $showInternetOverlay, overlay: internetOverlay,
                            openInternet: { showInternetSettings = true })
                        APRSMapFilterControls(filter: $mapFilter)
                        mapView
                            .frame(height: 300).phoneAPRSMapBorder(studio).listRowInsets(EdgeInsets())
                        Text("\(mapped.count) of \(matching.count) received positions shown\(showInternetOverlay ? " · APRS-IS overlay" : "")\(submitted == nil ? "" : " + submitted beacon")")
                            .font(.caption).foregroundStyle(.secondary)
                        APRSMapNavigationControls(navigation: $mapNavigation, camera: $camera, selection: $selectedMapStation,
                            targets: targets, visibleRegion: mapVisibleRegion)
                        if let submitted {
                            APRSSubmittedBeaconSummary(beacon: submitted, showOnMap: {
                                selectedMapStation = submitted.id
                                camera = .region(.init(center: .init(latitude: submitted.position.latitude, longitude: submitted.position.longitude),
                                    latitudinalMeters: 30_000, longitudinalMeters: 30_000))
                            })
                        }
                        if let station = mapped.first(where: { $0.id == selectedMapStation }) {
                            PhoneAPRSCallsign(value: station.id)
                            APRSMapSymbolSummary(symbol: station.positionSymbol)
                            APRSMapPositionSummary(positionAt: station.positionAt, lastPacketAt: station.packet.time,
                                receivedVia: station.positionReceivedVia, at: timeline.date)
                            Button("Inspect station", systemImage: "info.circle") { inspectedMapStation = station }
                            if model.history.stations[station.id] != nil {
                                Button("Radio station tools", systemImage: "antenna.radiowaves.left.and.right") {
                                    guard model.history.stations[station.id] != nil else { return }
                                    toolsPanel = .stations; toolsStation = station.id; showTools = true
                                }
                            } else {
                                Text("Internet-only station · receive-only map details")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } else {
                            Text(mapped.isEmpty ? "No positions match these input and age filters." : "Tap a station for its position age and input.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .onChange(of: targets.map(\.id)) { _, ids in
                if let selectedMapStation, !ids.contains(selectedMapStation) { self.selectedMapStation = nil }
            }
        }
    }

    private var mapReceptionPackets: [APRSPacket] {
        (model.history.recent + (showInternetOverlay ? internetOverlay.history.recent : []))
            .sorted { $0.time > $1.time }
    }

    private var stationSection: some View {
        Section("Recent stations · \(stations.count)") {
            ForEach(stations, id: \.packet.station) { station in
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        APRSActivitySymbol(symbol: station.positionSymbol)
                        PhoneAPRSCallsign(value: station.packet.station)
                    }
                    Text(station.packet.time, style: .relative).font(.caption).foregroundStyle(.secondary)
                    if let position = station.position {
                        Text(String(format: "%.5f, %.5f", position.latitude, position.longitude))
                            .font(.system(.caption, design: .monospaced))
                    }
                    Text(station.packet.body).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    if !station.weatherSummary.isEmpty { Text(station.weatherSummary).font(.caption) }
                    Button("Details & Messages") { toolsPanel = .stations; toolsStation = station.id; showTools = true }
                }
            }
            if stations.isEmpty { Text("No stations heard in this connection yet.").foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private var packetSection: some View {
        Section {
            Toggle("Messages only", isOn: $messagesOnly)
            Text("Received messages, bulletins and acknowledgements are shown here. Open APRS Tools → Messages for conversations and reviewed sending.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Section("Latest packets · up to 60") {
            let packets = Array(model.history.recent.filter { !messagesOnly || APRSMessage.parse($0) != nil }.prefix(60))
            ForEach(APRSPacketGroup.grouped(packets)) { group in
                let packet = group.packet
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        APRSActivitySymbol(symbol: APRSActivitySymbolSource.symbol(for: packet), packet: true)
                        PhoneAPRSCallsign(value: packet.source)
                        Spacer()
                        Text(packet.time, style: .time).font(.caption)
                    }
                    APRSReceiveGroupLabel(group: group)
                    Text("\(packet.source)>\(packet.destination)\(packet.path.map { "," + $0 }.joined()):\(packet.body)")
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    APRSInspectReceptionButton {
                        reception = .init(packet: packet, recent: model.history.recent)
                    }
                }
            }
            if packets.isEmpty { Text("No matching packets received yet.").foregroundStyle(.secondary) }
        }
    }

    private var beaconSection: some View {
        Section("Beacon position · \(model.callsign.isEmpty ? "Set callsign before connecting" : model.callsign)") {
            if let blocker = model.beaconBlocker { Text(blocker).font(.callout).foregroundStyle(.orange) }
            TextField("Latitude in decimal degrees", text: $latitude).keyboardType(.numbersAndPunctuation)
            TextField("Longitude in decimal degrees", text: $longitude).keyboardType(.numbersAndPunctuation)
            APRSBeaconNavigationView(navigation: model.navigation, latitude: $latitude, longitude: $longitude,
                review: { model.reviewMovementSession(symbol: symbol, comment: comment) })
            APRSBeaconSymbolPicker(symbol: $symbol)
            TextField("Comment (43 ASCII characters)", text: $comment).autocorrectionDisabled()
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Button(model.sending ? "Submitting to Bluetooth…" : "Review Beacon") {
                    if let coordinates {
                        model.review(latitude: coordinates.0, longitude: coordinates.1, symbol: symbol, comment: comment)
                    }
                }.disabled(model.beaconBlocker != nil || coordinates == nil)
            }
            APRSSentBeaconHistoryButton(store: model.sentBeaconHistory, currentCallsign: model.callsign)
        }
        .listRowBackground(studio ? PhoneStudio.surface : nil)
    }
}
