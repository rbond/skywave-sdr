import SwiftUI
import simd

/// The decoder and its high-rate signal model stay in RemoteDigitalContent.
/// Opening a display or a sheet never starts a new receiver or decoder session.
struct LiveDigitalDashboard<Controls: View, Signal: View, HeardMap: View>: View {
    let state: RemoteDigitalState
    let stations: [RemoteDigitalDecode]
    @Binding var mapSelection: String?
    let controls: Controls
    let signal: Signal
    let map: HeardMap

    @ObservedObject private var planner = SatellitePlannerStore.shared
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var showDecoder = false
    @State private var showMap = false
    @State private var showSignal = false
    @State private var selectedStation: String?
    @State private var expanded = false

    // A station may have a different decode ID on every UTC slot. Keep a
    // deliberate selection through updates and fall back if it ages out.
    private var selected: RemoteDigitalDecode? {
        if let selectedStation, let match = stations.first(where: { ($0.station ?? $0.message) == selectedStation }) {
            return match
        }
        return stations.first
    }

    private var site: SatelliteObserver? {
        // Compare grid centers, independent of the site's exact position.
        guard let observer = planner.library.observer, observer.valid, let grid = observer.gridSquare else { return nil }
        return SatelliteObserver.maidenhead(grid)
    }

    private var stacked: Bool { typeSize >= .xxLarge }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        PhoneLive.title("Digital modes")
                        Spacer(minLength: 6)
                        if state.running {
                            Button("Decoder", systemImage: "slider.horizontal.3") { showDecoder = true }
                                .font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                                .foregroundStyle(PhoneLive.accent)
                        }
                    }
                    .frame(minHeight: 56).id("digital-top")

                    if !state.running {
                        controls.livePanel(padding: 14)
                    }
                    if state.running || !stations.isEmpty {
                        let route = DigitalGridPath(site: site, decode: selected)
                        VStack(spacing: 0) {
                            if state.running { receiver }
                            if showSignal && state.running {
                                signal.padding(12)
                            } else {
                                DigitalGlobe(stations: stations, selected: selected, route: route, select: select)
                                    .frame(height: 264)
                            }
                            if let selected { report(selected, route: route) }
                        }
                        .livePanel()
                        .padding(.top, state.running ? 0 : 12)
                        log(proxy)
                    }
                    footnotes
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 18)
            }
        }
        .sheet(isPresented: $showDecoder) {
            sheet("Decoder", content: controls)
        }
        .sheet(isPresented: $showMap) {
            sheet("Stations heard", content: map)
        }
        .onChange(of: mapSelection) { _, id in
            if showMap, let id, let station = stations.first(where: { $0.id == id }) {
                select(station)
            }
        }
        .onChange(of: state.sessionID) { _, _ in
            selectedStation = nil
            expanded = false
            showSignal = false
            showDecoder = false
            showMap = false
        }
    }

    private func sheet(_ title: String, content: some View) -> some View {
        NavigationStack {
            ScrollView { content.livePanel(padding: 14).padding(14) }
                .background(PhoneLive.canvas)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showDecoder = false; showMap = false }
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var receiver: some View {
        let band = RemoteDigitalMode(rawValue: state.mode)?.presets.first { $0.frequency == state.frequency }?.band
        let status = state.decoding ? "Decoding" : state.receiving ? "Receiving" : "Connecting"
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            HStack(spacing: 10) {
                PhoneLive.icon("waveform")
                VStack(alignment: .leading, spacing: 3) {
                    Text([state.mode, band].compactMap { $0 }.joined(separator: " · ")).font(.headline)
                    Text("\(PhoneTuningReadout.digits(state.frequency)) MHz · USB")
                        .font(.footnote.monospacedDigit()).foregroundStyle(PhoneLive.secondary)
                }
            }
            if !stacked { Spacer(minLength: 2) }
            PhoneLive.badge(status, active: state.receiving)
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func report(_ station: RemoteDigitalDecode, route: DigitalGridPath) -> some View {
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        return VStack(alignment: .leading, spacing: 7) {
            layout {
                HStack {
                    if let call = station.station { Text(call).font(.headline) }
                    Text(station.grid ?? "No grid").font(.caption.weight(.semibold))
                        .foregroundStyle(PhoneLive.accent)
                        .padding(.horizontal, 7).padding(.vertical, 4)
                        .background(PhoneLive.selection, in: RoundedRectangle(cornerRadius: 6))
                }
                if let distance = route.kilometers {
                    if !stacked { Spacer(minLength: 2) }
                    Text("≈ \(distance.formatted()) km")
                        .font(.subheadline.monospaced().weight(.semibold)).foregroundStyle(PhoneLive.amber)
                }
            }
            layout {
                Text(station.message).font(.footnote.monospaced()).foregroundStyle(PhoneLive.accent)
                if !stacked { Spacer(minLength: 0) }
                Text("\(station.snr) dB · \(station.audioOffset.formatted()) Hz")
                    .font(.footnote.monospacedDigit()).foregroundStyle(PhoneLive.secondary)
                    .fixedSize(horizontal: !stacked, vertical: true)
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func select(_ station: RemoteDigitalDecode) {
        selectedStation = station.station ?? station.message
        showSignal = false
    }

    private func log(_ proxy: ScrollViewProxy) -> some View {
        let selectedID = selected?.id
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Stations heard").font(.headline).accessibilityAddTraits(.isHeader)
                Text("UTC").font(.caption).foregroundStyle(PhoneLive.secondary)
                Spacer(minLength: 0)
                if state.running {
                    Button(showSignal ? "Globe" : "Signal", systemImage: showSignal ? "globe" : "waveform.path") {
                        showSignal.toggle()
                        proxy.scrollTo("digital-top", anchor: .top)
                    }
                    .frame(minHeight: 44).font(.subheadline.weight(.semibold))
                    .foregroundStyle(PhoneLive.accent)
                }
            }
            .frame(minHeight: 48)

            if stations.isEmpty {
                Text("Waiting for the first decoded station. Keep the Mac’s clock accurate for UTC slots.")
                    .font(.footnote).foregroundStyle(PhoneLive.secondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(stations.prefix(expanded ? 100 : 8)) { station in
                        let active = station.id == selectedID
                        Button {
                            select(station)
                            proxy.scrollTo("digital-top", anchor: .top)
                        } label: {
                            row(station, active: active)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }.livePanel()
                if stations.count > 8 {
                    Button(expanded ? "Show fewer stations" : "Show all \(min(stations.count, 100)) stations") {
                        expanded.toggle()
                    }.font(.subheadline).frame(minHeight: 44)
                }
            }
        }
    }

    private func row(_ station: RemoteDigitalDecode, active: Bool) -> some View {
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            HStack(spacing: 10) {
                Image(systemName: "antenna.radiowaves.left.and.right").foregroundStyle(PhoneLive.accent)
                    .accessibilityHidden(true)
                Text("\(station.station ?? station.message) · \(station.grid ?? "No grid")")
                    .font(.subheadline.weight(.semibold))
            }
            if !stacked { Spacer(minLength: 0) }
            HStack(spacing: 8) {
                Text("\(station.snr) dB").fontWeight(.semibold)
                Text(station.time, format: Self.utcTime)
                Image(systemName: "chevron.right").accessibilityHidden(true)
            }
            .font(.caption.monospaced())
            .fixedSize(horizontal: !stacked, vertical: true)
            .foregroundStyle(active ? PhoneLive.accent : PhoneLive.secondary)
        }
        .foregroundStyle(active ? PhoneLive.accent : PhoneLive.text)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: 49, alignment: .leading)
        .background(active ? PhoneLive.selection : .clear)
        .overlay(alignment: .leading) { if active { PhoneLive.accent.frame(width: 3) } }
        .overlay(alignment: .bottom) { PhoneLive.border.frame(height: 1) }
        .contentShape(Rectangle())
    }

    private static var utcTime: Date.FormatStyle {
        Date.FormatStyle(timeZone: .gmt)
            .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)
            .locale(Locale(identifier: "en_GB"))
    }

    private var footnotes: some View {
        VStack(alignment: .leading, spacing: 7) {
            if !stations.isEmpty {
                Button("Heard map", systemImage: "map") {
                    mapSelection = selected?.id
                    showMap = true
                }
                .frame(minHeight: 44).foregroundStyle(PhoneLive.accent)
                if let site {
                    Text("Distances use grid centers from \(site.name), the observing site in Satellites.")
                } else {
                    Text("Set an observing location in Satellites to see paths and approximate distances.")
                }
                Text("Stations without a grid stay in the list.")
            }
            Text("Decoding runs on the Mac. Changing tabs keeps the session running. Disconnecting stops a session started by this phone.")
        }
        .font(.footnote).foregroundStyle(PhoneLive.secondary)
        .padding(.top, 8)
    }
}

private typealias GridVector = SIMD3<Double>

private func gridPoint(_ latitude: Double, _ longitude: Double) -> GridVector {
    let lat = latitude * .pi / 180, lon = longitude * .pi / 180
    return GridVector(cos(lat) * sin(lon), sin(lat), cos(lat) * cos(lon))
}

private extension RemoteDigitalDecode {
    var globePoint: GridVector? {
        guard let latitude, let longitude, let grid, SatelliteObserver.maidenhead(grid) != nil else { return nil }
        return gridPoint(latitude, longitude)
    }
}

private struct DigitalGridPath {
    let site: SatelliteObserver?
    let origin: GridVector?
    let destination: GridVector?

    init(site: SatelliteObserver?, decode: RemoteDigitalDecode?) {
        self.site = site
        origin = site.map { gridPoint($0.latitude, $0.longitude) }
        destination = decode?.globePoint
    }

    var kilometers: Int? {
        guard let origin, let destination else { return nil }
        return Int((6371 * acos(min(1, max(-1, simd_dot(origin, destination))))).rounded())
    }

    /// The normalized midpoint keeps both stations visible across the date line.
    /// Antipodes have no unique shorter route, so show the selected station alone.
    var center: GridVector {
        if let origin, let destination, simd_length(origin + destination) > 0.0001 {
            return simd_normalize(origin + destination)
        }
        return destination ?? origin ?? gridPoint(24, -52)
    }
}

private struct DigitalProjection {
    let center: CGPoint
    let radius: Double
    let normal: GridVector
    let east: GridVector
    let south: GridVector

    init(size: CGSize, normal: GridVector) {
        center = CGPoint(x: size.width / 2, y: size.height / 2)
        radius = min(size.width, size.height) * 0.46
        self.normal = normal
        east = gridPoint(0, 90 + atan2(normal.x, normal.z) * 180 / .pi)
        south = simd_cross(east, normal)
    }

    func position(_ vector: GridVector) -> CGPoint? {
        guard simd_dot(vector, normal) >= 0 else { return nil }
        return CGPoint(x: center.x + radius * simd_dot(east, vector),
                       y: center.y + radius * simd_dot(south, vector))
    }

    func line(_ points: [GridVector], into path: inout Path) {
        var drawing = false
        for vector in points {
            guard let point = position(vector) else { drawing = false; continue }
            if drawing { path.addLine(to: point) } else { path.move(to: point) }
            drawing = true
        }
    }
}

private struct DigitalGlobe: View {
    let stations: [RemoteDigitalDecode]
    let selected: RemoteDigitalDecode?
    let route: DigitalGridPath
    let select: (RemoteDigitalDecode) -> Void

    // Reuse the packaged Natural Earth outlines. Project only when this view
    // changes, never for individual spectrum frames or a continuously running clock.
    private static let coastlines: [[GridVector]] = SatelliteOfflineMap.outlines.map { ring in
        ring.compactMap { $0.count >= 2 ? gridPoint($0[1], $0[0]) : nil }
    }
    private static let grid: [[GridVector]] = {
        var lines = [[GridVector]]()
        for lat in stride(from: -75.0, through: 75, by: 15) {
            lines.append(stride(from: -180.0, through: 180, by: 3).map { gridPoint(lat, $0) })
        }
        for lon in stride(from: -180.0, to: 180, by: 15) {
            lines.append(stride(from: -90.0, through: 90, by: 3).map { gridPoint($0, lon) })
        }
        return lines
    }()

    var body: some View {
        GeometryReader { geo in
            let projection = DigitalProjection(size: geo.size, normal: route.center)
            let points = stations.compactMap { station -> (RemoteDigitalDecode, CGPoint)? in
                guard let vector = station.globePoint, let point = projection.position(vector) else { return nil }
                return (station, point)
            }
            Canvas { context, size in
                drawEarth(&context, projection)
                drawStations(&context, projection, points, size)
            }
            .background(Color(red: 0.03, green: 0.07, blue: 0.11))
            .overlay(alignment: .bottomLeading) {
                Text("Grid centers").font(.caption2).foregroundStyle(PhoneLive.secondary).padding(10)
            }
            .contentShape(Rectangle())
            .gesture(SpatialTapGesture().onEnded { event in
                func distance(_ p: CGPoint) -> CGFloat { hypot(event.location.x - p.x, event.location.y - p.y) }
                if let match = points.min(by: { distance($0.1) < distance($1.1) }), distance(match.1) <= 22 {
                    select(match.0)
                }
            })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Globe of decoded grid centers. Choose a station in the list to focus it.")
        }
    }

    private func drawEarth(_ context: inout GraphicsContext, _ projection: DigitalProjection) {
        let center = projection.center, radius = projection.radius
        let disc = circle(center, radius)
        let light = CGPoint(x: center.x - radius * 0.4, y: center.y - radius * 0.55)
        let ocean = Gradient(colors: [Color(red: 0.09, green: 0.31, blue: 0.40),
                                      Color(red: 0.05, green: 0.19, blue: 0.29),
                                      Color(red: 0.02, green: 0.07, blue: 0.14)])
        context.fill(disc, with: .radialGradient(ocean, center: light, startRadius: 0, endRadius: radius * 1.65))
        var coast = Path(), grid = Path()
        for ring in Self.coastlines { projection.line(ring, into: &coast) }
        for line in Self.grid { projection.line(line, into: &grid) }
        context.stroke(grid, with: .color(PhoneLive.accent.opacity(0.22)), lineWidth: 0.55)
        context.stroke(coast, with: .color(Color(red: 0.47, green: 0.79, blue: 0.88)), lineWidth: 0.65)
        context.stroke(disc, with: .color(PhoneLive.accent.opacity(0.65)), lineWidth: 1)
    }

    private func circle(_ center: CGPoint, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }

    private func drawStations(_ context: inout GraphicsContext, _ projection: DigitalProjection,
                              _ points: [(RemoteDigitalDecode, CGPoint)], _ size: CGSize) {
        let gold = PhoneLive.amber
        var labels: [(CGPoint, String, Color)] = []
        if let start = route.origin, let home = projection.position(start), let grid = route.site?.name {
            if let end = route.destination, simd_length(start + end) > 0.0001 {
                // Normalized linear interpolation follows the great-circle arc.
                let samples = (0...64).map { i in simd_normalize(start + (end - start) * (Double(i) / 64)) }
                var line = Path()
                projection.line(samples, into: &line)
                context.stroke(line, with: .color(gold), style: StrokeStyle(lineWidth: 1.6, dash: [4, 3]))
            }
            var diamond = Path()
            diamond.addLines([CGPoint(x: home.x, y: home.y - 5), CGPoint(x: home.x + 5, y: home.y),
                              CGPoint(x: home.x, y: home.y + 5), CGPoint(x: home.x - 5, y: home.y)])
            context.fill(diamond, with: .color(gold))
            labels.append((home, grid, PhoneLive.text))
        }
        // Draw the selected station last when several calls share one grid.
        var markers = points
        if let index = markers.firstIndex(where: { $0.0.id == selected?.id }) {
            let focused = markers.remove(at: index)
            markers.append(focused)
        }
        for (station, point) in markers {
            let active = station.id == selected?.id
            let color = active ? gold : PhoneLive.accent
            let halo = circle(point, active ? 11 : 7)
            context.fill(halo, with: .color(color.opacity(0.2)))
            context.stroke(halo, with: .color(color.opacity(0.5)), lineWidth: 0.75)
            context.fill(circle(point, active ? 4 : 3), with: .color(color))
            let label = station.station ?? station.grid ?? ""
            if active { labels.insert((point, label, gold), at: 0) }
            else if labels.count < 8 { labels.append((point, label, PhoneLive.text)) }
        }
        var occupied = points.map { CGRect(x: $0.1.x - 7, y: $0.1.y - 7, width: 14, height: 14) }
        if let origin = route.origin, let home = projection.position(origin) {
            occupied.append(CGRect(x: home.x - 6, y: home.y - 6, width: 12, height: 12))
        }
        let available = CGRect(origin: .zero, size: size).insetBy(dx: 4, dy: 4)
        for (point, title, color) in labels {
            let label = context.resolve(Text(verbatim: String(title.prefix(16)))
                .font(.system(size: 10.5, weight: .semibold)).foregroundColor(color))
            let bounds = label.measure(in: size), dx = bounds.width / 2 + 14
            for offset in [CGPoint(x: 0, y: -18), CGPoint(x: dx, y: 0), CGPoint(x: -dx, y: 0), CGPoint(x: 0, y: 18)] {
                let anchor = CGPoint(x: point.x + offset.x, y: point.y + offset.y)
                let box = CGRect(x: anchor.x - bounds.width / 2, y: anchor.y - bounds.height / 2,
                                 width: bounds.width, height: bounds.height).insetBy(dx: -3, dy: -1)
                guard available.contains(box), !occupied.contains(where: { $0.intersects(box) }) else { continue }
                occupied.append(box)
                context.fill(Path(roundedRect: box, cornerRadius: 3), with: .color(PhoneLive.canvas.opacity(0.75)))
                context.draw(label, at: anchor)
                break
            }
        }
    }
}
