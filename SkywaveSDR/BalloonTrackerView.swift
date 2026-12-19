import AppKit
import Charts
import MapKit
import SwiftUI
import UniformTypeIdentifiers

struct BalloonTrackerView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @State private var receiverChoice = ServiceReceiverChoice()
    @State private var antenna = ReceiverAntenna.a
    @ObservedObject var session: RadioSession
    @StateObject private var receiver: BalloonReceiver

    init(session: RadioSession, receiver: BalloonReceiver? = nil) {
        self.session = session
        _receiver = StateObject(wrappedValue: receiver ?? BalloonReceiver())
    }

    @AppStorage("SkywaveBalloonFrequency") private var frequency = "403.000"
    @AppStorage("SkywaveBalloonDecoderFolder") private var decoderFolder = ""
    @State private var landingAltitude = ""
    @State private var selected: BalloonTelemetry.TrackID?
    @State private var camera: MapCameraPosition = .automatic
    @State private var guideExpanded = false
    @State private var importing = false

    private var tools: BalloonDecoderTools? { BalloonDecoderTools.locate(preferred: decoderFolder) }
    private var device: RadioDevice? {
        session.receiverForExternalReception("Weather Balloon Tracker", requestedID: receiverChoice.requestedID, compatible: compatible)
    }

    private func compatible(_ device: RadioDevice) -> Bool {
        device.family == .sdrplay || tools?.tuner != nil
    }
    private var tunedHz: UInt32? {
        let trimmed = frequency.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let mhz = Double(trimmed), (400.15...406).contains(mhz) else { return nil }
        return UInt32((mhz * 1e6).rounded())
    }
    private var orderedTracks: [BalloonTrack] {
        receiver.tracks.values.sorted { $0.latest.time > $1.latest.time }
    }
    private var track: BalloonTrack? {
        if let selected, let track = receiver.tracks[selected] { return track }
        if receiver.busy, let live = orderedTracks.first(where: { $0.id.source == .live }) { return live }
        return orderedTracks.first
    }
    private var projection: BalloonTrack.Projection? {
        guard let height = Double(landingAltitude), (-100...5_000).contains(height) else { return nil }
        return track?.projectedPosition(at: height)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 10 : 12) {
            header
            VStack(alignment: .leading, spacing: studio ? 8 : 12) {
                HStack(spacing: 14) {
                    let assigned = session.externalReceiver(for: "Weather Balloon Tracker")
                    ServiceReceiverPicker(session: session, choice: $receiverChoice, assigned: assigned, compatible: compatible)
                    if receiverChoice.showsSDRplayInput(in: session, assigned: assigned, candidate: device) {
                        SDRplayAntennaPicker(antenna: $antenna).disabled(receiver.busy)
                    }
                }
                controls
                guide
            }
            .studioToolPanel(studio)
            if let track {
                HSplitView {
                    flightMap(track)
                        .frame(minWidth: 410)
                        .padding(.trailing, studio ? 10 : 0)
                    BalloonFlightProfile(track: track).frame(minWidth: 300, idealWidth: 390)
                }
            } else {
                ContentUnavailableView("No Balloon Track", systemImage: "balloon",
                                       description: Text("Start listening on a nearby launch frequency, import a saved log, or load the sample flight."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .studioToolPanel(studio)
            }
        }
        .padding(studio ? 16 : 18)
        .frame(minWidth: 800, minHeight: 625)
        .onAppear { antenna = session.selectedAntenna == .highZ ? .a : session.selectedAntenna }
        .onDisappear { receiver.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            receiver.stopForApplicationTermination()
        }
        .onChange(of: selected) { _, _ in camera = .automatic }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .json, .data]) { result in
            switch result {
            case .success(let url):
                Task { await receiver.importLog(url) }
            case .failure(let error):
                receiver.show(error.localizedDescription, failed: true)
            }
        }
        .studioToolWindow()
    }

    private var header: some View {
        HStack(alignment: .top) {
            if studio {
                StudioMapTitle(title: "Weather Balloon Tracker", symbol: "balloon.fill",
                               subtitle: "Vaisala RS41 · Position and atmospheric measurements",
                               status: receiver.busy ? "Tracking" : "Standby", active: receiver.busy)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Weather Balloon Tracker", systemImage: "balloon.fill").font(.title2.bold())
                    Text("Vaisala RS41 · Position and atmospheric measurements")
                        .foregroundStyle(.secondary).font(.callout)
                }
            }
            Spacer()
            Menu("Try It") {
                Button("Load Sample Flight") {
                    receiver.loadSample()
                    selected = orderedTracks.first { $0.id.source == .sample }?.id
                }
                Button("Import RS41 Log…") { importing = true }
            }
            .fixedSize()
            .disabled(receiver.busy)
            Button(receiver.busy ? "Stop Tracking" : "Start Tracking",
                   systemImage: receiver.busy ? "stop.fill" : "dot.radiowaves.left.and.right") {
                if receiver.busy { receiver.stop() }
                else if let tunedHz, let tools, let device {
                    let input = antenna
                    receiverChoice.run(on: device, session: session) { id in
                        selected = nil
                        camera = .automatic
                        receiver.start(frequency: tunedHz, tools: tools, session: session, receiverID: id, antenna: input)
                    }
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!receiver.busy && (tunedHz == nil || tools == nil || device == nil))
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 9) {
                TextField("Frequency", text: $frequency)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 100)
                    .disabled(receiver.busy)
                    .accessibilityLabel("Balloon frequency in MHz")
                Text("MHz").foregroundStyle(.secondary)
                Spacer()
                if tools == nil {
                    Text("RS41 decoder unavailable").foregroundStyle(.orange)
                }
                Button("Choose Decoder…", action: chooseDecoder).disabled(receiver.busy)
            }
            Text(tunedHz == nil ? "Enter a frequency between 400.150 and 406.000 MHz." : receiver.status)
                .font(.callout)
                .foregroundStyle(receiver.failed || tunedHz == nil ? Color.orange : .secondary)
        }
    }

    private var guide: some View {
        DisclosureGroup(isExpanded: $guideExpanded) {
            VStack(alignment: .leading, spacing: 7) {
                Text("Use a vertically mounted antenna that covers about 403 MHz. A quarter-wave whip is about 19 cm (7.3 in). A clear view of the sky helps as the balloon rises.")
                Text("Tune to the assigned frequency of a nearby RS41 launch. The tracker listens on one frequency. Temperature, humidity, and pressure appear as the received frames provide them.")
                    .foregroundStyle(.secondary)
                Link("National Weather Service radiosonde information", destination: URL(string: "https://www.weather.gov/upperair/factsheet")!)
            }
            .font(.callout).padding(.top, 8)
        } label: {
            Label("Antenna and reception guide", systemImage: "antenna.radiowaves.left.and.right")
                .font(.subheadline.weight(.semibold))
        }
        .padding(studio ? 0 : 9)
        .background {
            if !studio { RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.25)) }
        }
    }

    private func flightMap(_ track: BalloonTrack) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Flight", selection: Binding(get: { self.track?.id }, set: { selected = $0 })) {
                    ForEach(orderedTracks) { item in
                        Text("\(item.id.serial) · \(item.id.source.rawValue)").tag(Optional(item.id))
                    }
                }
                .fixedSize(horizontal: !studio, vertical: true)
                Spacer()
                Button("Fit Flight", systemImage: "arrow.up.left.and.arrow.down.right") { camera = .automatic }
            }
            Map(position: $camera) {
                if track.points.count > 1 {
                    MapPolyline(coordinates: track.points.map(\.coordinate)).stroke(.cyan, lineWidth: 3)
                }
                Marker(track.id.serial, systemImage: "balloon.fill", coordinate: track.latest.coordinate)
                    .tint(.cyan)
                if let projection {
                    let estimate = CLLocationCoordinate2D(latitude: projection.latitude, longitude: projection.longitude)
                    MapPolyline(coordinates: [track.latest.coordinate, estimate])
                        .stroke(.orange, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    Marker("Estimated position", systemImage: "mappin", coordinate: estimate).tint(.orange)
                }
            }
            .mapStyle(.standard(pointsOfInterest: .excludingAll))
            .mapControls { MapScaleView() }
            .clipShape(RoundedRectangle(cornerRadius: 9))
            .studioMapCanvas(studio)
            HStack {
                TextField("Target elevation", text: $landingAltitude, prompt: Text("Elevation (m)"))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 120)
                if let projection {
                    Text("Estimated in \(Int((projection.seconds / 60).rounded(.up))) min · constant-motion estimate")
                        .foregroundStyle(.orange)
                } else {
                    Text("Optional descent estimate at the entered elevation.")
                        .foregroundStyle(.secondary)
                }
            }.font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            .studioToolPanel(studio, padding: 8)
        }
    }

    private func chooseDecoder() {
        let panel = NSOpenPanel()
        panel.message = "Choose the folder containing fsk_demod and rs41mod."
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        guard ["fsk_demod", "rs41mod"].allSatisfy({
            FileManager.default.isExecutableFile(atPath: folder.appendingPathComponent($0).path)
        }) else {
            receiver.show("Choose a folder containing the two executable RS41 decoder tools.", failed: true)
            return
        }
        decoderFolder = folder.path
        receiver.show("Decoder folder selected.")
    }
}

