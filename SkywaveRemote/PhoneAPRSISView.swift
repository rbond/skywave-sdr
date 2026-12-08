import CoreLocation
import MapKit
import SwiftUI

/// A direct, receive-only Internet feed. The app service owns its lifetime;
/// presenting or leaving this screen never starts or stops a connection.
@MainActor struct PhoneAPRSISView: View {
    @ObservedObject private var service: PhoneAPRSISService
    @ObservedObject private var client: APRSISSession
    @ObservedObject private var tools: APRSLocalToolsStore
    @ObservedObject private var inbox: APRSMessageInbox
    @StateObject private var location = RemoteBeaconLocation()
    @Environment(\.scenePhase) private var scenePhase
    @State private var panel = Panel.map
    @State private var showConnection = true
    @State private var showAdvanced = false
    @State private var showHistory = false
    @State private var requestedLocation = false
    @State private var connectionError: String?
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
        case map = "Map", stations = "Stations", packets = "Packets", messages = "Received Messages"
        var id: Self { self }
    }

    init(service: PhoneAPRSISService? = nil) {
        let service = service ?? .shared
        self.service = service
        client = service.client; tools = service.tools; inbox = service.inbox
    }

    private var stations: [APRSStationHistory.Station] {
        tools.history.stations.values.sorted { $0.packet.time > $1.packet.time }
    }
    private var mapped: [APRSStationHistory.Station] {
        mapFilter.mappedStations(from: stations, at: date)
    }
    private var server: String {
        if client.running, let configuration = service.activeConfiguration {
            return "\(configuration.host):\(configuration.port)"
        }
        return service.settings.server
    }

    var body: some View {
        List {
            statusSection
            Section {
                DisclosureGroup("Connection & feed", isExpanded: $showConnection) {
                    APRSISFeedPresetView(store: service.feedPresets, settings: $service.settings,
                        loadDisabled: client.running || location.locating, load: loadFeedPreset)
                    connectionFields
                }
            }
            Section {
                Picker("Show", selection: $panel) {
                    ForEach(Panel.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.menu)
            }
            switch panel {
            case .map: mapSection
            case .stations: stationsSection
            case .packets: packetsSection
            case .messages: messagesSection
            }
            Section("History & data") {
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
        .scrollDismissesKeyboard(.interactively)
        .onAppear {
            showConnection = !client.running
            showAdvanced = service.settings.useCustomServer
        }
        .onChange(of: service.settings) { _, _ in connectionError = nil }
        .onChange(of: service.settings.useArea) { _, enabled in if !enabled { cancelLocation() } }
        .onChange(of: client.running) { _, running in
            mapNavigation = APRSMapNavigation(); selectedStation = nil; camera = .automatic
            if running { showConnection = false; cancelLocation() }
        }
        .onChange(of: location.fix?.timestamp) { _, _ in applyLocation() }
        .onChange(of: scenePhase) { _, phase in if phase == .background { cancelLocation() } }
        .onDisappear { cancelLocation() }
        .task {
            while !Task.isCancelled {
                date = .now
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        }
        .sheet(isPresented: $showHistory) {
            NavigationStack {
                APRSDirectHistoryView(link: tools)
                    .navigationTitle("iPhone APRS-IS History")
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showHistory = false } } }
            }
        }
        .sheet(item: $reception) { APRSReceptionInspectorView(record: $0) }
    }

    private var statusSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 5) {
                Label("Direct APRS-IS · iPhone", systemImage: "globe.americas.fill").font(.headline)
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
            Text("Receive only · No Mac required. Backgrounding stops reception; reconnect explicitly after returning.")
        }
    }

    @ViewBuilder private var connectionFields: some View {
        Group {
            TextField("APRS-IS login callsign / SSID", text: $service.settings.callsign)
                .textInputAutocapitalization(.characters).autocorrectionDisabled()
                .accessibilityLabel("APRS-IS login callsign and SSID")
            Text("Use your callsign with a unique Internet suffix, such as -IP. This login is separate from your radio’s RF callsign/SSID and the Mac’s Internet login.")
                .font(.caption).foregroundStyle(.secondary)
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
            }
        }
        .disabled(client.running)
        if client.running {
            Text("Disconnect to change the login, area, followed callsigns or server.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var mapSection: some View {
        Section("Internet positions") {
            APRSMapFilterControls(filter: $mapFilter)
            APRSOfflineMapContainer(camera: $camera, selection: $selectedStation,
                items: mapped.prefix(200).map { APRSOfflineMapItem(station: $0, isOld: mapFilter.isOld($0, at: date)) },
                onUserGesture: { mapNavigation.followingID = nil },
                onVisibleRegionChange: { mapVisibleRegion = $0 }) {
                Map(position: $camera, selection: $selectedStation) {
                    ForEach(mapped.prefix(200)) { station in
                        if station.trail.count > 1 {
                            MapPolyline(coordinates: station.trail.map { coordinate($0.position) })
                                .stroke(.purple.opacity(mapFilter.isOld(station, at: date) ? 0.2 : 0.65), lineWidth: 2)
                        }
                        if let position = station.position {
                            Annotation(station.id, coordinate: coordinate(position)) {
                                APRSStationMapIcon(symbol: station.positionSymbol, isWeather: station.weather != nil, isSelected: selectedStation == station.id)
                                    .opacity(mapFilter.isOld(station, at: date) ? 0.35 : 1)
                            }.tag(station.id)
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
            .frame(height: 310).listRowInsets(EdgeInsets())
            LabeledContent("Mapped positions", value: "\(min(200, mapped.count)) shown · \(mapped.count) matching")
                .font(.caption).foregroundStyle(.secondary)
            APRSMapNavigationControls(navigation: $mapNavigation, camera: $camera, selection: $selectedStation,
                targets: Array(mapped.prefix(200)).compactMap { station in
                    station.position.map { APRSMapTarget(id: station.id, position: $0) }
                }, visibleRegion: mapVisibleRegion)
            if let station = mapped.first(where: { $0.id == selectedStation }) {
                NavigationLink {
                    PhoneAPRSISStationDetail(tools: tools, station: station)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(station.id).font(.headline)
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
        .onChange(of: mapped.prefix(200).map(\.id)) { _, ids in
            if let selectedStation, !ids.contains(selectedStation) { self.selectedStation = nil }
        }
    }

    @ViewBuilder private var stationsSection: some View {
        let matching = stations.filter {
            (search.isEmpty || $0.id.localizedCaseInsensitiveContains(search))
                && (!favoritesOnly || tools.favorites.contains($0.id))
        }
        Section {
            TextField("Find callsign or object", text: $search)
                .textInputAutocapitalization(.characters).autocorrectionDisabled()
            Toggle("Favorites only", isOn: $favoritesOnly)
        }
        Section("Retained stations · \(matching.count)") {
            ForEach(matching) { station in
                HStack(alignment: .top) {
                    NavigationLink {
                        PhoneAPRSISStationDetail(tools: tools, station: station)
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(station.id).font(.headline)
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
                    Text(group.packet.station).font(.headline)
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

    @ViewBuilder private var messagesSection: some View {
        let received = inbox.records.filter { $0.direction == .received }
        Section("Received messages · latest 100") {
            Text("Messages, bulletins and acknowledgements retained from this Internet feed. Sending and automatic acknowledgements are unavailable.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(received.prefix(100)) { record in
                VStack(alignment: .leading, spacing: 5) {
                    Text("\(record.source) → \(record.addressee)").font(.headline)
                    Text(record.lastHeard, style: .time).font(.caption).foregroundStyle(.secondary)
                    Text(record.text).textSelection(.enabled)
                    APRSMessageOriginView(record: record)
                    Text(record.kind.rawValue.capitalized).font(.caption).foregroundStyle(.secondary)
                    if record.copies > 1 { Text("\(record.copies) matching copies").font(.caption).foregroundStyle(.secondary) }
                }
            }
            if received.isEmpty { Text("No messages are retained from this feed yet.").foregroundStyle(.secondary) }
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
        }.font(.caption).fixedSize(horizontal: false, vertical: true)
    }

    private func changeConnection() {
        if client.running { service.stop(); return }
        cancelLocation()
        do { try service.connect(); connectionError = nil }
        catch { connectionError = error.localizedDescription }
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
        guard requestedLocation, scenePhase != .background, service.foreground, !client.running,
              let fix = location.fix else { return }
        service.settings.latitude = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), fix.coordinate.latitude)
        service.settings.longitude = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), fix.coordinate.longitude)
        service.settings.useArea = true
        cancelLocation()
    }
    private func cancelLocation() { requestedLocation = false; location.cancel() }
    private func coordinate(_ position: APRSPosition) -> CLLocationCoordinate2D {
        .init(latitude: position.latitude, longitude: position.longitude)
    }
}

/// Internet station details deliberately omit RF composition and watch controls.
@MainActor private struct PhoneAPRSISStationDetail: View {
    @ObservedObject var tools: APRSLocalToolsStore
    let station: APRSStationHistory.Station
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
                    }.frame(height: 220)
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
            }
            Section("Latest packet") {
                Text(current.packet.body).font(.callout.monospaced()).textSelection(.enabled)
                Text(current.packet.path.isEmpty ? "No relay path reported" : current.packet.path.joined(separator: " → "))
                    .font(.caption.monospaced()).textSelection(.enabled)
                APRSInspectReceptionButton { reception = .init(packet: current.packet, recent: tools.history.recent) }
            }
        }
        .navigationTitle(station.id)
        .sheet(item: $reception) { APRSReceptionInspectorView(record: $0) }
    }
}
