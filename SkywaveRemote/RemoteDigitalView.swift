import MapKit
import SwiftUI

struct RemoteDigitalView: View {
    @ObservedObject var client: RemoteClient
    var body: some View {
        Group {
            if !client.connected {
                ContentUnavailableView("Connect to your Mac", systemImage: "wifi",
                    description: Text("Choose Settings → Connect to Mac at the top right to start Digital Modes."))
            } else if !client.digitalSupported {
                ContentUnavailableView("Update Skywave on the Mac", systemImage: "desktopcomputer",
                    description: Text("This Mac version does not support remote Digital Modes."))
            } else {
                RemoteDigitalContent(model: client.digital, start: client.startDigital, stop: client.stopDigital)
            }
        }
        .onAppear { client.setDigitalVisible(true) }
        .onDisappear { client.setDigitalVisible(false) }
    }
}

struct RemoteDigitalContent: View {
    @ObservedObject var model: RemoteDigitalModel
    let start: (String?, RemoteDigitalMode, UInt32) -> Void
    let stop: () -> Void
    @State private var receiver = "auto"
    @State private var mode = RemoteDigitalMode.ft8
    @State private var frequency: UInt32 = 14_074_000
    @State private var camera = MapCameraPosition.automatic
    @State private var selected: String?
    @State private var showAllStations = false
    @State private var fittedMap = false
    private var stations: [RemoteDigitalDecode] {
        var seen = Set<String>()
        return (model.state?.decodes ?? []).filter { seen.insert($0.station ?? $0.message).inserted }
    }
    private var compatible: [RemoteDigitalReceiver] {
        (model.state?.receivers ?? []).filter { $0.available && ($0.minimum...$0.maximum).contains(frequency) }
    }
    private var canStart: Bool {
        model.state?.availableModes.contains(mode) == true && !compatible.isEmpty
            && (receiver == "auto" || compatible.contains { $0.id == receiver })
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let state = model.state {
                    controls(state)
                    RemoteDigitalSignalView(model: model.signal)
                    heard
                    map
                    Text("Decoding runs on the Mac. Changing tabs keeps the session running. Disconnecting stops a session started by this phone. Grid locations are approximate; keep the Mac’s clock accurate.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else { ProgressView("Loading Digital Modes…").frame(maxWidth: .infinity) }
            }.padding()
        }
        .onChange(of: mode) { old, next in
            if model.state?.running == true { return }
            let band = old.presets.first { $0.frequency == frequency }?.band
            frequency = next.presets.first { $0.band == band }?.frequency ?? next.defaultFrequency
        }
        .onChange(of: model.state?.sessionID) { _, _ in sync(); selected = nil; fittedMap = false; fitMap() }
        .onChange(of: stations.count) { _, _ in if !fittedMap { fitMap() } }
        .onChange(of: model.state?.receivers.map(\.id)) { _, ids in
            if receiver != "auto", ids?.contains(receiver) != true { receiver = "auto" }
        }
        .onAppear { sync(); fitMap() }
    }
    private func sync() {
        guard let state = model.state, state.running, let next = RemoteDigitalMode(rawValue: state.mode) else { return }
        mode = next; frequency = state.frequency; receiver = state.receiverID ?? "auto"
    }
    private func controls(_ state: RemoteDigitalState) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Receiver", selection: $receiver) {
                Text("Auto · free compatible SDR").tag("auto")
                ForEach(state.receivers) { device in
                    Text(device.available ? device.name : "\(device.name) · In use")
                        .tag(device.id).disabled(!device.available)
                }
            }.disabled(state.running || model.pending != nil)
            HStack {
                Picker("Mode", selection: $mode) {
                    ForEach(RemoteDigitalMode.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Band", selection: $frequency) {
                    ForEach(mode.presets) { Text($0.band).tag($0.frequency) }
                }
            }.disabled(state.running || model.pending != nil)
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(String(format: "%.6f MHz", Double(state.running ? state.frequency : frequency) / 1_000_000))
                        .font(.system(.title3, design: .monospaced).bold()).minimumScaleFactor(0.65).lineLimit(1)
                    Text(state.running ? "\(state.receiver) · \(state.mode) · USB" : "USB dial frequency").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(state.running ? "Stop decoding" : "Start decoding") {
                    if state.running { stop() } else { start(receiver == "auto" ? nil : receiver, mode, frequency) }
                }.buttonStyle(.borderedProminent)
                    .disabled(model.pending != nil || (state.running ? !state.canControl : !canStart))
            }
            Label(state.decoding ? "Decoding…" : state.receiving ? "Receiving" : state.running ? "Starting / reconnecting" : "Stopped",
                  systemImage: state.receiving ? "circle.fill" : "circle")
                .font(.caption).foregroundStyle(state.receiving ? .green : .secondary)
            Text(state.detail).font(.footnote).foregroundStyle(.secondary)
            if let result = model.result { Text(result).font(.footnote).foregroundStyle(.secondary) }
            if !state.running {
                if !state.availableModes.contains(mode) {
                    Text("Configure the WSJT-X decoder for \(mode.rawValue) in Digital Modes on the Mac.").font(.footnote).foregroundStyle(.orange)
                }
                if compatible.isEmpty { Text("No free receiver supports this band. Stop an existing session first.").font(.footnote).foregroundStyle(.orange) }
                ForEach(state.receivers.filter { !$0.available }) { receiver in
                    Text("\(receiver.name): \(receiver.detail)").font(.caption).foregroundStyle(.secondary)
                }
            } else if !state.canControl {
                Text("This session was started on the Mac or another phone. Stop it there to change its settings.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }
    private var heard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Stations heard").font(.headline)
            if stations.isEmpty { Text("Decoded stations appear after a complete UTC slot: 15 seconds for FT8, 7.5 seconds for FT4, or 2 minutes for WSPR.").font(.footnote).foregroundStyle(.secondary) }
            ForEach(stations.prefix(showAllStations ? 100 : 8)) { station in
                Button {
                    selected = station.id
                    if let lat = station.latitude, let lon = station.longitude {
                        camera = .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                            span: MKCoordinateSpan(latitudeDelta: 20, longitudeDelta: 30)))
                    }
                } label: {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(station.station ?? station.message).fontWeight(.semibold)
                            Text(station.message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            Text(station.time, style: .time).font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 3) {
                            Text("\(station.snr) dB").monospacedDigit()
                            Text("\(station.audioOffset) Hz").font(.caption).foregroundStyle(.secondary)
                            Text(station.grid ?? "No grid").font(.caption).foregroundStyle(.secondary)
                        }
                    }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(selected == station.id ? Color.cyan.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 8))
                }.buttonStyle(.plain)
                Divider()
            }
            if stations.count > 8 {
                Button(showAllStations ? "Show fewer stations" : "Show all \(min(100, stations.count)) stations") { showAllStations.toggle() }
                    .font(.footnote)
            }
        }
    }
    private var map: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text("Heard map").font(.headline); Spacer(); Button("Fit", action: fitMap).font(.caption) }
            Map(position: $camera, selection: $selected) {
                ForEach(stations.filter { $0.latitude != nil && $0.longitude != nil }) { station in
                    Marker(station.station ?? station.grid ?? "Station",
                        coordinate: CLLocationCoordinate2D(latitude: station.latitude!, longitude: station.longitude!))
                        .tint(selected == station.id ? .orange : .cyan).tag(station.id)
                }
            }.frame(height: 260).clipShape(RoundedRectangle(cornerRadius: 10))
            if let station = stations.first(where: { $0.id == selected }) {
                Text("\(station.station ?? station.message) · \(station.grid ?? "No decoded grid") · \(station.snr) dB").font(.caption)
            }
            Text("Positions use the centers of decoded Maidenhead grids. Stations without a grid remain in the heard list.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func fitMap() {
        let points = stations.compactMap { station -> CLLocationCoordinate2D? in
            guard let latitude = station.latitude, let longitude = station.longitude else { return nil }
            return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }
        guard let first = points.first else { return }
        let south = points.map(\.latitude).min()!, north = points.map(\.latitude).max()!
        let west = points.map(\.longitude).min()!, east = points.map(\.longitude).max()!
        camera = .region(MKCoordinateRegion(center: points.count == 1 ? first : CLLocationCoordinate2D(latitude: (south + north) / 2, longitude: (west + east) / 2),
            span: MKCoordinateSpan(latitudeDelta: min(160, max(15, (north - south) * 1.35)), longitudeDelta: min(350, max(20, (east - west) * 1.35)))))
        fittedMap = true
    }
}

