import MapKit
import SwiftUI

/// The last packet and the filtered position can be different observations.
/// Use the latter for the map, its input and age. UTC in the log is last heard.
struct LiveAPRSReport: Identifiable {
    let id: String
    let heardAt: Date
    let positionAt: Date?
    let input: APRSReceiveSource?
    let symbol: String?

    init(_ station: RemoteAPRSStation) {
        id = station.id
        heardAt = station.heardAt
        positionAt = station.positionAt
        input = station.positionReceivedVia
        symbol = station.positionSymbol
    }

    init(_ station: APRSStationHistory.Station) {
        id = station.id
        heardAt = station.packet.time
        positionAt = station.positionAt
        input = station.positionReceivedVia
        symbol = station.positionSymbol
    }

    var kind: String {
        switch APRSMapFilter.StationKind.kind(for: symbol) {
        case .vehicles: "Mobile"
        case .weather: "Weather"
        case .fixed: "Fixed"
        case .digipeaters: "Digipeater"
        case .people: "Person"
        case .other: "Station"
        }
    }

    var utc: String { heardAt.aprsUTC }
}

private extension Date {
    var aprsUTC: String {
        formatted(.verbatim("\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
                            timeZone: .gmt, calendar: Calendar(identifier: .gregorian)))
    }
}

/// Use each packet's own symbol. A relayed line can be truncated, so its
/// only link is the reported sender, never a position parsed from that line.
struct LiveAPRSPacket: Identifiable {
    let id: UUID
    let station: String
    let time: Date
    let symbol: String?
    let summary: String

    init(_ packet: RemoteAPRSPacket) {
        id = packet.id
        station = packet.source
        time = packet.time
        symbol = APRSActivitySymbolSource.symbol(for: packet)
        summary = packet.line
    }

    init(_ packet: APRSPacket) {
        id = packet.id
        station = packet.station
        time = packet.time
        symbol = APRSActivitySymbolSource.symbol(for: packet)
        summary = packet.body
    }
}

