import SwiftUI

@MainActor struct MacKenwoodBluetoothStatusBar: View {
    @Environment(\.receiverDeskLayout) private var layout
    @ObservedObject var link: BBLinkAPRSSession
    var body: some View {
        HStack(spacing: 12) {
            let status = link.stopping ? "Stopping" : link.configuringRadio ? "Packet Setup" : link.radioConnected ? "Connected" : link.running ? "Checking" : "Stopped"
            if layout == .studio {
                Label("Kenwood · Bluetooth", systemImage: "antenna.radiowaves.left.and.right")
                    .foregroundStyle(StudioDeskColors.highlight)
                StudioStatus(label: status, color: link.radioConnected ? .green : .secondary)
                StudioMapMetric(title: "stations", value: link.history.stations.count, symbol: "mappin")
                StudioMapMetric(title: "packets", value: link.packetCount, symbol: "waveform.path")
            } else {
                Label("Kenwood · Bluetooth", systemImage: "antenna.radiowaves.left.and.right")
                Label(status, systemImage: "circle.fill")
                    .foregroundStyle(link.radioConnected ? Color.green : .secondary).fixedSize()
                Text("\(link.history.stations.count) stations · \(link.packetCount) packets").monospacedDigit().fixedSize()
            }
            Spacer(minLength: 0)
            Text(link.status).foregroundStyle(.secondary).lineLimit(1).help(link.status)
        }.font(.caption).padding(.horizontal, 14).padding(.vertical, 8).background(.regularMaterial)
    }
}

