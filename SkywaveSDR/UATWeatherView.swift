import AppKit
import Combine
import MapKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class UATWeatherStore: ObservableObject {
    @Published private(set) var reports: [UATWeatherReport] = []
    @Published private(set) var tiles: [UATRadarTile] = []
    @Published private(set) var station: CLLocationCoordinate2D?
    @Published private(set) var packets = 0
    @Published private(set) var source = "Live"
    private var reportIndex: [String: UATWeatherReport] = [:]
    private var tileIndex: [String: UATRadarTile] = [:]

    func reset(_ source: String) {
        self.source = source
        reports = []
        tiles = []
        station = nil
        packets = 0
        reportIndex = [:]
        tileIndex = [:]
    }

    func ingest(_ frames: [UATFrame], now: Date = .now) {
        guard !frames.isEmpty else { return }
        var reportsChanged = false
        var tilesChanged = false
        for frame in frames {
            if let coordinate = frame.station, station == nil {
                station = CLLocationCoordinate2D(latitude: coordinate.latitude, longitude: coordinate.longitude)
            }
            for report in frame.reports where reportIndex[report.id]?.text != report.text {
                reportIndex[report.id] = report
                reportsChanged = true
            }
            for tile in frame.tiles {
                if let old = tileIndex[tile.id], old.observation > tile.observation { continue }
                if source == "Live", now.timeIntervalSince(tile.observation) > tile.product.retention { continue }
                tileIndex[tile.id] = tile
                tilesChanged = true
            }
        }
        packets += frames.count
        if reportsChanged {
            reports = Array(reportIndex.values.sorted { $0.received > $1.received }.prefix(350))
            reportIndex = Dictionary(uniqueKeysWithValues: reports.map { ($0.id, $0) })
        }
        if tilesChanged {
            tiles = Array(tileIndex.values.sorted { $0.observation > $1.observation }.prefix(950))
            tileIndex = Dictionary(uniqueKeysWithValues: tiles.map { ($0.id, $0) })
        }
        expire(now)
    }

    func expire(_ now: Date = .now) {
        guard source == "Live" else { return }
        let current = tiles.filter { now.timeIntervalSince($0.observation) <= $0.product.retention }
        if current.count != tiles.count {
            tiles = current
            tileIndex = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        }
    }

    func loadSample() {
        reset("Sample")
        let now = Date.now
        let weather = UATWeatherReport(kind: "METAR", station: "KJFK",
            text: "METAR KJFK 181351Z 24012KT 10SM BKN032 18/10 A3005", received: now)
        let pixels = (0..<128).map { index in
            let x = Double(index % 32) - 15
            let y = Double(index / 32) * 3 - 4
            return UInt8(max(0, 6 - Int(hypot(x, y) / 2)))
        }
        let tile = UATRadarTile(product: .regional, block: 0, south: false, scale: 0,
                                north: 40.90, west: -74.35, height: 0.16, width: 0.80,
                                pixels: pixels, observation: now)
        ingest([UATFrame(reports: [weather], tiles: [tile], station: (40.7, -73.9))], now: now)
    }
}