/// A compact presentation around the source's own map, including offline
/// downloads, station symbols, trails and distinct submitted-beacon markers.
struct LiveAPRSMap<MapContent: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var offeredSelection = false
    @State private var showingPackets = false
    let source: String
    let connected: Bool
    let access: String
    let reports: [LiveAPRSReport]
    let submitted: APRSSubmittedBeacon?
    var throughMac = false
    var unpositioned: [LiveAPRSReport] = []
    var recentPackets: () -> [LiveAPRSPacket] = { [] }
    let targets: [APRSMapTarget]
    @Binding var navigation: APRSMapNavigation
    @Binding var camera: MapCameraPosition
    @Binding var selected: String?
    let visibleRegion: MKCoordinateRegion?
    let tools: () -> Void
    let stations: () -> Void
    let packets: () -> Void
    let inspect: (String) -> Void
    @ViewBuilder let map: () -> MapContent

    private var station: LiveAPRSReport? {
        reports.first { $0.id == selected }
    }

    private var listedReports: [LiveAPRSReport] {
        let mappedIDs = Set(reports.map(\.id))
        return (reports + unpositioned.filter { !mappedIDs.contains($0.id) }).sorted { $0.heardAt > $1.heardAt }
    }

    private func recentReports(_ all: [LiveAPRSReport]) -> [LiveAPRSReport] {
        var recent = Array(all.prefix(6))
        if let station, let last = recent.indices.last, !recent.contains(where: { $0.id == station.id }) {
            recent[last] = station
        }
        return recent
    }

    private var target: APRSMapTarget? {
        targets.first { $0.id == selected && $0.position.valid }
    }

    private var layout: AnyLayout {
        typeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
            : AnyLayout(HStackLayout(spacing: 8))
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                header
                if !showingPackets { mapPanel } else { Divider() }
                if let selected, let submitted, submitted.id == selected {
                    APRSSubmittedBeaconSummary(beacon: submitted, throughMac: throughMac).padding(12)
                } else if let station, let target {
                    summary(station, position: target.position)
                } else {
                    Text(reports.isEmpty ? "No positions match the current map filters." : "Select a station to see its position.")
                        .font(.subheadline).foregroundStyle(PhoneLive.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }
                Divider()
                actions
            }
            .livePanel()
            if showingPackets { packetList } else { stationList }
        }
        .buttonStyle(.borderless)
        .tint(PhoneLive.accent)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .onChange(of: reports.first?.id, initial: true) { _, first in
            // Direct APRS-IS also uses the selection as a message recipient.
            // Never preselect a station on that route.
            guard throughMac, !offeredSelection, let first else { return }
            offeredSelection = true
            if selected == nil { selected = first }
        }
        .onChange(of: targets, initial: true) { _, _ in
            navigation.reconcile(with: targets, cameraMovedByUser: camera.positionedByUser)
            if let following = navigation.followingID, let target, following == target.id {
                center(target)
            }
        }
        .onChange(of: selected) { _, id in
            if id != navigation.followingID { navigation.followingID = nil }
        }
    }

    private var mapPanel: some View {
        map()
            .frame(height: typeSize.isAccessibilitySize ? 300 : 246)
            .overlay(alignment: .trailing) {
                if !targets.isEmpty {
                    Button(action: fit) {
                        Image(systemName: "scope").font(.title3)
                            .frame(width: 44, height: 44)
                            .background(PhoneLive.nav.opacity(0.94), in: RoundedRectangle(cornerRadius: 10))
                    }
                    .accessibilityLabel("Fit stations")
                    .padding(.trailing, 9).padding(.top, 60)
                }
            }
    }

    private var header: some View {
        HStack(spacing: 4) {
            layout {
                PhoneLive.badge(connected ? source : "History", active: connected)
                if typeSize < .xxLarge { Spacer(minLength: 0) }
                Text("\(access) · \(reports.count) mapped")
                    .font(.caption).foregroundStyle(PhoneLive.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if typeSize >= .xxLarge { Spacer(minLength: 0) }
            Button(action: tools) { Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44) }
                .accessibilityLabel("Connection and map tools")
        }
        .padding(.leading, 13).padding(.trailing, 2).padding(.vertical, 2)
    }

    private func summary(_ report: LiveAPRSReport, position: APRSPosition) -> some View {
        Button {
            inspect(report.id)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                layout {
                    Text(report.id).font(.headline).foregroundStyle(PhoneLive.text)
                    Text(report.kind).font(.caption.weight(.semibold))
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(PhoneLive.selection, in: RoundedRectangle(cornerRadius: 6))
                    if typeSize < .xxLarge { Spacer(minLength: 0) }
                    TimelineView(.periodic(from: .now, by: 15)) { clock in
                        Text(report.positionAt.map { APRSConnectionHealth.age($0, at: clock.date) } ?? "Age unknown")
                            .font(.caption).foregroundStyle(PhoneLive.secondary)
                            .accessibilityLabel("Position age")
                            .accessibilityValue(report.positionAt.map { APRSConnectionHealth.age($0, at: clock.date) } ?? "Unknown")
                    }
                    Image(systemName: "chevron.right").font(.caption).accessibilityHidden(true)
                }
                layout {
                    Text(String(format: "%.3f° %@ · %.3f° %@",
                                abs(position.latitude), position.latitude < 0 ? "S" : "N",
                                abs(position.longitude), position.longitude < 0 ? "W" : "E"))
                        .font(.caption.monospacedDigit()).foregroundStyle(PhoneLive.text)
                    if typeSize < .xxLarge { Spacer(minLength: 0) }
                    Text(report.input.map { $0.isRF ? "RF" : "APRS-IS" } ?? "Input unknown")
                        .font(.caption.weight(.medium)).accessibilityLabel(report.input?.label ?? "Input unknown")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(13).contentShape(Rectangle())
        }
        .accessibilityHint("Inspect the selected station")
    }

    private var actions: some View {
        layout {
            if let target {
                let following = navigation.followingID == target.id
                Button {
                    showingPackets = false
                    navigation.followingID = following ? nil : target.id
                    if !following {
                        camera = .region(.init(center: .init(latitude: target.position.latitude, longitude: target.position.longitude),
                                               latitudinalMeters: 15_000, longitudinalMeters: 15_000))
                    }
                } label: {
                    Label(following ? "Stop following" : "Follow \(station?.id ?? "beacon")", systemImage: "location.viewfinder")
                        .frame(minHeight: 44)
                }
            } else {
                Button { tools() } label: {
                    Label(connected ? "Map tools" : "Connection", systemImage: "slider.horizontal.3").frame(minHeight: 44)
                }
            }
            if typeSize < .xxLarge { Spacer(minLength: 0) }
            Button { showingPackets.toggle() } label: {
                Label(showingPackets ? "Map" : "Packets", systemImage: showingPackets ? "map" : "list.bullet")
                    .frame(minHeight: 44)
            }
        }
        .font(.subheadline.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
    }

    private var stationList: some View {
        let listed = listedReports
        return VStack(spacing: 0) {
            listHeader("Stations", time: "UTC · \(listed.count)", viewAll: stations)
            if !listed.isEmpty {
                VStack(spacing: 0) {
                    ForEach(recentReports(listed)) { report in
                        if report.id != listed.first?.id { Divider() }
                        let mapped = targets.contains { $0.id == report.id }
                        Button {
                            if mapped { select(report.id) } else { inspect(report.id) }
                        } label: {
                            row(report.id, symbol: report.symbol, utc: report.utc,
                                kind: mapped ? report.kind : "No position")
                        }
                        .accessibilityAddTraits(report.id == selected ? .isSelected : [])
                        .accessibilityHint(mapped ? "Show this station on the map" : "Inspect this station")
                    }
                }
                .livePanel()
            }
            Button(action: tools) {
                Label("Connection and map tools", systemImage: "slider.horizontal.3").frame(minHeight: 44)
            }.font(.subheadline)
        }
    }

    private var packetList: some View {
        let recent = recentPackets()
        return VStack(spacing: 0) {
            listHeader("Packets", time: "UTC", viewAll: packets)
            if recent.isEmpty {
                Text("No recent packets from this source.").font(.subheadline).foregroundStyle(PhoneLive.secondary)
                    .livePanel(padding: 14)
            } else {
                VStack(spacing: 0) {
                    ForEach(recent) { packet in
                        if packet.id != recent.first?.id { Divider() }
                        let mapped = targets.contains { $0.id == packet.station }
                        let content = row(packet.station, symbol: packet.symbol, utc: packet.time.aprsUTC,
                                          packet: packet.summary, selectable: mapped)
                        if mapped {
                            Button { select(packet.station) } label: { content }
                                .accessibilityHint("Show this station’s last mapped position")
                        } else { content }
                    }
                }
                .livePanel()
            }
        }
    }

    private func listHeader(_ title: String, time: String, viewAll: @escaping () -> Void) -> some View {
        layout {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            if typeSize < .xxLarge { Spacer(minLength: 0) }
            Text(time).font(.caption).foregroundStyle(PhoneLive.secondary)
            Button(action: viewAll) { Text("View all").font(.subheadline).frame(minHeight: 44) }
                .accessibilityLabel("View all \(title)")
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
    }

    private func row(_ id: String, symbol: String?, utc: String, kind: String? = nil,
                     packet: String? = nil, selectable: Bool = true) -> some View {
        let highlighted = id == selected
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                APRSActivitySymbol(symbol: symbol, packet: packet != nil)
                layout {
                    Text(id).font(.subheadline.weight(.semibold))
                    if let kind { Text(kind).foregroundStyle(PhoneLive.secondary) }
                    if typeSize < .xxLarge { Spacer(minLength: 0) }
                    Text(utc).font(.caption.monospaced()).monospacedDigit()
                }
                if typeSize >= .xxLarge { Spacer(minLength: 0) }
                if selectable { Image(systemName: "chevron.right").font(.caption).accessibilityHidden(true) }
            }
            if let packet { Text(packet).font(.caption.monospaced()).lineLimit(2).foregroundStyle(PhoneLive.secondary) }
        }
        .font(.caption).foregroundStyle(highlighted ? PhoneLive.accent : PhoneLive.text)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 13).padding(.vertical, 8)
        .frame(minHeight: 46)
        .background(highlighted ? PhoneLive.selection : .clear)
        .overlay(alignment: .leading) { if highlighted { Rectangle().fill(PhoneLive.accent).frame(width: 3) } }
        .contentShape(Rectangle())
    }

    private func select(_ id: String) {
        guard let target = targets.first(where: { $0.id == id }) else { return }
        showingPackets = false
        selected = id
        center(target)
    }

    private func center(_ target: APRSMapTarget) {
        if let region = APRSMapCameraPolicy.centered(on: target.position, preserving: camera.region ?? visibleRegion) {
            camera = .region(region)
        }
    }

    private func fit() {
        navigation.followingID = nil
        if let region = APRSMapNavigation.region(fitting: targets) { camera = .region(region) }
    }
}