@MainActor struct MacKenwoodBluetoothConnectionControls: View {
    @ObservedObject var service: MacKenwoodBluetoothAPRS
    @ObservedObject private var link: BBLinkAPRSSession
    @Environment(\.receiverDeskLayout) private var layout
    var isLocalMap: Bool
    private let below: Bool
    @State private var allowTransmit = false
    @State private var showSetup = false
    @State private var showTools = false
    init(service: MacKenwoodBluetoothAPRS, isLocalMap: Bool = false, below: Bool = false) {
        self.service = service; link = service.link; self.isLocalMap = isLocalMap; self.below = below
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if below && layout == .studio && !isLocalMap {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) { connection }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Divider()
                    VStack(alignment: .leading, spacing: 6) { settings }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 8) { tools }
                }
                .controlSize(.small)
            } else {
                connection
                if layout == .studio && !isLocalMap {
                    Divider()
                    settings
                }
                if !isLocalMap { tools }
            }
            if !isLocalMap {
                Text("Enable APRS transmit in Kenwood APRS Map’s connection controls.").font(.caption).foregroundStyle(.secondary)
            }
            if let issue = service.connectionIssue {
                Text(issue).font(.caption).foregroundStyle(.orange)
                KenwoodControlRecoveryView(ownership: service.ownership, showsMessage: false, bluetooth: true)
            }
            if let result = link.result, result != service.connectionIssue { Text(result).font(.caption).textSelection(.enabled) }
            Text("Pair the TH-D74 in macOS System Settings → Bluetooth first. Power off B.B. Link while using the Mac directly. Set Menu 983 to Bluetooth and select KISS 12/96 on the radio before connecting. Read Packet Settings verifies tuning. This connection carries packets, with no audio or I/Q.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .font(.callout)
        .textFieldStyle(.roundedBorder)
        .fixedSize(horizontal: false, vertical: true)
        .sheet(isPresented: $showSetup) { BBLinkPacketSetupView(session: link) }
        .sheet(isPresented: $showTools) {
            APRSDirectToolsView(link: link, onDiagnostics: { MacDiagnosticsContext.shared.selectTarget("kenwood-bluetooth") })
        }
    }

    @ViewBuilder private var connection: some View {
        if layout == .studio {
            HStack {
                StudioSectionHeader(title: isLocalMap ? "Kenwood Bluetooth" : "Connection", symbol: "antenna.radiowaves.left.and.right")
                if isLocalMap {
                    Spacer()
                    StudioStatus(label: link.radioConnected ? "Connected" : link.running ? "Checking" : "Stopped",
                                 color: link.radioConnected ? .green : .secondary)
                }
            }
        } else {
            Text("Kenwood Bluetooth").font(.headline)
        }
        if service.active {
            if !below { LabeledContent("Bluetooth", value: link.radioConnected ? "Connected" : "Connecting") }
            LabeledContent("Radio", value: link.adapterName)
            if isLocalMap {
                Toggle("Enable APRS transmit", isOn: Binding(get: { link.transmitEnabled }, set: { link.setBeaconAccess($0) }))
                    .disabled(link.configuringRadio || link.sending || service.ending || link.stopping)
            }
            Button(service.ending || link.stopping ? "Disconnecting…" : "Disconnect Kenwood Bluetooth") { service.stop() }
                .disabled(service.ending || link.stopping)
        } else {
            if isLocalMap { Toggle("Enable APRS transmit", isOn: $allowTransmit) }
            Button(link.scanning ? "Stop Scan" : "Refresh Paired Kenwoods") {
                if link.scanning { service.stop(reason: "Scan stopped. Scan again when ready.") }
                else { service.scan() }
            }
            ForEach(link.devices.prefix(8)) { device in
                Button("Connect \(device.name)") { service.connect(device, allowTransmit: isLocalMap && allowTransmit) }
                    .disabled(service.blocker(for: device) != nil)
            }
        }
    }

    @ViewBuilder private var settings: some View {
        StudioSectionHeader(title: "Packet setup", symbol: "radio")
        if !below { LabeledContent("Access", value: link.transmitEnabled ? "Send enabled" : "Receive only") }
        if let settings = link.packetSettings {
            LabeledContent("Packet band", value: settings.band == 0 ? "A" : "B")
            LabeledContent("Data rate", value: "\(settings.bitsPerSecond) bps")
            LabeledContent("Last read", value: settings.readAt.formatted(date: .omitted, time: .standard))
        } else if below {
            Text("No settings read").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var tools: some View {
        Button("APRS Setup…", systemImage: "slider.horizontal.3") { showSetup = true }
            .disabled(service.ending || link.stopping || link.sending)
        Button("APRS Tools…", systemImage: "tray.full") { showTools = true }
    }
}

@MainActor struct MacKenwoodBluetoothStatusView: View {
    @ObservedObject var link: BBLinkAPRSSession
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("APRS · Kenwood Bluetooth", systemImage: "antenna.radiowaves.left.and.right").font(.title2)
            Label(link.configuringRadio ? "Packet Setup · reception paused" : link.radioConnected && !link.checkingRadio ? "Connected" : link.running ? "Checking radio" : "Stopped", systemImage: "circle.fill")
                .foregroundStyle(link.radioConnected && !link.configuringRadio ? Color.green : .secondary)
            HStack(spacing: 30) {
                VStack(alignment: .leading) { Text("\(link.history.stations.count)").font(.largeTitle.monospacedDigit()); Text("Stations").foregroundStyle(.secondary) }
                VStack(alignment: .leading) { Text("\(link.packetCount)").font(.largeTitle.monospacedDigit()); Text("Packets").foregroundStyle(.secondary) }
            }
            if let settings = link.packetSettings {
                Text("Last read · Band \(settings.band == 0 ? "A" : "B") · \(PacketRadioSettings.mhz(settings.selected.frequency)) MHz · \(settings.bitsPerSecond) bps")
                Text("Read \(settings.readAt.formatted(date: .abbreviated, time: .standard)); tuning is not monitored live.").font(.caption).foregroundStyle(.secondary)
            } else { Text("Frequency not read. Use Packet Setup to read the connected radio.").foregroundStyle(.secondary) }
            if let source = link.lastSource, let date = link.lastPacketAt {
                Text("Last heard · \(source) · \(date.formatted(date: .omitted, time: .standard))")
            }
            Text(link.status).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Stations and received packets are available in Kenwood APRS Map. Closing either window keeps this shared connection running; Disconnect ends it.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Both layouts use the same app-owned packet link and connection controls.
@MainActor struct MacKenwoodBluetoothDeskContent: View {
    let session: RadioSession
    @ObservedObject var service: MacKenwoodBluetoothAPRS
    @ObservedObject private var link: BBLinkAPRSSession
    var receiverSelector: AnyView
    var connectionSelector: AnyView
    @Environment(\.openWindow) private var openWindow
    @Environment(\.receiverDeskLayout) private var layout
    init(session: RadioSession, service: MacKenwoodBluetoothAPRS, receiverSelector: AnyView, connectionSelector: AnyView) {
        self.session = session
        self.service = service; link = service.link; self.receiverSelector = receiverSelector; self.connectionSelector = connectionSelector
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if layout == .studio {
                StudioKenwoodHeader(title: "APRS", phase: service.activity?.phase ?? (link.scanning ? "Scanning" : "Stopped"),
                                    connected: service.activity?.connected == true, packets: true) {
                    connectionSelector
                }
            } else {
                classicHeader
            }
            KenwoodWorkspace(title: "Packet Controls") {
                if layout == .studio {
                    StudioKenwoodPackets(link: link, openMap: openMap)
                } else {
                    MacKenwoodBluetoothStatusView(link: link).padding(16)
                }
            } inspector: { below in
                VStack(alignment: .leading, spacing: 10) {
                    MacKenwoodBluetoothConnectionControls(service: service, below: below)
                    if layout == .studio {
                        Divider()
                        Button("Receiver Setup", systemImage: "gearshape") { openWindow(id: "receiver-setup") }
                    }
                }
            }
        }
    }

    private func openMap() {
        session.selectKenwoodAPRSForDisplay(preferred: .kenwoodBluetooth)
        openWindow(id: "kenwood-aprs")
    }

    @ViewBuilder private var classicHeader: some View {
        HStack(alignment: .bottom, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("FREQUENCY · LAST READ").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Text(link.packetSettings.map { PacketRadioSettings.mhz($0.selected.frequency) } ?? "—")
                    .font(.system(size: 32, weight: .medium, design: .monospaced))
                    .frame(width: 224, alignment: .leading)
            }
            Text("MHz").foregroundStyle(.secondary).padding(.bottom, 6)
            Spacer()
            connectionSelector.padding(.bottom, 3)
            Button("Open APRS Map", action: openMap).buttonStyle(.borderedProminent).padding(.bottom, 3)
        }
        HStack { Text("KISS packet radio · \(link.transmitEnabled ? "Reviewed beacons enabled" : "Receive only")").foregroundStyle(.secondary); Spacer(); receiverSelector }
    }
}

