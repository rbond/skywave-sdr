import Charts
import SwiftUI

// Keep the adapter and location manager outside the presentation contract.
@MainActor protocol WiFiMonitoring: ObservableObject {
    var link: WiFiLink? { get }
    var history: [WiFiSample] { get }
    var networks: [WiFiAccessPoint] { get }
    var scanning: Bool { get }
    var scanError: String? { get }
    var scannedAt: Date? { get }
    var awaitingPermission: Bool { get }
    var hasLocationAccess: Bool { get }
    func sampleWhileVisible() async
    func scanNearby()
    func stopScan()
}

extension WiFiMonitor: WiFiMonitoring {}

struct WiFiView<Monitor: WiFiMonitoring>: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @StateObject private var monitor: Monitor
    @State private var band: WiFiBand = .two
    @State private var sort = [KeyPathComparator(\WiFiAccessPoint.signal, order: .reverse)]
    @State private var selection: WiFiAccessPoint.ID?

    init() where Monitor == WiFiMonitor {
        _monitor = StateObject(wrappedValue: WiFiMonitor())
    }

    init(monitor: Monitor, selected: WiFiAccessPoint? = nil) {
        _monitor = StateObject(wrappedValue: monitor)
        _selection = State(initialValue: selected?.id)
        _band = State(initialValue: selected?.channel.band ?? .two)
    }

    private var plotted: [WiFiAccessPoint] {
        monitor.networks.filter { $0.channel.band == band && $0.channel.number != nil }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: studio ? 10 : 16) {
                header.studioToolPanel(studio)
                AntennaGuideView(topic: .wifi)
                connection
                HStack(alignment: .top, spacing: studio ? 10 : 14) {
                    channelChart.frame(maxWidth: .infinity)
                    historyChart.frame(maxWidth: .infinity)
                }
                networkTable.studioToolPanel(studio, padding: 12)
            }
            .padding(studio ? 14 : 22)
        }
        .frame(minWidth: 940, minHeight: 640)
        .task { await monitor.sampleWhileVisible() }
        .onDisappear { monitor.stopScan() }
        .onChange(of: monitor.scannedAt) {
            selection = nil
            let available = Set(monitor.networks.map(\.channel.band))
            if !available.contains(band), let first = WiFiBand.allCases.first(where: { $0 != .unknown && available.contains($0) }) {
                band = first
            }
        }
        .studioToolWindow()
    }

    private var header: some View {
        HStack(spacing: 12) {
            if studio {
                StudioToolHeading(title: "Wi-Fi", symbol: "wifi", subtitle: "Channel explorer · Mac Wi-Fi adapter")
            } else {
                Image(systemName: "wifi")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.cyan)
                    .frame(width: 46, height: 46)
                    .background(.cyan.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Wi-Fi").font(.title.bold())
                    Text("Channel explorer · Mac Wi-Fi adapter").foregroundStyle(.secondary)
                }
            }
            Spacer()
            if monitor.scanning { ProgressView().controlSize(.small) }
            Button(monitor.awaitingPermission ? "Waiting for Permission…" : monitor.scanning ? "Scanning…" : "Scan Nearby", systemImage: "dot.radiowaves.left.and.right") {
                monitor.scanNearby()
            }
            .buttonStyle(.borderedProminent)
            .tint(studio ? StudioDeskColors.accent : nil)
            .disabled(monitor.scanning || monitor.awaitingPermission)
        }
    }

    private var connection: some View {
        let link = monitor.link
        let connected = link?.connected == true
        let status = connected ? "Connected" : link?.powerOn == false ? "Wi-Fi off" : "No active connection"
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Current Connection", systemImage: "link").font(.headline)
                Spacer()
                if studio {
                    StudioStatus(label: status, color: connected ? .green : .secondary)
                } else {
                    Text(status).font(.caption.weight(.medium))
                        .foregroundStyle(connected ? Color.green : Color.secondary)
                }
            }
            Text(connected ? link?.name ?? "Network name unavailable" : "Join a Wi-Fi network to see live link stats.")
                .font(.title2.weight(.semibold)).lineLimit(1)
            HStack(spacing: studio ? 8 : 12) {
                metric("Channel", connected ? channelLabel(link?.channel) : "—")
                metric("Width", connected ? link?.channel.widthLabel ?? "—" : "—")
                metric("Signal", dBm(connected ? link?.signal : nil))
                metric("Noise", dBm(connected ? link?.noise : nil))
                metric("Signal to noise", connected ? link?.snr.map { "\($0) dB" } ?? "—" : "—")
                metric("Link rate", connected ? link?.rate.map { String(format: "%.0f Mb/s", $0) } ?? "—" : "—")
            }
        }
        .padding(studio ? 12 : 15)
        .background(Color.cyan.opacity(studio ? 0 : 0.07), in: RoundedRectangle(cornerRadius: 12))
        .studioToolPanel(studio, padding: 0)
    }

    private var channelChart: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                if studio { StudioSectionHeader(title: "Channel Map", symbol: "chart.bar.xaxis") }
                else { Text("Channel Map").font(.headline) }
                Spacer()
                Picker("Band", selection: $band) {
                    ForEach(WiFiBand.allCases.filter { $0 != .unknown }) { band in
                        Text(band.rawValue).tag(band)
                    }
                }
                .labelsHidden()
                .accessibilityLabel("Wi-Fi band")
                .pickerStyle(.segmented)
                .frame(width: 180)
            }
            if plotted.isEmpty {
                chartPlaceholder(monitor.scannedAt == nil ? "Scan to see nearby access points." : "No access points detected on \(band.rawValue).")
            } else {
                Chart(plotted) { accessPoint in
                    if let channel = accessPoint.channel.number {
                        PointMark(x: .value("Primary channel", channel), y: .value("Signal", accessPoint.signal))
                            .symbolSize(selection == accessPoint.id ? 120 : 45)
                            .foregroundStyle(selection == accessPoint.id ? Color.orange : signalColor.opacity(0.8))
                            .accessibilityLabel(accessPoint.displayName)
                            .accessibilityValue("Channel \(channel), \(accessPoint.signal) dBm")
                    }
                }
                .chartXScale(domain: band.chartRange)
                .chartYScale(domain: signalRange(plotted.map(\.signal)))
                .chartXAxisLabel("Primary channel")
                .chartYAxisLabel("dBm")
                .frame(height: 148)
            }
            Text("Each dot is an access point from the last scan.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(13)
        .studioInsetBackground(studio, opacity: 0.22, radius: 12)
    }

    private var historyChart: some View {
        VStack(alignment: .leading, spacing: 9) {
            if studio { StudioSectionHeader(title: "Connection History", symbol: "waveform.path.ecg").frame(height: 24) }
            else { Text("Connection History").font(.headline).frame(height: 24, alignment: .leading) }
            if monitor.history.isEmpty {
                chartPlaceholder("Waiting for a connected Wi-Fi link.")
            } else {
                Chart {
                    ForEach(monitor.history) { sample in
                        LineMark(x: .value("Time", sample.time), y: .value("dBm", sample.signal))
                            .foregroundStyle(by: .value("Reading", "Signal"))
                        if let noise = sample.noise {
                            LineMark(x: .value("Time", sample.time), y: .value("dBm", noise))
                                .foregroundStyle(by: .value("Reading", "Noise"))
                        }
                    }
                }
                .chartForegroundStyleScale(["Signal": signalColor, "Noise": Color.orange])
                .chartYScale(domain: signalRange(monitor.history.flatMap { [$0.signal, $0.noise].compactMap { $0 } }))
                .chartXScale(domain: historyRange)
                .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { AxisGridLine(); AxisTick(); AxisValueLabel(format: .dateTime.hour().minute().second()) } }
                .chartYAxisLabel("dBm")
                .frame(height: 148)
            }
            Text("Live readings · last 90 seconds")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(13)
        .studioInsetBackground(studio, opacity: 0.22, radius: 12)
    }

    private var networkTable: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                if studio { StudioSectionHeader(title: "Nearby Networks", symbol: "wifi") }
                else { Text("Nearby Networks").font(.headline) }
                Spacer()
                if let time = monitor.scannedAt {
                    Text("\(monitor.networks.count) access points · \(time.formatted(date: .omitted, time: .standard))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error = monitor.scanError {
                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
            }
            if !monitor.hasLocationAccess {
                Text("macOS may hide network names and access point IDs. Allow Skywave in System Settings → Privacy & Security → Location Services for details.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if monitor.networks.isEmpty {
                Text(monitor.scannedAt == nil ? "Choose Scan Nearby to list access points." : "The Mac reported no access points with signal readings.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
            } else {
                Table(monitor.networks.sorted(using: sort), selection: $selection, sortOrder: $sort) {
                    TableColumn("Network", value: \.displayName) { point in
                        if let bssid = point.bssid, bssid == monitor.link?.bssid {
                            Label(point.displayName, systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        } else {
                            Text(point.displayName)
                        }
                    }
                    TableColumn("Band", value: \.bandLabel).width(min: 65, ideal: 75)
                    TableColumn("Channel", value: \.channelNumber) { point in
                        Text(point.channel.number.map { String($0) } ?? "—").monospacedDigit()
                    }.width(min: 55, ideal: 65)
                    TableColumn("Width", value: \.widthMHz) { point in
                        Text(point.channel.widthLabel).monospacedDigit()
                    }.width(min: 65, ideal: 78)
                    TableColumn("Signal", value: \.signal) { point in
                        Text(dBm(point.signal)).monospacedDigit()
                    }.width(min: 68, ideal: 80)
                    TableColumn("Noise") { point in
                        Text(dBm(point.noise)).monospacedDigit()
                    }.width(min: 68, ideal: 80)
                    TableColumn("Access Point ID") { point in
                        Text(point.bssid ?? "—").monospaced()
                    }.width(min: 127, ideal: 145)
                }
                .frame(height: 228)
                .studioDetailList(studio)
                .onChange(of: selection) {
                    guard let point = monitor.networks.first(where: { $0.id == selection }),
                          point.channel.band != .unknown else { return }
                    band = point.channel.band
                }
            }
        }
    }

    private var signalColor: Color { studio ? StudioDeskColors.highlight : .cyan }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.subheadline.weight(.semibold)).monospacedDigit().lineLimit(1)
                .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(studio ? 8 : 0)
        .background { if studio { RoundedRectangle(cornerRadius: 7).fill(StudioDeskColors.workArea) } }
    }

    private func chartPlaceholder(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity).frame(height: 148)
    }

    private func channelLabel(_ channel: WiFiChannel?) -> String {
        guard let channel, let number = channel.number else { return "—" }
        return "\(number) · \(channel.band.rawValue)"
    }

    private func dBm(_ value: Int?) -> String { value.map { "\($0) dBm" } ?? "—" }

    private func signalRange(_ values: [Int]) -> ClosedRange<Int> {
        min(-100, (values.min() ?? -100) - 3)...max(-25, (values.max() ?? -25) + 3)
    }

    private var historyRange: ClosedRange<Date> {
        let latest = monitor.history.last?.time ?? Date()
        return latest.addingTimeInterval(-90)...latest
    }
}
