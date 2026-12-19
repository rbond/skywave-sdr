import MapKit
import SwiftUI

/// The toggle changes a host-owned display preference. Managing the listener is
/// a separate, explicit sheet action and never implicitly opens a connection.
@MainActor struct PhoneAPRSISOverlayControls: View {
    @Environment(\.studioMapDetail) private var studio
    @Binding var isOn: Bool
    @ObservedObject var overlay: PhoneAPRSISMapOverlay
    var openInternet: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: $isOn) {
                if studio {
                    Label("Show APRS-IS", systemImage: "globe")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary, .purple)
                } else { Text("Show APRS-IS") }
            }
            .accessibilityHint("Shows retained positions from this iPhone's direct Internet feed. Radio reception stays independent.")
            if isOn {
                Text(overlay.status).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Manage APRS-IS…", systemImage: "globe", action: openInternet)
                Label("Globe badges mark Internet positions. Input and age filters apply to both layers.", systemImage: "globe")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.font(studio ? .footnote : .caption)
    }
}

/// Closing management keeps the app-owned feed's current foreground session.
@MainActor struct PhoneAPRSISOverlayConnectionSheet: View {
    private let service: PhoneAPRSISService
    @Environment(\.dismiss) private var dismiss

    init(service: PhoneAPRSISService? = nil) { self.service = service ?? .shared }

    var body: some View {
        NavigationStack {
            PhoneAPRSISView(service: service, handlesActivityRoute: false)
                .studioDetailPage("Direct APRS-IS", symbol: "globe", subtitle: "Manage the iPhone’s Internet feed")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

@MainActor struct PhoneAPRSOverlayMapIcon: View {
    @Environment(\.studioMapDetail) private var studio
    let station: APRSStationHistory.Station
    let isSelected: Bool

    var body: some View {
        APRSStationMapIcon(symbol: station.positionSymbol, isWeather: station.weather != nil, isSelected: isSelected)
            .overlay(alignment: .bottomTrailing) {
                if station.positionReceivedVia?.kind == .aprsIS {
                    Image(systemName: "globe").font(.caption2.weight(.semibold))
                        .foregroundStyle(.purple).padding(2)
                        .background {
                            if studio { Circle().fill(PhoneStudio.surface) }
                            else { Circle().fill(.background) }
                        }
                        .overlay { Circle().strokeBorder(.purple.opacity(0.5), lineWidth: 1) }
                        .offset(x: 3, y: 3)
                }
            }
            .accessibilityLabel("\(station.id), \(station.positionSymbol.flatMap { APRSSymbol(rawValue: $0) }?.accessibilityDescription ?? "APRS symbol not recorded"), position input: \(station.positionReceivedVia?.label ?? "not recorded")")
    }
}

/// A read-only snapshot of the map's selected projection. Never look up a
/// same-ID station in just the radio store: its displayed coordinates and the
/// newest packet may have arrived through different, independently owned inputs.
@MainActor struct PhoneAPRSOverlayStationDetail: View {
    @Environment(\.studioMapDetail) private var studio
    let station: APRSStationHistory.Station
    let recent: [APRSPacket]
    @ObservedObject private var service: PhoneAPRSISService
    @State private var reception: APRSReceptionRecord?
    @State private var offlineMapCamera = MapCameraPosition.automatic
    @State private var offlineMapSelection: String?
    @Environment(\.dismiss) private var dismiss

    init(station: APRSStationHistory.Station, recent: [APRSPacket], service: PhoneAPRSISService? = nil) {
        self.station = station; self.recent = recent
        self.service = service ?? .shared
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { context in
            Form {
                if let position = station.position {
                    Section("Selected map position") {
                        APRSOfflineMapContainer(camera: $offlineMapCamera, selection: $offlineMapSelection,
                            items: [APRSOfflineMapItem(station: station)]) {
                            Map {
                                if station.trail.count > 1 {
                                    MapPolyline(coordinates: station.trail.map { coordinate($0.position) })
                                        .stroke(.cyan.opacity(0.65), lineWidth: 2)
                                }
                                Annotation(station.id, coordinate: coordinate(position)) {
                                    PhoneAPRSOverlayMapIcon(station: station, isSelected: true)
                                }
                            }
                        }.frame(height: 230).phoneAPRSMapBorder(studio)
                        Text(String(format: "%.5f, %.5f", position.latitude, position.longitude))
                            .font(.caption.monospaced()).textSelection(.enabled)
                        APRSMapSymbolSummary(symbol: station.positionSymbol)
                        APRSMapPositionSummary(positionAt: station.positionAt, lastPacketAt: station.packet.time,
                            receivedVia: station.positionReceivedVia, at: context.date)
                    }
                }
                Section("Recorded receptions") {
                    LabeledContent("Latest packet received", value: station.packet.time.formatted())
                    APRSReceiveSourceLabel(source: station.packet.receivedVia)
                    if let date = station.lastRFHeardAt { LabeledContent("Last RF reception", value: date.formatted()) }
                    if let date = station.lastInternetHeardAt { LabeledContent("Last Internet reception", value: date.formatted()) }
                    if !station.weatherSummary.isEmpty { Text(station.weatherSummary) }
                }
                if station.lastInternetHeardAt != nil || station.packet.receivedVia?.kind == .aprsIS || station.positionReceivedVia?.kind == .aprsIS {
                    Section("APRS-IS watchlist") {
                        APRSISWatchStationButton(watchlist: service.watchlist, callsign: station.packet.source)
                        APRSISWatchlistButton(watchlist: service.watchlist, addWatchedToFeed: service.addWatchedCallsignsToFeed)
                        Text("Watches this source in the iPhone's direct Internet feed. RF watchlists and connections stay independent.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Section("Latest packet") {
                    APRSReceptionBadge(header: .init(packet: station.packet))
                    Text(APRSRouteHeader(source: station.packet.source, destination: station.packet.destination,
                        path: station.packet.path).text)
                        .font(.caption.monospaced()).textSelection(.enabled)
                    Text(station.packet.body).font(.callout.monospaced()).textSelection(.enabled)
                    APRSInspectReceptionButton {
                        reception = APRSReceptionRecord(packet: station.packet, recent: recent)
                    }
                }
                Section {
                    Text("Read-only snapshot of the selected map station. Reception continues independently; radio controls stay with the radio connection.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .studioDetailPage(station.id, symbol: "map", subtitle: "Snapshot of the selected map station")
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        .sheet(item: $reception) { APRSReceptionInspectorView(record: $0) }
    }

    private func coordinate(_ position: APRSPosition) -> CLLocationCoordinate2D {
        .init(latitude: position.latitude, longitude: position.longitude)
    }
}
