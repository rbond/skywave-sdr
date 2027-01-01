import CoreLocation
import MapKit
import SwiftUI

struct RemoteAPRSView: View {
    @Environment(\.phoneLive) private var live
    @Environment(\.studioMapDetail) private var studio
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var height
    @ObservedObject var client: RemoteClient
    @ObservedObject private var direct = BBLinkAPRSSession.shared
    @ObservedObject private var radtel = RadtelAPRSManager.shared
    @ObservedObject private var internet = PhoneAPRSISService.shared
    @AppStorage("remoteAPRSDirect") private var useDirect = false
    @AppStorage("remoteAPRSSource") private var source = PhoneAPRSSource.mac
    var body: some View {
        VStack(spacing: 0) {
            if live {
                liveHeader
            } else {
                routePicker("APRS connection", symbol: source.symbol, primary: true) {
                    Picker("APRS connection", selection: $source) {
                        ForEach(PhoneAPRSSource.allCases) { Text($0.label).tag($0) }
                    }.pickerStyle(.menu).labelsHidden()
                }.padding(.bottom, 8)
            }
            if source != .radtel, !radtel.activeReceivers.isEmpty {
                Button("Radtel APRS is still connected · Open") { source = .radtel }.font(.caption).padding(.bottom, 6)
            }
            if source != .bbLink, direct.running || direct.stopping || direct.reconnecting {
                Button("B.B. Link APRS is still active · Open") { source = .bbLink }.font(.caption).padding(.bottom, 6)
            }
            if source != .aprsIS, internet.client.running {
                Button("APRS-IS is still active · Open") { source = .aprsIS }.font(.caption).padding(.bottom, 6)
            }
            if source == .aprsIS {
                PhoneAPRSISView(service: internet)
            } else if source == .radtel {
                RadtelPhoneAPRSView()
            } else if source == .bbLink {
                BBLinkAPRSView(model: direct)
            } else {
                VStack(spacing: 8) {
                    if !live {
                        routePicker("APRS source on Mac", symbol: client.aprsRelaySource == .aprsIS ? "globe" : "radio") {
                            Picker("APRS source on Mac", selection: Binding(get: { client.aprsRelaySource }, set: client.selectAPRSRelaySource)) {
                                ForEach(RemoteAPRSRelaySource.allCases) { source in
                                    Text(source.label).tag(source).disabled(source == .aprsIS && client.connected && !client.aprsISViewSupported)
                                }
                            }.pickerStyle(.menu).labelsHidden()
                        }
                    }
                    if client.connected, !client.aprsSourceChoiceSupported {
                        Text("This Mac follows its own APRS source selection. Update the Mac app to choose either radio here.")
                            .font(.caption).foregroundStyle(.secondary).padding(.horizontal)
                    }
                    if !client.connected {
                        ContentUnavailableView("Connect to your Mac", systemImage: "wifi", description: Text(live ? "Open the Mac connection above or choose a direct APRS source." : "Choose Settings → Connect to Mac at the top right to pair with Skywave and view the Mac’s APRS session."))
                    } else if !client.aprsSupported {
                        ContentUnavailableView("Update Skywave on the Mac", systemImage: "desktopcomputer", description: Text("This Mac version does not support the iPhone APRS view."))
                    } else if client.aprsRelaySource == .aprsIS, !client.aprsISViewSupported {
                        ContentUnavailableView("Update Skywave on the Mac", systemImage: "globe",
                            description: Text("This Mac does not support APRS-IS viewing. Your saved Internet choice has not changed the Mac’s radio selection."))
                        Button("View Mac radio") { client.selectAPRSRelaySource(.kenwood) }
                    } else {
                        RemoteAPRSContent(model: client.aprs, prepare: client.prepareBeacon, transmit: client.sendBeacon,
                            controlSupported: client.aprsControlSupported, setService: client.setAPRSService,
                            prepareMessage: client.prepareAPRSMessage, sendMessage: client.sendAPRSMessage, cancelMessage: client.cancelAPRSMessage, kenwoodMessagesSupported: client.kenwoodMessagesSupported, radtelControlSupported: client.radtelAPRSControlSupported, setRadtelService: client.setRadtelAPRSService)
                    }
                }
            }
        }
        .studioDetailCanvas(studio && !live)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if UserDefaults.standard.object(forKey: "remoteAPRSSource") == nil { source = useDirect ? .bbLink : .mac }
            client.setAPRSVisible(source == .mac)
        }
        .onChange(of: source) { _, value in
            client.aprs.cancelReview(); direct.cancelReview()
            radtel.cancelReviews()
            useDirect = value != .mac
            client.setAPRSVisible(value == .mac)
            RemoteAPRSLiveActivity.shared.refresh()
        }
        .onDisappear { client.setAPRSVisible(false); direct.cancelReview() }
    }

    private var liveHeader: some View {
        let layout = typeSize >= .xxLarge && height != .compact
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0)) : AnyLayout(HStackLayout())
        return layout {
            PhoneLive.title("APRS")
            if typeSize < .xxLarge || height == .compact { Spacer(minLength: 6) }
            Menu {
                Section("Through Mac") {
                    if client.connected && !client.aprsSourceChoiceSupported {
                        Button("Mac radio", systemImage: "desktopcomputer") {
                            if client.aprsRelaySource == .aprsIS { client.selectAPRSRelaySource(.kenwood) }
                            source = .mac
                        }
                    } else {
                        ForEach(RemoteAPRSRelaySource.allCases) { relay in
                            Button {
                                if client.aprsRelaySource != relay { client.selectAPRSRelaySource(relay) }
                                source = .mac
                            } label: {
                                if source == .mac && relay == client.aprsRelaySource {
                                    Label(relay.label, systemImage: "checkmark")
                                } else { Text(relay.label) }
                            }
                            .disabled(relay == .aprsIS && client.connected && !client.aprsISViewSupported)
                        }
                    }
                }
                Section("Direct from iPhone") {
                    ForEach(PhoneAPRSSource.allCases.filter { $0 != .mac }) { option in
                        Button { source = option } label: {
                            Label(option.label, systemImage: source == option ? "checkmark" : option.symbol)
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(source == .mac ? "Mac · \(client.aprsRelaySource.label)" : "Direct · \(source.label)")
                    Image(systemName: "chevron.down").font(.caption)
                }
                .font(.subheadline.weight(.semibold)).foregroundStyle(PhoneLive.accent).frame(minHeight: 44)
            }
            .accessibilityHint("Choose a Mac or iPhone APRS source")
        }
        .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading).padding(.horizontal, 14)
    }

    private func routePicker<Options: View>(_ title: String, symbol: String, primary: Bool = false,
                                            @ViewBuilder options: () -> Options) -> some View {
        let stacked = studio && typeSize >= .xxLarge && height != .compact
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout())
        return layout {
            if studio {
                Label(primary ? "Connection" : "Mac source", systemImage: symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(PhoneStudio.secondary)
                    .accessibilityHidden(true)
            } else {
                Text(title).font(primary ? .subheadline : .body)
            }
            if !stacked { Spacer() }
            options()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, studio ? 10 : 0)
        .studioDetailPanel(studio, padding: 4)
        .padding(.horizontal)
    }
}