struct KenwoodBluetoothBeaconInput {
    let latitude: String
    let longitude: String
    let comment: String
    private func decimal(_ text: String) -> Double? {
        Double(text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "−", with: "-"))
    }
    private var lat: Double? { decimal(latitude) }
    private var lon: Double? { decimal(longitude) }
    var coordinates: (Double, Double)? {
        guard let lat, let lon, lat.isFinite, lon.isFinite,
              (-90...90).contains(lat), (-180...180).contains(lon) else { return nil }
        return (lat, lon)
    }
    var validationMessage: String? {
        guard let lat, lat.isFinite, (-90...90).contains(lat) else {
            return "Enter latitude in decimal degrees from −90 to 90."
        }
        guard let lon, lon.isFinite, (-180...180).contains(lon) else {
            return "Enter longitude in decimal degrees from −180 to 180; west is negative."
        }
        guard comment.utf8.count <= 43, comment.utf8.allSatisfy({ (32...126).contains($0) }) else {
            return "The optional comment allows up to 43 printable ASCII characters."
        }
        return nil
    }
    var positionSummary: String? {
        guard let (lat, lon) = coordinates else { return nil }
        return String(format: "%.5f° %@ · %.5f° %@", abs(lat), lat.sign == .minus ? "S" : "N",
                      abs(lon), lon.sign == .minus ? "W" : "E")
    }
    @MainActor func reviewBlocker(for link: BBLinkAPRSSession) -> String? {
        link.beaconBlocker ?? validationMessage
    }
}

