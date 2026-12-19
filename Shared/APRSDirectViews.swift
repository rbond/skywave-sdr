import CoreLocation
import MapKit
import SwiftUI
import UniformTypeIdentifiers

struct APRSExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText, .commaSeparatedText] }
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws { text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: Data(text.utf8)) }
}

@MainActor final class APRSObserverLocation: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    @Published private(set) var fix: CLLocation?
    @Published private(set) var locating = false
    @Published private(set) var status = "Distance and bearing use a location you request here."
    private var manager: CLLocationManager?
    private var timeout: Task<Void, Never>?
    func request(clearPreviousFix: Bool = false) {
        cancel()
        if clearPreviousFix { fix = nil }
        locating = true
        if manager == nil { manager = CLLocationManager(); manager?.delegate = self; manager?.desiredAccuracy = kCLLocationAccuracyHundredMeters }
        guard let manager else { return }
        status = "Getting your location…"
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
        else if authorized(manager.authorizationStatus) { locate() }
        else { locating = false; status = "Allow location in system settings to show distance and bearing." }
    }
    private func authorized(_ status: CLAuthorizationStatus) -> Bool {
        #if os(macOS)
        status == .authorizedAlways
        #else
        status == .authorizedAlways || status == .authorizedWhenInUse
        #endif
    }
    private func locate() {
        guard locating else { return }
        manager?.requestLocation(); timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            self?.locating = false
            self?.status = "No recent location arrived. Try again outdoors."
        }
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard locating else { return }
        if authorized(manager.authorizationStatus) { locate() }
        else if manager.authorizationStatus != .notDetermined {
            cancel(); status = "Allow location in system settings to show distance and bearing."
        }
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard locating, let value = locations.last, value.horizontalAccuracy.isFinite, value.horizontalAccuracy >= 0,
              CLLocationCoordinate2DIsValid(value.coordinate), abs(value.timestamp.timeIntervalSinceNow) < 120 else { return }
        timeout?.cancel(); fix = value
        status = "From your fix at \(value.timestamp.formatted(date: .omitted, time: .shortened)) · ±\(Int(value.horizontalAccuracy)) m"
        locating = false
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard locating else { return }
        cancel(); status = "Location unavailable. You can still browse stations."
    }
    func cancel() { timeout?.cancel(); timeout = nil; locating = false; manager?.stopUpdatingLocation() }
    var position: APRSPosition? { fix.map { APRSPosition(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude) } }
}

enum APRSDirectTool: String, CaseIterable, Identifiable {
    case history = "History", stations = "Stations", messages = "Messages", health = "Health"
    var id: Self { self }
}