/// Large text uses a menu instead of squeezing the panel names into segments.
/// The source still owns the selection and the live panel below the picker.
struct PhoneAPRSPanelPicker<Item: Hashable & RawRepresentable>: View where Item.RawValue == String {
    @Environment(\.studioMapDetail) private var studio
    @Environment(\.dynamicTypeSize) private var typeSize
    let items: [Item]
    @Binding var selection: Item
    var title = "APRS view"

    var body: some View {
        if studio && typeSize >= .xxLarge {
            picker.pickerStyle(.menu)
        } else {
            picker.pickerStyle(.segmented).labelsHidden()
        }
    }

    private var picker: some View {
        Picker(title, selection: $selection) {
            ForEach(items, id: \.self) { Text($0.rawValue).tag($0) }
        }
    }
}

struct PhoneAPRSCallsign: View {
    @Environment(\.studioMapDetail) private var studio
    let value: String

    var body: some View {
        if studio {
            Text(value).font(.headline.monospacedDigit()).foregroundStyle(PhoneStudio.accent)
        } else { Text(value).font(.headline) }
    }
}

extension View {
    func phoneAPRSMapBorder(_ studio: Bool) -> some View {
        overlay {
            if studio {
                Rectangle().strokeBorder(PhoneStudio.border).allowsHitTesting(false)
            }
        }
    }
}

private enum APRSPhonePanel: String, CaseIterable { case map = "Map", stations = "Stations", packets = "Packets", beacon = "Beacon" }

