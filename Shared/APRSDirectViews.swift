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
    @ObservedObject var link: BBLinkAPRSSession
    @State var panel: APRSDirectTool = .stations
    @State var recipient = ""
    var initialStationID: String? = nil
    var onDiagnostics: (() -> Void)? = nil
    @State private var showDiagnostics = false
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("APRS tools", selection: $panel) {
                    ForEach(APRSDirectTool.allCases) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).padding()
                Button("Diagnostics & Support", systemImage: "stethoscope") {
                    #if os(macOS)
                    onDiagnostics?()
                    openWindow(id: "radio-diagnostics")
                    #else
                    showDiagnostics = true
                    #endif
                }.padding(.bottom, 8)
                APRSDataToolsButtons(link: link).padding(.bottom, 8)
                switch panel {
                case .history: APRSDirectHistoryView(link: link)
                case .stations:
                    APRSDirectStationsView(link: link, initialStationID: initialStationID) { callsign in recipient = callsign; panel = .messages }
                case .messages: APRSDirectMessagesView(link: link, recipient: $recipient)
                case .health: APRSDirectHealthView(link: link)
                }
            }
            .navigationTitle("APRS Tools")
            .formStyle(.grouped)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(isPresented: $showDiagnostics) {
                RadioDiagnosticsView(targets: [.init(id: "bb-link", title: "Kenwood · B.B. Link", capture: { link.diagnosticSnapshot() })], showsDone: true)
            }
        }
        #if os(macOS)
        .frame(minWidth: 620, idealWidth: 680, minHeight: 620)
        #endif
    }
}