/// Shared tools live in a sheet, preserving the existing receiver and packet layouts.
@MainActor struct APRSDirectToolsView: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var link: BBLinkAPRSSession
    @State var panel: APRSDirectTool = .stations
    @State var recipient = ""
    var initialStationID: String? = nil
    var onDiagnostics: (() -> Void)? = nil
    var library: APRSMessageLibrary? = nil
    @State private var showDiagnostics = false
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                #if os(macOS)
                if studio {
                    StudioDetailHeader(title: "APRS Tools", symbol: "tray.full", subtitle: "Kenwood · Bluetooth KISS") { dismiss() }
                    StudioAPRSTabs(panel: $panel)
                } else { picker }
                let actions = studio ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 0))
                actions {
                    if studio {
                        StudioStatus(label: link.radioConnected ? "Connected" : link.running ? "Checking" : "Stopped",
                                     color: link.radioConnected ? .green : .secondary)
                        Spacer(minLength: 0)
                    }
                    toolActions
                }
                .padding(.horizontal, studio ? 14 : 0)
                .padding(.bottom, studio ? 6 : 0)
                #else
                picker
                VStack(spacing: studio ? 10 : 0) { toolActions }
                    .frame(maxWidth: studio ? .infinity : nil)
                    .studioDetailPanel(studio, padding: 9)
                    .padding(.horizontal, studio ? 14 : 0)
                #endif
                switch panel {
                case .history: APRSDirectHistoryView(link: link)
                case .stations:
                    APRSDirectStationsView(link: link, initialStationID: initialStationID) { callsign in recipient = callsign; panel = .messages }
                case .messages: APRSDirectMessagesView(link: link, recipient: $recipient, library: library)
                case .health: APRSDirectHealthView(link: link)
                }
            }
            .studioDetailCanvas(studio)
            #if os(iOS)
            .studioDetailPage("APRS Tools", symbol: "tray.full", subtitle: "Kenwood · B.B. Link") { dismiss() }
            #else
            .navigationTitle(studio ? "" : "APRS Tools")
            #endif
            .formStyle(.grouped)
            .toolbar {
                if !studio { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            }
            .sheet(isPresented: $showDiagnostics) {
                RadioDiagnosticsView(targets: [.init(id: "bb-link", title: "Kenwood · B.B. Link", capture: { link.diagnosticSnapshot() })], showsDone: true)
            }
        }
        #if os(macOS)
        .frame(minWidth: 620, idealWidth: 680, minHeight: 620)
        #endif
    }

    private var picker: some View {
        Picker("APRS tools", selection: $panel) {
            ForEach(APRSDirectTool.allCases) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented)
        #if os(iOS)
        .padding(studio ? 10 : 16)
        #else
        .padding()
        #endif
    }

    @ViewBuilder private var toolActions: some View {
        Button("Diagnostics & Support", systemImage: "stethoscope") {
            #if os(macOS)
            onDiagnostics?()
            openWindow(id: "radio-diagnostics")
            #else
            showDiagnostics = true
            #endif
        }.padding(.bottom, studio ? 0 : 8)
        APRSDataToolsButtons(link: link).padding(.bottom, studio ? 0 : 8)
    }
}

