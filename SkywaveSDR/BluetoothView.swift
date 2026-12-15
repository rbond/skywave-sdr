import Charts
import Combine
import SwiftUI

struct BluetoothView: View {
    @StateObject private var monitor = BluetoothMonitor()
    @StateObject private var reader = BluetoothReader()
    @State private var selection: UUID?
    @State private var query = ""
    @State private var sort = [KeyPathComparator(\NearbyBluetoothDevice.signalOrder, order: .reverse)]

    private var strongest: [NearbyBluetoothDevice] {
        Array(monitor.devices.values.filter { $0.signal != nil }.sorted {
            $0.signalOrder == $1.signalOrder ? $0.id.uuidString < $1.id.uuidString : $0.signalOrder > $1.signalOrder
        }.prefix(6))
    }

    private var selected: NearbyBluetoothDevice? {
        selection.flatMap { monitor.devices[$0] } ?? strongest.first
    }

    private var matches: [NearbyBluetoothDevice] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return monitor.devices.values.filter {
            text.isEmpty || $0.label.localizedCaseInsensitiveContains(text) ||
                $0.serviceLabels.localizedCaseInsensitiveContains(text)
        }.sorted(using: sort)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header.id("top")
                    if let device = reader.device {
                        BluetoothReaderPanel(reader: reader, device: device)
                    } else if let message = reader.message {
                        Label(message, systemImage: "info.circle").foregroundStyle(.secondary)
                    }
                    nearbyTable
                    // The strongest device is only a chart fallback. Never use it as a connection target.
                    if let selection, let device = monitor.devices[selection] {
                        BluetoothDevicePreview(device: device, canConnect: reader.device == nil) {
                            reader.connect(device)
                            proxy.scrollTo("top", anchor: .top)
                        }
                        .id(selection)
                    }
                    HStack(alignment: .top, spacing: 14) {
                        strongestChart.frame(maxWidth: .infinity)
                        historyChart.frame(maxWidth: .infinity)
                    }
                    pairedDevices
                    AntennaGuideView(topic: .bluetooth)
                }
                .padding(22)
            }
        }
        .frame(minWidth: 940, minHeight: 640)
        .onChange(of: query) { selection = nil }
        .task {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                monitor.tick()
                reader.tick()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: RadioRegistry.changed).receive(on: RunLoop.main)) { _ in
            reader.checkRadioOwnership()
        }
        .onDisappear {
            reader.disconnect()
            monitor.close()
            selection = nil
            query = ""
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 23, weight: .semibold))
                .foregroundStyle(.purple)
                .frame(width: 46, height: 46)
                .background(.purple.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("Bluetooth").font(.title.bold())
                Text(monitor.status).foregroundStyle(.secondary)
            }
            Spacer()
            if monitor.scanning || monitor.preparing { ProgressView().controlSize(.small) }
            Button(monitor.scanning ? "Stop Scan" : "Scan Nearby",
                   systemImage: monitor.scanning ? "stop.circle" : "dot.radiowaves.left.and.right") {
                if monitor.scanning { monitor.stop() }
                else { selection = nil; monitor.start() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(monitor.preparing)
        }
    }

    private var pairedDevices: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Paired with This Mac", systemImage: "link").font(.headline)
                Spacer()
                if !monitor.paired.isEmpty {
                    Text("\(monitor.paired.filter(\.connected).count) connected")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if monitor.paired.isEmpty {
                Text("Paired devices appear here when macOS makes them available.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), alignment: .leading)], spacing: 8) {
                    ForEach(monitor.paired) { device in
                        HStack(spacing: 6) {
                            Image(systemName: device.connected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(device.connected ? Color.green : Color.secondary)
                            Text(device.name).lineLimit(1)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(device.name), \(device.connected ? "connected" : "paired")")
                    }
                }
            }
        }
        .padding(14)
        .background(.purple.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
    }

    private var strongestChart: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Strongest Nearby Signals").font(.headline)
            if strongest.isEmpty {
                placeholder("Scan to discover nearby Bluetooth LE devices.")
            } else {
                Chart(Array(strongest.enumerated()), id: \.element.id) { index, device in
                    if let signal = device.signal {
                        BarMark(xStart: .value("Floor", -127), xEnd: .value("RSSI", signal),
                                y: .value("Device", "\(index + 1) · \(device.label.prefix(22))"))
                            .foregroundStyle(selected?.id == device.id ? Color.orange : Color.purple.opacity(0.8))
                            .accessibilityValue("\(signal) dBm")
                    }
                }
                .chartXScale(domain: -127...20)
                .chartXAxisLabel("Signal (dBm)")
                .frame(height: 150)
            }
            Text("Latest reading for each device during this scan.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(13)
        .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 12))
    }

    private var historyChart: some View {
        let readings = selected?.history.filter { monitor.now.timeIntervalSince($0.time) < 60 } ?? []
        let newest = max(monitor.now, readings.last?.time ?? monitor.now)
        return VStack(alignment: .leading, spacing: 8) {
            Text("Signal History").font(.headline)
            if readings.isEmpty {
                placeholder("Waiting for signal readings.")
            } else {
                Chart(readings) { reading in
                    LineMark(x: .value("Time", reading.time), y: .value("Signal", reading.signal))
                        .foregroundStyle(.purple)
                    PointMark(x: .value("Time", reading.time), y: .value("Signal", reading.signal))
                        .foregroundStyle(.purple).symbolSize(12)
                }
                .chartXScale(domain: newest.addingTimeInterval(-60)...newest)
                .chartYScale(domain: -127...20)
                .chartYAxisLabel("dBm")
                .frame(height: 150)
            }
            Text("\(selected?.label ?? "Select a device") · Last 60 seconds")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(13)
        .background(.quaternary.opacity(0.22), in: RoundedRectangle(cornerRadius: 12))
    }

    private var nearbyTable: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Nearby Bluetooth LE").font(.headline)
                Text("\(monitor.devices.count) seen this scan").font(.caption).foregroundStyle(.secondary)
                Spacer()
                TextField("Filter by name or service, e.g. 180D", text: $query)
                    .textFieldStyle(.roundedBorder).frame(width: 255)
                    .accessibilityLabel("Filter Bluetooth devices")
                if !query.isEmpty {
                    Button("Clear filter", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                }
            }
            if monitor.devices.isEmpty {
                Text("For live heart rate, enable broadcasting on your watch, scan and select its Heart Rate (180D) row.")
                    .foregroundStyle(.secondary).frame(minHeight: 48)
            } else {
                Table(matches, selection: $selection, sortOrder: $sort) {
                    TableColumn("Device", value: \.label) { device in
                        HStack(spacing: 5) {
                            if device.advertisesHeartRate {
                                Image(systemName: "heart.fill").foregroundStyle(.pink).accessibilityLabel("Heart Rate")
                            }
                            Text(device.label).lineLimit(1)
                        }
                    }
                    TableColumn("Signal", value: \.signalOrder) { device in
                        Text(device.signal.map { "\($0) dBm" } ?? "—").monospacedDigit()
                    }.width(min: 68, ideal: 80)
                    TableColumn("Advertising", value: \.connectableLabel).width(min: 95, ideal: 105)
                    TableColumn("Last Seen", value: \.lastSeen) { device in
                        Text(device.lastSeen.formatted(date: .omitted, time: .standard)).monospacedDigit()
                    }.width(min: 85, ideal: 105)
                    TableColumn("Advertised Services") { device in
                        Text(device.services.isEmpty ? "—" : device.serviceLabels)
                            .lineLimit(1)
                            .help(device.serviceLabels)
                    }
                }
                .frame(height: 228)
                .overlay {
                    if matches.isEmpty { Text("No devices match this filter.").foregroundStyle(.secondary) }
                }
                if selection == nil {
                    Text("Select a device to inspect its advertisement or connect. A heart marks devices advertising Heart Rate (180D).")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func placeholder(_ text: String) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity).frame(height: 150)
    }
}
