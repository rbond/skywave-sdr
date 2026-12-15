import Charts
import SwiftUI

private func bluetoothByteCount(_ count: Int) -> String {
    count == 1 ? "1 byte" : "\(count) bytes"
}

struct BluetoothDevicePreview: View {
    let device: NearbyBluetoothDevice
    let canConnect: Bool
    let connect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(device.label).font(.headline).lineLimit(1)
                    Text(device.services.isEmpty ? "No advertised services" : device.serviceLabels)
                        .foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                if device.connectable == false {
                    Label("Broadcast only", systemImage: "dot.radiowaves.left.and.right")
                } else if canConnect {
                    Button(device.advertisesHeartRate ? "Connect & Read Heart Rate" : "Connect & Inspect",
                           systemImage: device.advertisesHeartRate ? "heart.fill" : "link", action: connect)
                        .buttonStyle(.borderedProminent)
                }
            }
            if device.manufacturerData != nil || !device.serviceData.isEmpty {
                DisclosureGroup("Advertisement payloads") {
                    VStack(alignment: .leading, spacing: 6) {
                        if let bytes = device.manufacturerData {
                            payload("Manufacturer", bytes)
                        }
                        ForEach(device.serviceData.keys.sorted(), id: \.self) { id in
                            if let bytes = device.serviceData[id] { payload("Service \(id)", bytes) }
                        }
                    }
                    .padding(.top, 4)
                }
            }
            if canConnect && device.connectable != false {
                Text("Connect only to a device you have permission to use. Protected values may prompt macOS to pair.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(.purple.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    private func payload(_ label: String, _ data: Data) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("\(label) · \(bluetoothByteCount(data.count))").font(.caption).foregroundStyle(.secondary)
            Text(data.isEmpty ? "Empty value" : BluetoothValueDecoder.hex(data))
                .font(.body.monospaced()).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct BluetoothReaderPanel: View {
    @ObservedObject var reader: BluetoothReader
    let device: NearbyBluetoothDevice

    private var status: String {
        switch reader.phase {
        case .idle: "Disconnected"
        case .connecting: "Connecting…"
        case .discovering: "Finding services…"
        case .ready: reader.services.count == 1 ? "Connected · 1 service" : "Connected · \(reader.services.count) services"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if reader.phase == .ready {
                    Image(systemName: "link.circle.fill").font(.title2).foregroundStyle(.green)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(device.label).font(.title3.bold()).lineLimit(1)
                Text(status).foregroundStyle(.secondary)
                Spacer()
                Button(reader.phase == .ready ? "Disconnect" : "Cancel") { reader.disconnect() }
            }
            if let message = reader.message {
                Label(message, systemImage: "info.circle").foregroundStyle(.secondary)
            }
            if let item = reader.heartMeasurement {
                BluetoothHeartRateChart(state: reader.values[item.id] ?? BluetoothValueState())
            }
            if reader.phase == .ready {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(reader.services) { service in
                        Divider()
                        BluetoothServiceSection(reader: reader, service: service)
                    }
                }
                Text("Read a value once or subscribe to updates. Readings stay on this Mac and clear when you disconnect.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.24), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct BluetoothServiceSection: View {
    @ObservedObject var reader: BluetoothReader
    let service: BluetoothService
    @State private var expanded: Bool

    init(reader: BluetoothReader, service: BluetoothService) {
        self.reader = reader
        self.service = service
        _expanded = State(initialValue: ["180D", "180F"].contains(service.uuid) || reader.services.count == 1)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(service.characteristics) { item in
                    characteristic(item, state: reader.values[item.id] ?? BluetoothValueState())
                }
            }
            .padding(.leading, 14).padding(.vertical, 6)
        } label: {
            HStack {
                Text(BluetoothValueDecoder.serviceName(service.uuid) ?? "Service").font(.headline)
                Text(service.uuid).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                Spacer()
                let count = service.characteristics.filter { reader.values[$0.id]?.subscribed == true }.count
                if count > 0 {
                    Label("\(count) subscribed", systemImage: "waveform").font(.caption).foregroundStyle(.tint)
                }
            }
        }
    }

    private func characteristic(_ item: BluetoothCharacteristic, state: BluetoothValueState) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                if let name = BluetoothValueDecoder.characteristicName(item.uuid) { Text(name) }
                Text(item.uuid).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                Spacer()
                if state.pending != nil { ProgressView().controlSize(.small) }
                if item.readable {
                    Button("Read") { reader.read(item.id) }
                        .disabled(state.subscribed)
                        .help(state.subscribed ? "Unsubscribe before a one-time read." : "Request the current value.")
                }
                if item.subscribable {
                    Button(state.subscribed ? "Unsubscribe" : "Subscribe") {
                        reader.subscribe(!state.subscribed, to: item.id)
                    }
                }
                if !item.readable && !item.subscribable {
                    Text("No read or updates").font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(state.pending != nil)
            if let error = state.error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if let bytes = state.data, let decoded = state.decoded, let timestamp = state.timestamp {
                let raw = BluetoothValueDecoder.hex(bytes)
                VStack(alignment: .leading, spacing: 3) {
                    if decoded.summary != raw {
                        Text(decoded.summary).font(.body.weight(.medium)).textSelection(.enabled)
                    }
                    if !bytes.isEmpty {
                        Text(raw).font(.callout.monospaced()).textSelection(.enabled)
                    }
                    Text("Last value at \(timestamp.formatted(date: .omitted, time: .standard)) · \(bluetoothByteCount(bytes.count)) · \(state.count) received")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else if state.subscribed {
                Text("Waiting for the first value…").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct BluetoothHeartRateChart: View {
    let state: BluetoothValueState

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let now = max(context.date, state.timestamp ?? .distantPast)
            let start = now.addingTimeInterval(-BluetoothValueState.historyDuration)
            let samples = state.pulses.filter { $0.time >= start }
            let live = state.liveHeartRate(at: now)
            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 5) {
                    Label("Heart Rate", systemImage: "heart.fill").foregroundStyle(.pink).font(.headline)
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(live.map { String($0.bpm) } ?? "—")
                            .font(.system(size: 38, weight: .semibold, design: .rounded)).monospacedDigit()
                        Text("bpm").foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    Text(status(live)).font(.callout).foregroundStyle(.secondary)
                }
                .frame(width: 168, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    if samples.isEmpty {
                        Text(state.pulses.isEmpty ? "The graph starts with the first measurement." : "No measurements in the last two minutes.")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .foregroundStyle(.secondary)
                    } else {
                        plot(samples, start: start, now: now)
                    }
                    Text("Last 2 minutes").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(height: 116)
            .padding(14)
            .background(.pink.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private func status(_ live: BluetoothHeartRate?) -> String {
        if state.pending != nil { return "Updating subscription…" }
        if state.error != nil { return "Update failed" }
        if !state.subscribed { return "Not subscribed" }
        if state.timestamp == nil { return "Waiting for device…" }
        if state.decoded?.heartRate == nil { return "Invalid measurement" }
        guard let live else { return "No recent readings" }
        return live.contactDetected == false ? "Poor or no contact" : "Live"
    }

    private func plot(_ samples: [BluetoothPulse], start: Date, now: Date) -> some View {
        let rates = samples.map(\.bpm)
        let low = max(0, (rates.min() ?? 0) - 5)
        let high = (rates.max() ?? 0) + 5
        return Chart(samples) { sample in
            LineMark(x: .value("Time", sample.time), y: .value("BPM", sample.bpm),
                     series: .value("Segment", sample.segment))
                .foregroundStyle(.pink)
            if sample.id == samples.last?.id {
                PointMark(x: .value("Time", sample.time), y: .value("BPM", sample.bpm))
                    .foregroundStyle(.pink).symbolSize(32)
            }
        }
        .chartXScale(domain: start...now)
        .chartYScale(domain: low...high)
        .chartXAxis {
            AxisMarks(values: .stride(by: .second, count: 30)) {
                AxisGridLine()
                AxisValueLabel(format: .dateTime.hour().minute().second())
            }
        }
        .accessibilityLabel("Heart rate over the last two minutes")
    }
}