struct RemoteAPRSContent: View {
    @Environment(\.phoneLive) private var live
    @State private var liveTools = false
    @State private var inspectedStation: RemoteAPRSStation?
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var model: RemoteAPRSModel
    let prepare: (RemoteBeaconDraft) -> Void
    let transmit: () -> Void
    var controlSupported = false
    var setService: (Bool, Bool) -> Void = { _, _ in }
    var prepareMessage: (String, String) -> Void = { _, _ in }
    var sendMessage: () -> Void = {}
    var cancelMessage: (UUID) -> Void = { _ in }
    var kenwoodMessagesSupported = false
    var radtelControlSupported = false
    var setRadtelService: (RemoteRadtelServiceRequest) -> Void = { _ in }
    @State private var radtelStart: RemoteRadtelStartReview?
    @State private var showRadtelStop = false
    @State private var radtelStopContext: UUID?
    @State private var showMessages = false
    @State private var sentHistory: RemoteAPRSSentBeaconHistory?
    @State private var confirmsRadioSettings = false
    @State private var showStart = false
    @State private var showStop = false
    @State private var enableBeacons = false
    @State private var panel = APRSPhonePanel.map
    @State private var messagesOnly = false
    @State private var reception: APRSReceptionRecord?
    @State private var showMessageLibrary = false
    @State private var dataPanel: APRSDataPanel?
    @State private var selected: String?
    @State private var camera: MapCameraPosition = .automatic
    @State private var mapNavigation = APRSMapNavigation()
    @State private var mapVisibleRegion: MKCoordinateRegion?
    @State private var mapFilter = APRSMapFilter()
    @StateObject private var location = RemoteBeaconLocation()
    @AppStorage("remoteBeaconLatitude") private var latitude = ""
    @AppStorage("remoteBeaconLongitude") private var longitude = ""
    @AppStorage("remoteBeaconSymbol") private var symbol = "["
    @AppStorage("remoteBeaconComment") private var comment = ""

