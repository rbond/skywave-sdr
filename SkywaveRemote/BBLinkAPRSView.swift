import CoreLocation
import MapKit
import SwiftUI

/// The same direct packet workflow on Mac and iPhone. It never controls USB audio.
@MainActor
struct BBLinkAPRSView: View {
    @ObservedObject var model: BBLinkAPRSSession
    @ObservedObject private var liveActivity = RemoteAPRSLiveActivity.shared
    @State private var showPacketSetup = false
    @State private var reception: APRSReceptionRecord?
    @State private var showTools = false
    @State private var toolsPanel = APRSDirectTool.stations
    @State private var toolsStation: String?
    @State private var toolsRecipient = ""
    @ObservedObject private var messageRoute = APRSMessageRoute.shared
    @StateObject private var location = RemoteBeaconLocation()
    @State private var allowTransmit = false
    @State private var panel = Panel.map
    @State private var messagesOnly = false
    @State private var latitude = ""
    @State private var longitude = ""
    @State private var symbol = "["
    @State private var comment = ""
    @State private var camera: MapCameraPosition = .automatic

    private enum Panel: String, CaseIterable { case map = "Map", stations = "Stations", packets = "Packets", beacon = "Beacon" }
    private var stations: [APRSStationHistory.Station] {
        Array(model.history.stations.values.sorted { $0.packet.time > $1.packet.time }.prefix(80))
    }
    private var coordinates: (Double, Double)? {
        guard let lat = Double(latitude), let lon = Double(longitude), lat.isFinite, lon.isFinite,
              (-90...90).contains(lat), (-180...180).contains(lon) else { return nil }
        return (lat, lon)
    }
    private var staleFix: Bool {
        guard let fix = location.fix,
              latitude == String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), fix.coordinate.latitude),
              longitude == String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), fix.coordinate.longitude) else { return false }
        return abs(fix.timestamp.timeIntervalSinceNow) > 120
    }

    var body: some View {
        List {
            connectionSection
            Section {
                Picker("APRS view", selection: $panel) {
                    ForEach(Panel.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
                if !model.running, model.packetCount > 0 {
                    Text("Saved APRS history · reception is stopped.")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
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
        .sheet(isPresented: $showPacketSetup) { BBLinkPacketSetupView(session: model) }
        .sheet(item: $reception) { APRSReceptionInspectorView(record: $0) }
        .sheet(isPresented: $showTools, onDismiss: { messageRoute.clear() }) {
            APRSDirectToolsView(link: model, panel: toolsPanel, recipient: toolsRecipient, initialStationID: toolsStation)
                .id(messageRoute.event)
        }
        .onChange(of: messageRoute.event) { _, event in if event != nil { openMessageNotification() } }
        .onAppear { if messageRoute.event != nil { openMessageNotification() } }
        .sheet(item: Binding(get: { model.preview }, set: { if $0 == nil { model.cancelReview() } })) { preview in
            NavigationStack {
                Form {
                    Section("Review RF beacon") {
                        Text(model.adapterName).font(.headline)
                        Text(preview.packet.tnc2).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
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
                .navigationTitle("Beacon Preview")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.cancelReview() } } }
            }
            .frame(minWidth: 300, minHeight: 300)
        }
        .onChange(of: location.fix) { _, fix in
            guard let fix else { return }
            latitude = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), fix.coordinate.latitude)
            longitude = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), fix.coordinate.longitude)
        }
        .onChange(of: model.running) { _, _ in allowTransmit = false; location.cancel() }
        .onDisappear {
            location.cancel(); model.cancelReview()
            if model.scanning { model.stop(reason: "Scan stopped. Scan again when ready.") }
        }
    }

    private var connectionSection: some View {
        Section("Kenwood · B.B. Link") {
            Label(model.status, systemImage: model.radioConnected ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash")
            if model.stopping {
                ProgressView("Disconnecting B.B. Link…")
            } else if model.running || model.reconnecting {
                LabeledContent("Adapter", value: model.adapterConnected ? "Connected" : "Connecting")
                LabeledContent("Paired radio", value: model.radioConnected ? "Connected" : "Unconfirmed")
                Text("\(model.packetCount) packets · \(model.transmitEnabled ? "Reviewed beacons enabled" : "Receive only")")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Stop B.B. Link APRS", role: .destructive) { model.stop() }
                Toggle("Enable APRS transmit", isOn: Binding(get: { model.transmitEnabled }, set: model.setBeaconAccess))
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
        }
    }

    private func openMessageNotification() {
        toolsPanel = messageRoute.destination == .stations ? .stations : .messages
        toolsStation = messageRoute.destination == .stations ? messageRoute.source : nil
        toolsRecipient = messageRoute.destination == .messages ? messageRoute.source : ""
        showTools = true
    }

    private var mapSection: some View {
        Section("Heard stations · last 80") {
            Map(position: $camera) {
                ForEach(stations, id: \.packet.station) { station in
                    if station.trail.count > 1 {
                        MapPolyline(coordinates: station.trail.map { .init(latitude: $0.position.latitude, longitude: $0.position.longitude) }).stroke(.cyan.opacity(0.65), lineWidth: 2)
                    }
                    if let position = station.position {
                        Annotation(station.packet.station, coordinate: CLLocationCoordinate2D(latitude: position.latitude, longitude: position.longitude)) {
                            Image(systemName: "antenna.radiowaves.left.and.right").padding(6).background(.cyan, in: Circle())
                        }
                    }
                }
            }.frame(height: 300).listRowInsets(EdgeInsets())
            Text(stations.contains { $0.position != nil } ? "Open Stations for packet details." : "Waiting for position packets from the Kenwood.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var stationSection: some View {
        Section("Recent stations · \(stations.count)") {
            ForEach(stations, id: \.packet.station) { station in
                VStack(alignment: .leading, spacing: 4) {
                    Text(station.packet.station).font(.headline)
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
            ForEach(packets) { packet in
                VStack(alignment: .leading, spacing: 4) {
                    HStack { Text(packet.source).font(.headline); Spacer(); Text(packet.time, style: .time).font(.caption) }
                    Text("\(packet.source)>\(packet.destination)\(packet.path.map { "," + $0 }.joined()):\(packet.body)")
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    Button("Inspect Reception", systemImage: "arrow.triangle.branch") {
                        reception = .init(packet: packet, recent: model.history.recent)
                    }.font(.caption)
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
            Button(location.locating ? "Getting location…" : "Use this device's GPS") { location.request() }
                .disabled(location.locating || model.sending)
            if !location.status.isEmpty { Text(location.status).font(.caption).foregroundStyle(.secondary) }
            Picker("Symbol", selection: $symbol) {
                Text("Person").tag("["); Text("Vehicle").tag(">"); Text("House").tag("-")
            }
            TextField("Comment (43 ASCII characters)", text: $comment).autocorrectionDisabled()
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                Button(model.sending ? "Submitting to Bluetooth…" : "Review Beacon") {
                    if let coordinates {
                        location.cancel()
                        model.review(latitude: coordinates.0, longitude: coordinates.1, symbol: symbol, comment: comment)
                    }
                }.disabled(model.beaconBlocker != nil || coordinates == nil || staleFix || location.locating)
                if staleFix { Text("Refresh the GPS fix before reviewing.").font(.caption).foregroundStyle(.orange) }
            }
        }
    }
}
