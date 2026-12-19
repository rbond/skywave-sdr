import SwiftUI
import Combine
import MapKit
import UniformTypeIdentifiers

struct SatelliteCSVDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.commaSeparatedText] }
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws { text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: Data(text.utf8)) }
}

struct SatellitePassView: View {
    let satellite: SatelliteRecord
    let observer: SatelliteObserver
    let pass: SatellitePass
    let minimumElevation: Double
    @ObservedObject var store: SatellitePlannerStore
    var initialProfileID: UUID? = nil
    var initialDownlinkID: String? = nil
    var initialNominalHz: Double? = nil
    @ObservedObject var passAlerts = SatellitePassAlerts.shared
    var weather: PlanningWeatherStore? = nil
    @Environment(\.studioMapDetail) private var studio
    @State private var profileID: UUID?
    @State private var downlinkID = ""
    @State private var frequencyText = ""
    @State private var offset = 0.0
    @State private var followNow = false
    @State private var now = Date()
    @State private var detailedMap = false
    @State private var exporting = false
    @State private var exportDocument = SatelliteCSVDocument(text: "")
    @State private var problem: String?
    @State private var operating = false
    @State private var initialized = false
    @State private var clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    private var downlink: SatelliteDownlink? { satellite.downlinks.first { $0.id == downlinkID } ?? satellite.downlinks.first }
    private var nominal: Double? {
        guard let link = downlink, let mhz = Double(frequencyText), mhz.isFinite else { return nil }
        let hz = mhz * 1e6
        return hz >= link.frequencyHz && hz <= (link.upperHz ?? link.frequencyHz) + 0.01 ? hz : nil
    }
    private var profile: SatelliteRadioProfile? { store.library.profiles.first { $0.id == profileID } ?? store.library.profiles.first }
    private var clockObserver: SatelliteObserver { store.observerForDisplay(observer) }
    private var selectedDate: Date { followNow ? now : pass.start.addingTimeInterval(offset) }
    private var current: SatelliteTrackPoint? {
        try? SatellitePrediction(record: satellite, observer: observer).point(at: selectedDate)
    }
    private var currentVisibility: SatelliteVisibility? {
        try? SatellitePrediction(record: satellite, observer: observer).visibility(at: selectedDate)
    }
    private var tuning: [SatelliteTuningRow] {
        guard let nominal, let profile, let downlink else { return [] }
        return SatelliteTuning.rows(pass: pass, nominal: nominal, mode: downlink.mode, profile: profile)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: studio ? 12 : 18) {
                header
                SatellitePassWeatherView(observer: clockObserver, pass: pass, weather: weather)
                track
                receiveSettings
                worksheetRows
                offlineControls
            }.padding()
        }
        .studioDetailCanvas(studio)
        .navigationTitle("Selected Pass")
        #if os(iOS)
        .fullScreenCover(isPresented: $operating) { operatingView }
        #else
        .sheet(isPresented: $operating) { operatingView.frame(minWidth: 760, minHeight: 680) }
        #endif
        .task(id: observer) { await store.resolveTimeZoneIfNeeded(for: observer) }
        .onAppear {
            guard !initialized else { return }
            initialized = true
            profileID = initialProfileID ?? store.library.profiles.first?.id
            downlinkID = initialDownlinkID ?? ""; selectDownlink()
            if let initialNominalHz { frequencyText = Self.mhz(initialNominalHz) }
            now = Date(); followNow = now >= pass.start && now <= pass.end
            if followNow { offset = now.timeIntervalSince(pass.start) }
        }
        .onChange(of: downlinkID) { old, next in
            if old.isEmpty, next == initialDownlinkID, let initialNominalHz {
                frequencyText = Self.mhz(initialNominalHz)
            } else { selectDownlink() }
        }
        .onReceive(clock) { tick in
            now = tick
            if followNow { offset = max(0, min(pass.duration, tick.timeIntervalSince(pass.start))) }
        }
        .fileExporter(isPresented: $exporting, document: exportDocument, contentType: .commaSeparatedText,
                      defaultFilename: "Satellite-\(satellite.id)-Receive") { result in
            if case .failure(let error) = result { problem = error.localizedDescription }
        }
    }

    // Keep the same controls, map gestures and draft frequency mounted across
    // layout changes on both platforms.
    @ViewBuilder private func panel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        #if os(macOS) || os(iOS)
        VStack(alignment: .leading, spacing: studio ? 10 : 18) { content() }
            .frame(maxWidth: .infinity, alignment: .leading)
            .studioDetailPanel(studio, padding: 12)
        #else
        content()
        #endif
    }

    @ViewBuilder private var header: some View {
        let interval = "\(clockObserver.format(pass.start)) – \(clockObserver.format(pass.end, date: .omitted))"
        VStack(alignment: .leading, spacing: 5) {
            #if os(macOS)
            if studio { StudioToolHeading(title: satellite.name, symbol: "satellite", subtitle: interval) }
            #elseif os(iOS)
            if studio { PhoneStudio.heading(satellite.name, symbol: "globe.americas", subtitle: interval) }
            #endif
            if !studio {
                Text(satellite.name).font(.title2.bold())
                Text(interval)
            }
            Text("\(observer.name)\(observer.gridSquare.map { " · \($0)" } ?? "") · \(observer.latitude.formatted(.number.precision(.fractionLength(4)))), \(observer.longitude.formatted(.number.precision(.fractionLength(4)))) · \(Int(observer.altitudeMeters)) m")
                .font(.caption).foregroundStyle(.secondary)
            Text("Times: \(clockObserver.timeZoneLabel) · Maximum elevation \(pass.maximumElevation.formatted(.number.precision(.fractionLength(1))))° · Cutoff \(Int(minimumElevation))°")
                .font(.caption).foregroundStyle(.secondary)
            if pass.startsBeforeWindow || pass.endsAfterWindow {
                Text("This visibility interval extends beyond the prediction window; its displayed start or end is clipped.")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
        Button {
            operating = true
        } label: {
            #if os(iOS)
            Label("Work This Pass", systemImage: "antenna.radiowaves.left.and.right")
            #else
            Label("Live Tracking Dashboard", systemImage: "antenna.radiowaves.left.and.right")
            #endif
        }.buttonStyle(.borderedProminent).controlSize(.large)
    }

    @ViewBuilder private var track: some View {
        let visibility = currentVisibility
        panel {
            #if os(macOS)
            if studio { StudioSectionHeader(title: "Ground track", symbol: "globe.americas") }
            #elseif os(iOS)
            if studio { Label("Ground track", systemImage: "globe.americas").font(.headline).foregroundStyle(PhoneStudio.accent) }
            #endif
            if let epoch = satellite.elements.epoch {
                Text("Orbit epoch: \(clockObserver.format(epoch, time: .shortened)) · Downloaded \(clockObserver.format(satellite.fetchedAt, time: .shortened))")
                    .font(.caption).foregroundStyle(.secondary)
                if abs(selectedDate.timeIntervalSince(epoch)) > 3 * 86400 {
                    Label("These orbital elements are more than 3 days from the pass. Refresh before leaving when possible.", systemImage: "clock.badge.exclamationmark")
                        .font(.callout).foregroundStyle(.orange)
                }
            }
            Toggle("Detailed map (internet may be needed)", isOn: $detailedMap)
            if detailedMap {
                SatelliteOnlineMap(observer: observer, pass: pass, current: current, illumination: visibility?.illumination).frame(height: 280)
                    #if os(macOS)
                    .studioMapCanvas(studio)
                    #endif
            } else {
                SatelliteOfflineMap(observer: observer, pass: pass, current: current, illumination: visibility?.illumination).frame(height: 260)
                Text("Offline land outlines · Drag to pan, pinch to zoom · Track is the satellite’s position above Earth.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text(clockObserver.format(selectedDate, date: .omitted)).monospacedDigit()
                Spacer()
                Toggle("Follow time", isOn: $followNow).fixedSize()
            }
            Text(followNow ? "Current predicted position · \(selectedDate >= pass.start && selectedDate <= pass.end ? "Within selected pass" : "Outside selected pass")" : "Pass preview · Move the slider or enable Follow time")
                .font(.caption).foregroundStyle(.secondary)
            Slider(value: Binding(get: { offset }, set: { offset = $0; followNow = false }), in: 0...max(1, pass.duration))
                .accessibilityLabel("Selected time during the pass")
        }
        if let visibility { SatelliteVisibilityIndicator(visibility: visibility, minimumElevation: minimumElevation) }
        if let p = current {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Point your antenna").font(.headline)
                    Text("Azimuth \(p.azimuth.formatted(.number.precision(.fractionLength(1))))° true")
                    Text("Elevation \(p.elevation.formatted(.number.precision(.fractionLength(1))))°")
                    Text("Range \(p.rangeKm.formatted(.number.precision(.fractionLength(0)))) km").font(.caption)
                }
                Spacer()
                SatelliteSkyPlot(pass: pass, current: p, illumination: visibility?.illumination).frame(width: 150, height: 150)
            }.studioDetailPanel(studio, padding: 12)
        }
    }

    private var receiveSettings: some View {
        panel {
            if !studio { Divider() }
            Text("Downlink tuning").font(.title3.bold())
            Picker("Downlink", selection: $downlinkID) {
                ForEach(satellite.downlinks) { link in
                    Text("\(link.name) · \(link.mode) · \(Self.mhz(link.frequencyHz))\(link.isPassband ? "–" + Self.mhz(link.upperHz!) : "") MHz").tag(link.id)
                }
            }
            if let downlink {
                TextField("Nominal downlink in MHz", text: $frequencyText)
                    .textFieldStyle(.roundedBorder)
                if downlink.isPassband {
                    Text("Select the particular signal within this transponder passband. Its lower edge is not an assigned voice channel.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("\(downlink.reportedStatus) · Metadata updated \(downlink.updated.map { clockObserver.format($0, time: .shortened) } ?? "unknown")")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Source: \(downlink.source)").font(.caption).textSelection(.enabled)
            }
            Picker("Radio profile", selection: $profileID) {
                ForEach(store.library.profiles) { profile in Text(profile.name).tag(Optional(profile.id)) }
            }
            if let p = current, let nominal {
                Text("Predicted receive: \(Self.mhz(p.receiveHz(nominal))) MHz").font(.headline.monospacedDigit())
                Text("Doppler: \(p.shiftHz(nominal).formatted(.number.precision(.fractionLength(1)).sign(strategy: .always()))) Hz")
                    .monospacedDigit()
                if let profile, let band = profile.band(frequency: nominal, mode: downlink?.mode ?? "") {
                    let rounded = band.rounded(p.receiveHz(nominal))
                    if band.supports(rounded, mode: downlink?.mode ?? "") {
                        Text("Set \(profile.name): \(Self.mhz(rounded)) MHz").font(.title3.bold().monospacedDigit()).foregroundStyle(SatelliteColors.accent(studio))
                        Text("Receive only · \(band.stepHz.formatted()) Hz step · Rounding error \((rounded - p.receiveHz(nominal)).formatted(.number.precision(.fractionLength(1)))) Hz")
                            .font(.caption).foregroundStyle(.secondary)
                    } else { Text("The shifted frequency is outside this profile’s receive band.").foregroundStyle(.orange) }
                } else { Text("This profile does not cover the selected frequency and mode. Edit its bands or choose another profile.").foregroundStyle(.orange) }
            } else { Text("Enter a nominal frequency within the selected downlink range.").foregroundStyle(.orange) }
        }
    }

    @ViewBuilder private var worksheetRows: some View {
        let rows = tuning
        if !rows.isEmpty {
            panel {
                Text("Programming worksheet").font(.headline)
                Text("Change to each setting at the listed time. Predictions are sampled every \(max(5, pass.duration / 2000).formatted(.number.precision(.fractionLength(0)))) seconds. CSV contains UTC timestamps; this table uses \(clockObserver.timeZoneLabel). Generic CSV is a worksheet, not a radio-specific programming file.")
                    .font(.caption).foregroundStyle(.secondary)
                if rows.contains(where: { $0.channel.isEmpty }) {
                    Text("Some settings exceed this profile’s memory capacity or name length. Those rows have no channel label; adjust the profile or tune them manually.")
                        .font(.caption).foregroundStyle(.orange)
                }
                HStack {
                    Button("Export CSV", systemImage: "square.and.arrow.up") { exportCSV() }
                    ShareLink(item: worksheet) { Label("Share worksheet", systemImage: "square.and.arrow.up") }
                }
                ForEach(rows.prefix(200)) { row in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(clockObserver.format(row.date, date: .omitted)).monospacedDigit()
                            Text(row.channel.isEmpty ? "Manual tuning" : row.channel).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing) {
                            Text("\(Self.mhz(row.radioHz)) MHz").monospacedDigit()
                            Text("Δ \(row.shift.formatted(.number.precision(.fractionLength(0)).sign(strategy: .always()))) Hz").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Divider()
                }
                if rows.count > 200 { Text("Showing 200 changes. Export the complete table as CSV.").font(.caption) }
            }
        }
    }

    private var offlineControls: some View {
        panel {
            #if os(macOS)
            if studio { StudioSectionHeader(title: "Offline access and reminders", symbol: "bookmark") }
            #elseif os(iOS)
            if studio { Label("Offline access and reminders", systemImage: "bookmark").font(.headline).foregroundStyle(PhoneStudio.accent) }
            #endif
            Button("Save for Offline Use", systemImage: "arrow.down.circle") {
                store.save(.init(satellite: satellite, observer: observer, minimumElevation: minimumElevation, pass: pass))
            }.buttonStyle(.borderedProminent)
            if let saved = store.library.saved.first(where: { $0.pass.id == pass.id && $0.observer.sameSite(as: observer) }) {
                SatellitePassReminderControl(saved: saved, alerts: passAlerts)
            } else {
                Text("Save this pass offline to enable its one-hour reminder.").font(.caption).foregroundStyle(.secondary)
            }
            if let newObserver = store.library.observer, !newObserver.sameSite(as: observer) {
                NavigationLink("Plan this satellite at \(newObserver.name)") { SatelliteDetailView(record: satellite, store: store) }
                Text("This saved pass keeps its original location. Recalculate before using its antenna bearings or radio settings at a different site.")
                    .font(.caption).foregroundStyle(.orange)
            }
            Text(store.message).font(.caption).foregroundStyle(.secondary)
            if let problem { Text(problem).foregroundStyle(.orange) }
        }
    }

    private var operatingView: some View {
        SatelliteOperatingView(satellite: satellite, observer: observer, pass: pass,
            minimumElevation: minimumElevation, store: store, profileID: $profileID,
            downlinkID: $downlinkID, frequencyText: $frequencyText)
    }

    private var worksheet: String {
        guard let nominal, let downlink, let profile else { return "" }
        return SatelliteTuning.csv(pass: pass, satellite: satellite, observer: observer, nominal: nominal, mode: downlink.mode, profile: profile)
    }
    private func exportCSV() { exportDocument = .init(text: worksheet); exporting = true }
    private func selectDownlink() {
        if downlinkID.isEmpty { downlinkID = satellite.downlinks.first?.id ?? "" }
        if let downlink { frequencyText = downlink.isPassband ? "" : Self.mhz(downlink.frequencyHz) }
    }
    static func mhz(_ value: Double) -> String { String(format: "%.6f", value / 1e6) }
}

struct SatelliteSkyPlot: View {
    @Environment(\.studioMapDetail) private var studio
    let pass: SatellitePass
    let current: SatelliteTrackPoint
    var illumination: SatelliteIllumination? = nil
    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2), radius = min(size.width, size.height) / 2 - 14
            for scale in [1.0, 2.0 / 3, 1.0 / 3] {
                let r = radius * scale
                context.stroke(Path(ellipseIn: CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)), with: .color(.secondary.opacity(0.35)))
            }
            func position(_ point: SatelliteTrackPoint) -> CGPoint {
                let r = radius * (90 - max(0, point.elevation)) / 90, a = point.azimuth * .pi / 180
                return CGPoint(x: center.x + r * sin(a), y: center.y - r * cos(a))
            }
            var path = Path()
            for (i, p) in pass.track.enumerated() { if i == 0 { path.move(to: position(p)) } else { path.addLine(to: position(p)) } }
            context.stroke(path, with: .color(SatelliteColors.accent(studio)), lineWidth: 2)
            let point = position(current)
            context.fill(Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)), with: .color(illumination?.color ?? .orange))
            for (label, x, y) in [("N", center.x, 6.0), ("S", center.x, size.height - 6), ("E", size.width - 6, center.y), ("W", 6.0, center.y)] {
                context.draw(Text(label).font(.caption2), at: CGPoint(x: x, y: y))
            }
        }.accessibilityLabel("Sky plot. North up, east right; center is overhead. Azimuth \(Int(current.azimuth)) degrees, elevation \(Int(current.elevation)) degrees.")
    }
}