@MainActor struct APRSDirectHistoryView<Source: APRSStationToolsSource>: View {
    @ObservedObject var link: Source
    @Environment(\.studioMapDetail) private var studio
    @State private var export = false
    @State private var csv = false
    @State private var exportDocument = APRSExportDocument(text: "")
    @State private var clear = false
    @State private var exportError: String?
    @State private var exportNotice: String?
    @State private var reception: APRSReceptionRecord?
    // On iPhone these are individual form rows, including the destructive
    // action. Combining buttons in a single row can dispatch multiple taps.
    private var desktopSummary: Bool {
        #if os(macOS)
        studio
        #else
        false
        #endif
    }
    var body: some View {
        Form {
            Section("Saved on this device") {
                if desktopSummary {
                    #if os(macOS)
                    HStack(spacing: 16) {
                        StudioMapMetric(title: "stations", value: link.history.stations.count, symbol: "antenna.radiowaves.left.and.right")
                        StudioMapMetric(title: "packets received", value: link.packetCount, symbol: "waveform")
                        Spacer(minLength: 0)
                        if let date = link.lastPacketAt {
                            Text("Last heard \(date.formatted())").font(.callout).foregroundStyle(StudioDeskColors.secondary)
                        }
                    }
                    #endif
                } else {
                    LabeledContent("Stations", value: "\(link.history.stations.count)")
                    LabeledContent("Packets received", value: "\(link.packetCount)")
                }
                Text("History survives disconnects and app restarts. The archive keeps the latest 400 packets, up to 500 stations and 32 position reports per station. Counts can include earlier connections and frequencies.")
                    .font(.caption).foregroundStyle(.secondary)
                if let scope = link.historyScopeDescription { Text(scope).font(.caption).foregroundStyle(.secondary) }
                if desktopSummary {
                    HStack { archiveActions }.controlSize(.small)
                } else {
                    if let date = link.lastPacketAt { LabeledContent("Last heard", value: date.formatted()) }
                    archiveActions
                }
                if let error = link.storageError { Text(error).foregroundStyle(.orange) }
                if let exportError { Text(exportError).foregroundStyle(.orange) }
                if let exportNotice { Text(exportNotice).font(.caption).foregroundStyle(.secondary) }
            }
            Section("Latest packets") {
                if studio && link.history.recent.isEmpty {
                    Text("No saved packets for this input.").foregroundStyle(.secondary)
                }
                ForEach(APRSPacketGroup.grouped(link.history.recent).prefix(80)) { group in
                    let packet = group.packet
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            APRSActivitySymbol(symbol: APRSActivitySymbolSource.symbol(for: packet), packet: true)
                            Text(packet.source).bold()
                            #if os(macOS)
                            if studio { APRSReceptionBadge(header: .init(packet: packet)) }
                            #endif
                            Spacer()
                            Text(packet.time, style: .time).font(.caption)
                        }
                        #if os(iOS)
                        if studio { APRSReceptionBadge(header: .init(packet: packet)) }
                        #endif
                        APRSReceiveSourceLabel(source: packet.receivedVia)
                        if group.copies > 1 { Text("\(group.copies) matching copies · \(group.sourceLabels.joined(separator: ", "))").font(.caption).foregroundStyle(.secondary) }
                        Text(packet.body).font(.caption.monospaced()).textSelection(.enabled)
                        APRSInspectReceptionButton {
                            reception = .init(packet: packet, recent: link.history.recent)
                        }
                    }
                }
            }
        }
        // Standalone sheets must scroll on macOS too; automatic Form uses a column layout.
        .formStyle(.grouped)
        .studioDetailList(studio)
        .fileExporter(isPresented: $export, document: exportDocument,
                      contentType: csv ? .commaSeparatedText : .plainText, defaultFilename: csv ? "Skywave-APRS-stations" : "Skywave-APRS-packets") { result in
            switch result {
            case .success(let url): exportNotice = "Exported \(url.lastPathComponent)."
            case .failure(let error):
                let failure = error as NSError
                if failure.domain != NSCocoaErrorDomain || failure.code != NSUserCancelledError {
                    exportError = error.localizedDescription
                }
            }
        }
        .confirmationDialog("Clear saved stations, trails and packets?", isPresented: $clear, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) { link.clearSavedHistory() }
        } message: {
            if let scope = link.historyScopeDescription { Text(scope) }
            Text("Reception continues. Favorites and message conversations are kept.")
        }
        .sheet(item: $reception) { APRSReceptionInspectorView(record: $0) }
    }

    @ViewBuilder private var archiveActions: some View {
        Button("Export Recent Packets…") { beginExport(csv: false) }.disabled(link.history.recent.isEmpty)
        Button("Export Stations as CSV…") { beginExport(csv: true) }.disabled(link.history.stations.isEmpty)
        if desktopSummary { Spacer(minLength: 8) }
        Button("Clear Saved Station History", role: .destructive) { clear = true }
            .disabled(link.history.recent.isEmpty && link.history.stations.isEmpty)
    }

    private func beginExport(csv: Bool) {
        self.csv = csv
        // Freeze the selected archive while the native save picker is open and reception continues.
        exportDocument = APRSExportDocument(text: csv ? link.history.stationCSV : link.history.tnc2Export)
        exportError = nil
        exportNotice = nil
        export = true
    }
}

@MainActor struct APRSDirectStationsView<Source: APRSStationToolsSource>: View {
    @ObservedObject var link: Source
    @Environment(\.studioMapDetail) private var studio
    var initialStationID: String? = nil
    var canCompose = true
    var compose: (String) -> Void
    @State private var filter = APRSStationFilter.recent
    @State private var search = ""
    @State private var selected: APRSStationHistory.Station?
    @StateObject private var location = APRSObserverLocation()

