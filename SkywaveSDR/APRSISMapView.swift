import MapKit
import SwiftUI

/// The Internet feed has its own connection, verified sender and message tools.
@MainActor struct APRSISMapView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @ObservedObject var service: MacAPRSISService
    @ObservedObject private var client: APRSISSession
    @ObservedObject private var tools: APRSLocalToolsStore
    @ObservedObject private var inbox: APRSMessageInbox
    @ObservedObject private var internetRoute = APRSISActivityRoute.shared
    @StateObject private var location = APRSObserverLocation()
    @State private var requestedLocation = false
    @State private var showConnection = true
    @State private var showAdvanced = false
    @State private var showHistory = false
    @State private var mapFilter = APRSMapFilter()
    @State private var camera: MapCameraPosition = .automatic
    @StateObject private var mapLocation = APRSMacMapLocation()
    @State private var mapNavigation = APRSMapNavigation()
    @State private var mapVisibleRegion: MKCoordinateRegion?
    @State private var selection: String?
    @State private var panel = Panel.packets
    @State private var error: String?
    @State private var feedNotice: String?
    @State private var mapAreaNotice: String?
    @State private var mapAreaError: String?
    @State private var selectedMapArea = false
    @State private var notificationSource = ""
    @State private var showNotificationStation = false
    @State private var reception: APRSReceptionRecord?
    @State private var compose: APRSISMessageComposeRequest?
    @State private var date = Date.now
    @Environment(\.openWindow) private var openWindow

    private enum Panel: String, CaseIterable, Identifiable {
        case packets = "Packets", stations = "Stations", messages = "Messages", beacon = "Beacon"
        var id: Self { self }
    }
    init(service: MacAPRSISService) {
        self.service = service
        client = service.client; tools = service.tools; inbox = service.inbox
    }
    private var mapped: [APRSStationHistory.Station] {
        mapFilter.mappedStations(from: Array(tools.history.stations.values), at: date)
    }
    private var submitted: APRSSubmittedBeacon? {
        let beacon = service.submittedBeacon
        return mapFilter.submittedBeacon(beacon,
            latestReceivedAt: beacon.flatMap { tools.history.stations[$0.source]?.positionAt }, at: .now)
    }
    private var offlineItems: [APRSOfflineMapItem] {
        mapped.prefix(350).map { APRSOfflineMapItem(station: $0, isOld: mapFilter.isOld($0, at: date)) }
            + (submitted.map { [APRSOfflineMapItem(submitted: $0, isOld: mapFilter.isOld(positionAt: $0.submittedAt, at: .now))] } ?? [])
    }
    private var mapTargets: [APRSMapTarget] {
        mapped.prefix(350).compactMap { station in
            station.position.map { APRSMapTarget(id: station.id, position: $0) }
        } + (submitted.map { [APRSMapTarget(id: $0.id, position: $0.position)] } ?? [])
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header.studioMapPanel(studio)
                APRSISAutomaticBeaconStatusView(automatic: service.transmitter.automatic)
                DisclosureGroup("Connection & feed", isExpanded: $showConnection) {
                    VStack(alignment: .leading, spacing: 12) {
                        APRSISFeedPresetView(store: service.feedPresets, settings: $service.settings,
                            loadDisabled: location.locating, load: loadFeedPreset, isConnected: client.running)
                        connectionFields
                    }.padding(.top, 8)
                }
                .studioMapPanel(studio, padding: 12)
                if client.running { liveFeedControls.studioMapPanel(studio) }
                if let error { Text(error).font(.callout).foregroundStyle(.orange) }
                Text(client.status).font(.callout).foregroundStyle(.secondary)
                HStack {
                    Text("\(client.packetCount) packets this connection · \(tools.history.stations.count) retained stations")
                        .monospacedDigit()
                    Spacer()
                    Button("History & Export…") { showHistory = true }
                    APRSISWatchlistButton(watchlist: service.watchlist, addWatchedToFeed: service.addWatchedCallsignsToFeed)
                    APRSDataToolsButtons(link: tools)
                }.font(.caption)
                APRSMapFilterControls(filter: $mapFilter)
                APRSMapNavigationControls(navigation: $mapNavigation, camera: $camera,
                    selection: $selection, targets: mapTargets, visibleRegion: mapVisibleRegion)
                APRSISMapAreaActions(running: client.running, available: !location.locating && feedMapRegion != nil,
                    blocker: service.mapAreaProblem, selected: selectedMapArea,
                    notice: mapAreaNotice, error: mapAreaError, connectProblem: service.connectBlocker,
                    choose: useMapArea, connect: connectSelectedArea)
                if let feedNotice { Text(feedNotice).font(.caption).foregroundStyle(.secondary) }
                HSplitView {
                    map.frame(minWidth: 420).studioMapCanvas(studio)
                    VStack(alignment: .leading, spacing: 9) {
                        Picker("Activity", selection: $panel) {
                            ForEach(Panel.allCases) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented)
                        if panel != .beacon, let station = mapped.first(where: { $0.id == selection }) { stationDetails(station) }
                        if panel != .beacon, let submitted, selection == submitted.id { APRSSubmittedBeaconSummary(beacon: submitted) }
                        switch panel {
                        case .packets: packets.studioDetailList(studio)
                        case .stations: stations.studioDetailList(studio)
                        case .messages: messages
                        case .beacon:
                            ScrollView {
                                APRSISBeaconPanel(transmitter: service.transmitter, localCallsign: service.currentCallsign)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }.frame(minWidth: 310, idealWidth: 340)
                        .studioMapPanel(studio)
                        .padding(.leading, 12)
                }.frame(height: 430)
                HStack {
                    Text("\(mapped.count) received positions\(submitted == nil ? "" : " + submitted beacon") · \(client.connected ? "Internet reception + saved history" : "Saved Internet history")")
                    Spacer()
                }.font(.caption).foregroundStyle(.secondary)
                if let submitted {
                    HStack(alignment: .top) {
                        APRSSubmittedBeaconSummary(beacon: submitted)
                        Spacer()
                        Button("Show Submitted Beacon") { showSubmitted(submitted) }
                    }
                }
                DisclosureGroup("Connection details") { connectionDetails.padding(.top, 8) }
                    .studioMapPanel(studio)
                if let issue = tools.storageError { Text(issue).font(.caption).foregroundStyle(.orange) }
                if let issue = inbox.storageError { Text(issue).font(.caption).foregroundStyle(.orange) }
            }.padding(studio ? 14 : 18)
        }
        .frame(minWidth: 850, minHeight: 700)
        .onAppear { showAdvanced = service.settings.useCustomServer; openInternetRoute() }
        .onChange(of: internetRoute.event) { _, event in if event != nil { openInternetRoute() } }
        .onChange(of: service.settings) { _, _ in error = nil }
        .onChange(of: service.transmitter.lastBeaconSubmittedAt) { _, _ in
            date = .now
            if let beacon = submitted { showSubmitted(beacon) }
        }
        .onChange(of: client.phase) { _, phase in
            guard mapAreaNotice == "Connecting to the selected area…" else { return }
            if phase == .connected {
                mapAreaNotice = "Connected · \(service.settings.radiusKM) km area requested"
                selectedMapArea = false
            } else if phase == .attention || phase == .stopped {
                mapAreaNotice = "Area selected · \(service.settings.radiusKM) km radius"
                mapAreaError = client.status
            }
        }
        .onChange(of: location.fix?.timestamp) { _, _ in
            guard requestedLocation, let fix = location.fix else { return }
            service.settings.latitude = String(format: "%.5f", locale: Locale(identifier: "en_US_POSIX"), fix.coordinate.latitude)
            service.settings.longitude = String(format: "%.5f", locale: Locale(identifier: "en_US_POSIX"), fix.coordinate.longitude)
            service.settings.useArea = true
            requestedLocation = false; location.cancel()
        }
        .onChange(of: client.running) { _, running in
            mapNavigation = APRSMapNavigation(); selection = nil; camera = .automatic
            if running { requestedLocation = false; location.cancel() }
        }
        .onChange(of: service.settings.useArea) { _, enabled in if !enabled { requestedLocation = false; location.cancel() } }
        .onChange(of: selection) { _, selected in
            if let selected, let position = mapTargets.first(where: { $0.id == selected })?.position {
                camera = .region(.init(center: coordinate(position), latitudinalMeters: 30_000, longitudinalMeters: 30_000))
            }
        }
        .onDisappear {
            requestedLocation = false; location.cancel()
            service.transmitter.automatic.stop("APRS-IS window closed; automatic beaconing stopped.")
        }
        .task {
            while !Task.isCancelled {
                date = .now
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
        .sheet(isPresented: $showHistory) {
            NavigationStack {
                APRSDirectHistoryView(link: tools)
                    .studioDetailPage("APRS-IS History", symbol: "clock.arrow.circlepath", subtitle: "Internet packets and saved positions")
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showHistory = false } } }
            }.frame(minWidth: 660, minHeight: 620)
        }
        .sheet(item: $compose) { request in
            APRSISMessageComposerView(transmitter: service.transmitter, recipient: request.recipient,
                onSubmitted: { panel = .messages })
        }
        .sheet(item: $reception) { APRSReceptionInspectorView(record: $0) }
        .sheet(isPresented: $showNotificationStation) {
            NavigationStack {
                Group {
                    APRSISNotificationStationView(tools: tools, watchlist: service.watchlist, source: notificationSource)
                }
                .studioDetailPage(notificationSource, symbol: "mappin.circle", subtitle: "APRS-IS station activity")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showNotificationStation = false } } }
            }.frame(minWidth: 460, minHeight: 360)
        }
        .studioToolWindow()
    }

    private var header: some View {
        HStack {
            let server = client.running ? service.activeConfiguration.map { "\($0.host):\($0.port)" } ?? service.settings.server : service.settings.server
            if studio {
                StudioMapTitle(title: "APRS-IS Map", symbol: "globe.americas.fill",
                               subtitle: "\(client.authenticationStatus.label) · \(server)",
                               status: client.connected ? "Connected" : client.running ? "Connecting" : "Idle",
                               active: client.connected)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Label("APRS-IS Map", systemImage: "globe.americas.fill").font(.title2.bold())
                    Text("\(client.authenticationStatus.label) · \(server)").font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if studio {
                Menu("Radio Maps", systemImage: "map") { radioMaps }.fixedSize()
            } else { radioMaps }
            Button(client.running ? "Disconnect APRS-IS" : "Connect APRS-IS", systemImage: client.running ? "stop.fill" : "network") {
                if client.running { service.stop() }
                else {
                    do { try service.connect(); error = nil; showConnection = false }
                    catch { self.error = error.localizedDescription }
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!client.running && (service.connectBlocker != nil || location.locating))
        }
    }

    @ViewBuilder private var radioMaps: some View {
        Button("Kenwood APRS") { openWindow(id: "kenwood-aprs") }
        Button("Radtel APRS") { openWindow(id: "radtel-aprs") }
    }

    private var connectionFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            APRSISStationSettingsView(settings: $service.settings, credentials: service.credentials, running: client.running)
            Text("Server: \(service.settings.server)").font(.caption).foregroundStyle(.secondary)
            if !client.running, let issue = service.connectBlocker {
                Text(issue).font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Nearby area", isOn: $service.settings.useArea)
            if service.settings.useArea {
                HStack {
                    TextField("Latitude · decimal degrees", text: $service.settings.latitude)
                        .disabled(location.locating)
                    TextField("Longitude · decimal degrees", text: $service.settings.longitude)
                        .disabled(location.locating)
                    Picker("Radius", selection: $service.settings.radiusKM) {
                        ForEach(radiusChoices, id: \.self) { Text("\($0) km").tag($0) }
                    }.frame(width: 180)
                    Button("Use Mac Location") { requestedLocation = true; location.request() }
                        .disabled(location.locating)
                    if location.locating { Button("Cancel location") { requestedLocation = false; location.cancel() } }
                }
                if requestedLocation { Text(location.status).font(.caption).foregroundStyle(.secondary) }
            }
            TextField("Follow callsigns / SSIDs · comma-separated", text: $service.settings.callsigns)
                .accessibilityLabel("Exact source callsigns to follow")
            Text("Receive positions in the selected area, plus traffic from the listed callsigns wherever they are. Choose an area, callsigns, or both. This sets the incoming Internet feed.")
                .font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Use custom server", isOn: $service.settings.useCustomServer)
                    HStack {
                        TextField("TCP server hostname or IP", text: $service.settings.host)
                            .accessibilityLabel("Custom APRS-IS server hostname")
                        TextField("Port", text: $service.settings.port).frame(width: 100)
                            .accessibilityLabel("Custom APRS-IS TCP port")
                    }.disabled(!service.settings.useCustomServer)
                    Text("Default: noam.aprs2.net · TCP port 14580. Custom servers must support the APRS-IS filtered TCP feed.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.top, 6)
            }.disabled(client.running)
            if !client.running, let issue = service.settings.problem { Text(issue).font(.caption).foregroundStyle(.secondary) }
            if client.running { Text("Choose Apply Feed to submit area or callsign edits. Disconnect to change the login or server.").font(.caption).foregroundStyle(.secondary) }
        }
        .textFieldStyle(.roundedBorder)
    }

    private var liveFeedControls: some View {
        APRSISFeedStatusView(configuration: service.activeConfiguration, hasChanges: service.hasPendingFeedChanges,
            problem: service.liveFeedProblem, busy: location.locating, editedSubscription: try? service.settings.subscription) {
            do {
                try service.applyFeed(); error = nil
                feedNotice = "Feed update requested. Saved history is retained."
                mapAreaNotice = nil
            } catch { self.error = error.localizedDescription }
        }
    }

    private var feedMapRegion: MKCoordinateRegion? {
        mapVisibleRegion ?? camera.region ?? APRSMapNavigation.region(fitting: mapTargets)
    }

    private func useMapArea() {
        guard !location.locating, let region = feedMapRegion else { return }
        do {
            guard let range = try APRSISMapFeedArea.subscription(for: region, preserving: .init()).range else { return }
            if client.running {
                try service.applyMapArea(range: range)
                mapAreaNotice = "Feed update requested · \(range.radiusKM) km radius"
                    + (service.hasPendingFeedChanges ? ". Other changes not applied." : ". Followed callsigns unchanged.")
            } else {
                service.settings = try service.settings.applying(range: range)
                selectedMapArea = true
                mapAreaNotice = "Area selected · \(range.radiusKM) km radius"
            }
            error = nil; mapAreaError = nil; feedNotice = nil
        } catch { mapAreaError = error.localizedDescription }
    }

    private func connectSelectedArea() {
        do {
            try service.connect(); mapAreaError = nil
            mapAreaNotice = "Connecting to the selected area…"
        } catch { mapAreaError = error.localizedDescription }
    }

    private func openInternetRoute() {
        guard internetRoute.event != nil else { return }
        notificationSource = internetRoute.source
        panel = .stations; showNotificationStation = true
        internetRoute.clear()
    }

    private var radiusChoices: [Int] {
        Array(Set([25, 50, 100, 200, 500, 1000] + ((1...1000).contains(service.settings.radiusKM) ? [service.settings.radiusKM] : []))).sorted()
    }
    private func loadFeedPreset(_ id: UUID) throws {
        guard !location.locating else { throw APRSISConfigurationError.invalid("Finish or cancel the location request before loading a preset.") }
        try service.loadFeedPreset(id: id)
        requestedLocation = false; location.cancel()
    }

    private var map: some View {
        APRSOfflineMapContainer(camera: $camera, selection: $selection,
            items: offlineItems,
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
                ForEach(mapped.prefix(350)) { station in
                    if station.trail.count > 1 {
                        MapPolyline(coordinates: station.trail.map { coordinate($0.position) })
                            .stroke(.purple.opacity(mapFilter.isOld(station, at: date) ? 0.2 : 0.65), lineWidth: 2)
                    }
                    if let position = station.position {
                        Annotation(station.id, coordinate: coordinate(position)) {
                            APRSMapSelectionButton(selection: $selection, id: station.id) {
                                APRSStationMapIcon(symbol: station.positionSymbol, isWeather: station.weather != nil, isSelected: selection == station.id)
                                    .opacity(mapFilter.isOld(station, at: date) ? 0.35 : 1)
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
                Text(tools.history.stations.isEmpty ? "APRS-IS position reports appear here after connecting." : "No positions match the map filters.")
                    .font(.caption).padding(8).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6)).padding(8)
                    .allowsHitTesting(false)
            }
        }
    }

    private func stationDetails(_ station: APRSStationHistory.Station) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            MacAPRSStationSelectionView(station: station, isFavorite: tools.favorites.contains(station.id), showsMessage: false,
                inspect: { reception = .init(packet: station.packet, recent: tools.history.recent) },
                toggleFavorite: { tools.toggleFavorite(station.id) }, message: {})
            Button("Message via APRS-IS", systemImage: "text.bubble") {
                compose = .init(recipient: station.packet.source)
            }.labelStyle(.titleAndIcon).disabled(!service.transmitter.ready)
            APRSISWatchStationButton(watchlist: service.watchlist, callsign: station.packet.source)
        }
    }
    private var packets: some View {
        List(APRSPacketGroup.grouped(tools.history.recent)) { group in
            VStack(alignment: .leading, spacing: 4) {
                Button { selection = APRSMapSelection.toggled(current: selection, selecting: group.packet.station) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            APRSActivitySymbol(symbol: APRSActivitySymbolSource.symbol(for: group.packet), packet: true)
                            Text(group.packet.station).font(.callout.weight(.semibold))
                        }
                        APRSReceiveGroupLabel(group: group)
                        Text(group.packet.body).font(.caption.monospaced()).lineLimit(2)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                APRSInspectReceptionButton { reception = .init(packet: group.packet, recent: tools.history.recent) }
            }
        }.overlay { if tools.history.recent.isEmpty { Text("Waiting for Internet packets.").font(.callout).foregroundStyle(.secondary) } }
    }
    private var stations: some View {
        List(mapped) { station in
            Button { selection = APRSMapSelection.toggled(current: selection, selecting: station.id) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        APRSActivitySymbol(symbol: station.positionSymbol)
                        Text(station.id).font(.callout.weight(.semibold))
                    }
                    APRSMapPositionSummary(positionAt: station.positionAt, lastPacketAt: station.packet.time,
                        receivedVia: station.positionReceivedVia, at: date)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
    }
    private var messages: some View {
        ScrollView {
            APRSISMessagesView(transmitter: service.transmitter, inbox: inbox, initialRecipient: selection ?? "", localCallsign: service.currentCallsign)
                .frame(maxWidth: .infinity, alignment: .leading).padding(8)
        }
    }
    private var connectionDetails: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Login: \(client.loginStatus)")
            Text("\(client.running ? "Requested filter" : "Last requested filter"): \(client.filterText.isEmpty ? "None" : client.filterText)").textSelection(.enabled)
            Text("Last complete server line: \(client.lastLineAt.map { APRSConnectionHealth.age($0, at: date) } ?? "None this connection")")
            Text("Last APRS packet: \(client.lastPacketAt.map { APRSConnectionHealth.age($0, at: date) } ?? "None this connection")")
            Text("Reconnect attempt: \(client.reconnectAttempt) · Skipped malformed/unsupported lines: \(client.rejectedLineCount)")
            Text("The feed also follows your base callsign across device SSIDs. Use a different SSID on each device. APRS-IS sends live traffic, not earlier positions; the originating connection does not receive its own packet back. Submitted-here pins record local sends without claiming reception.")
                .foregroundStyle(.secondary)
            Text("Server comments keep the connection active without counting as APRS packets. Closing this window keeps the Mac-owned listener running. Disconnect, Mac sleep or quitting ends it.")
                .foregroundStyle(.secondary)
        }.font(.caption)
    }
    private func showSubmitted(_ beacon: APRSSubmittedBeacon) {
        selection = beacon.id
        camera = .region(.init(center: coordinate(beacon.position), latitudinalMeters: 30_000, longitudinalMeters: 30_000))
    }

    private func coordinate(_ position: APRSPosition) -> CLLocationCoordinate2D {
        .init(latitude: position.latitude, longitude: position.longitude)
    }
}