    private var draft: RemoteBeaconDraft? {
        guard let lat = Double(latitude), let lon = Double(longitude) else { return nil }
        var result = RemoteBeaconDraft(id: UUID(), latitude: lat, longitude: lon, symbol: symbol,
            comment: comment, positionDescription: positionDescription)
        result.radtelContext = model.state?.radtel?.context
        return result.valid ? result : nil
    }
    private var usesFix: Bool {
        guard let fix = location.fix else { return false }
        return latitude == String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), fix.coordinate.latitude)
            && longitude == String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), fix.coordinate.longitude)
    }
    private var positionDescription: String {
        usesFix ? location.status : "Manually entered position: \(latitude), \(longitude)"
    }
    private var staleFix: Bool { usesFix && (location.fix.map { abs($0.timestamp.timeIntervalSinceNow) > 120 } ?? true) }

    var body: some View {
        Group {
            if let state = model.state {
                List {
                    if live {
                        LiveAPRSControls(showTools: $liveTools, panel: $panel, map: .map,
                            panels: APRSPhonePanel.allCases.filter { !state.isInternet || $0 != .beacon })
                    }
                    if !live || liveTools { connectionSections(state) }
                    switch panel {
                    case .map: mapSection(state)
                    case .stations: stationSection(state)
                    case .packets: packetSection(state)
                    case .beacon: beaconSection(state)
                    }
                    if let result = model.result, !state.isInternet {
                        Section("Beacon result") { Text(result).font(.callout).textSelection(.enabled) }
                    }
                }
                .phoneAPRSList(live: live, studio: studio)
                .onChange(of: state.connected) { _, connected in
                    if connected { liveTools = false }
                }
            } else { ProgressView("Waiting for APRS status from the Mac…") }
        }
        .sheet(item: $inspectedStation) { station in
            NavigationStack {
                List { RemoteAPRSStationDetail(station: station) }
                    .studioDetailPage(station.id, symbol: "desktopcomputer", subtitle: "Station received through your Mac")
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { inspectedStation = nil } } }
            }
        }
        .onChange(of: model.state?.origin) { _, _ in resetMapNavigation() }
        .onChange(of: model.state?.receiver) { _, _ in resetMapNavigation() }
        .onChange(of: model.state?.connected) { _, _ in resetMapNavigation() }
        .onChange(of: model.state?.packetConnection?.id) { _, _ in resetMapNavigation() }
        .onChange(of: model.state?.radtel?.connectionID) { _, _ in resetMapNavigation() }
        .onChange(of: model.state?.isInternet) { _, internet in
            if internet == true {
                panel = .map; showMessages = false; showStart = false; showStop = false
                radtelStart = nil; showRadtelStop = false
                location.cancel(); model.cancelReview()
            }
        }
        .sheet(item: Binding(get: { model.preview }, set: { if $0 == nil, model.preview != nil { model.cancelReview() } })) { preview in
            NavigationStack {
                Form {
                    Section("Review RF beacon") {
                        Text(preview.positionDescription)
                        if let connection = preview.packetConnection { RemoteAPRSPacketConnectionView(connection: connection) }
                        if let route = preview.route { APRSTransmitRouteView(route: route) }
                        Text(preview.tnc2).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: studio)
                        Text("The position belongs to the callsign in this packet. Your Mac sends it through the radio shown in this session.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if model.state?.radtel != nil {
                        Section("Check the transmitting radio") {
                            Text("Confirm its APRS frequency, modem, power and antenna on the handheld. KISS cannot verify these settings.")
                            Toggle("I checked the radio settings and position", isOn: $confirmsRadioSettings)
                        }
                    }
                    TimelineView(.periodic(from: .now, by: 1)) { timeline in
                        Section {
                            Button("Transmit Beacon Once", action: transmit)
                                .disabled(timeline.date >= preview.expiresAt || (model.state?.radtel != nil && !confirmsRadioSettings))
                            Text(timeline.date >= preview.expiresAt ? "Preview expired. Cancel and review again." : "Review expires in \(max(0, Int(preview.expiresAt.timeIntervalSince(timeline.date)))) seconds.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .studioDetailPage("Beacon Preview", symbol: "location", subtitle: "Radio transmission through your Mac")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.cancelReview() } } }
            }
        }
        .sheet(item: $radtelStart) { review in
            RemoteRadtelStartView(model: model, review: review, start: setRadtelService)
        }
        .confirmationDialog("Stop Radtel APRS on the Mac?", isPresented: $showRadtelStop, titleVisibility: .visible) {
            Button("Stop Radtel APRS", role: .destructive) {
                if let context = radtelStopContext {
                    setRadtelService(.init(id: UUID(), context: context, running: false, endpointID: nil,
                        confirmsKISS: false, allowBeacons: false, allowMessages: false))
                }
            }.disabled(radtelStopContext != model.state?.radtel?.context)
        } message: {
            Text("Stops the shared Radtel KISS connection for the Mac and all phones, including movement beaconing and further message attempts. Already-submitted packets cannot be recalled. The radio's KISS setting is unchanged.")
        }
        .onChange(of: model.preview?.id) { _, _ in confirmsRadioSettings = false }
        .sheet(item: $sentHistory) { capture in
            APRSSentBeaconHistoryView(records: capture.historyRecords, sourceLabel: capture.sourceLabel,
                guidance: capture.guidance)
        }
        .sheet(isPresented: $showMessages) {
            NavigationStack {
                RemoteAPRSMessagesView(model: model, prepare: prepareMessage, send: sendMessage, cancel: cancelMessage)
                    .studioDetailPage("Messages · Through Mac", symbol: "bubble.left.and.bubble.right",
                                      subtitle: "The Mac controls this radio connection")
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showMessages = false } } }
            }
        }
        .onChange(of: location.fix) { _, fix in
            guard let fix else { return }
            latitude = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), fix.coordinate.latitude)
            longitude = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), fix.coordinate.longitude)
        }
        .onDisappear { location.cancel() }
        .sheet(isPresented: $showStart) {
            NavigationStack {
                Form {
                    Section("Start Kenwood KISS APRS") {
                        Text(model.state?.service?.portName ?? "Kenwood TH-D74")
                        Text("The radio must already be configured for KISS over USB. Start verifies its data band, frequency and packet speed without retuning. Setup stays on the Mac.")
                            .font(.callout)
                        if let hint = model.state?.service?.configurationHint { Text(hint).font(.caption).foregroundStyle(.secondary) }
                        Toggle("Enable beacon and message transmit", isOn: $enableBeacons)
                        LabeledContent("Callsign", value: model.state?.callsign.isEmpty == false ? model.state!.callsign : "Set on Mac")
                        LabeledContent("Path", value: model.state?.path.isEmpty == false ? model.state!.path : "Direct RF")
                        Text("Starting sends no RF packets. Each phone beacon or message requires its own review and confirmation. Automatic message acknowledgements start off.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Section {
                        Button("Start APRS") { setService(true, enableBeacons); showStart = false }
                            .disabled(model.serviceBusy || model.state?.service?.canStart != true)
                    }
                }
                .studioDetailPage("Start APRS", symbol: "cable.connector", subtitle: "Kenwood KISS over USB on your Mac")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showStart = false } } }
            }
        }
        .confirmationDialog("Stop Kenwood APRS on the Mac?", isPresented: $showStop, titleVisibility: .visible) {
            Button("Stop Kenwood APRS", role: .destructive) { setService(false, false) }
        } message: {
            Text("Stops this USB APRS connection, automatic beaconing and pending APRS messages. SDR reception continues.")
        }
    }

    @ViewBuilder private func connectionSections(_ state: RemoteAPRSState) -> some View {
        Section {
            let symbol = state.isInternet ? "globe" : state.connected ? "antenna.radiowaves.left.and.right" : "cable.connector.slash"
            if studio {
                PhoneStudio.heading(state.receiver, symbol: symbol, subtitle: state.status)
            } else {
                Label(state.receiver, systemImage: symbol).font(.headline)
                Text(state.status).font(.caption).foregroundStyle(.secondary)
            }
            if state.isInternet {
                Label("Viewing the Mac’s APRS-IS feed", systemImage: "globe")
                Text("Receive only. Start, stop and configure this Internet feed on the Mac. Viewing it does not connect or transmit through a radio.")
                    .font(.caption).foregroundStyle(.secondary)
                if let internet = state.internet {
                    LabeledContent("Server", value: internet.server)
                    LabeledContent("Subscription", value: internet.filter)
                    Text(internet.loginStatus).font(.caption).foregroundStyle(.secondary)
                    if let date = internet.lastLineAt { Text("Last server activity: \(date.formatted())").font(.caption) }
                    if let date = internet.lastPacketAt { Text("Last APRS packet: \(date.formatted())").font(.caption) }
                }
                Text("Through Mac updates while this APRS screen is open.").font(.caption).foregroundStyle(.secondary)
            } else if let radtel = state.radtel {
                Label("Using the Mac's Radtel connection", systemImage: "desktopcomputer")
                Text("The connection runs on the Mac. Set KISS and its port on the handheld before starting.").font(.caption).foregroundStyle(.secondary)
                if radtelControlSupported {
                    let control = radtel.control ?? RemoteRadtelControlState(running: false, canStop: false, endpoints: [], preferredEndpointID: nil, transmitBlocker: nil)
                    Button(control.running ? "Stop Radtel APRS" : "Start Radtel APRS", systemImage: control.running ? "stop.fill" : "play.fill") {
                        if control.running { radtelStopContext = radtel.context; showRadtelStop = true }
                        else { radtelStart = .init(context: radtel.context, receiver: state.receiver, control: control) }
                    }.buttonStyle(.bordered)
                        .disabled(model.serviceBusy || (control.running ? !control.canStop : (!control.canStart || model.busy || model.messageBusy)))
                    if !control.running && !control.canStart {
                        Text(control.endpoints.first?.blocker ?? "Select and verify the Radtel in Receiver Setup on the Mac first.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("Update Skywave on the Mac to start and stop Radtel from this phone.").font(.caption).foregroundStyle(.secondary)
                }
                Text(radtel.setup.transmitAccess).font(.caption)
            } else if state.origin == "kenwoodBluetooth" {
                Label("Viewing the Mac's direct Bluetooth session", systemImage: "desktopcomputer")
                Text("Connect and stop on the Mac. Messages use its existing verified, transmit-enabled connection. Your iPhone does not need B.B. Link for this view.").font(.caption).foregroundStyle(.secondary)
                if let rate = state.packetsPerMinute { Text("\(rate) packets in the last minute").font(.caption) }
            } else if controlSupported, let service = state.service {
                Button(service.running ? "Stop Kenwood APRS" : "Start Kenwood APRS",
                       systemImage: service.running ? "stop.fill" : "play.fill") {
                    if service.running { showStop = true }
                    else { enableBeacons = false; showStart = true }
                }
                .buttonStyle(.bordered)
                .disabled(model.serviceBusy || model.busy || (service.running ? !service.canStop : !service.canStart))
                if !service.running, let blocker = service.startBlocker {
                    Text(blocker).font(.caption).foregroundStyle(.secondary)
                }
                if service.running {
                    Text(service.transmitEnabled ? "Beacon and message transmit enabled" : "Receive-only connection")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text("Update Skywave on the Mac to start and stop APRS from this phone.").font(.caption).foregroundStyle(.secondary)
            }
            if state.radtel != nil || kenwoodMessagesSupported && state.kenwoodMessages != nil {
                Button("Messages", systemImage: "bubble.left.and.bubble.right") { showMessages = true }
            } else if state.radtel == nil, !state.isInternet {
                Text("Update Skywave on the Mac for conversations, Reply and reviewed message sending here.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let result = model.serviceResult { Text(result).font(.caption).foregroundStyle(.secondary) }
            if !state.connected, !state.stations.isEmpty {
                Text(state.isInternet ? "Saved Internet history. The Mac feed is not currently connected." : "Saved session history. Reception is stopped.").font(.caption).foregroundStyle(.orange)
            }
            if !live {
                PhoneAPRSPanelPicker(items: APRSPhonePanel.allCases.filter { !state.isInternet || $0 != .beacon },
                                     selection: $panel)
            }
        }
        .listRowBackground(studio ? PhoneStudio.surface : nil)
        if !state.isInternet {
            Section {
                DisclosureGroup("Connection health · Mac radio") {
                    if let health = state.connectionHealth {
                        APRSConnectionHealthView { health }
                    } else {
                        Text("Current connection health has not been provided by the Mac for this radio session.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("Reported by the Mac. The phone-to-Mac connection is separate.").font(.caption).foregroundStyle(.secondary)
            }
        }
        if !state.isInternet {
            Section {
                DisclosureGroup("Packet setup summary · Mac radio") { APRSSetupSummaryView { state.packetSetupSummary } }
            }
        }
        if let connection = state.packetConnection {
            Section("Packet connection") { RemoteAPRSPacketConnectionView(connection: connection) }
        }
        if let bands = state.kenwoodBands, !bands.isEmpty {
            Section("Kenwood · Last-read settings") { RemoteKenwoodBandRows(bands: bands) }
        }
    }

    private func resetMapNavigation() {
        mapNavigation = APRSMapNavigation(); selected = nil; camera = .automatic; inspectedStation = nil
    }

    @ViewBuilder private func mapSection(_ state: RemoteAPRSState) -> some View {
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            let mapped = Array(mapFilter.mappedStations(from: state.stations, at: timeline.date).prefix(80))
            let localBeacon = state.internet?.submittedBeacon
            let submitted = mapFilter.submittedBeacon(localBeacon,
                latestReceivedAt: localBeacon.flatMap { state.receivedPositionTime(forStation: $0.source) }, at: .now)
            let submittedItems = submitted.map { [APRSOfflineMapItem(submitted: $0,
                isOld: mapFilter.isOld(positionAt: $0.submittedAt, at: .now), throughMac: true)] } ?? []
            let targets = mapped.compactMap { station -> APRSMapTarget? in
                guard let latitude = station.latitude, let longitude = station.longitude else { return nil }
                return APRSMapTarget(id: station.id, position: .init(latitude: latitude, longitude: longitude))
            } + (submitted.map { [APRSMapTarget(id: $0.id, position: $0.position)] } ?? [])
            let mapView = APRSOfflineMapContainer(camera: $camera, selection: $selected,
                items: mapped.map { APRSOfflineMapItem(station: $0, isOld: mapFilter.isOld(positionAt: $0.positionAt, at: timeline.date)) } + submittedItems,
                onUserGesture: { mapNavigation.followingID = nil },
                onVisibleRegionChange: { mapVisibleRegion = $0 }) {
                Map(position: $camera) {
                    if let submitted {
                        Annotation(submitted.source + " · Submitted on Mac", coordinate: .init(latitude: submitted.position.latitude, longitude: submitted.position.longitude)) {
                            APRSMapSelectionButton(selection: $selected, id: submitted.id, title: submitted.source + " · Submitted on Mac") {
                                APRSSubmittedBeaconMapIcon(beacon: submitted, isSelected: selected == submitted.id, throughMac: true)
                                    .opacity(mapFilter.isOld(positionAt: submitted.submittedAt, at: .now) ? 0.4 : 1)
                            }
                        }.annotationTitles(.hidden)
                    }
                    ForEach(mapped) { station in
                        if let trail = station.trail, trail.count > 1 {
                            MapPolyline(coordinates: trail.map { .init(latitude: $0.latitude, longitude: $0.longitude) })
                                .stroke(.cyan.opacity(mapFilter.isOld(positionAt: station.positionAt, at: timeline.date) ? 0.25 : 0.65), lineWidth: 2)
                        }
                        if let lat = station.latitude, let lon = station.longitude {
                            Annotation(station.id, coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon)) {
                                APRSMapSelectionButton(selection: $selected, id: station.id) {
                                    APRSStationMapIcon(symbol: station.positionSymbol, isWeather: !station.weather.isEmpty, isSelected: selected == station.id)
                                        .opacity(mapFilter.isOld(positionAt: station.positionAt, at: timeline.date) ? 0.4 : 1)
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
                        source: state.isInternet ? "APRS-IS" : state.radtel != nil ? "Radtel" : "Kenwood",
                        connected: state.connected, access: state.connected ? (state.isInternet ? "Receive only" : state.packetSetupSummary.transmitAccess) : "Saved positions",
                        reports: mapped.map(LiveAPRSReport.init), submitted: submitted, throughMac: true,
                        unpositioned: state.stations.filter { $0.latitude == nil }.map(LiveAPRSReport.init),
                        recentPackets: { state.packets.prefix(8).map(LiveAPRSPacket.init) },
                        targets: targets, navigation: $mapNavigation, camera: $camera, selected: $selected,
                        visibleRegion: mapVisibleRegion, tools: { liveTools = true },
                        stations: { panel = .stations }, packets: { panel = .packets },
                        inspect: { id in
                            inspectedStation = mapped.first { $0.id == id } ?? state.stations.first { $0.id == id }
                        }) { mapView }
                } else {
                    Section(state.isInternet ? "Internet positions · up to 80" : "Map positions · up to 80") {
                        APRSMapFilterControls(filter: $mapFilter)
                        mapView
                            .frame(height: 320).phoneAPRSMapBorder(studio).listRowInsets(EdgeInsets())
                        Text("\(mapped.count) received positions\(submitted == nil ? "" : " + submitted beacon")").font(.caption).foregroundStyle(.secondary)
                        APRSMapNavigationControls(navigation: $mapNavigation, camera: $camera, selection: $selected,
                            targets: targets, visibleRegion: mapVisibleRegion)
                        if let submitted {
                            APRSSubmittedBeaconSummary(beacon: submitted, throughMac: true)
                            Button("Show Mac’s Submitted Beacon") {
                                selected = submitted.id
                                camera = .region(.init(center: .init(latitude: submitted.position.latitude, longitude: submitted.position.longitude),
                                    latitudinalMeters: 30_000, longitudinalMeters: 30_000))
                            }
                        }
                        if let station = mapped.first(where: { $0.id == selected }) {
                            RemoteAPRSStationDetail(station: station)
                        } else {
                            Text(mapped.isEmpty ? "No positions match these input and age filters. Older Macs may omit position input metadata; choose All inputs to view their saved positions." : "Tap a station for details.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .onChange(of: targets.map(\.id)) { _, ids in
                if let selected, !ids.contains(selected) { self.selected = nil }
            }
        }
    }

    @ViewBuilder private func stationSection(_ state: RemoteAPRSState) -> some View {
        Section("Recent stations · \(state.stations.count)") {
            ForEach(state.stations) { station in
                NavigationLink {
                    List { RemoteAPRSStationDetail(station: station) }
                        .studioDetailPage(station.id, symbol: "desktopcomputer", subtitle: "Station received through your Mac")
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            APRSActivitySymbol(symbol: station.positionSymbol)
                            PhoneAPRSCallsign(value: station.id)
                        }
                        Text(station.heardAt, style: .relative).font(.caption).foregroundStyle(.secondary)
                        if !station.weather.isEmpty { Text(station.weather).font(.caption) }
                    }
                }
            }
            if state.stations.isEmpty { Text("No saved stations from this session yet.").foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private func packetSection(_ state: RemoteAPRSState) -> some View {
        Section {
            Toggle("Messages only", isOn: $messagesOnly)
            Text(state.isInternet ? "Packets and received messages from the Mac’s Internet subscription." : "Received packets and messages from this Mac session.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Contacts & Quick Messages…", systemImage: "person.crop.rectangle") { showMessageLibrary = true }
            HStack {
                Button("Telemetry", systemImage: "gauge.with.dots.needle.50percent") { dataPanel = .telemetry }
                Button("Bulletins", systemImage: "list.bullet.rectangle") { dataPanel = .bulletins }
            }.buttonStyle(.borderless)
            Text(state.isInternet ? "This receive-only Internet feed does not generate radio watchlist alerts or automatic message acknowledgements." : "Station watchlist alerts for this connection run on the Mac. Direct B.B. Link has a separate phone watchlist in APRS Tools → Stations.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .sheet(isPresented: $showMessageLibrary) { APRSMessageLibraryView(library: .shared) }
        .sheet(item: $dataPanel) { panel in
            APRSDataView(packets: state.packets.compactMap(\.dataPacket), panel: panel,
                context: "Through Mac · complete relevant packets from the last 60 relayed entries only. Older Macs or snapshots without full data/header fields cannot supply these views; truncated previews are never decoded. Definitions outside this window are unavailable.")
        }
        Section("Latest packets · up to 60") {
            let packets = state.packets.filter { !messagesOnly || $0.message != nil }
            ForEach(packets) { packet in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        APRSActivitySymbol(symbol: APRSActivitySymbolSource.symbol(for: packet), packet: true)
                        PhoneAPRSCallsign(value: packet.source)
                        Spacer()
                        Text(packet.time, style: .time).font(.caption)
                    }
                    APRSReceiveSourceLabel(source: packet.receivedVia)
                    Text(messagesOnly ? packet.message ?? packet.line : packet.line)
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    if let header = packet.reception {
                        APRSInspectReceptionButton {
                            reception = .init(id: packet.id, header: header, recordedAt: packet.time, receivedVia: packet.receivedVia)
                        }
                    }
                }
            }
            if packets.isEmpty { Text(messagesOnly ? "No messages received yet." : "No packets received yet.").foregroundStyle(.secondary) }
        }
        .sheet(item: $reception) { APRSReceptionInspectorView(record: $0) }
    }

    @ViewBuilder private func beaconSection(_ state: RemoteAPRSState) -> some View {
        if state.isInternet {
            Section("APRS-IS · receive only") { Text("Select Kenwood or Radtel to review an RF beacon. The Internet feed has no transmit route.") }
        } else if state.origin == "kenwoodBluetooth" {
            Section("Bluetooth · Through Mac") { Text("Review Bluetooth beacons on the Mac. Use Messages above for reviewed phone messages through its existing connection.") }
        } else {
        Section("Station configured on Mac") {
            LabeledContent("Callsign", value: state.callsign.isEmpty ? "Set on Mac" : state.callsign)
            LabeledContent("Path", value: state.path.isEmpty ? "Direct RF" : state.path)
            if let blocker = state.beaconBlocker { Text(blocker).font(.callout).foregroundStyle(.orange) }
        }
        Section("Beacon position") {
            LabeledContent("Latitude") {
                TextField("Decimal degrees", text: $latitude).beaconCoordinateKeyboard()
                    .multilineTextAlignment(.trailing).accessibilityLabel("Latitude in decimal degrees")
            }
            LabeledContent("Longitude") {
                TextField("Decimal degrees", text: $longitude).beaconCoordinateKeyboard()
                    .multilineTextAlignment(.trailing).accessibilityLabel("Longitude in decimal degrees")
            }
            Button(location.locating ? "Getting iPhone GPS…" : "Use iPhone GPS") { location.request() }
                .disabled(location.locating || model.busy)
            if !location.status.isEmpty { Text(location.status).font(.caption).foregroundStyle(.secondary) }
            Text("North/east are positive; south/west are negative. Use a position appropriate for the transmitting station.")
                .font(.caption).foregroundStyle(.secondary)
            APRSBeaconSymbolPicker(symbol: $symbol)
            TextField("Comment (43 ASCII characters)", text: $comment).autocorrectionDisabled()
        }.disabled(model.busy)
        Section {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Button(model.busy ? "Waiting for Mac…" : "Review Beacon") {
                    if let draft { confirmsRadioSettings = false; location.cancel(); prepare(draft) }
                }
                .disabled(model.busy || model.serviceBusy || state.beaconBlocker != nil || draft == nil || staleFix || location.locating)
                if staleFix { Text("The iPhone fix is older than two minutes. Get a fresh fix before reviewing.").font(.caption) }
            }
            if draft == nil { Text("Enter valid coordinates and a comment of at most 43 printable ASCII characters.").font(.caption).foregroundStyle(.secondary) }
            Text("Each transmission needs a preview and confirmation. Automatic beaconing stays on the Mac.")
                .font(.caption).foregroundStyle(.secondary)
        }
        }
        if !state.isInternet {
            Section("Sent beacons · Through Mac") {
                if let capture = state.sentBeaconHistory {
                    Button("Sent Beacon History & Export…", systemImage: "clock.arrow.circlepath") {
                        sentHistory = capture
                    }
                    Text("Read-only Mac capture · \(capture.records.count) of \(capture.totalRecords) retained attempts. Open the Mac for its complete history and clearing.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Sent-beacon history is unavailable from this Mac or selected source. Update Skywave on the Mac and reconnect; history remains available on the transmitting device.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private extension View {
    @ViewBuilder func beaconCoordinateKeyboard() -> some View {
        #if os(iOS)
        keyboardType(.numbersAndPunctuation)
        #else
        self
        #endif
    }
}

private struct RemoteAPRSStationDetail: View {
    let station: RemoteAPRSStation
    @State private var reception: APRSReceptionRecord?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PhoneAPRSCallsign(value: station.id)
            Text("Last received \(station.heardAt.formatted(date: .abbreviated, time: .standard))").font(.caption)
            APRSReceiveSourceLabel(source: station.receivedVia)
            if let date = station.lastRFHeardAt { Text("Last RF reception: \(date.formatted())").font(.caption) }
            if let date = station.lastInternetHeardAt { Text("Last Internet reception: \(date.formatted())").font(.caption) }
            if let lat = station.latitude, let lon = station.longitude {
                Text(String(format: "%.5f, %.5f", lat, lon)).font(.system(.callout, design: .monospaced))
                APRSMapSymbolSummary(symbol: station.positionSymbol)
                APRSMapPositionSummary(positionAt: station.positionAt, lastPacketAt: station.heardAt,
                    receivedVia: station.positionReceivedVia)
            }
            if !station.weather.isEmpty { Text(station.weather) }
            Text(station.detail).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            if let header = station.reception {
                APRSReceptionBadge(header: header)
                APRSInspectReceptionButton {
                    reception = .init(header: header, recordedAt: station.heardAt, receivedVia: station.receivedVia)
                }.font(.caption)
            } else {
                Text("Reception header not included in this Mac snapshot.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .sheet(item: $reception) { APRSReceptionInspectorView(record: $0) }
    }
}


struct RemoteAPRSPacketConnectionView: View {
    @Environment(\.studioMapDetail) private var studio
    let connection: RemoteAPRSPacketConnection
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if studio {
                Label(connection.summary, systemImage: "radio")
                    .font(.subheadline.weight(.semibold)).foregroundStyle(PhoneStudio.accent)
                    .fixedSize(horizontal: false, vertical: true)
            } else { Text(connection.summary).font(.caption.weight(.semibold)) }
            Text("Verified at connection start \(connection.verifiedAt.formatted(date: .abbreviated, time: .standard)); not polled during KISS.")
                .font(.caption2).foregroundStyle(.secondary)
            Text("Stop and configure the packet band on the Mac before starting another connection.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}