@MainActor struct APRSDirectHistoryView<Source: APRSStationToolsSource>: View {
    @ObservedObject var link: Source
    @State private var export = false
    @State private var csv = false
    @State private var exportDocument = APRSExportDocument(text: "")
    @State private var clear = false
    @State private var exportError: String?
    @State private var exportNotice: String?
    @State private var reception: APRSReceptionRecord?
    var body: some View {
        Form {
            Section("Saved on this device") {
                LabeledContent("Stations", value: "\(link.history.stations.count)")
                LabeledContent("Packets received", value: "\(link.packetCount)")
                Text("History survives disconnects and app restarts. The archive keeps the latest 400 packets, up to 500 stations and 32 position reports per station. Counts can include earlier connections and frequencies.")
                    .font(.caption).foregroundStyle(.secondary)
                if let scope = link.historyScopeDescription { Text(scope).font(.caption).foregroundStyle(.secondary) }
                if let date = link.lastPacketAt { LabeledContent("Last heard", value: date.formatted()) }
                Button("Export Recent Packets…") { beginExport(csv: false) }.disabled(link.history.recent.isEmpty)
                Button("Export Stations as CSV…") { beginExport(csv: true) }.disabled(link.history.stations.isEmpty)
                Button("Clear Saved Station History", role: .destructive) { clear = true }
                    .disabled(link.history.recent.isEmpty && link.history.stations.isEmpty)
                if let error = link.storageError { Text(error).foregroundStyle(.orange) }
                if let exportError { Text(exportError).foregroundStyle(.orange) }
                if let exportNotice { Text(exportNotice).font(.caption).foregroundStyle(.secondary) }
            }
            Section("Latest packets") {
                ForEach(APRSPacketGroup.grouped(link.history.recent).prefix(80)) { group in
                    let packet = group.packet
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            APRSActivitySymbol(symbol: APRSActivitySymbolSource.symbol(for: packet), packet: true)
                            Text(packet.source).bold(); Spacer(); Text(packet.time, style: .time).font(.caption)
                        }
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
    var initialStationID: String? = nil
    var canCompose = true
    var compose: (String) -> Void
    @State private var filter = APRSStationFilter.recent
    @State private var search = ""
    @State private var selected: APRSStationHistory.Station?
    @StateObject private var location = APRSObserverLocation()
    var body: some View {
        VStack {
            HStack {
                TextField("Find callsign or object", text: $search).textFieldStyle(.roundedBorder)
                Picker("Show", selection: $filter) { ForEach(APRSStationFilter.allCases) { Text($0.rawValue).tag($0) } }
                    .fixedSize()
            }.padding(.horizontal)
            HStack { Button("Use My Location") { location.request() }; Text(location.status).font(.caption).foregroundStyle(.secondary); Spacer() }.padding(.horizontal)
            HStack { APRSWatchlistButton(watchlist: link.watchlist); Spacer() }.padding(.horizontal)
            TimelineView(.periodic(from: .now, by: 15)) { timeline in
                let stations = link.stations(filter: filter, search: search, at: timeline.date)
                List(stations) { station in
                    HStack(alignment: .top) {
                        Button { selected = station } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    APRSActivitySymbol(symbol: station.positionSymbol)
                                    Text(station.id).font(.headline)
                                }
                                Text(station.packet.time, style: .relative).font(.caption).foregroundStyle(.secondary)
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
                }.overlay {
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
                    Text(String(format: "%.5f, %.5f", position.latitude, position.longitude)).font(.caption.monospaced())
                    if let date = current.positionAt { Text("Position reported \(date.formatted())").font(.caption) }
                    if let origin { Text(String(format: "%.1f mi away · bearing %.0f°", origin.distance(to: position) / 1_609.344, origin.bearing(to: position))) }
                    Text("\(current.trail.count) retained position reports. Trails show reported positions, with gaps where packets were not heard.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("Station") {
                APRSMapSymbolSummary(symbol: current.positionSymbol)
                LabeledContent("Last heard", value: current.packet.time.formatted())
                APRSReceiveSourceLabel(source: current.packet.receivedVia)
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
        .navigationTitle(station.id)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .sheet(item: $reception) { APRSReceptionInspectorView(record: $0) }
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
    @State private var mine = true
    @FocusState private var messageFocused: Bool
    private let composerID = "direct-aprs-message-composer"
    init(link: BBLinkAPRSSession, recipient: Binding<String>, library: APRSMessageLibrary? = nil) {
        self.link = link; inbox = link.inbox; _recipient = recipient; self.library = library ?? .shared
    }
    private var local: String? { try? APRSAddress(link.callsign).text }
    private var partner: String? { try? APRSAddress(recipient).text }
    private var shown: [APRSMessageRecord] {
        inbox.records.filter { record in
            (!mine || record.source == local || record.addressee == local || record.kind == .bulletin)
                && (recipient.isEmpty || record.source == partner || record.addressee == partner)
        }
    }
    private var validation: String? {
        do { _ = try APRSOutboundPacket.message(from: link.callsign, to: recipient, path: link.path, text: draft, identifier: "00001"); return nil }
        catch { return error.localizedDescription }
    }
    var body: some View {
        ScrollViewReader { scroll in
            Form {
                Section("Message access") {
                    Toggle("Notify for new messages to my callsign", isOn: Binding(get: { link.messageNotifications }, set: { enabled in Task { await link.setMessageNotifications(enabled) } }))
                    Toggle("Automatically acknowledge messages to me", isOn: Binding(get: { link.automaticAcknowledgements }, set: { link.setAutomaticAcknowledgements($0) }))
                        .disabled(link.beaconBlocker != nil && !link.automaticAcknowledgements)
                    Text("Acknowledgements transmit short RF replies. This switch resets after disconnect, radio setup or disabling transmit. Notifications apply to new messages addressed to your exact callsign/SSID.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Send a message") {
                    APRSTransmitRouteView(route: link.transmitRoute)
                    APRSMessageAidsView(library: library, recipient: $recipient, text: $draft)
                    TextField("Recipient callsign / SSID", text: $recipient).autocorrectionDisabled()
                        .id(composerID)
                    TextField("Message · up to 67 ASCII characters", text: $draft, axis: .vertical).lineLimit(2...4)
                        .focused($messageFocused)
                    Text("\(draft.utf8.count)/67 · \(link.callsign) · \(link.path.isEmpty ? "Direct RF" : link.path)").font(.caption)
                    if let blocker = link.beaconBlocker { Text(blocker).font(.caption).foregroundStyle(.orange) }
                    if let validation, !draft.isEmpty { Text(validation).font(.caption).foregroundStyle(.secondary) }
                    Button("Review Message…") {
                        do { review = try APRSMessageDraft(recipient: recipient, text: draft); error = nil }
                        catch { self.error = error.localizedDescription }
                    }.disabled(link.beaconBlocker != nil || validation != nil)
                    Text("One submission attempt. Acknowledged means the recipient's APRS station replied; submitted alone does not confirm RF reception. Changing connection or leaving the foreground cancels pending attempts.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let error { Text(error).font(.caption).foregroundStyle(.orange) }
                }
                Section(recipient.isEmpty ? "Conversations" : "Conversation · \(recipient.uppercased())") {
                    Toggle("My messages and bulletins", isOn: $mine)
                    if !recipient.isEmpty { Button("Show All Conversations") { recipient = "" } }
                    ForEach(shown.prefix(200)) { record in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack { Text("\(record.source) → \(record.addressee)").bold(); Spacer(); Text(record.lastHeard, style: .time).font(.caption) }
                            Text(record.text).textSelection(.enabled)
                            if let route = record.transmitRoute { Text(route.summary).font(.caption).foregroundStyle(.secondary) }
                            APRSMessageOriginView(record: record)
                            Text(record.direction == .sent ? record.delivery.label : record.kind.rawValue.capitalized).font(.caption).foregroundStyle(.secondary)
                            if let detail = record.detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
                            HStack {
                                if record.direction == .received && record.kind == .text,
                                   (try? APRSOutboundPacket.messageRecipient(record.source)) != nil {
                                    Button("Reply") {
                                        review = nil; error = nil
                                        recipient = record.source
                                        withAnimation { scroll.scrollTo(composerID, anchor: .top) }
                                        messageFocused = true
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel("Reply to \(record.source)")
                                    .accessibilityHint("Opens the message composer and keyboard. Review is required before sending.")
                                }
                                if record.delivery == .waiting { Button("Cancel Waiting") { inbox.cancel(record.id) } }
                            }
                        }
                    }
                    if shown.isEmpty { Text("Messages appear here as they are heard.").foregroundStyle(.secondary) }
                    if !inbox.acknowledgementStatus.isEmpty { Text(inbox.acknowledgementStatus).font(.caption) }
                    if let issue = inbox.storageError { Text(issue).font(.caption).foregroundStyle(.orange) }
                }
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
    var body: some View {
        NavigationStack {
            Form {
                Section("Review RF message") {
                    Text("\(link.callsign) → \(recipient.uppercased())").font(.headline)
                    APRSTransmitRouteView(route: route)
                    Text(text).textSelection(.enabled)
                    if route == nil { Text(path.isEmpty ? "Direct RF" : path).font(.caption) }
                    TimelineView(.periodic(from: .now, by: 1)) { timeline in
                        Button("Send Message Once") {
                            guard !consumed, route == link.transmitRoute, connection == link.activitySessionID, station == link.callsign, path == link.path,
                                  Date().timeIntervalSince(created) < 60, link.beaconBlocker == nil else { return }
                            consumed = true; submit()
                        }
                            .disabled(consumed || route != link.transmitRoute || connection != link.activitySessionID || station != link.callsign || path != link.path
                                      || timeline.date.timeIntervalSince(created) >= 60 || link.beaconBlocker != nil)
                    }
                    Text("Review expires in 60 seconds and is valid only for this connection and station. The recipient's acknowledgement is separate from Bluetooth submission.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Message Preview")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .onAppear { connection = link.activitySessionID; station = link.callsign; path = link.path; route = link.transmitRoute }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 350)
        #endif
    }
}

@MainActor struct APRSDirectHealthView: View {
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
        }
    }
}
