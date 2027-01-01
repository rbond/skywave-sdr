import CoreLocation
import MapKit
import SwiftUI

/// A direct Internet feed with explicit, verified transmission. The app service owns its lifetime;
/// presenting or leaving this screen never starts or stops a connection.
@MainActor struct PhoneAPRSISView: View {
    @Environment(\.phoneLive) private var live
    @State private var liveTools = false
    @Environment(\.studioMapDetail) private var studio
    private let handlesActivityRoute: Bool
    @ObservedObject private var service: PhoneAPRSISService
    @ObservedObject private var client: APRSISSession
    @ObservedObject private var tools: APRSLocalToolsStore
    @ObservedObject private var inbox: APRSMessageInbox
    @ObservedObject private var activityRoute = APRSISActivityRoute.shared
    @StateObject private var location = RemoteBeaconLocation()
    @Environment(\.scenePhase) private var scenePhase
    @State private var panel = Panel.map
    @State private var showConnection = true
    @State private var showAdvanced = false
    @State private var showHistory = false
    @State private var requestedLocation = false
    @State private var connectionError: String?
    @State private var feedNotice: String?
    @State private var mapAreaIssue: String?
    @State private var mapAreaNotice: String?
    @State private var selectedMapArea = false
    @State private var watchRouteNotice: String?
    @State private var routedStationID: String?
    @State private var camera: MapCameraPosition = .automatic
    @State private var mapNavigation = APRSMapNavigation()
    @State private var mapVisibleRegion: MKCoordinateRegion?
    @State private var selectedStation: String?
    @State private var mapFilter = APRSMapFilter()
    @State private var search = ""
    @State private var favoritesOnly = false
    @State private var reception: APRSReceptionRecord?
    @State private var date = Date.now

    private enum Panel: String, CaseIterable, Identifiable {
        case map = "Map", stations = "Stations", packets = "Packets", messages = "Messages", beacon = "Beacon"
        var id: Self { self }
    }

    init(service: PhoneAPRSISService? = nil, handlesActivityRoute: Bool = true) {
        let service = service ?? .shared
        self.handlesActivityRoute = handlesActivityRoute
        self.service = service
        client = service.client; tools = service.tools; inbox = service.inbox
    }

    private var stations: [APRSStationHistory.Station] {
        tools.history.stations.values.sorted { $0.packet.time > $1.packet.time }
    }
    private var mapped: [APRSStationHistory.Station] {
        mapFilter.mappedStations(from: stations, at: date)
    }
    private var submitted: APRSSubmittedBeacon? {
        let beacon = service.submittedBeacon
        return mapFilter.submittedBeacon(beacon,
            latestReceivedAt: beacon.flatMap { tools.history.stations[$0.source]?.positionAt }, at: .now)
    }
    private var mapTargets: [APRSMapTarget] {
        mapped.prefix(200).compactMap { station in
            station.position.map { APRSMapTarget(id: station.id, position: $0) }
        } + (submitted.map { [APRSMapTarget(id: $0.id, position: $0.position)] } ?? [])
    }
    private var offlineItems: [APRSOfflineMapItem] {
        mapped.prefix(200).map { APRSOfflineMapItem(station: $0, isOld: mapFilter.isOld($0, at: date)) }
            + (submitted.map { [APRSOfflineMapItem(submitted: $0, isOld: mapFilter.isOld(positionAt: $0.submittedAt, at: .now))] } ?? [])
    }
    private var server: String {
        if client.running, let configuration = service.activeConfiguration {
            return "\(configuration.host):\(configuration.port)"
        }
        return service.settings.server
    }