    private var stationControls: some View {
        #if os(macOS)
        let actions = studio ? AnyLayout(HStackLayout(spacing: 10)) : AnyLayout(VStackLayout())
        #else
        let actions = AnyLayout(VStackLayout())
        #endif
        return VStack {
            HStack {
                if studio { Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true) }
                TextField("Find callsign or object", text: $search).textFieldStyle(.roundedBorder)
                Picker("Show", selection: $filter) { ForEach(APRSStationFilter.allCases) { Text($0.rawValue).tag($0) } }
                    .fixedSize()
            }
            actions {
                HStack {
                    Button("Use My Location") { location.request() }
                    Text(location.status).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }
                HStack {
                    APRSWatchlistButton(watchlist: link.watchlist)
                    if !studio { Spacer() }
                }
            }
        }
        .studioDetailPanel(studio)
        .padding(.horizontal, studio ? 14 : nil).padding(.top, studio ? 8 : 0)
    }

    var body: some View {
        VStack {
            stationControls
            TimelineView(.periodic(from: .now, by: 15)) { timeline in
                let stations = link.stations(filter: filter, search: search, at: timeline.date)
                #if os(macOS)
                if studio {
                    StudioMapListHeader(title: "Stations", count: stations.count, symbol: "antenna.radiowaves.left.and.right")
                        .padding(.horizontal, 16).padding(.top, 4)
                }
                #endif
                List(stations) { station in
                    HStack(alignment: .top) {
                        Button { selected = station } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    APRSActivitySymbol(symbol: station.positionSymbol)
                                    Text(station.id).font(.headline)
                                    if studio {
                                        Spacer()
                                        Text(station.packet.time, style: .relative).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                if !studio {
                                    Text(station.packet.time, style: .relative).font(.caption).foregroundStyle(.secondary)
                                }
                                if let origin = location.position, let position = station.position {
                                    Text(String(format: "%.1f mi · %.0f° bearing", origin.distance(to: position) / 1_609.344, origin.bearing(to: position))).font(.caption)
                                }
                                if !station.weatherSummary.isEmpty { Text(station.weatherSummary).font(.caption) }
                                Text(station.packet.body).font(.caption.monospaced()).lineLimit(2).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        Button { link.toggleFavorite(station.id) } label: {
                            Image(systemName: link.favorites.contains(station.id) ? "star.fill" : "star")
                        }.buttonStyle(.borderless).accessibilityLabel("Favorite \(station.id)")
                    }
                    .padding(.vertical, studio ? 4 : 0)
                }
                .studioDetailList(studio)
                .overlay {
                    if stations.isEmpty { ContentUnavailableView("No Matching Stations", systemImage: "antenna.radiowaves.left.and.right", description: Text("Try another filter or keep listening.")) }
                }
            }
        }
        .sheet(item: $selected) { station in
            NavigationStack {
                APRSDirectStationDetail(link: link, station: station, origin: location.position, canCompose: canCompose) {
                    selected = nil; compose(station.packet.source)
                }
            }
            #if os(macOS)
            .frame(minWidth: 560, minHeight: 580)
            #endif
        }
        .onDisappear { location.cancel() }
        .onAppear {
            if let initialStationID {
                selected = link.history.stations[initialStationID] ?? link.history.stations.values
                    .filter { $0.packet.source == initialStationID }.max { $0.packet.time < $1.packet.time }
            }
        }
    }
}