struct BalloonFlightProfile: View {
    @Environment(\.studioMapDetail) private var studio
    let track: BalloonTrack

    var body: some View {
        let point = track.latest
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if studio {
                    HStack {
                        StudioSectionHeader(title: "Flight Profile", symbol: "chart.xyaxis.line")
                        Spacer()
                        Text(track.id.source.rawValue)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(StudioDeskColors.highlight)
                    }
                } else { Text("Flight Profile").font(.headline) }
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                    GridRow {
                        summary("Altitude", measurement(point.altitude, unit: "m", precision: 0))
                        summary("Vertical speed", measurement(point.verticalSpeed, unit: "m/s", precision: 1))
                    }
                    GridRow {
                        summary("Temperature", measurement(point.temperature, unit: "°C", precision: 1))
                        summary("Humidity", measurement(point.humidity, unit: "%", precision: 0))
                    }
                    GridRow {
                        summary("Pressure", measurement(point.pressure, unit: "hPa", precision: 1))
                        summary("GPS satellites", point.satellites.map { $0.formatted() } ?? "—")
                    }
                    GridRow {
                        summary("Ground speed", measurement(point.horizontalSpeed, unit: "m/s", precision: 1))
                        summary("Course", measurement(point.heading, unit: "°", precision: 0))
                    }
                }
                .studioToolPanel(studio)
                Text("Latest point \(point.time.formatted(date: .abbreviated, time: .standard))")
                    .font(.caption).foregroundStyle(.secondary)
                profileChart("Temperature", unit: "°C", points: track.points, metric: \.temperature, color: .orange)
                profileChart("Humidity", unit: "%", points: track.points, metric: \.humidity, color: studio ? StudioDeskColors.highlight : .cyan)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
        }
    }

    private func profileChart(_ title: String, unit: String, points: [BalloonTelemetry],
                              metric: KeyPath<BalloonTelemetry, Double?>, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if studio {
                Label("\(title) by Altitude", systemImage: unit == "%" ? "humidity" : "thermometer.medium")
                    .font(.subheadline.weight(.semibold))
            } else { Text("\(title) by Altitude").font(.subheadline.weight(.semibold)) }
            if points.contains(where: { $0[keyPath: metric] != nil }) {
                Chart(points) { point in
                    if let value = point[keyPath: metric] {
                        PointMark(x: .value(title, value), y: .value("Altitude (km)", point.altitude / 1_000))
                            .foregroundStyle(color.opacity(0.65))
                            .symbolSize(12)
                    }
                }
                .chartXAxisLabel(unit)
                .chartYAxisLabel("km")
                .frame(height: 140)
            } else {
                Text("Waiting for \(title.lowercased()) measurements.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioToolPanel(studio)
    }

    private func summary(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(studio ? .headline.monospacedDigit() : .callout.monospacedDigit().bold())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func measurement(_ value: Double?, unit: String, precision: Int) -> String {
        guard let value else { return "—" }
        return value.formatted(.number.precision(.fractionLength(precision))) + " " + unit
    }
}

private extension BalloonTelemetry {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}