/// Keep the same source-owned panel, drafts and service instance when
/// revealing setup, radio permissions and the detailed map controls.
struct LiveAPRSControls<Panel: RawRepresentable & Hashable>: View where Panel.RawValue == String {
    @Binding var showTools: Bool
    @Binding var panel: Panel
    let map: Panel
    let panels: [Panel]

    var body: some View {
        if showTools || panel != map {
            HStack {
                Button {
                    panel = map
                    showTools = false
                } label: {
                    Label("Map", systemImage: "chevron.left").frame(minHeight: 44)
                }
                Spacer()
                Menu {
                    Button("Connection and map tools", systemImage: "slider.horizontal.3") {
                        panel = map
                        showTools = true
                    }
                    ForEach(panels, id: \.self) { choice in
                        Button(choice.rawValue) {
                            panel = choice
                            showTools = false
                        }
                    }
                } label: {
                    HStack {
                        Text(showTools ? "Connection & tools" : panel.rawValue)
                        Image(systemName: "chevron.down").font(.caption)
                    }.frame(minHeight: 44)
                }
            }
            .font(.subheadline.weight(.semibold)).buttonStyle(.borderless)
            .listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
        }
    }
}

extension View {
    @ViewBuilder func phoneAPRSList(live: Bool, studio: Bool) -> some View {
        if live {
            self.scrollContentBackground(.hidden)
                .contentMargins(.top, 0, for: .scrollContent)
                .contentMargins(.horizontal, 14, for: .scrollContent)
                .background(PhoneLive.canvas)
        } else { self.studioDetailList(studio) }
    }
}