struct SatelliteOnlineMap: View {
    let observer: SatelliteObserver
    let pass: SatellitePass
    let current: SatelliteTrackPoint?
    var illumination: SatelliteIllumination? = nil
    var body: some View {
        Map(initialPosition: .region(.init(center: .init(latitude: observer.latitude, longitude: observer.longitude),
                                            span: .init(latitudeDelta: 70, longitudeDelta: 120)))) {
            Marker(observer.name, systemImage: "location.fill", coordinate: .init(latitude: observer.latitude, longitude: observer.longitude)).tint(.orange)
            ForEach(Array(Self.segments(pass.track).enumerated()), id: \.offset) { _, points in
                MapPolyline(coordinates: points.map { .init(latitude: $0.latitude, longitude: $0.longitude) }).stroke(.cyan, lineWidth: 3)
            }
            if let first = pass.track.first { Annotation("Start", coordinate: .init(latitude: first.latitude, longitude: first.longitude)) { Image(systemName: "play.circle.fill").foregroundStyle(.green) } }
            if let last = pass.track.last { Annotation("End", coordinate: .init(latitude: last.latitude, longitude: last.longitude)) { Image(systemName: "stop.circle.fill").foregroundStyle(.orange) } }
            if let current {
                Marker(coordinate: .init(latitude: current.latitude, longitude: current.longitude)) {
                    Label(illumination.map { "Satellite · \($0.rawValue)" } ?? "Satellite", image: "SatelliteIcon")
                }.tint(illumination?.color ?? .cyan)
            }
        }
    }
    static func segments(_ points: [SatelliteTrackPoint]) -> [[SatelliteTrackPoint]] {
        var segments: [[SatelliteTrackPoint]] = [], current: [SatelliteTrackPoint] = []
        for point in points {
            if let last = current.last, abs(point.longitude - last.longitude) > 180 { segments.append(current); current = [] }
            current.append(point)
        }
        if !current.isEmpty { segments.append(current) }
        return segments
    }
}

