import MapKit
import SwiftUI

struct TVAPRSView: View {
    @ObservedObject var client: TVClient
    @State private var selected: String?
    @State private var camera = MapCameraPosition.automatic
    @State private var zoom = 1.0
    @State private var packets = false

    private var stations: [RemoteAPRSStation] { client.aprs?.stations ?? [] }
    private var targets: [APRSMapTarget] {
        stations.compactMap { row in
            guard let lat = row.latitude, let lon = row.longitude else { return nil }
            return APRSMapTarget(id: row.id, position: .init(latitude: lat, longitude: lon))
        }
    }

    private func frame(_ targets: [APRSMapTarget]) {
        if let selected, !targets.contains(where: { $0.id == selected }) {
            self.selected = nil
            zoom = 1
        }
        let visible = targets.filter { selected == nil || $0.id == selected }
        guard let region = APRSMapNavigation.region(fitting: visible),
              let next = APRSMapCameraPolicy.zoomed(region, factor: zoom) else {
            camera = .automatic
            return
        }
        camera = .region(next)
    }

    private func select(_ id: String?) {
        selected = id
        zoom = 1
        frame(targets)
    }

    private var isInternet: Bool { client.aprsSource == .aprsIS }
    private var connecting: Bool { client.aprsStarting || client.aprs?.internet?.running == true }
    private var receiving: Bool { client.aprs?.connected == true }

    private var guidance: String {
        if receiving || connecting {
            return "Stations appear when the Mac receives reports with coordinates."
        }
        guard isInternet else {
            return "Start \(client.aprsSource.label) reception on your Mac. Stations appear when the Mac receives coordinates."
        }
        guard client.supportsAPRSISReceive else {
            return "Update Skywave SDR on your Mac to enable Start Receive, or start APRS-IS on the Mac."
        }
        if let reason = client.aprs?.internet?.receiveBlocker { return "On your Mac, open APRS-IS Map. \(reason)" }
        return "Start Receive uses the Internet feed saved on your Mac. No SDR is needed. Stop the feed on your Mac."
    }

    private var status: String {
        if !client.aprsStartMessage.isEmpty { return client.aprsStartMessage }
        if isInternet, !receiving, !connecting {
            if !client.supportsAPRSISReceive { return "Update Skywave SDR on the Mac for Start Receive." }
            if let reason = client.aprs?.internet?.receiveBlocker { return "On the Mac: \(reason)" }
        }
        return client.aprs?.status ?? "Waiting for \(client.aprsSource.label) on your Mac…"
    }