@MainActor struct APRSDirectStationDetail<Source: APRSStationToolsSource>: View {
    @ObservedObject var link: Source
    @Environment(\.studioMapDetail) private var studio
    let station: APRSStationHistory.Station
    var origin: APRSPosition?
    var canCompose = true
    var compose: () -> Void
    @State private var reception: APRSReceptionRecord?
    @State private var offlineMapCamera = MapCameraPosition.automatic
    @State private var offlineMapSelection: String?
    @Environment(\.dismiss) private var dismiss
    private var current: APRSStationHistory.Station { link.history.stations[station.id] ?? station }
    var body: some View {
        VStack(spacing: 0) {
            #if os(macOS)
            if studio {
                StudioDetailHeader(title: station.id, symbol: "mappin.and.ellipse",
                                   subtitle: current.packet.receivedVia?.receptionLabel ?? "Station details") { dismiss() }
            }
            #endif
            stationDetails.studioDetailList(studio)
        }
        #if os(iOS)
        .studioDetailPage(station.id, symbol: "mappin.and.ellipse", subtitle: "Station details") { dismiss() }
        #else
        .navigationTitle(studio ? "" : station.id)
        #endif
        .toolbar {
            if !studio { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .sheet(item: $reception) { APRSReceptionInspectorView(record: $0) }
    }

    private var stationDetails: some View {
        Form {
            if let position = current.position {
                Section {
                    APRSOfflineMapContainer(camera: $offlineMapCamera, selection: $offlineMapSelection,
                        items: [APRSOfflineMapItem(station: current)]) {
                        Map {
                            Annotation(current.id, coordinate: .init(latitude: position.latitude, longitude: position.longitude)) {
                                APRSStationMapIcon(symbol: current.positionSymbol, isWeather: current.weather != nil, isSelected: false)
                            }
                            if current.trail.count > 1 {
                                MapPolyline(coordinates: current.trail.map { .init(latitude: $0.position.latitude, longitude: $0.position.longitude) }).stroke(.cyan, lineWidth: 3)
                            }
                        }
                    }.frame(height: 240)
                    #if os(macOS)
                    .studioMapCanvas(studio)
                    #endif
                    Text(String(format: "%.5f, %.5f", position.latitude, position.longitude)).font(.caption.monospaced())
                    if let date = current.positionAt { Text("Position reported \(date.formatted())").font(.caption) }
                    if let origin { Text(String(format: "%.1f mi away · bearing %.0f°", origin.distance(to: position) / 1_609.344, origin.bearing(to: position))) }
                    Text("\(current.trail.count) retained position reports. Trails show reported positions, with gaps where packets were not heard.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Station") {
                APRSMapSymbolSummary(symbol: current.positionSymbol)
                LabeledContent("Last heard", value: current.packet.time.formatted())
                #if os(iOS)
                APRSReceiveSourceLabel(source: current.packet.receivedVia)
                #else
                if !studio || current.packet.receivedVia == nil { APRSReceiveSourceLabel(source: current.packet.receivedVia) }
                #endif
                if let date = current.lastRFHeardAt { LabeledContent("Last RF reception", value: date.formatted()) }
                if let date = current.lastInternetHeardAt { LabeledContent("Last Internet reception", value: date.formatted()) }
                if !current.weatherSummary.isEmpty { Text(current.weatherSummary) }
                Button(link.favorites.contains(station.id) ? "Remove Favorite" : "Add Favorite") { link.toggleFavorite(station.id) }
                APRSWatchStationButton(watchlist: link.watchlist, callsign: current.packet.source)
                Button(canCompose ? "Message \(current.packet.source)" : "View heard messages from \(current.packet.source)") { compose() }
                    .disabled((try? APRSAddress(current.packet.source)) == nil)
            }
            Section("Latest packet") {
                APRSReceptionBadge(header: .init(packet: current.packet))
                APRSInspectReceptionButton {
                    reception = .init(packet: current.packet, recent: link.history.recent)
                }
                Text(current.packet.body).font(.callout.monospaced()).textSelection(.enabled)
                Text(current.packet.path.isEmpty ? "No relay path reported" : current.packet.path.joined(separator: " → "))
                    .font(.caption.monospaced()).textSelection(.enabled)
            }
        }
    }
}

@MainActor struct APRSDirectMessagesView: View {
    @ObservedObject var link: BBLinkAPRSSession
    @ObservedObject private var inbox: APRSMessageInbox
    @Binding var recipient: String
    private let library: APRSMessageLibrary
    @State private var draft = ""
    @State private var error: String?
    @State private var review: APRSMessageDraft?
    @FocusState private var messageFocused: Bool
    private let composerID = "direct-aprs-message-composer"
    private let policy = "One submission attempt, with up to 120 seconds to receive a matching APRS acknowledgement. Changing connection or leaving the foreground cancels pending attempts."
    init(link: BBLinkAPRSSession, recipient: Binding<String>, library: APRSMessageLibrary? = nil) {
        self.link = link; inbox = link.inbox; _recipient = recipient; self.library = library ?? .shared
    }
    private var validation: String? {
        do { _ = try APRSOutboundPacket.message(from: link.callsign, to: recipient, path: link.path, text: draft, identifier: "00001"); return nil }
        catch { return error.localizedDescription }
    }
    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                APRSMessagesLayout {
                    APRSTransmitRouteView(route: link.transmitRoute)
                    LabeledContent("Station", value: link.callsign.isEmpty ? "Not configured" : link.callsign)
                    LabeledContent("Path", value: link.path.isEmpty ? "Direct RF" : link.path)
                    if let blocker = link.beaconBlocker {
                        Text(blocker).font(.callout).foregroundStyle(.orange)
                    } else {
                        Label("Ready to review messages", systemImage: "checkmark.circle").foregroundStyle(.green)
                    }
                    Text(policy).font(.caption).foregroundStyle(.secondary)
                } conversations: {
                    APRSRadioConversationsView(records: inbox.records, readStatus: inbox.conversations,
                        localCallsign: link.callsign, scope: .bluetoothRadio(link.physicalRadioID), showsHeading: false,
                        initialPeer: recipient, reply: { peer in
                            review = nil; error = nil; recipient = peer
                            withAnimation { scroll.scrollTo(composerID, anchor: .top) }
                            messageFocused = true
                        }, cancel: { inbox.cancel($0) })
                    if !inbox.acknowledgementStatus.isEmpty { Text(inbox.acknowledgementStatus).font(.caption) }
                    if let issue = inbox.storageError { Text(issue).font(.caption).foregroundStyle(.orange) }
                } compose: {
                    APRSMessageComposerFields(recipient: $recipient, text: $draft, library: library,
                        canReview: link.beaconBlocker == nil && validation == nil,
                        problem: draft.isEmpty ? nil : validation, focusMessage: $messageFocused) {
                            do { review = try APRSMessageDraft(recipient: recipient, text: draft); error = nil }
                            catch { self.error = error.localizedDescription }
                        }
                        .id(composerID)
                    if let error { Text(error).font(.caption).foregroundStyle(.orange) }
                } settings: {
                    Toggle("Notify for new messages to my callsign", isOn: Binding(get: { link.messageNotifications }, set: { enabled in Task { await link.setMessageNotifications(enabled) } }))
                    Toggle("Automatically acknowledge messages to me", isOn: Binding(get: { link.automaticAcknowledgements }, set: { link.setAutomaticAcknowledgements($0) }))
                        .disabled(link.beaconBlocker != nil && !link.automaticAcknowledgements)
                    Text("Acknowledgements transmit short RF replies. This switch resets after disconnect, radio setup or disabling transmit. Notifications apply to new messages addressed to your exact callsign/SSID.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Configure station callsign, path and transmit access in this radio's connection controls. Direct Kenwood Bluetooth requires Read Packet Settings before sending.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding()
            }
            .sheet(item: $review) { reviewed in
                APRSDirectMessageReview(link: link, recipient: reviewed.recipient, text: reviewed.text) {
                    do { try link.sendMessage(to: reviewed.recipient, text: reviewed.text); draft = ""; error = nil }
                    catch { self.error = error.localizedDescription }
                    review = nil
                }
            }
            .onChange(of: recipient) { _, _ in review = nil }
            .onChange(of: draft) { _, _ in review = nil }
            .onChange(of: link.foreground) { _, foreground in if !foreground { review = nil } }
            .onChange(of: link.activitySessionID) { _, _ in review = nil }
        }
    }
}

@MainActor private struct APRSDirectMessageReview: View {
    @ObservedObject var link: BBLinkAPRSSession
    let recipient: String
    let text: String
    let submit: () -> Void
    @State private var created = Date()
    @State private var connection: UUID?
    @State private var station = ""
    @State private var path = ""
    @State private var route: APRSTransmitRoute?
    @State private var consumed = false
    @Environment(\.dismiss) private var dismiss
    private var problem: String? {
        if consumed { return "This review was already used. Review again before sending another message." }
        guard connection != nil else { return "Preparing the sending route…" }
        guard route == link.transmitRoute, connection == link.activitySessionID,
              station == link.callsign, path == link.path else {
            return "The connection, station or sending route changed. Close this review and review again."
        }
        guard Date().timeIntervalSince(created) < 60 else { return "This 60-second review expired. Review again." }
        return link.beaconBlocker
    }
    var body: some View {
        APRSMessageReviewPage(station: station, recipient: recipient.uppercased(), text: text,
            routeSummary: route?.summary ?? "Kenwood Bluetooth · RF", path: path,
            policy: "One submission attempt, followed by up to 120 seconds waiting for the recipient's APRS acknowledgement. This single-use review expires after 60 seconds and is valid only for this connection and station.",
            problem: { problem }, send: {
                guard problem == nil else { return }
                consumed = true; submit()
            }, cancel: { dismiss() })
        .onAppear {
            if connection == nil {
                connection = link.activitySessionID; station = link.callsign; path = link.path; route = link.transmitRoute
            }
        }
    }
}

@MainActor struct APRSDirectHealthView: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var link: BBLinkAPRSSession
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            Form {
                Section("Connection health") { APRSConnectionHealthView { link.connectionHealth } }
                Section("Packet setup summary") { APRSSetupSummaryView { link.packetSetupSummary } }
                Section("Connection") {
                    LabeledContent("Transport", value: link.usesAdapterStatus ? "iPhone → B.B. Link → Kenwood" : "Mac → Kenwood Bluetooth")
                    LabeledContent("Bluetooth", value: link.adapterConnected ? "Connected" : link.reconnecting ? "Recovering" : "Disconnected")
                    LabeledContent("Radio", value: link.radioConnected ? "Connected" : "Unconfirmed")
                    LabeledContent("KISS decoding", value: link.sessionPacketCount > 0 ? "Packets decoded on this connection" : "Waiting for a valid packet")
                    Text(link.status).font(.caption).foregroundStyle(.secondary)
                    Toggle("Recover listening after Bluetooth drops", isOn: Binding(get: { link.autoReconnect }, set: { link.setAutoReconnect($0) }))
                    Text("Up to five attempts with increasing waits. Recovery keeps history and disables transmit. Stop cancels recovery. iPhone background timing is controlled by iOS; after an app restart, connect explicitly.")
                        .font(.caption).foregroundStyle(.secondary)
                    if link.reconnecting { Button("Stop Recovery") { link.stop() } }
                }
                Section("Current connection") {
                    LabeledContent("Decoded packets", value: "\(link.sessionPacketCount)")
                    LabeledContent("Packets in the last minute", value: "\(link.packetsPerMinute(at: timeline.date))")
                    LabeledContent("Undecoded data frames", value: "\(link.undecodedFrames)")
                    if let date = link.lastBytesAt { LabeledContent("Last serial data", value: date.formatted(date: .omitted, time: .standard)) }
                    if let date = link.lastPacketAt { LabeledContent("Last decoded packet · saved history", value: date.formatted()) }
                    Text("A quiet channel can be normal. Bluetooth connection alone does not verify packet mode, tuning, or RF reception.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Last verified settings") {
                    if let settings = link.packetSettings {
                        Text("Band \(settings.band == 0 ? "A" : "B") · \(PacketRadioSettings.mhz(settings.selected.frequency)) MHz · \(settings.bitsPerSecond) bps")
                        Text("Read \(settings.readAt.formatted()). Tuning is not monitored live.").font(.caption)
                    } else { Text("Use Packet Setup & Presets to read this connection. Saved history does not verify current tuning.").font(.caption) }
                    if let issue = link.lastDisconnect { Text("Last disconnect: \(issue)").font(.caption).foregroundStyle(.secondary) }
                }
            }
            .studioDetailList(studio)
        }
    }
}