@MainActor
struct UATWeatherView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }

    @State private var receiverChoice = ServiceReceiverChoice()
    @State private var antenna = ReceiverAntenna.a
    private var device: RadioDevice? { session.receiverForExternalReception(AviationDataMode.weather.name, requestedID: receiverChoice.requestedID) { _ in true } }
    @ObservedObject var session: RadioSession
    @StateObject private var receiver = AviationDataReceiver()
    @StateObject private var weather: UATWeatherStore

    init(session: RadioSession, weather: UATWeatherStore? = nil) {
        self.session = session
        _weather = StateObject(wrappedValue: weather ?? UATWeatherStore())
    }

    @AppStorage("UATHelperFolder") private var helperFolder = ""
    @State private var chooseFolder = false
    @State private var importLog = false
    @State private var importStatus = ""
    @State private var guide = false
    @State private var search = ""
    @State private var product = UATRadarProduct.regional
    private let expiration = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    private var filteredReports: [UATWeatherReport] {
        guard !search.isEmpty else { return weather.reports }
        return weather.reports.filter {
            $0.station.localizedCaseInsensitiveContains(search) || $0.kind.localizedCaseInsensitiveContains(search)
        }
    }

    private var filteredTiles: [UATRadarTile] { weather.tiles.filter { $0.product == product } }

    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 9 : 12) {
            HStack {
                if studio {
                    StudioMapTitle(title: "Cockpit Weather", symbol: "cloud.bolt.rain",
                                   subtitle: "978 MHz · FAA FIS-B · \(weather.source)",
                                   status: receiver.active ? "Listening" : "Idle", active: receiver.active)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Cockpit Weather", systemImage: "cloud.bolt.rain").font(.title2.bold())
                        Text("978 MHz · FAA FIS-B · \(weather.source)")
                            .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Menu("Options") {
                    Button("Choose Decoder Folder…") { chooseFolder = true }
                    Button("Import dump978 Uplink Log…") { importLog = true }
                    Button("Load Sample Weather") { weather.loadSample(); product = .regional; importStatus = "Loaded example data." }
                }
                .disabled(receiver.active)
                Button(receiver.active ? "Stop Listening" : "Start Listening") {
                    if receiver.active { receiver.stop() }
                    else if let device {
                        let input = antenna
                        receiverChoice.run(on: device, session: session) { id in
                            if weather.source != "Live" { weather.reset("Live") }
                            importStatus = ""
                            receiver.start(.weather, folder: helperFolder, session: session, receiverID: id, antenna: input) { lines in
                                let received = Date()
                                weather.ingest(lines.compactMap { UATDecoder.decode($0, received: received) }, now: received)
                            }
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!receiver.active && device == nil)
            }
            HStack(spacing: 14) {
                let assigned = session.externalReceiver(for: AviationDataMode.weather.name)
                ServiceReceiverPicker(session: session, choice: $receiverChoice, assigned: assigned)
                if receiverChoice.showsSDRplayInput(in: session, assigned: assigned, candidate: device) {
                    SDRplayAntennaPicker(antenna: $antenna).disabled(receiver.active)
                }
                Spacer(minLength: 0)
                if studio {
                    StudioMapMetric(title: "uplinks", value: weather.packets, symbol: "antenna.radiowaves.left.and.right")
                }
            }
            .studioToolPanel(studio)
            Text(receiver.status).font(.callout).foregroundStyle(.secondary)
            if !importStatus.isEmpty { Text(importStatus).font(.callout).foregroundStyle(.secondary) }
            HSplitView {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        MapSelectionTitle(title: "NEXRAD", symbol: "dot.radiowaves.left.and.right")
                        Spacer()
                        Picker("Radar", selection: $product) {
                            ForEach(UATRadarProduct.allCases) { product in Text(product.name).tag(product) }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 170)
                    }
                    UATRadarMap(tiles: filteredTiles, station: weather.station, source: weather.source)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(alignment: .topLeading) {
                            if filteredTiles.isEmpty {
                                Text("Waiting for \(product.name.lowercased()) radar blocks.")
                                    .font(.callout).padding(8)
                                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                                    .padding(8).allowsHitTesting(false)
                            }
                        }
                    HStack(spacing: 5) {
                        Text("Light")
                        ForEach(2..<8) { intensity in
                            Color(nsColor: UATRadarOverlay.color(intensity)).frame(width: 10, height: 8)
                        }
                        Text("Heavy")
                        Spacer()
                        Text("\(filteredTiles.count) radar blocks")
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    if let time = filteredTiles.map(\.observation).max() {
                        Text("Newest radar block \(radarTime(time)) UTC").font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .studioToolPanel(studio)
                .padding(.trailing, 6).frame(minWidth: 410)
                VStack(alignment: .leading, spacing: 8) {
                    MapSelectionTitle(title: "Airport Weather", symbol: "airplane")
                    TextField("Filter by airport or report type", text: $search)
                        .textFieldStyle(.roundedBorder)
                    List(filteredReports) { report in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(report.station) · \(report.kind)").font(.headline)
                            Text(report.text).font(.caption.monospaced()).textSelection(.enabled)
                            if weather.source == "Live" {
                                Text("Received \(report.received.formatted(date: .omitted, time: .standard))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                    .studioDetailList(studio)
                    .overlay {
                        if filteredReports.isEmpty {
                            ContentUnavailableView("No Airport Reports", systemImage: "cloud",
                                                   description: Text("Received METAR, SPECI and TAF text appears here."))
                        }
                    }
                }
                .studioToolPanel(studio)
                .padding(.leading, 6).frame(minWidth: 290)
            }
            HStack {
                Text("\(weather.packets) ground uplinks · \(weather.reports.count) airport reports")
                Spacer()
                Text("Radar fills in as blocks arrive.")
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            DisclosureGroup("Antenna and reception guide", isExpanded: $guide) {
                Text("Use an antenna rated near 978 MHz with a clear path toward an FAA ground station. FIS-B is designed for aircraft and can be harder to hear from the ground. Radar time comes from the broadcast. Use an official aviation briefing for flight decisions.")
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 6)
            }
            .studioToolPanel(studio, padding: 8)
        }
        .padding(studio ? 12 : 18).frame(minWidth: 810, minHeight: 575)
        .onReceive(expiration) { now in weather.expire(now) }
        .onAppear { antenna = session.selectedAntenna == .highZ ? .a : session.selectedAntenna }
        .onDisappear { receiver.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in receiver.stopForQuit() }
        .fileImporter(isPresented: $chooseFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { helperFolder = url.path }
        }
        .fileImporter(isPresented: $importLog, allowedContentTypes: [.plainText]) { result in
            if case .success(let url) = result { Task { await readLog(url) } }
        }
        .studioToolWindow()
    }

    private func radarTime(_ date: Date) -> String {
        let minutes = Int(date.timeIntervalSince1970 / 60) % 1_440
        return String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    private func readLog(_ url: URL) async {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        do {
            let now = Date()
            let frames = try await Task.detached(priority: .utility) {
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let maxBytes = 8 * 1024 * 1024
                let bytes = try handle.read(upToCount: maxBytes + 1) ?? Data()
                guard bytes.count <= maxBytes, let text = String(data: bytes, encoding: .utf8) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                return text.split(whereSeparator: \.isNewline).suffix(2_000).compactMap {
                    UATDecoder.decode(String($0), received: now)
                }
            }.value
            if frames.isEmpty { importStatus = "No 978 MHz uplink frames were found."; return }
            guard !receiver.active else { return }
            weather.reset("Imported")
            weather.ingest(frames, now: now)
            if !weather.tiles.contains(where: { $0.product == product }), let first = weather.tiles.first {
                product = first.product
            }
            importStatus = "Read \(frames.count) ground uplinks."
        } catch { importStatus = "Could not import this log. \(error.localizedDescription)" }
    }
}

private struct UATRadarMap: NSViewRepresentable {
    let tiles: [UATRadarTile]
    let station: CLLocationCoordinate2D?
    let source: String

    final class Coordinator: NSObject, MKMapViewDelegate {
        var overlays: [String: UATRadarOverlay] = [:]
        var source = ""
        var centered = false

        func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
            guard let radar = overlay as? UATRadarOverlay else { return MKOverlayRenderer(overlay: overlay) }
            return UATRadarRenderer(overlay: radar)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.pointOfInterestFilter = .excludingAll
        map.setRegion(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 39, longitude: -98),
                                         span: MKCoordinateSpan(latitudeDelta: 45, longitudeDelta: 55)), animated: false)
        return map
    }

    func updateNSView(_ map: MKMapView, context: Context) {
        let coordinator = context.coordinator
        if coordinator.source != source {
            coordinator.source = source
            coordinator.centered = false
        }
        let visible = tiles.filter { $0.pixels.contains(where: { $0 > 1 }) }
        let desired = Set(visible.map(\.id))
        for (id, overlay) in coordinator.overlays where !desired.contains(id) {
            map.removeOverlay(overlay)
            coordinator.overlays.removeValue(forKey: id)
        }
        for tile in visible {
            if let existing = coordinator.overlays[tile.id] {
                if existing.observation == tile.observation && existing.pixels == tile.pixels { continue }
                map.removeOverlay(existing)
            }
            let overlay = UATRadarOverlay(tile: tile)
            coordinator.overlays[tile.id] = overlay
            map.addOverlay(overlay, level: .aboveLabels)
        }
        if !coordinator.centered, let station {
            map.setRegion(MKCoordinateRegion(center: station,
                                             span: MKCoordinateSpan(latitudeDelta: 5, longitudeDelta: 5)), animated: false)
            coordinator.centered = true
        } else if !coordinator.centered, let tile = visible.first {
            let center = CLLocationCoordinate2D(latitude: tile.north - tile.height / 2, longitude: tile.west + tile.width / 2)
            map.setRegion(MKCoordinateRegion(center: center,
                                             span: MKCoordinateSpan(latitudeDelta: 5, longitudeDelta: 5)), animated: false)
            coordinator.centered = true
        }
    }
}

private final class UATRadarOverlay: NSObject, MKOverlay {
    let coordinate: CLLocationCoordinate2D
    let boundingMapRect: MKMapRect
    let observation: Date
    let pixels: [UInt8]
    let image: CGImage?

    static func color(_ value: Int) -> NSColor {
        switch value {
        case 2: NSColor(srgbRed: 0.18, green: 0.80, blue: 0.40, alpha: 0.72)
        case 3: NSColor(srgbRed: 0.08, green: 0.58, blue: 0.25, alpha: 0.78)
        case 4: NSColor(srgbRed: 0.98, green: 0.84, blue: 0.04, alpha: 0.84)
        case 5: NSColor(srgbRed: 1, green: 0.48, blue: 0.06, alpha: 0.86)
        case 6: NSColor(srgbRed: 0.96, green: 0.16, blue: 0.14, alpha: 0.89)
        case 7: NSColor(srgbRed: 0.78, green: 0.13, blue: 0.69, alpha: 0.92)
        default: .clear
        }
    }

    // No-return cells are transparent. NSColor.clear can use a grayscale
    // color space, where asking for redComponent raises an AppKit exception.
    private static let rgba: [Int: [UInt8]] = Dictionary(uniqueKeysWithValues: (2...7).map { level in
        let color = UATRadarOverlay.color(level)
        let components = [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent]
        return (level, components.map { UInt8(($0 * 255).rounded()) })
    })

    init(tile: UATRadarTile) {
        observation = tile.observation
        pixels = tile.pixels
        let nw = MKMapPoint(CLLocationCoordinate2D(latitude: min(85, tile.north), longitude: tile.west))
        let bottom = MKMapPoint(CLLocationCoordinate2D(latitude: max(-85, tile.north - tile.height), longitude: tile.west))
        let width = tile.width / 360 * MKMapRect.world.size.width
        boundingMapRect = MKMapRect(x: nw.x, y: nw.y, width: width, height: max(0, bottom.y - nw.y))
        coordinate = MKMapPoint(x: nw.x + width / 2, y: (nw.y + bottom.y) / 2).coordinate
        let data = pixels.flatMap { Self.rgba[Int($0)] ?? [0, 0, 0, 0] }
        if let provider = CGDataProvider(data: Data(data) as CFData) {
            image = CGImage(width: 32, height: 4, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 128,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        } else { image = nil }
        super.init()
    }
}

private final class UATRadarRenderer: MKOverlayRenderer {
    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in context: CGContext) {
        guard let radar = overlay as? UATRadarOverlay, let image = radar.image else { return }
        let area = rect(for: radar.boundingMapRect)
        context.saveGState()
        context.interpolationQuality = .none
        context.translateBy(x: area.minX, y: area.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: area.size))
        context.restoreGState()
    }
}