    var body: some View {
        let positions = targets
        VStack(spacing: 23) {
            HStack(spacing: 22) {
                ForEach(client.aprsSources) { source in
                    Button(source.label) {
                        guard client.aprsSource != source else { return }
                        client.selectAPRSSource(source)
                        select(nil)
                    }.buttonStyle(TVButtonStyle(selected: client.aprsSource == source))
                }
                Spacer(minLength: 10)
                TVChoiceButton(title: "Packets", icon: "list.bullet") { packets = true }.frame(width: 219)
                    .disabled(client.aprs?.packets.isEmpty != false)
                Group {
                    Button { select(nil) } label: { Label("Fit all", systemImage: "viewfinder") }
                    Button {
                        zoom *= 2
                        frame(positions)
                    } label: { Image(systemName: "minus.magnifyingglass") }
                        .accessibilityLabel("Zoom out").disabled(zoom >= 4096)
                    Button {
                        zoom /= 2
                        frame(positions)
                    } label: { Image(systemName: "plus.magnifyingglass") }
                        .accessibilityLabel("Zoom in").disabled(zoom <= 1.0 / 4096)
                }.disabled(positions.isEmpty)
            }.buttonStyle(TVButtonStyle()).focusSection()

            HStack(spacing: 26) {
                VStack(alignment: .leading, spacing: 15) {
                    if positions.isEmpty {
                        VStack(spacing: 22) {
                            Image(systemName: "map").font(.system(size: 74)).foregroundStyle(Color.tvSky)
                            Text(isInternet && !receiving && !connecting ? "APRS-IS" : "Waiting for positions").font(.system(size: 43, weight: .bold))
                            Text(guidance)
                                .multilineTextAlignment(.center).font(.system(size: 28)).foregroundStyle(.secondary)
                        }.padding(48).frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.tvPanel, in: RoundedRectangle(cornerRadius: 25))
                    } else {
                        map
                    }
                    if let id = selected, let station = stations.first(where: { $0.id == id }) {
                        HStack {
                            Label("Following \(id)", systemImage: "scope").foregroundStyle(Color.tvMint)
                            Spacer()
                            if let time = station.positionAt {
                                Text("Position  \(time.formatted(date: .abbreviated, time: .standard))")
                            } else { Text("Position age unknown") }
                        }.font(.system(size: 26, weight: .semibold))
                        Text([station.weather, station.detail].filter { !$0.isEmpty }.joined(separator: "   ·   "))
                            .font(.system(size: 24)).lineLimit(2).foregroundStyle(.secondary)
                    } else {
                        Text("Select a station to follow it and view its trail. Times reflect received reports.")
                            .font(.system(size: 24)).foregroundStyle(.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 15) {
                    Label(receiving ? "Receiving" : connecting ? "Connecting…" : "Source offline",
                          systemImage: receiving ? "dot.radiowaves.left.and.right" : connecting ? "clock" : "pause.circle")
                        .foregroundStyle(receiving ? Color.tvMint : connecting ? Color.tvSky : Color.orange)
                        .font(.system(size: 29, weight: .semibold))
                    if isInternet && !receiving {
                        Button { client.startAPRSISReceive() } label: {
                            Label(connecting ? "Starting…" : "Start Receive", systemImage: "play.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(TVButtonStyle(selected: client.canStartAPRSISReceive))
                        .disabled(!client.canStartAPRSISReceive)
                        Text("Receive only  ·  No beacons or ACKs")
                            .font(.system(size: 22)).foregroundStyle(Color.tvSky).minimumScaleFactor(0.85)
                    }
                    Text(status).font(.system(size: 23)).foregroundStyle(.secondary).lineLimit(4)
                    HStack {
                        Text("\(positions.count) mapped")
                        Spacer()
                        if let rate = client.aprs?.packetsPerMinute { Text("\(rate) packets/min") }
                    }.font(.system(size: 24, weight: .medium)).monospacedDigit()
                    ScrollView {
                        LazyVStack(spacing: 15) {
                            ForEach(stations) { row in
                                Button { select(row.id == selected ? nil : row.id) } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: symbol(row))
                                        Text(row.id)
                                        Spacer()
                                        if let time = row.positionAt {
                                            Text(time, style: .time).font(.system(size: 21)).monospacedDigit()
                                        } else if row.latitude == nil { Text("No fix").font(.system(size: 21)) }
                                    }
                                }.buttonStyle(TVButtonStyle(selected: row.id == selected))
                                    .disabled(row.latitude == nil || row.longitude == nil)
                            }
                        }.padding(13)
                    }
                }.padding(24).frame(width: 485)
                    .background(Color.tvPanel, in: RoundedRectangle(cornerRadius: 25))
                    .focusSection()
            }
        }
        .onChange(of: positions, initial: true) { _, next in frame(next) }
        .fullScreenCover(isPresented: $packets) {
            TVPanel(title: "\(client.aprsSource.label)   ·   Recent packets", close: { packets = false }) {
                let rows = client.aprs?.packets ?? []
                TVChoiceList(count: rows.count, size: 3) { range in
                    ForEach(rows[range]) { packet in
                        VStack(alignment: .leading, spacing: 10) {
                            Text("\(packet.source)   ·   \(packet.time.formatted(date: .abbreviated, time: .standard))")
                                .fontWeight(.semibold).foregroundStyle(Color.tvMint)
                            Text(packet.line).font(.system(size: 24, design: .monospaced)).lineLimit(4).minimumScaleFactor(0.82)
                        }
                        .padding(22).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.tvPanel, in: RoundedRectangle(cornerRadius: 18))
                        .focusable()
                    }
                }
            }
        }
    }

    private func symbol(_ station: RemoteAPRSStation) -> String {
        if !station.weather.isEmpty { return "cloud.sun.fill" }
        switch station.positionSymbol?.last {
        case ">", "k", "v", "u": return "car.fill"
        case "-": return "house.fill"
        case "[": return "figure.walk"
        case "_": return "cloud.sun.fill"
        default: return "antenna.radiowaves.left.and.right"
        }
    }

    private var map: some View {
        Map(position: $camera, interactionModes: []) {
            ForEach(stations) { station in
                if let lat = station.latitude, let lon = station.longitude {
                    let chosen = station.id == selected
                    if chosen, let trail = station.trail, trail.count > 1 {
                        MapPolyline(coordinates: trail.map { .init(latitude: $0.latitude, longitude: $0.longitude) })
                            .stroke(Color.tvMint, lineWidth: 5)
                    }
                    Annotation(station.id, coordinate: .init(latitude: lat, longitude: lon)) {
                        Image(systemName: symbol(station))
                            .font(.system(size: chosen ? 28 : 21, weight: .semibold))
                            .foregroundStyle(Color.tvInk).padding(9)
                            .background(chosen ? Color.orange : station.weather.isEmpty ? Color.tvMint : Color.tvSky, in: Circle())
                            .overlay(Circle().stroke(.white, lineWidth: 2)).shadow(radius: 4)
                    }
                }
            }
        }
        .mapStyle(.standard(emphasis: .muted, pointsOfInterest: .excludingAll))
        .clipShape(RoundedRectangle(cornerRadius: 25)).allowsHitTesting(false)
    }
}