@MainActor struct MacKenwoodBluetoothBeaconView: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var link: BBLinkAPRSSession
    @ObservedObject private var setup: BBLinkPacketSetupModel
    @AppStorage("KenwoodBluetoothBeaconLatitude") private var latitude = ""
    @AppStorage("KenwoodBluetoothBeaconLongitude") private var longitude = ""
    @AppStorage("KenwoodBluetoothBeaconSymbol") private var symbol = "["
    @AppStorage("KenwoodBluetoothBeaconComment") private var comment = ""
    init(link: BBLinkAPRSSession) { self.link = link; setup = link.packetSetup }
    private var input: KenwoodBluetoothBeaconInput { .init(latitude: latitude, longitude: longitude, comment: comment) }
    private var canRead: Bool { link.running && link.radioConnected && link.foreground && !link.sending && !link.stopping && !setup.busy }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if studio {
                    StudioSectionHeader(title: "Position Beacon", symbol: "location.circle")
                        .foregroundStyle(StudioDeskColors.highlight)
                } else {
                    Text("Position Beacon").font(.headline)
                }
                APRSTransmitRouteView(route: link.transmitRoute)
                    .frame(maxWidth: studio ? .infinity : nil, alignment: .leading)
                    .studioToolPanel(studio, padding: 8)
                Text("Enable APRS transmit in Kenwood APRS Map’s connection controls.").font(.caption).foregroundStyle(.secondary)
                APRSStationFields(callsign: $link.callsign, path: $link.path,
                    locked: link.sending || link.configuringRadio || link.stopping || link.inbox.hasPending)
                APRSBeaconNavigationView(navigation: link.navigation, latitude: $latitude, longitude: $longitude,
                    review: { link.reviewMovementSession(symbol: symbol, comment: comment) })
                verification
                    .frame(maxWidth: studio ? .infinity : nil, alignment: .leading)
                    .studioToolPanel(studio, padding: 8)
                APRSBeaconPositionFields(latitude: $latitude, longitude: $longitude, symbol: $symbol, comment: $comment)
                    .disabled(link.sending || link.configuringRadio)
                if let position = input.positionSummary { Text(position).font(.caption.monospaced()) }
                APRSBeaconPacketPreview(packet: beaconPacket)
                if let blocker = input.reviewBlocker(for: link) {
                    Text(blocker).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                Button("Review Beacon…") {
                    if let (lat, lon) = input.coordinates { link.review(latitude: lat, longitude: lon, symbol: symbol, comment: comment) }
                }.disabled(input.reviewBlocker(for: link) != nil)
                    .tint(studio ? StudioDeskColors.accent : nil)
                Text("A one-shot review sends one packet. Movement beaconing uses its own reviewed arm and live position source above. Automatic message acknowledgements have a separate opt-in in APRS Tools.")
                    .font(.caption).foregroundStyle(.secondary)
                if let result = link.result { Text(result).font(.callout).textSelection(.enabled) }
                APRSSentBeaconHistoryButton(store: link.sentBeaconHistory, currentCallsign: link.callsign)
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 4)
        }
        .textFieldStyle(.roundedBorder)
        .onChange(of: latitude) { _, _ in link.cancelReview() }
        .onChange(of: longitude) { _, _ in link.cancelReview() }
        .onChange(of: symbol) { _, _ in link.navigation.disarm("Beacon symbol changed; review movement again."); link.cancelReview() }
        .onChange(of: comment) { _, _ in link.navigation.disarm("Beacon comment changed; review movement again."); link.cancelReview() }
        .onDisappear { if !link.navigation.armed { link.navigation.stop("Beacon editor closed; position tracking stopped.") }; link.cancelReview() }
        .sheet(item: Binding(get: { link.preview }, set: { if $0 == nil { link.cancelReview() } })) { preview in
            MacAPRSBeaconReviewView(radioLabel: "Kenwood · \(link.adapterName) · Bluetooth KISS",
                radioDetail: "Packet settings were read on this connection. Keep the handheld’s APRS frequency, modem and power correct.",
                packet: preview.packet, position: preview.position, expiresAt: preview.expiresAt,
                route: preview.route,
                canTransmit: { link.beaconBlocker == nil && link.preview?.id == preview.id },
                transmit: { if $0 { link.transmit() } }, cancel: link.cancelReview)
        }
    }
    private var beaconPacket: APRSOutboundPacket? {
        guard let (lat, lon) = input.coordinates else { return nil }
        return try? APRSOutboundPacket.beacon(from: link.callsign, path: link.path, latitude: lat, longitude: lon, symbol: symbol, comment: comment)
    }
    private var verification: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let settings = link.packetSettings {
                Text("Last read · Band \(settings.band == 0 ? "A" : "B") · \(PacketRadioSettings.mhz(settings.selected.frequency)) MHz · \(settings.bitsPerSecond) bps")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("First, verify this Bluetooth connection").font(.caption.weight(.semibold))
            }
            Button(setup.busy ? "Reading Packet Settings…" : "Read Packet Settings") { Task { await setup.read() } }
                .disabled(!canRead)
            Text("Read once after each connection. Reception briefly pauses; no RF packet is sent. Reading turns transmit off—enable it again afterward.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if setup.needsManualRecovery, !setup.busy {
                Text("Packet setup needs recovery. Open Packet Setup & Presets to review the saved settings before continuing.")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

}