    var body: some View {
        List {
            if live {
                LiveAPRSControls(showTools: $liveTools, panel: $panel, map: .map, panels: Panel.allCases)
            }
            if !live || liveTools { statusSection }
            if service.transmitter.automatic.armed || service.transmitter.automatic.tracking {
                Section { APRSISAutomaticBeaconStatusView(automatic: service.transmitter.automatic) }
            }
            if !live || liveTools { connectionControls }
            switch panel {
            case .map: mapSection
            case .stations: stationsSection
            case .packets: packetsSection
            case .messages: messagesSection
            case .beacon:
                Section("Beacon · APRS-IS") {
                    APRSISBeaconPanel(transmitter: service.transmitter, localCallsign: service.currentCallsign)
                }
            }
            Section("History & data") {
                APRSISWatchlistButton(watchlist: service.watchlist, addWatchedToFeed: addWatchedToFeed)
                Button("History & Export…", systemImage: "square.and.arrow.up") { showHistory = true }
                APRSDataToolsButtons(link: tools)
                if let issue = tools.storageError { Text(issue).font(.caption).foregroundStyle(.orange) }
                if let issue = inbox.storageError { Text(issue).font(.caption).foregroundStyle(.orange) }
            }
            Section {
                DisclosureGroup("Connection details") { connectionDetails }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .phoneAPRSList(live: live, studio: studio)
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            if live, !handlesActivityRoute || (!client.running && stations.isEmpty) { liveTools = true }
            showConnection = !client.running
            showAdvanced = service.settings.useCustomServer
            openActivityRoute()
        }
        .onChange(of: activityRoute.event) { _, _ in openActivityRoute() }
        .onChange(of: service.settings) { _, _ in connectionError = nil }
        .onChange(of: service.transmitter.lastBeaconSubmittedAt) { _, _ in
            date = .now
            if let beacon = submitted { showSubmitted(beacon) }
        }
        .onChange(of: client.phase) { _, phase in
            if phase == .connected, !selectedMapArea, handlesActivityRoute { liveTools = false }
            guard mapAreaNotice == "Connecting to the selected area…" else { return }
            if phase == .connected {
                mapAreaNotice = "Connected · \(service.settings.radiusKM) km area requested"
                selectedMapArea = false
            } else if phase == .attention || phase == .stopped {
                mapAreaNotice = "Area selected · \(service.settings.radiusKM) km radius"
                mapAreaIssue = client.status
            }
        }
        .onChange(of: service.settings.useArea) { _, enabled in if !enabled { cancelLocation() } }
        .onChange(of: client.running) { _, running in
            mapNavigation = APRSMapNavigation(); selectedStation = nil; camera = .automatic
            cancelLocation()
            if running { showConnection = false }
        }
        .onChange(of: location.fix?.timestamp) { _, _ in applyLocation() }
        .onChange(of: scenePhase) { _, phase in if phase == .background { cancelLocation() } }
        .onDisappear {
            cancelLocation()
            service.transmitter.automatic.stop("Left APRS-IS; automatic beaconing stopped.")
        }
        .task {
            while !Task.isCancelled {
                date = .now
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        }
        .sheet(isPresented: $showHistory) {
            NavigationStack {
                APRSDirectHistoryView(link: tools)
                    .studioDetailPage("iPhone APRS-IS History", symbol: "clock.arrow.circlepath",
                                      subtitle: "Packets retained from this iPhone’s Internet feed")
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showHistory = false } } }
            }
        }
        .sheet(item: $reception) { APRSReceptionInspectorView(record: $0) }
        .navigationDestination(item: $routedStationID) { id in
            if let station = tools.history.stations[id] {
                PhoneAPRSISStationDetail(tools: tools, watchlist: service.watchlist, transmitter: service.transmitter, station: station)
            } else {
                ContentUnavailableView("Station Not Retained", systemImage: "antenna.radiowaves.left.and.right",
                    description: Text("This station is no longer in the direct APRS-IS history."))
            }
        }
    }

    @ViewBuilder private var connectionControls: some View {
        Section {
            DisclosureGroup("Connection & feed", isExpanded: $showConnection) {
                APRSISFeedPresetView(store: service.feedPresets, settings: $service.settings,
                    loadDisabled: location.locating, load: loadFeedPreset, isConnected: client.running)
                connectionFields
            }
        }
        if client.running {
            Section {
                APRSISFeedStatusView(configuration: service.activeConfiguration, hasChanges: service.hasPendingFeedChanges,
                    problem: service.liveFeedProblem, busy: location.locating,
                    editedSubscription: try? service.settings.subscription, apply: applyFeed)
                if let feedNotice { Text(feedNotice).font(.caption).foregroundStyle(.secondary) }
            }
        }
        if !live || panel == .map {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    if !live {
                        Picker(studio ? "APRS-IS view" : "Show", selection: $panel) {
                            ForEach(Panel.allCases) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.menu)
                    }
                    if panel == .map { APRSMapFilterControls(filter: $mapFilter) }
                }
            }
        }
    }

    private var statusSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 5) {
                if studio {
                    PhoneStudio.heading("Direct APRS-IS", symbol: "globe.americas.fill", subtitle: "Internet feed on this iPhone")
                } else { Label("Direct APRS-IS · iPhone", systemImage: "globe.americas.fill").font(.headline) }
                Label(client.authenticationStatus.label,
                      systemImage: client.transmitReady ? "checkmark.shield" : "lock.shield")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(client.authenticationStatus == .passcodeRejected ? Color.orange :
                                        studio && client.transmitReady ? PhoneStudio.accent : .secondary)
                Text(client.status).font(.callout)
                    .foregroundStyle(client.phase == .attention ? Color.orange : .secondary)
                Text(server).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                Text("\(client.packetCount) packets this connection · \(tools.history.stations.count) retained stations")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            VStack(alignment: .leading, spacing: 6) {
                Button(client.running ? "Disconnect APRS-IS" : "Connect APRS-IS",
                    systemImage: client.running ? "stop.fill" : "network", action: changeConnection)
                    .buttonStyle(.borderedProminent)
                    .disabled(!client.running && (service.connectBlocker != nil || location.locating))
                if let connectionError { Text(connectionError).font(.caption).foregroundStyle(.orange) }
                if !client.running, let issue = service.connectBlocker {
                    Text(issue).font(.caption).foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text("No Mac required. Backgrounding stops the Internet connection; reconnect explicitly after returning.")
            Text("Your base callsign and device SSIDs are included in the live feed. Use a distinct SSID on each device and connect before the next beacon; earlier positions are not downloaded.")
        }
        .listRowBackground(studio ? PhoneStudio.surface : nil)
    }

    @ViewBuilder private var connectionFields: some View {
        Group {
            APRSISStationSettingsView(settings: $service.settings, credentials: service.credentials, running: client.running)
            Toggle("Nearby area", isOn: $service.settings.useArea)
            if service.settings.useArea {
                LabeledContent("Latitude") {
                    TextField("Decimal degrees", text: $service.settings.latitude)
                        .keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing)
                        .disabled(location.locating)
                        .accessibilityLabel("Area center latitude in decimal degrees")
                }
                LabeledContent("Longitude") {
                    TextField("Decimal degrees", text: $service.settings.longitude)
                        .keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing)
                        .disabled(location.locating)
                        .accessibilityLabel("Area center longitude in decimal degrees")
                }
                Picker("Radius", selection: $service.settings.radiusKM) {
                    ForEach(radiusChoices, id: \.self) { Text("\($0) km").tag($0) }
                }.pickerStyle(.menu)
                Button(location.locating ? "Getting iPhone Location…" : "Use iPhone Location", systemImage: "location") {
                    requestedLocation = true; location.request()
                }.disabled(location.locating)
                if !location.status.isEmpty { Text(location.status).font(.caption).foregroundStyle(.secondary) }
                Text("Location fills the area center once. These coordinates are sent to the APRS-IS server as a receive filter.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            TextField("Follow exact callsigns / SSIDs", text: $service.settings.callsigns, axis: .vertical)
                .lineLimit(1...3).textInputAutocapitalization(.characters).autocorrectionDisabled()
                .accessibilityLabel("Exact source callsigns to follow, separated by commas")
            Text("Separate callsigns with commas. Receive traffic from these stations wherever they are, plus positions in your nearby area. Choose an area, callsigns, or both.")
                .font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                Toggle("Use custom server", isOn: $service.settings.useCustomServer)
                TextField("TCP server hostname or IP", text: $service.settings.host)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .disabled(!service.settings.useCustomServer)
                    .accessibilityLabel("Custom APRS-IS server hostname or IP address")
                LabeledContent("TCP port") {
                    TextField("14580", text: $service.settings.port)
                        .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        .disabled(!service.settings.useCustomServer)
                        .accessibilityLabel("Custom APRS-IS TCP port")
                }
                Text("Default: noam.aprs2.net · TCP port 14580. Custom servers must support the APRS-IS filtered TCP feed.")
                    .font(.caption).foregroundStyle(.secondary)
            }.disabled(client.running)
        }
        if client.running {
            Text("Apply changes the incoming area and followed callsigns while keeping this connection. Disconnect to change the login or server.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var mapSection: some View {
        let mapView = APRSOfflineMapContainer(camera: $camera, selection: $selectedStation,
            items: offlineItems,
            onUserGesture: { mapNavigation.followingID = nil },
            onVisibleRegionChange: { mapVisibleRegion = $0 }) {
            Map(position: $camera) {
                if let submitted {
                    Annotation(submitted.label, coordinate: coordinate(submitted.position)) {
                        APRSMapSelectionButton(selection: $selectedStation, id: submitted.id, title: submitted.label) {
                            APRSSubmittedBeaconMapIcon(beacon: submitted, isSelected: selectedStation == submitted.id)
                                .opacity(mapFilter.isOld(positionAt: submitted.submittedAt, at: .now) ? 0.35 : 1)
                        }
                    }.annotationTitles(.hidden)
                }
                ForEach(mapped.prefix(200)) { station in
                    if station.trail.count > 1 {
                        MapPolyline(coordinates: station.trail.map { coordinate($0.position) })
                            .stroke(.purple.opacity(mapFilter.isOld(station, at: date) ? 0.2 : 0.65), lineWidth: 2)
                    }
                    if let position = station.position {
                        Annotation(station.id, coordinate: coordinate(position)) {
                            APRSMapSelectionButton(selection: $selectedStation, id: station.id) {
                                APRSStationMapIcon(symbol: station.positionSymbol, isWeather: station.weather != nil, isSelected: selectedStation == station.id)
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
        Group {
            if live && !liveTools {
                LiveAPRSMap(
                    source: "APRS-IS", connected: client.connected,
                    access: client.connected ? client.authenticationStatus.label : "Saved positions",
                    reports: mapped.prefix(200).map(LiveAPRSReport.init), submitted: submitted,
                    unpositioned: stations.filter { $0.position == nil }.map(LiveAPRSReport.init),
                    recentPackets: { tools.history.recent.prefix(8).map(LiveAPRSPacket.init) },
                    targets: mapTargets, navigation: $mapNavigation, camera: $camera, selected: $selectedStation,
                    visibleRegion: mapVisibleRegion, tools: { liveTools = true },
                    stations: { panel = .stations }, packets: { panel = .packets },
                    inspect: { id in
                        routedStationID = id
                    }) { mapView }
            } else {
                Section {
                    mapView
                        .frame(height: 310).phoneAPRSMapBorder(studio).listRowInsets(EdgeInsets())
                    VStack(alignment: .leading, spacing: 12) {
                        Text("\(min(200, mapped.count)) received positions shown · \(mapped.count) matching\(submitted == nil ? "" : " + submitted beacon")")
                            .font(.caption).foregroundStyle(.secondary)
                        APRSMapNavigationControls(navigation: $mapNavigation, camera: $camera, selection: $selectedStation,
                            targets: mapTargets, visibleRegion: mapVisibleRegion)
                        Divider()
                        APRSISMapAreaActions(running: client.running, available: !location.locating && feedMapRegion != nil,
                            blocker: service.mapAreaProblem, selected: selectedMapArea,
                            notice: mapAreaNotice, error: mapAreaIssue, connectProblem: service.connectBlocker,
                            choose: useMapArea, connect: connectSelectedArea)
                    }
                    .labelStyle(.titleAndIcon)
                    .buttonStyle(.borderless)
                    .fixedSize(horizontal: false, vertical: true)
                    if let submitted {
                        APRSSubmittedBeaconSummary(beacon: submitted)
                        Button("Show Submitted Beacon") { showSubmitted(submitted) }
                    }
                    if let station = mapped.first(where: { $0.id == selectedStation }) {
                        NavigationLink {
                            PhoneAPRSISStationDetail(tools: tools, watchlist: service.watchlist, transmitter: service.transmitter, station: station)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                PhoneAPRSCallsign(value: station.id)
                                APRSMapSymbolSummary(symbol: station.positionSymbol)
                                APRSMapPositionSummary(positionAt: station.positionAt, lastPacketAt: station.packet.time,
                                    receivedVia: station.positionReceivedVia, at: date)
                            }
                        }
                    } else {
                        Text(mapped.isEmpty ? "No positions match these filters. This Internet feed has no RF input; choose All inputs or APRS-IS to view Internet reports." : "Tap a station for its position input, age and details.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onChange(of: mapTargets.map(\.id)) { _, ids in
            if let selectedStation, !ids.contains(selectedStation) { self.selectedStation = nil }
        }
    }

    @ViewBuilder private var stationsSection: some View {
        let matching = stations.filter {
            (search.isEmpty || $0.id.localizedCaseInsensitiveContains(search) || $0.packet.source.localizedCaseInsensitiveContains(search))
                && (!favoritesOnly || tools.favorites.contains($0.id))
        }
        Section {
            TextField("Find callsign or object", text: $search)
                .textInputAutocapitalization(.characters).autocorrectionDisabled()
            Toggle("Favorites only", isOn: $favoritesOnly)
            if let watchRouteNotice { Text(watchRouteNotice).font(.caption).foregroundStyle(.secondary) }
        }
        Section("Retained stations · \(matching.count)") {
            ForEach(matching) { station in
                HStack(alignment: .top) {
                    NavigationLink {
                        PhoneAPRSISStationDetail(tools: tools, watchlist: service.watchlist, transmitter: service.transmitter, station: station)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                APRSActivitySymbol(symbol: station.positionSymbol)
                                PhoneAPRSCallsign(value: station.id)
                            }
                            Text("Last packet \(APRSConnectionHealth.age(station.packet.time, at: date))")
                                .font(.caption).foregroundStyle(.secondary)
                            if !station.weatherSummary.isEmpty { Text(station.weatherSummary).font(.caption) }
                        }
                    }
                    Button { tools.toggleFavorite(station.id) } label: {
                        Image(systemName: tools.favorites.contains(station.id) ? "star.fill" : "star")
                    }.buttonStyle(.borderless)
                        .accessibilityLabel("\(tools.favorites.contains(station.id) ? "Remove favorite" : "Favorite") \(station.id)")
                }
            }
            if matching.isEmpty { Text("No retained stations match this search and favorite filter.").foregroundStyle(.secondary) }
        }
    }

    private var packetsSection: some View {
        Section("Recent Internet packets · latest 80 groups") {
            ForEach(APRSPacketGroup.grouped(tools.history.recent).prefix(80)) { group in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        APRSActivitySymbol(symbol: APRSActivitySymbolSource.symbol(for: group.packet), packet: true)
                        PhoneAPRSCallsign(value: group.packet.station)
                    }
                    Text(group.packet.time, style: .time).font(.caption).foregroundStyle(.secondary)
                    APRSReceiveGroupLabel(group: group)
                    Text(group.packet.body).font(.caption.monospaced()).textSelection(.enabled)
                    APRSInspectReceptionButton {
                        reception = .init(packet: group.packet, recent: tools.history.recent)
                    }
                }
            }
            if tools.history.recent.isEmpty { Text("Received Internet packets appear here after connecting.").foregroundStyle(.secondary) }
        }
    }

    private var messagesSection: some View {
        Section("Messages · APRS-IS") {
            APRSISMessagesView(transmitter: service.transmitter, inbox: inbox, initialRecipient: selectedStation ?? "", localCallsign: service.currentCallsign)
        }
    }

    private var connectionDetails: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Login: \(client.loginStatus)")
            Text("\(client.running ? "Requested subscription" : "Last requested subscription"): \(client.filterText.isEmpty ? "None" : client.filterText)")
                .textSelection(.enabled)
            Text("Last complete server line: \(client.lastLineAt.map { APRSConnectionHealth.age($0, at: date) } ?? "None this connection")")
            Text("Last APRS packet: \(client.lastPacketAt.map { APRSConnectionHealth.age($0, at: date) } ?? "None this connection")")
            Text("Reconnect attempt: \(client.reconnectAttempt)")
            if let next = client.nextRetryAt { Text("Next attempt: \(next.formatted(date: .omitted, time: .standard))") }
            Text("Skipped malformed or unsupported lines: \(client.rejectedLineCount)")
            Text("Server comments show server activity without counting as APRS packets. Saved history is separate from the current connection and may span earlier areas, servers and sessions.")
                .foregroundStyle(.secondary)
            Text("Switching APRS sources while Skywave stays active keeps this direct feed running. Entering the background ends it, and returning permits another explicit Connect. Radio station settings remain separate.")
                .foregroundStyle(.secondary)
        }
        .font(studio ? .footnote : .caption)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func changeConnection() {
        if client.running { service.stop(); return }
        cancelLocation()
        do { try service.connect(); connectionError = nil }
        catch { connectionError = error.localizedDescription }
    }
    private func applyFeed() {
        guard !location.locating else { return }
        do {
            try service.applyFeed()
            connectionError = nil
            feedNotice = "Feed change requested. Saved history is retained."
            mapAreaNotice = nil
        } catch { connectionError = error.localizedDescription }
    }
    private func addWatchedToFeed() throws {
        guard !location.locating else { throw APRSISConfigurationError.invalid("Finish the location request before adding watched callsigns to the feed.") }
        try service.addWatchedCallsignsToFeed()
        showConnection = true
    }
    private var feedMapRegion: MKCoordinateRegion? {
        mapVisibleRegion ?? camera.region ?? APRSMapNavigation.region(fitting: Array(mapped.prefix(200)).compactMap { station in
            station.position.map { APRSMapTarget(id: station.id, position: $0) }
        })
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
            connectionError = nil
            mapAreaIssue = nil
            feedNotice = nil
        } catch { mapAreaIssue = error.localizedDescription }
    }
    private func connectSelectedArea() {
        guard !location.locating else { return }
        do {
            try service.connect(); mapAreaIssue = nil
            mapAreaNotice = "Connecting to the selected area…"
        } catch { mapAreaIssue = error.localizedDescription }
    }
    private func openActivityRoute() {
        guard handlesActivityRoute, activityRoute.event != nil else { return }
        let source = activityRoute.source
        liveTools = false; panel = .stations; search = source; favoritesOnly = false
        if let station = stations.first(where: { $0.id == source }) ?? stations.first(where: { $0.packet.source == source }) {
            routedStationID = station.id
            watchRouteNotice = nil
        } else {
            routedStationID = nil
            watchRouteNotice = "No retained station matches \(source). Reception and feed settings remain unchanged."
        }
        activityRoute.clear()
    }
    private var radiusChoices: [Int] {
        Array(Set([25, 50, 100, 200, 500, 1000] + ((1...1000).contains(service.settings.radiusKM) ? [service.settings.radiusKM] : []))).sorted()
    }
    private func loadFeedPreset(_ id: UUID) throws {
        guard !location.locating else { throw APRSISConfigurationError.invalid("Finish the location request before loading a preset.") }
        try service.loadFeedPreset(id: id)
        cancelLocation()
    }
    private func applyLocation() {
        guard requestedLocation, scenePhase != .background, service.foreground,
              let fix = location.fix else { return }
        service.settings.latitude = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), fix.coordinate.latitude)
        service.settings.longitude = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), fix.coordinate.longitude)
        service.settings.useArea = true
        cancelLocation()
    }
    private func cancelLocation() { requestedLocation = false; location.cancel() }
    private func showSubmitted(_ beacon: APRSSubmittedBeacon) {
        selectedStation = beacon.id
        camera = .region(.init(center: coordinate(beacon.position), latitudinalMeters: 30_000, longitudinalMeters: 30_000))
    }

    private func coordinate(_ position: APRSPosition) -> CLLocationCoordinate2D {
        .init(latitude: position.latitude, longitude: position.longitude)
    }
}