/// Inspection presented from an alert has its own sheet state, so opening the
/// reception inspector does not compete with the already presented alert sheet.
@MainActor private struct APRSISNotificationStationView: View {
    @ObservedObject var tools: APRSLocalToolsStore
    @ObservedObject var watchlist: APRSISWatchlist
    let source: String
    @State private var reception: APRSReceptionRecord?
    private var station: APRSStationHistory.Station? {
        tools.history.stations[source] ?? tools.history.stations.values
            .filter { $0.packet.source == source }.max { $0.packet.time < $1.packet.time }
    }

    var body: some View {
        Group {
            if let station {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        MacAPRSStationSelectionView(station: station, isFavorite: tools.favorites.contains(station.id), showsMessage: false,
                            inspect: { reception = .init(packet: station.packet, recent: tools.history.recent) },
                            toggleFavorite: { tools.toggleFavorite(station.id) }, message: {})
                        APRSISWatchStationButton(watchlist: watchlist, callsign: source)
                        APRSISWatchlistButton(watchlist: watchlist)
                    }.padding()
                }
            } else {
                ContentUnavailableView("No Retained Station", systemImage: "globe",
                    description: Text("\(source) is not in this device's retained APRS-IS history. Connect explicitly when ready to receive new packets."))
            }
        }
        .sheet(item: $reception) { APRSReceptionInspectorView(record: $0) }
    }
}
