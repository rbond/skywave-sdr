import AppKit
import Charts
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct WeatherSensorView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @State private var receiverChoice = ServiceReceiverChoice()
    @ObservedObject var session: RadioSession
    @StateObject private var receiver: WeatherSensorReceiver
    @AppStorage("weatherSensorDecoderPath") private var decoderPath = ""
    @State private var band: WeatherSensorBand = .uhf433
    @State private var antenna = ReceiverAntenna.a
    @State private var selection: WeatherSensorReading.Key?
    @State private var metric: WeatherSensorMetric = .temperature
    @State private var choosingFile = false
    @State private var importKind = ImportKind.log
    @State private var listeningTask: Task<Void, Never>?

    init(session: RadioSession, receiver: WeatherSensorReceiver? = nil) {
        self.session = session
        _receiver = StateObject(wrappedValue: receiver ?? WeatherSensorReceiver())
    }

    private var accent: Color { studio ? StudioDeskColors.highlight : .cyan }

    private enum ImportKind {
        case log, decoder
        var types: [UTType] { self == .log ? [.plainText, .json, .data] : [.item] }
    }

    private var decoder: URL? { WeatherSensorReceiver.executable(preferredPath: decoderPath) }
    private var device: RadioDevice? {
        session.receiverForExternalReception(WeatherSensorReceiver.receiverOwner, requestedID: receiverChoice.requestedID)
    }

    private var stations: [WeatherSensorSeries] {
        receiver.sensors.values.filter { $0.id.band == band }
            .sorted { $0.lastSeen > $1.lastSeen }
    }

    private var current: WeatherSensorSeries? {
        guard let selection, selection.band == band else { return stations.first }
        return receiver.sensors[selection] ?? stations.first
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: studio ? 12 : 16) {
                if studio {
                    StudioMapTitle(title: "Backyard Weather Sensors", symbol: "thermometer.medium",
                                   subtitle: "Direct reception · Temperature, humidity, rain and wind",
                                   status: receiver.listeningBand == nil ? "Standby" : "Listening",
                                   active: receiver.listeningBand != nil)
                } else { header }
                controls
                if let current {
                    TimelineView(.explicit(sensorStatusUpdates)) { timeline in
                        let now = max(timeline.date, .now)
                        HStack(alignment: .top, spacing: 14) {
                            sensorList(at: now)
                                .frame(width: 270)
                            readings(current, at: now)
                                .frame(maxWidth: .infinity)
                        }
                    }
                } else {
                    emptyState
                }
                guidance
            }
            .padding(studio ? 16 : 22)
        }
        .frame(minWidth: 820, minHeight: 610)
        .onAppear { antenna = session.selectedAntenna == .highZ ? .a : session.selectedAntenna }
        .onChange(of: band) { selection = nil }
        .onDisappear {
            listeningTask?.cancel()
            receiver.stop()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            listeningTask?.cancel()
            receiver.stopForApplicationTermination()
        }
        .fileImporter(isPresented: $choosingFile, allowedContentTypes: importKind.types) { result in
            switch result {
            case .success(let url):
                if importKind == .decoder {
                    let resolved = url.resolvingSymlinksInPath()
                    guard resolved.lastPathComponent == "rtl_433",
                          FileManager.default.isExecutableFile(atPath: resolved.path) else {
                        receiver.showError("Choose the rtl_433 executable.")
                        return
                    }
                    decoderPath = resolved.path
                } else {
                    let selectedBand = band
                    Task { await receiver.importLog(url, band: selectedBand) }
                }
            case .failure(let error):
                receiver.showError(error.localizedDescription)
            }
        }
        .studioToolWindow()
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "cloud.sun")
                .font(.system(size: 25, weight: .semibold))
                .foregroundStyle(.cyan)
                .frame(width: 48, height: 48)
                .background(.cyan.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Backyard Weather Sensors").font(.title.bold())
                Text("Direct reception · Temperature, humidity, rain, and more")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Group {
                    if studio {
                        StudioToolTabs("Sensor frequency", selection: $band, items: WeatherSensorBand.allCases,
                                       title: { $0.label }, symbol: { _ in "antenna.radiowaves.left.and.right" })
                            .frame(width: 315)
                    } else {
                        Picker("Sensor frequency", selection: $band) {
                            ForEach(WeatherSensorBand.allCases) { profile in
                                Text(profile.label).tag(profile)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 315)
                    }
                }
                .disabled(receiver.busy)
                Spacer()
                Menu("Data", systemImage: "tray") {
                    Button("Load Sample Readings", systemImage: "chart.xyaxis.line") {
                        selection = nil
                        receiver.loadSample(band: band)
                        selection = stations.first(where: { $0.id.source == .demo })?.id
                    }
                    Button("Import Sensor Log…", systemImage: "square.and.arrow.down") {
                        choose(.log)
                    }
                    Divider()
                    Button("Choose Decoder…", systemImage: "terminal") {
                        choose(.decoder)
                    }
                    if !decoderPath.isEmpty {
                        Button("Use Automatically Detected Decoder") { decoderPath = "" }
                    }
                    if let url = URL(string: "https://github.com/merbanan/rtl_433#installation") {
                        Link("rtl_433 Installation", destination: url)
                    }
                }
                .disabled(receiver.busy)
                if receiver.busy {
                    if session.externalReceiver(for: WeatherSensorReceiver.receiverOwner) != nil {
                        Button("Stop", systemImage: "stop.fill", action: receiver.stop)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                } else {
                    Button("Listen", systemImage: "dot.radiowaves.left.and.right") {
                        guard let decoder, let device else { return }
                        let selectedBand = band
                        let selectedAntenna = antenna
                        receiverChoice.run(on: device, session: session) { id in
                            selection = nil
                            listeningTask = Task {
                                await receiver.start(band: selectedBand, decoder: decoder, session: session,
                                                     receiverID: id, antenna: selectedAntenna)
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(decoder == nil || device == nil)
                }
            }
            HStack(spacing: 14) {
                let assigned = session.externalReceiver(for: WeatherSensorReceiver.receiverOwner)
                ServiceReceiverPicker(session: session, choice: $receiverChoice, assigned: assigned)
                if receiverChoice.showsSDRplayInput(in: session, assigned: assigned, candidate: device) {
                    SDRplayAntennaPicker(antenna: $antenna)
                        .pickerStyle(.menu)
                        .disabled(receiver.busy)
                }
            }
            if device == nil, !receiver.busy, let otherReceiver = session.externalReceiverReservations.first(where: { $0.name != WeatherSensorReceiver.receiverOwner })?.name {
                Label("\(otherReceiver) is using the USB receiver.", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
            } else if !receiver.busy, !receiver.problem, session.scanning, device == nil {
                Label("Choose an available receiver to listen for sensors.", systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            } else {
                Label(receiver.status, systemImage: receiver.problem ? "exclamationmark.circle" : "info.circle")
                    .foregroundStyle(receiver.problem ? .orange : .secondary)
            }
            if decoder == nil {
                Text("Live listening needs rtl_433. Choose it from the Data menu after installation. You can explore sample readings or import a JSON Lines sensor log now.")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .padding(studio ? 0 : 14)
        .background {
            if !studio { RoundedRectangle(cornerRadius: 12).fill(.cyan.opacity(0.08)) }
        }
        .studioToolPanel(studio)
    }

    private func choose(_ kind: ImportKind) {
        importKind = kind
        choosingFile = true
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "sensor")
                .font(.system(size: 35))
                .foregroundStyle(accent)
                .accessibilityHidden(true)
            Text("Waiting for weather readings").font(.title3.bold())
            Text("Match the frequency printed on your outdoor sensor or its manual. Some sensors report only every minute or when a reading changes.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 385)
        }
        .frame(maxWidth: .infinity, minHeight: 210)
        .padding(12)
        .studioInsetBackground(studio, opacity: 0.25, radius: 12)
    }

    private var sensorStatusUpdates: [Date] {
        let now = Date.now
        guard receiver.listeningBand == band else { return [now] }
        let expirations = stations.filter { $0.id.source == .live && $0.staleAt > now }.map(\.staleAt)
        return [now] + expirations.sorted()
    }

    private func sensorList(at now: Date) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if studio {
                StudioMapListHeader(title: "Sensors", count: stations.count, symbol: "sensor")
            } else {
                HStack {
                    Text("Sensors").font(.headline)
                    Spacer()
                    Text(stations.count.formatted()).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(stations) { station in
                        let status = station.receptionStatus(listeningOn: receiver.listeningBand, at: now)
                        Button {
                            selection = station.id
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(station.id.model).font(.callout.weight(.semibold)).lineLimit(1)
                                Text(identity(station))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Text(status.rawValue)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(status == .live ? Color.green : status == .stale ? .orange : .secondary)
                                    .help(status == .stale ? "No packets received for at least 10 minutes." : "")
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(9)
                            .background(current?.id == station.id ? accent.opacity(0.17) : .clear,
                                        in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(current?.id == station.id ? .isSelected : [])
                    }
                }
            }
            .frame(maxHeight: 310)
        }
        .padding(13)
        .studioInsetBackground(studio, opacity: 0.25, radius: 12)
    }

    private func readings(_ station: WeatherSensorSeries, at now: Date) -> some View {
        let status = station.receptionStatus(listeningOn: receiver.listeningBand, at: now)
        let available = WeatherSensorMetric.allCases.filter { station.history[$0] != nil }
        let activeMetric = available.contains(metric) ? metric : available[0]
        let points = station.history[activeMetric] ?? []
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(station.id.model).font(.headline)
                    Text("\(identity(station)) · \(status.rawValue)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(station.lastSeen.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) {
                ForEach(available) { field in
                    if let point = station.history[field]?.last {
                        Button {
                            metric = field
                        } label: {
                            metricTile(title: field.rawValue, value: field.formatted(point.value), symbol: field.symbol,
                                       highlighted: field == activeMetric)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(field == activeMetric ? .isSelected : [])
                        .accessibilityHint("Show history")
                    }
                }
                if let battery = station.battery {
                    metricTile(title: "Battery", value: battery == 0 ? "Low" : battery == 1 ? "OK" :
                        battery.formatted(.percent.precision(.fractionLength(0))),
                        symbol: battery == 0 ? "battery.0percent" : "battery.75percent", highlighted: false)
                }
            }
            history(points, metric: activeMetric)
        }
        .padding(13)
        .studioInsetBackground(studio, opacity: 0.25, radius: 12)
    }

    private func metricTile(title: String, value: String, symbol: String, highlighted: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(title, systemImage: symbol).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Text(value).font(.title3.weight(.semibold).monospacedDigit()).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9)
        .background(accent.opacity(highlighted ? 0.17 : 0.05), in: RoundedRectangle(cornerRadius: 8))
        .overlay {
            if studio && highlighted {
                RoundedRectangle(cornerRadius: 8).strokeBorder(accent.opacity(0.55)).allowsHitTesting(false)
            }
        }
    }

    private func history(_ points: [WeatherSensorSeries.Point], metric: WeatherSensorMetric) -> some View {
        let chart = Chart(points) { point in
            let time = PlottableValue.value("Time", point.time)
            let value = PlottableValue.value(metric.unit, metric.displayValue(point.value))
            if points.count > 1 {
                LineMark(x: time, y: value).foregroundStyle(accent)
            }
            if points.count == 1 || (metric == .temperature && point.id == points.last?.id) {
                PointMark(x: time, y: value).foregroundStyle(accent)
            }
        }
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
        .chartYAxisLabel(metric.unit)

        return VStack(alignment: .leading, spacing: 5) {
            if studio {
                StudioSectionHeader(title: "\(metric.rawValue) History", symbol: "chart.xyaxis.line")
            } else { Text("\(metric.rawValue) History").font(.subheadline.bold()) }
            Group {
                if metric == .temperature,
                   let low = points.lazy.map(\.value).min(), let high = points.lazy.map(\.value).max() {
                    let minimum = metric.displayValue(low)
                    let maximum = metric.displayValue(high)
                    let padding = max(0.5, (maximum - minimum) * 0.1)
                    chart.chartYScale(domain: (minimum - padding)...(maximum + padding))
                } else {
                    chart
                }
            }
            .frame(height: 170)
            Text("Latest \(points.count) readings · stored for this window session")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func identity(_ station: WeatherSensorSeries) -> String {
        "ID " + station.id.sensorID + (station.id.channel.map { " · Channel " + $0 } ?? "")
    }

    private var guidance: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                Text("Start with a vertical whip tuned for \(band.label). A quarter-wave element is about \(band.whip) and needs a ground plane. For better indoor reception, try a window nearer the sensor and keep the coax short.")
                Text("Match the exact sensor model and regional version. Examples include the AcuRite Iris 5-in-1 on 433 MHz and the Ambient Weather WS-2902 outdoor array on 915 MHz. Decoder support can vary by hardware revision.")
                Text("Skywave listens on one band at a time. The console’s Wi-Fi frequency may differ from the outdoor sensor’s radio frequency.")
            }
            .foregroundStyle(.secondary)
            .padding(.top, 7)
        } label: {
            Label("Antennas and Supported Sensors", systemImage: "antenna.radiowaves.left.and.right")
                .font(.headline)
        }
        .padding(13)
        .studioInsetBackground(studio, opacity: 0.25, radius: 12)
    }
}