struct SatelliteOfflineMap: View {
    let observer: SatelliteObserver
    let pass: SatellitePass
    let current: SatelliteTrackPoint?
    var illumination: SatelliteIllumination? = nil
    @State private var zoom: Double?
    @State private var centerLongitude: Double?
    @State private var centerLatitude: Double?
    @GestureState private var magnification = 1.0
    private var fitted: (latitude: Double, longitude: Double, zoom: Double) {
        let latitudes = pass.track.map(\.latitude) + [observer.latitude]
        let longitudes = pass.track.map { point in
            (point.longitude - observer.longitude + 540).truncatingRemainder(dividingBy: 360) - 180
        } + [0]
        let south = latitudes.min() ?? -90, north = latitudes.max() ?? 90
        let west = longitudes.min() ?? -180, east = longitudes.max() ?? 180
        let longitude = (observer.longitude + (east + west) / 2 + 540).truncatingRemainder(dividingBy: 360) - 180
        let scale = max(1, min(8, min(360 / (max(30, east - west) * 1.5), 180 / (max(20, north - south) * 1.5))))
        return ((south + north) / 2, longitude, scale)
    }
    static let outlines: [[[Double]]] = {
        guard let url = Bundle.main.url(forResource: "SatelliteOfflineLand", withExtension: "geojson"),
              let data = try? Data(contentsOf: url), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let features = json["features"] as? [[String: Any]] else { return [] }
        return features.flatMap { feature -> [[[Double]]] in
            guard let geometry = feature["geometry"] as? [String: Any] else { return [] }
            if let polygons = geometry["coordinates"] as? [[[[Double]]]] { return polygons.flatMap { $0 } }
            return geometry["coordinates"] as? [[[Double]]] ?? []
        }
    }()
    var body: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                let fit = fitted
                let scale = min(8, max(1, (zoom ?? fit.zoom) * magnification)), center = centerLongitude ?? fit.longitude
                func position(_ lat: Double, _ lon: Double) -> CGPoint {
                    let delta = (lon - center + 540).truncatingRemainder(dividingBy: 360) - 180
                    return CGPoint(x: size.width / 2 + delta / 360 * size.width * scale,
                                   y: size.height / 2 - (lat - (centerLatitude ?? fit.latitude)) / 180 * size.height * scale)
                }
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.025, green: 0.075, blue: 0.13)))
                for lat in stride(from: -60.0, through: 60.0, by: 30) {
                    let y = position(lat, center).y
                    var line = Path(); line.move(to: .init(x: 0, y: y)); line.addLine(to: .init(x: size.width, y: y))
                    context.stroke(line, with: .color(.white.opacity(0.1)))
                }
                for outline in Self.outlines {
                    var path = Path(), previous: CGPoint?
                    for pair in outline where pair.count >= 2 {
                        let p = position(pair[1], pair[0])
                        if let previous, abs(p.x - previous.x) < size.width * scale / 2 { path.addLine(to: p) }
                        else { path.move(to: p) }
                        previous = p
                    }
                    context.stroke(path, with: .color(.white.opacity(0.45)), lineWidth: 0.8)
                }
                var path = Path(), previous: CGPoint?
                for (index, point) in pass.track.enumerated() {
                    let p = position(point.latitude, point.longitude)
                    if let previous, abs(p.x - previous.x) < size.width * scale / 2 { path.addLine(to: p) }
                    else { path.move(to: p) }
                    previous = p
                    if index > 0 && index % max(1, pass.track.count / 5) == 0 {
                        let before = pass.track[index - 1], a = position(before.latitude, before.longitude)
                        if abs(p.x - a.x) < size.width / 2 {
                            let angle = atan2(p.y - a.y, p.x - a.x)
                            var arrow = Path(); arrow.move(to: .init(x: p.x - 7 * cos(angle - 0.5), y: p.y - 7 * sin(angle - 0.5)))
                            arrow.addLine(to: p); arrow.addLine(to: .init(x: p.x - 7 * cos(angle + 0.5), y: p.y - 7 * sin(angle + 0.5)))
                            context.stroke(arrow, with: .color(.cyan), lineWidth: 2)
                        }
                    }
                }
                context.stroke(path, with: .color(.cyan), lineWidth: 2)
                func marker(_ lat: Double, _ lon: Double, _ label: String, _ color: Color, dx: Double = 0, dy: Double = -13) {
                    let p = position(lat, lon)
                    context.fill(Path(ellipseIn: CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)), with: .color(color))
                    context.draw(Text(label).font(.caption2.bold()).foregroundColor(color), at: .init(x: p.x + dx, y: p.y + dy))
                }
                marker(observer.latitude, observer.longitude, "You", .orange, dx: -12, dy: -16)
                if let first = pass.track.first { marker(first.latitude, first.longitude, "Start", .green, dx: -12, dy: 15) }
                if let last = pass.track.last { marker(last.latitude, last.longitude, "End", .orange, dx: 12, dy: -15) }
                if let peak = pass.track.min(by: { abs($0.date.timeIntervalSince(pass.peak)) < abs($1.date.timeIntervalSince(pass.peak)) }) {
                    let peakPosition = position(peak.latitude, peak.longitude)
                    let currentPosition = current.map { position($0.latitude, $0.longitude) }
                    if currentPosition.map({ hypot($0.x - peakPosition.x, $0.y - peakPosition.y) > 20 }) ?? true {
                        marker(peak.latitude, peak.longitude, "Highest", .white, dx: -18)
                    }
                }
                if let current { marker(current.latitude, current.longitude, "Satellite", illumination?.color ?? .cyan, dx: 16, dy: 16) }
            }
            .clipped().clipShape(RoundedRectangle(cornerRadius: 10))
            .gesture(MagnifyGesture().updating($magnification) { value, state, _ in state = value.magnification }
                .onEnded { zoom = min(8, max(1, (zoom ?? fitted.zoom) * $0.magnification)) })
            .simultaneousGesture(DragGesture().onEnded { value in
                let lon = (centerLongitude ?? fitted.longitude) - value.translation.width / geometry.size.width * 360 / (zoom ?? fitted.zoom)
                centerLongitude = (lon + 540).truncatingRemainder(dividingBy: 360) - 180
                centerLatitude = max(-80, min(80, (centerLatitude ?? fitted.latitude) + value.translation.height / geometry.size.height * 180 / (zoom ?? fitted.zoom)))
            })
            .overlay(alignment: .topTrailing) {
                Button {
                    zoom = nil; centerLatitude = nil; centerLongitude = nil
                } label: { Image(systemName: "scope") }
                    .buttonStyle(.bordered).padding(8).accessibilityLabel("Fit selected pass and observing location")
            }
            .accessibilityLabel("Offline ground track map for the selected satellite pass, with your observing location, start, highest point, end and selected satellite position.")
        }
    }
}