private struct RemoteDigitalSignalView: View {
    @ObservedObject var model: RemoteDigitalSignalModel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack { Text("Audio spectrum").font(.headline); Spacer(); Text("0–3.2 kHz").font(.caption).foregroundStyle(.secondary) }
            if let frame = model.frame {
                RemoteSpectrumPlot(frame: RemoteSpectrumFrame(frequency: 1, mode: "Digital audio", sequence: 0,
                    lowerHz: 0, upperHz: 3_200, levels: frame.levels), audio: true).frame(height: 150)
            } else {
                ContentUnavailableView("Waiting for digital audio", systemImage: "waveform.path")
                    .frame(height: 150)
            }
            axis
            HStack { Text("Waterfall").font(.headline); Spacer(); Text("Newest at top · 60 s").font(.caption).foregroundStyle(.secondary) }
            if let image = model.waterfall {
                Image(decorative: image, scale: 1).resizable().interpolation(.none).frame(height: 180).clipped()
                    .accessibilityLabel("Digital audio waterfall, newest at top")
            } else { Color.black.frame(height: 180).overlay { Text("Start decoding to see the waterfall").font(.footnote).foregroundStyle(.secondary) } }
            axis
        }
    }
    private var axis: some View {
        HStack { Text("0"); Spacer(); Text("800"); Spacer(); Text("1,600"); Spacer(); Text("2,400"); Spacer(); Text("3,200 Hz") }
            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
    }
}