/// Internet station tools keep their watchlist independent of RF controls.
@MainActor private struct PhoneAPRSISStationDetail: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var tools: APRSLocalToolsStore
    @ObservedObject var watchlist: APRSISWatchlist
    @ObservedObject var transmitter: APRSISTransmitController
    let station: APRSStationHistory.Station
    @State private var compose: APRSISMessageComposeRequest?
    @State private var reception: APRSReceptionRecord?
    @State private var offlineMapCamera = MapCameraPosition.automatic
    @State private var offlineMapSelection: String?
    private var current: APRSStationHistory.Station { tools.history.stations[station.id] ?? station }

    var body: some View {
        Form {
            if let position = current.position {
                Section("Reported position") {
                    APRSOfflineMapContainer(camera: $offlineMapCamera, selection: $offlineMapSelection,
                        items: [APRSOfflineMapItem(station: current)]) {
                        Map {
                            Annotation(current.id, coordinate: .init(latitude: position.latitude, longitude: position.longitude)) {
                                APRSStationMapIcon(symbol: current.positionSymbol, isWeather: current.weather != nil, isSelected: true)
                            }
                        }
                    }.frame(height: 220).phoneAPRSMapBorder(studio)
                    Text(String(format: "%.5f, %.5f", position.latitude, position.longitude)).font(.caption.monospaced())
                    APRSMapSymbolSummary(symbol: current.positionSymbol)
                    APRSMapPositionSummary(positionAt: current.positionAt, lastPacketAt: current.packet.time,
                        receivedVia: current.positionReceivedVia)
                }
            }
            Section("Internet station") {
                LabeledContent("Last packet", value: current.packet.time.formatted())
                APRSReceiveSourceLabel(source: current.packet.receivedVia)
                if !current.weatherSummary.isEmpty { Text(current.weatherSummary) }
                Button(tools.favorites.contains(station.id) ? "Remove Favorite" : "Add Favorite", systemImage: "star") {
                    tools.toggleFavorite(station.id)
                }
                Button("Message via APRS-IS", systemImage: "text.bubble") {
                    compose = .init(recipient: current.packet.source)
                }.labelStyle(.titleAndIcon).disabled(!transmitter.ready)
                APRSISWatchStationButton(watchlist: watchlist, callsign: current.packet.source)
                APRSISWatchlistButton(watchlist: watchlist)
            }
            Section("Latest packet") {
                Text(current.packet.body).font(.callout.monospaced()).textSelection(.enabled)
                Text(current.packet.path.isEmpty ? "No relay path reported" : current.packet.path.joined(separator: " → "))
                    .font(.caption.monospaced()).textSelection(.enabled)
                APRSInspectReceptionButton { reception = .init(packet: current.packet, recent: tools.history.recent) }
            }
        }
        .studioDetailPage(station.id, symbol: "globe", subtitle: "Direct APRS-IS station")
        .sheet(item: $compose) { request in
            APRSISMessageComposerView(transmitter: transmitter, recipient: request.recipient)
        }
        .sheet(item: $reception) { APRSReceptionInspectorView(record: $0) }
    }
}
