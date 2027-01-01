import MapKit
import SwiftUI

struct RemoteDigitalView: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var client: RemoteClient
    var wsprMapOnly = false
    var body: some View {
        Group {
            if !client.connected {
                ContentUnavailableView("Connect to your Mac", systemImage: "wifi",
                    description: Text("Choose Settings → Connect to Mac at the top right to start Digital Modes."))
            } else if !client.digitalSupported {
                ContentUnavailableView("Update Skywave on the Mac", systemImage: "desktopcomputer",
                    description: Text("This Mac version does not support remote Digital Modes."))
            } else {
                RemoteDigitalContent(model: client.digital, start: client.startDigital, stop: client.stopDigital,
                                     wsprMapOnly: wsprMapOnly)
            }
        }
        .studioDetailCanvas(studio)
        .onAppear { client.setDigitalVisible(true, wsprMapOnly: wsprMapOnly) }
        .onDisappear { client.setDigitalVisible(false, wsprMapOnly: wsprMapOnly) }
    }
}

struct RemoteDigitalContent: View {
    @Environment(\.studioMapDetail) private var studio
    @Environment(\.dynamicTypeSize) private var typeSize
    #if os(iOS)
    @Environment(\.phoneLive) private var live
    #endif
    @ObservedObject var model: RemoteDigitalModel
    let start: (String?, RemoteDigitalMode, UInt32) -> Void
    let stop: () -> Void
    var wsprMapOnly = false
    @State private var receiver = "auto"
    @State private var mode = RemoteDigitalMode.ft8
    @State private var frequency: UInt32 = 14_074_000
    @State private var camera = MapCameraPosition.automatic
    @State private var selected: String?
    @State private var showAllStations = false
    @State private var fittedMap = false
    private var signalAccent: Color {
        #if os(iOS)
        PhoneStudio.accent
        #else
        .accentColor
        #endif
    }
    private var stations: [RemoteDigitalDecode] {
        var seen = Set<String>()
        return (model.state?.decodes ?? []).filter {
            (!wsprMapOnly || $0.mode == RemoteDigitalMode.wspr.rawValue)
                && seen.insert($0.station ?? $0.message).inserted
        }
    }
    private var compatible: [RemoteDigitalReceiver] {
        (model.state?.receivers ?? []).filter { $0.available && ($0.minimum...$0.maximum).contains(frequency) }
    }
    private var canStart: Bool {
        model.state?.availableModes.contains(mode) == true && !compatible.isEmpty
            && (receiver == "auto" || compatible.contains { $0.id == receiver })
    }
    var body: some View {
        content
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

    @ViewBuilder private var content: some View {
        #if os(iOS)
        if live, !wsprMapOnly, let state = model.state {
            LiveDigitalDashboard(state: state, stations: stations, mapSelection: $selected,
                                 controls: controls(state), signal: RemoteDigitalSignalView(model: model.signal), map: map)
        } else {
            standardContent
        }
        #else
        standardContent
        #endif
    }

    private var standardContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: studio ? 12 : 20) {
                if let state = model.state {
                    if wsprMapOnly {
                        map.studioDetailPanel(studio, padding: 12)
                        if stations.isEmpty {
                            let listening = state.running && state.mode == RemoteDigitalMode.wspr.rawValue
                            Text(listening ? "Waiting for WSPR stations. Each UTC slot lasts two minutes."
                                 : "To see stations here, start WSPR from the Digital tab or Digital Modes on your Mac.")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else {
                            heard.studioDetailPanel(studio, padding: 12)
                        }
                    } else {
                        controls(state).studioDetailPanel(studio, padding: 12)
                        RemoteDigitalSignalView(model: model.signal).studioDetailPanel(studio, padding: 10)
                        heard.studioDetailPanel(studio, padding: 12)
                        map.studioDetailPanel(studio, padding: 12)
                        Text("Decoding runs on the Mac. Changing tabs keeps the session running. Disconnecting stops a session started by this phone. Grid locations are approximate; keep the Mac’s clock accurate.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else { ProgressView("Loading Digital Modes…").frame(maxWidth: .infinity) }
            }.padding(.all, studio ? 12 : nil)
        }
    }
    private func sync() {
        guard let state = model.state, state.running, let next = RemoteDigitalMode(rawValue: state.mode) else { return }
        mode = next; frequency = state.frequency; receiver = state.receiverID ?? "auto"
    }
    private func controls(_ state: RemoteDigitalState) -> some View {
        let vertical = studio && typeSize >= .xLarge
        let layout = vertical ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        return VStack(alignment: .leading, spacing: studio ? 8 : 12) {
            if studio {
                layout {
                    Label("Decoder", systemImage: "waveform.path.ecg")
                        .font(.headline).accessibilityAddTraits(.isHeader)
                    if !vertical { Spacer() }
                    decoderStatus(state)
                }
            }
            Picker("Receiver", selection: $receiver) {
                Text("Auto · free compatible SDR").tag("auto")
                ForEach(state.receivers) { device in
                    Text(device.available ? device.name : "\(device.name) · In use")
                        .tag(device.id).disabled(!device.available)
                }
            }.disabled(state.running || model.pending != nil)
            layout {
                Picker("Mode", selection: $mode) {
                    ForEach(RemoteDigitalMode.allCases) { Text($0.rawValue).tag($0) }
                }
                if studio && !vertical { Divider().frame(height: 18) }
                Picker("Band", selection: $frequency) {
                    ForEach(mode.presets) { Text($0.band).tag($0.frequency) }
                }
            }.disabled(state.running || model.pending != nil)
            if studio { Divider() }
            layout {
                VStack(alignment: .leading, spacing: 3) {
                    Text(String(format: "%.6f MHz", Double(state.running ? state.frequency : frequency) / 1_000_000))
                        .font(.system(.title3, design: .monospaced).bold())
                        .foregroundStyle(studio ? signalAccent : Color.primary)
                        .minimumScaleFactor(0.65).lineLimit(1)
                    Text(state.running ? "\(state.receiver) · \(state.mode) · USB" : "USB dial frequency").font(.caption).foregroundStyle(.secondary)
                }
                if !vertical { Spacer() }
                Button(state.running ? "Stop decoding" : "Start decoding") {
                    if state.running { stop() } else { start(receiver == "auto" ? nil : receiver, mode, frequency) }
                }.buttonStyle(.borderedProminent)
                    .disabled(model.pending != nil || (state.running ? !state.canControl : !canStart))
            }
            if !studio { decoderStatus(state) }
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
    private func decoderStatus(_ state: RemoteDigitalState) -> some View {
        Label(state.decoding ? "Decoding…" : state.receiving ? "Receiving" : state.running ? "Starting / reconnecting" : "Stopped",
              systemImage: state.receiving ? "circle.fill" : "circle")
            .font(.caption).foregroundStyle(state.receiving ? .green : .secondary)
    }

    private var heard: some View {
        VStack(alignment: .leading, spacing: 8) {
            if studio {
                RemotePlotHeading(title: "Stations heard", symbol: "antenna.radiowaves.left.and.right",
                                  detail: stations.count.formatted())
            } else { Text("Stations heard").font(.headline) }
            if stations.isEmpty { Text("Decoded stations appear after a complete UTC slot: 15 seconds for FT8, 7.5 seconds for FT4, or 2 minutes for WSPR.").font(.footnote).foregroundStyle(.secondary) }
            ForEach(stations.prefix(showAllStations ? 100 : 8)) { station in
                Button {
                    selected = station.id
                    if let lat = station.latitude, let lon = station.longitude {
                        camera = .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: lat, longitude: lon),
                            span: MKCoordinateSpan(latitudeDelta: 20, longitudeDelta: 30)))
                    }
                } label: {
                    stationRow(station)
                }.buttonStyle(.plain)
                    .accessibilityAddTraits(selected == station.id ? .isSelected : [])
                Divider()
            }
            if stations.count > 8 {
                Button(showAllStations ? "Show fewer stations" : "Show all \(min(100, stations.count)) stations") { showAllStations.toggle() }
                    .font(.footnote)
            }
        }
    }

    private func stationRow(_ station: RemoteDigitalDecode) -> some View {
        let vertical = studio && typeSize.isAccessibilitySize
        let layout = vertical ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout(alignment: .top))
        return layout {
            VStack(alignment: .leading, spacing: 3) {
                Text(station.station ?? station.message).fontWeight(.semibold)
                if !studio || station.station != nil {
                    Text(station.message).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                Text(station.time, style: .time).font(.caption2).foregroundStyle(.secondary)
            }
            if !vertical { Spacer() }
            VStack(alignment: vertical ? .leading : .trailing, spacing: 3) {
                Text("\(station.snr) dB").monospacedDigit()
                    .foregroundStyle(studio ? signalAccent : Color.primary)
                Text("\(station.audioOffset) Hz").font(.caption).foregroundStyle(.secondary)
                Text(station.grid ?? "No grid").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
        .background(selected == station.id ? (studio ? signalAccent : .cyan).opacity(0.12) : .clear,
                    in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }

    private var map: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if studio {
                    Label("Heard map", systemImage: "map").font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Fit", systemImage: "arrow.up.left.and.arrow.down.right", action: fitMap)
                        .font(.subheadline).buttonStyle(.bordered)
                } else {
                    Text("Heard map").font(.headline)
                    Spacer()
                    Button("Fit", action: fitMap).font(.caption)
                }
            }
            Map(position: $camera, selection: $selected) {
                ForEach(stations.filter { $0.latitude != nil && $0.longitude != nil }) { station in
                    Marker(station.station ?? station.grid ?? "Station",
                        coordinate: CLLocationCoordinate2D(latitude: station.latitude!, longitude: station.longitude!))
                        .tint(selected == station.id ? .orange : studio ? signalAccent : .cyan).tag(station.id)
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
    @Environment(\.studioMapDetail) private var studio
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var model: RemoteDigitalSignalModel
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            RemotePlotHeading(title: "Audio spectrum", symbol: "waveform.path", detail: "0–3.2 kHz")
            if let frame = model.frame {
                RemoteSpectrumPlot(frame: RemoteSpectrumFrame(frequency: 1, mode: "Digital audio", sequence: 0,
                    lowerHz: 0, upperHz: 3_200, levels: frame.levels), audio: true).frame(height: 150)
                    .clipShape(RoundedRectangle(cornerRadius: studio ? 8 : 0))
            } else {
                ContentUnavailableView("Waiting for digital audio", systemImage: "waveform.path")
                    .frame(minHeight: 150, maxHeight: studio ? nil : 150)
            }
            axis
            RemotePlotHeading(title: "Waterfall", symbol: "water.waves", detail: "Newest at top · 60 s")
            if let image = model.waterfall {
                Image(decorative: image, scale: 1).resizable().interpolation(.none).frame(height: 180).clipped()
                    .clipShape(RoundedRectangle(cornerRadius: studio ? 8 : 0))
                    .accessibilityLabel("Digital audio waterfall, newest at top")
            } else if studio {
                Text("Start decoding to see the waterfall")
                    .font(.footnote).foregroundStyle(.white.opacity(0.8))
                    .multilineTextAlignment(.center).padding()
                    .frame(maxWidth: .infinity, minHeight: 180)
                    .background(Color(red: 0.042, green: 0.080, blue: 0.137), in: RoundedRectangle(cornerRadius: 8))
            } else { Color.black.frame(height: 180).overlay { Text("Start decoding to see the waterfall").font(.footnote).foregroundStyle(.secondary) } }
            axis
        }
    }
    private var axis: some View {
        HStack {
            Text("0")
            Spacer()
            if !studio || !typeSize.isAccessibilitySize {
                Text("800"); Spacer(); Text("1,600"); Spacer(); Text("2,400"); Spacer()
            }
            Text("3,200 Hz")
        }
        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
    }
}
