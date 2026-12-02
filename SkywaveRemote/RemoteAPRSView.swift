import CoreLocation
import MapKit
import SwiftUI

struct RemoteAPRSView: View {
    @ObservedObject var client: RemoteClient
    @ObservedObject private var direct = BBLinkAPRSSession.shared
    @ObservedObject private var radtel = RadtelAPRSManager.shared
    @AppStorage("remoteAPRSDirect") private var useDirect = false
    @AppStorage("remoteAPRSSource") private var source = PhoneAPRSSource.mac
    var body: some View {
        VStack(spacing: 0) {
            Picker("APRS connection", selection: $source) {
                ForEach(PhoneAPRSSource.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented).padding(.horizontal).padding(.bottom, 8)
            if source != .radtel, !radtel.activeReceivers.isEmpty {
                Button("Radtel APRS is still connected · Open") { source = .radtel }.font(.caption).padding(.bottom, 6)
            }
            if source != .bbLink, direct.running || direct.stopping || direct.reconnecting {
                Button("B.B. Link APRS is still active · Open") { source = .bbLink }.font(.caption).padding(.bottom, 6)
            }
            if source == .radtel {
                RadtelPhoneAPRSView()
            } else if source == .bbLink {
                BBLinkAPRSView(model: direct)
            } else {
                Group {
                    if !client.connected {
                        ContentUnavailableView("Connect to your Mac", systemImage: "wifi", description: Text("Use the connection button at the top right to pair with Skywave to view Kenwood APRS."))
                    } else if !client.aprsSupported {
                        ContentUnavailableView("Update Skywave on the Mac", systemImage: "desktopcomputer", description: Text("This Mac version does not support the iPhone APRS view."))
                    } else {
                        RemoteAPRSContent(model: client.aprs, prepare: client.prepareBeacon, transmit: client.sendBeacon,
                            controlSupported: client.aprsControlSupported, setService: client.setAPRSService)
                    }
                }
            }
        }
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
}

private enum APRSPhonePanel: String, CaseIterable { case map = "Map", stations = "Stations", packets = "Packets", beacon = "Beacon" }

struct RemoteAPRSContent: View {
    @ObservedObject var model: RemoteAPRSModel
    let prepare: (RemoteBeaconDraft) -> Void
    let transmit: () -> Void
    var controlSupported = false
    var setService: (Bool, Bool) -> Void = { _, _ in }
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
    @StateObject private var location = RemoteBeaconLocation()
    @AppStorage("remoteBeaconLatitude") private var latitude = ""
    @AppStorage("remoteBeaconLongitude") private var longitude = ""
    @AppStorage("remoteBeaconSymbol") private var symbol = "["
    @AppStorage("remoteBeaconComment") private var comment = ""

    private var draft: RemoteBeaconDraft? {
        guard let lat = Double(latitude), let lon = Double(longitude) else { return nil }
        let result = RemoteBeaconDraft(id: UUID(), latitude: lat, longitude: lon, symbol: symbol,
            comment: comment, positionDescription: positionDescription)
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
                    Section {
                        Label(state.receiver, systemImage: state.connected ? "antenna.radiowaves.left.and.right" : "cable.connector.slash")
                            .font(.headline)
                        Text(state.status).font(.caption).foregroundStyle(.secondary)
                        if state.origin == "kenwoodBluetooth" {
                            Label("Viewing the Mac's direct Bluetooth session", systemImage: "desktopcomputer")
                            Text("Connect, stop and transmit on the Mac. Your iPhone does not need B.B. Link for this view.").font(.caption).foregroundStyle(.secondary)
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
                                Text(service.transmitEnabled ? "Reviewed beacons enabled" : "Receive-only connection")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } else {
                            Text("Update Skywave on the Mac to start and stop APRS from this phone.").font(.caption).foregroundStyle(.secondary)
                        }
                        if let result = model.serviceResult { Text(result).font(.caption).foregroundStyle(.secondary) }
                        if !state.connected, !state.stations.isEmpty {
                            Text("Saved session history. Reception is stopped.").font(.caption).foregroundStyle(.orange)
                        }
                        Picker("APRS view", selection: $panel) {
                            ForEach(APRSPhonePanel.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.segmented).labelsHidden()
                    }
                    if let connection = state.packetConnection {
                        Section("Packet connection") { RemoteAPRSPacketConnectionView(connection: connection) }
                    }
                    if let bands = state.kenwoodBands, !bands.isEmpty {
                        Section("Kenwood · Last-read settings") { RemoteKenwoodBandRows(bands: bands) }
                    }
                    switch panel {
                    case .map: mapSection(state)
                    case .stations: stationSection(state)
                    case .packets: packetSection(state)
                    case .beacon: beaconSection(state)
                    }
                    if let result = model.result {
                        Section("Beacon result") { Text(result).font(.callout).textSelection(.enabled) }
                    }
                }
            } else { ProgressView("Waiting for Kenwood APRS status…") }
        }
        .sheet(item: Binding(get: { model.preview }, set: { if $0 == nil, model.preview != nil { model.cancelReview() } })) { preview in
            NavigationStack {
                Form {
                    Section("Review RF beacon") {
                        Text(preview.positionDescription)
                        if let connection = preview.packetConnection { RemoteAPRSPacketConnectionView(connection: connection) }
                        Text(preview.tnc2).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                        Text("The position belongs to the callsign in this packet. Your Mac sends it through its connected Kenwood radio.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    TimelineView(.periodic(from: .now, by: 1)) { timeline in
                        Section {
                            Button("Transmit Beacon Once", action: transmit)
                                .disabled(timeline.date >= preview.expiresAt)
                            Text(timeline.date >= preview.expiresAt ? "Preview expired. Cancel and review again." : "Review expires in \(max(0, Int(preview.expiresAt.timeIntervalSince(timeline.date)))) seconds.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .navigationTitle("Beacon Preview")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.cancelReview() } } }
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
                        Toggle("Enable reviewed beacons", isOn: $enableBeacons)
                        LabeledContent("Callsign", value: model.state?.callsign.isEmpty == false ? model.state!.callsign : "Set on Mac")
                        LabeledContent("Path", value: model.state?.path.isEmpty == false ? model.state!.path : "Direct RF")
                        Text("Starting sends no RF packets. Each phone beacon still requires its own preview and confirmation. Automatic message acknowledgements start off.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Section {
                        Button("Start APRS") { setService(true, enableBeacons); showStart = false }
                            .disabled(model.serviceBusy || model.state?.service?.canStart != true)
                    }
                }
                .navigationTitle("Start APRS")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showStart = false } } }
            }
        }
        .confirmationDialog("Stop Kenwood APRS on the Mac?", isPresented: $showStop, titleVisibility: .visible) {
            Button("Stop Kenwood APRS", role: .destructive) { setService(false, false) }
        } message: {
            Text("Stops this USB APRS connection, automatic beaconing and pending APRS messages. SDR reception continues.")
        }
    }

    @ViewBuilder private func mapSection(_ state: RemoteAPRSState) -> some View {
        Section("Heard stations · last 80") {
            Map(position: $camera, selection: $selected) {
                ForEach(state.stations) { station in
                    if let trail = station.trail, trail.count > 1 {
                        MapPolyline(coordinates: trail.map { .init(latitude: $0.latitude, longitude: $0.longitude) }).stroke(.cyan.opacity(0.65), lineWidth: 2)
                    }
                    if let lat = station.latitude, let lon = station.longitude {
                        Marker(station.id, systemImage: station.weather.isEmpty ? "antenna.radiowaves.left.and.right" : "cloud.sun.fill",
                            coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon))
                            .tint(station.weather.isEmpty ? .cyan : .orange).tag(station.id)
                    }
                }
            }
            .frame(height: 320).listRowInsets(EdgeInsets())
            if let station = state.stations.first(where: { $0.id == selected }) {
                RemoteAPRSStationDetail(station: station)
            } else {
                Text(state.stations.contains(where: { $0.latitude != nil }) ? "Tap a station for details." : "Waiting for position packets from the Kenwood connection.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func stationSection(_ state: RemoteAPRSState) -> some View {
        Section("Recent stations · \(state.stations.count)") {
            ForEach(state.stations) { station in
                NavigationLink {
                    List { RemoteAPRSStationDetail(station: station) }.navigationTitle(station.id)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(station.id).font(.headline)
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
            Text("Received packets and messages from this Kenwood session. Message sending is available on the Mac.")
                .font(.caption).foregroundStyle(.secondary)
            Button("Contacts & Quick Messages…", systemImage: "person.crop.rectangle") { showMessageLibrary = true }
            HStack {
                Button("Telemetry", systemImage: "gauge.with.dots.needle.50percent") { dataPanel = .telemetry }
                Button("Bulletins", systemImage: "list.bullet.rectangle") { dataPanel = .bulletins }
            }.buttonStyle(.borderless)
            Text("Station watchlist alerts for this connection run on the Mac. Direct B.B. Link has a separate phone watchlist in APRS Tools → Stations.")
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
                    HStack { Text(packet.source).font(.headline); Spacer(); Text(packet.time, style: .time).font(.caption) }
                    Text(messagesOnly ? packet.message ?? packet.line : packet.line)
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    if let header = packet.reception {
                        Button("Inspect Reception", systemImage: "arrow.triangle.branch") {
                            reception = .init(id: packet.id, header: header, recordedAt: packet.time)
                        }.font(.caption)
                    }
                }
            }
            if packets.isEmpty { Text(messagesOnly ? "No messages received yet." : "No packets received yet.").foregroundStyle(.secondary) }
        }
        .sheet(item: $reception) { APRSReceptionInspectorView(record: $0) }
    }

    @ViewBuilder private func beaconSection(_ state: RemoteAPRSState) -> some View {
        if state.origin == "kenwoodBluetooth" {
            Section("Bluetooth · Through Mac") { Text("This relay is read-only. Use the Mac's Beacon or Messages controls to review a transmission.") }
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
            Picker("Symbol", selection: $symbol) {
                Text("Person").tag("["); Text("Vehicle").tag(">"); Text("House").tag("-")
            }
            TextField("Comment (43 ASCII characters)", text: $comment).autocorrectionDisabled()
        }.disabled(model.busy)
        Section {
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Button(model.busy ? "Waiting for Mac…" : "Review Beacon") {
                    if let draft { location.cancel(); prepare(draft) }
                }
                .disabled(model.busy || model.serviceBusy || state.beaconBlocker != nil || draft == nil || staleFix || location.locating)
                if staleFix { Text("The iPhone fix is older than two minutes. Get a fresh fix before reviewing.").font(.caption) }
            }
            if draft == nil { Text("Enter valid coordinates and a comment of at most 43 printable ASCII characters.").font(.caption).foregroundStyle(.secondary) }
            Text("Each transmission needs a preview and confirmation. Automatic beaconing stays on the Mac.")
                .font(.caption).foregroundStyle(.secondary)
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
            Text(station.id).font(.headline)
            Text("Heard \(station.heardAt.formatted(date: .abbreviated, time: .standard))").font(.caption)
            if let lat = station.latitude, let lon = station.longitude {
                Text(String(format: "%.5f, %.5f", lat, lon)).font(.system(.callout, design: .monospaced))
                if let date = station.positionAt { Text("Position received \(date.formatted(date: .omitted, time: .standard))").font(.caption).foregroundStyle(.secondary) }
            }
            if !station.weather.isEmpty { Text(station.weather) }
            Text(station.detail).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            if let header = station.reception {
                APRSReceptionBadge(header: header)
                Button("Inspect Reception", systemImage: "arrow.triangle.branch") {
                    reception = .init(header: header, recordedAt: station.heardAt)
                }.font(.caption)
            } else {
                Text("Reception header not included in this Mac snapshot.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .sheet(item: $reception) { APRSReceptionInspectorView(record: $0) }
    }
}


struct RemoteAPRSPacketConnectionView: View {
    let connection: RemoteAPRSPacketConnection
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(connection.summary).font(.caption.weight(.semibold))
            Text("Verified at connection start \(connection.verifiedAt.formatted(date: .abbreviated, time: .standard)); not polled during KISS.")
                .font(.caption2).foregroundStyle(.secondary)
            Text("Stop and configure the packet band on the Mac before starting another connection.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}
