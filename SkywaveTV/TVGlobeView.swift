import SwiftUI

struct TVGlobeView: View {
    private enum Picker: String, Identifiable {
        case receiver, band
        var id: String { rawValue }
    }

    @ObservedObject var client: TVClient
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("SkywaveTV.homeGrid") private var homeGrid = ""
    @State private var editHome = false
    @State private var picker: Picker?
    @SceneStorage("SkywaveTV.globe.receiver") private var receiverID: String?
    @SceneStorage("SkywaveTV.globe.mode") private var preferredMode: RemoteDigitalMode = .ft8
    @SceneStorage("SkywaveTV.globe.band") private var band = "20 m"
    @State private var latitude = 24.0
    @State private var longitude = -52.0
    @State private var rotationStart: Date?

    private var home: SatelliteObserver? { SatelliteObserver.maidenhead(homeGrid) }
    private var modes: [RemoteDigitalMode] { client.digital?.availableModes ?? [] }
    private var mode: RemoteDigitalMode { modes.contains(preferredMode) ? preferredMode : modes.first ?? .ft8 }
    private var selectedBand: String { mode.presets.contains { $0.band == band } ? band : "20 m" }
    private var frequency: UInt32 { mode.presets.first { $0.band == selectedBand }?.frequency ?? mode.defaultFrequency }
    private var receivers: [RemoteDigitalReceiver] { client.digital?.receivers ?? [] }
    private var receiver: RemoteDigitalReceiver? { receivers.first { $0.id == receiverID } }
    private var receiverName: String { receiverID == nil ? "Auto" : receiver?.name ?? "Unavailable" }
    private var idle: Bool { client.digital?.running != true }
    private var ready: Bool {
        guard let state = client.digital, client.connected, !client.digitalPending else { return false }
        return state.canControl && !state.running && !modes.isEmpty && supports(frequency)
    }

    private func supports(_ hz: UInt32) -> Bool {
        receivers.contains {
            (receiverID == nil || $0.id == receiverID) && $0.available && ($0.minimum...$0.maximum).contains(hz)
        }
    }

    private var receiverNotice: String? {
        guard !supports(frequency) else { return nil }
        if receiverID == nil { return "Choose another band or free a compatible SDR on the Mac." }
        guard let receiver, receiver.available else { return "This SDR is unavailable. Choose another SDR or Auto." }
        return "This SDR cannot receive \(selectedBand). Choose another band or SDR."
    }

    var body: some View {
        let site = home
        let decodes = client.digital?.decodes ?? []
        var grids = Set<String>()
        let mapped = decodes.filter {
            guard let grid = $0.grid, $0.latitude != nil, $0.longitude != nil else { return false }
            return grids.insert(grid).inserted
        }.map { TVGlobeSpot($0, home: site) }

        HStack(spacing: 34) {
            VStack(spacing: 8) {
                TVGlobeSurface(spots: mapped, home: site, latitude: latitude, longitude: longitude,
                               rotationStart: rotationStart)
                HStack(spacing: 22) {
                    Button { turn(-35) } label: { Label("West", systemImage: "arrow.left") }
                    Button {
                        if rotationStart == nil { rotationStart = Date() } else { turn(0) }
                    } label: {
                        Label(rotationStart == nil ? "Rotate" : "Pause", systemImage: rotationStart == nil ? "play.fill" : "pause.fill")
                    }
                    Button { turn(35) } label: { Label("East", systemImage: "arrow.right") }
                    if let site {
                        Button { center(site.latitude, site.longitude) } label: {
                            Label(homeGrid, systemImage: "house.fill")
                        }
                    }
                }.buttonStyle(TVButtonStyle()).focusSection()
            }
            VStack(alignment: .leading, spacing: 24) {
                reception
                if !decodes.isEmpty {
                    TVGlobeHeard(decodes: decodes, mapped: mapped, idle: idle, center: center)
                } else {
                    empty
                }
                Spacer(minLength: 0)
                HStack(spacing: 20) {
                    TVChoiceButton(title: homeGrid.isEmpty ? "Set home grid" : "Edit home grid", icon: "house") {
                        editHome = true
                    }.frame(width: 305)
                    Text(homeGrid.isEmpty ? "Add your grid for paths and distances." : "Distances from \(homeGrid) use grid centers.")
                        .font(.system(size: 23)).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .padding(34)
            .frame(width: 736)
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .background(Color.tvPanel, in: RoundedRectangle(cornerRadius: 30))
            .focusSection()
        }
        .onAppear {
            if let site { center(site.latitude, site.longitude) }
            if !reduceMotion { rotationStart = Date() }
        }
        .onChange(of: reduceMotion) { _, reduced in if reduced { turn(0) } }
        .onChange(of: homeGrid) { _, _ in
            if let site = home { center(site.latitude, site.longitude) }
        }
        .onChange(of: idle) { _, stopped in if !stopped { picker = nil } }
        .fullScreenCover(isPresented: $editHome) {
            TVHomeGridEditor(grid: $homeGrid)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(TVBackground())
                .preferredColorScheme(.dark)
        }
        .fullScreenCover(item: $picker) { selection in
            switch selection {
            case .receiver: receiverPicker
            case .band: bandPicker
            }
        }
    }

    private func turn(_ delta: Double) {
        let degrees = rotationStart.map { Date().timeIntervalSince($0) * 3 } ?? 0
        longitude = (longitude + degrees + delta).truncatingRemainder(dividingBy: 360)
        rotationStart = nil
    }

    private func center(_ lat: Double, _ lon: Double) {
        latitude = lat
        longitude = lon
        rotationStart = nil
    }

    private var reception: some View {
        let state = client.digital
        let status = state?.receiving == true ? "Receiving" : (idle ? "Standby" : "Starting")
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Digital reception").font(.system(size: 39, weight: .bold))
                Spacer()
                Text(client.connected ? status : "Offline")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(state?.receiving == true ? Color.tvMint : Color.tvSky)
            }
            if !idle, let state {
                HStack {
                    Text("\(state.mode)  ·  \(mhz(state.frequency)) MHz")
                        .font(.system(size: 31, weight: .semibold)).monospacedDigit()
                    Spacer()
                    if client.canStopDigital {
                        Button("Stop decoding") { client.stopDigital() }
                            .buttonStyle(TVButtonStyle())
                    } else if !state.canControl {
                        Text("Observing").font(.system(size: 24)).foregroundStyle(.secondary)
                    }
                }
                Text("\(state.receiver)  ·  \(state.detail)")
                    .font(.system(size: 23)).lineLimit(2).foregroundStyle(.secondary)
            } else if !modes.isEmpty {
                HStack(spacing: 14) {
                    ForEach(modes) { choice in
                        Button(choice.rawValue) {
                            preferredMode = choice
                            if !choice.presets.contains(where: { $0.band == band }) { band = "20 m" }
                        }.buttonStyle(TVButtonStyle(selected: mode == choice))
                    }
                }.disabled(client.digitalPending)
                TVChoiceButton(title: "SDR  ·  \(receiverName)", icon: "antenna.radiowaves.left.and.right") {
                    picker = .receiver
                }.disabled(client.digitalPending)
                HStack(spacing: 20) {
                    TVChoiceButton(title: "\(selectedBand)  ·  \(mhz(frequency)) MHz", icon: "slider.horizontal.3") {
                        picker = .band
                    }.disabled(client.digitalPending)
                    Button("Start decoding") {
                        guard ready else { return }
                        client.startDigital(mode: mode, frequency: frequency, receiverID: receiverID)
                    }.buttonStyle(TVButtonStyle()).disabled(!ready)
                }
            }
            if idle, !modes.isEmpty, !client.digitalPending, let notice = receiverNotice {
                Text(notice).font(.system(size: 23)).foregroundStyle(Color.tvSky).lineLimit(2)
            } else if !client.digitalMessage.isEmpty {
                Text(client.digitalMessage).font(.system(size: 23)).foregroundStyle(Color.tvSky).lineLimit(2)
            } else if idle, let state, state.receiverID != nil, !state.detail.isEmpty {
                Text(state.detail).font(.system(size: 23)).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }

    private var empty: some View {
        let body: String
        if !client.connected {
            body = "Connect to Skywave on your Mac to see stations heard on FT8, FT4 and WSPR."
        } else if client.digital == nil {
            body = "Waiting for Digital Modes on the Mac."
        } else if !idle {
            body = "Stations appear after decoding. Only messages with a Maidenhead grid can be plotted."
        } else if modes.isEmpty {
            body = "Configure the FT8, FT4 or WSPR decoder in Digital Modes on your Mac."
        } else {
            body = "Choose an SDR or use Auto to find a free one. Decoding takes a full \(mode.period.formatted())-second slot. Disconnecting this TV ends any decoding started here."
        }
        return VStack(alignment: .leading, spacing: 18) {
            Divider()
            Label(idle ? "Listen around the world" : "Listening for stations", systemImage: "antenna.radiowaves.left.and.right")
                .font(.system(size: 32, weight: .semibold))
            Text(body).font(.system(size: 27)).lineSpacing(5).foregroundStyle(.secondary)
        }
    }

    private var receiverPicker: some View {
        var options = [TVChoice(id: "auto", title: "Auto", detail: "Let the Mac choose a free SDR for the selected band.")]
        if let receiverID, receiver == nil {
            options.append(TVChoice(id: receiverID, title: "Previous SDR", detail: "No longer connected", enabled: false))
        }
        options += receivers.map { device in
            let range = device.minimum...device.maximum
            let compatible = mode.presets.contains { range.contains($0.frequency) }
            let detail: String
            if !device.available {
                detail = device.detail.isEmpty ? "In use" : device.detail
            } else if !compatible {
                detail = "No supported \(mode.rawValue) bands"
            } else {
                detail = range.contains(frequency) ? "Available on \(selectedBand)" : "Available on other bands"
            }
            return TVChoice(id: device.id, title: device.name, detail: detail, enabled: device.available && compatible)
        }
        return TVPickerScreen(title: "Choose an SDR", options: options, selectedID: receiverID ?? "auto", choose: { id in
            guard idle, !client.digitalPending else { return }
            receiverID = id == "auto" ? nil : id
            picker = nil
        }, close: { picker = nil })
    }

    private var bandPicker: some View {
        let options = mode.presets.map { preset in
            let enabled = supports(preset.frequency)
            let reason = receiverID == nil ? "No free compatible SDR" : "Unavailable on this SDR"
            return TVChoice(id: preset.band, title: "\(preset.band)  ·  \(mhz(preset.frequency)) MHz",
                            detail: enabled ? "" : reason, enabled: enabled)
        }
        return TVPickerScreen(title: "Choose a \(mode.rawValue) band", options: options, selectedID: selectedBand, choose: { id in
            guard idle, !client.digitalPending else { return }
            band = id
            picker = nil
        }, close: { picker = nil })
    }

    private func mhz(_ hz: UInt32) -> String {
        String(format: "%.4f", Double(hz) / 1_000_000)
    }
}

private struct TVGlobeHeard: View {
    let decodes: [RemoteDigitalDecode]
    let mapped: [TVGlobeSpot]
    let idle: Bool
    let center: (Double, Double) -> Void
    private static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "HH:mm:ss'Z'"
        return formatter
    }()

    var body: some View {
        let farthest = mapped.filter { $0.kilometers != nil }.max { ($0.kilometers ?? 0) < ($1.kilometers ?? 0) }
        VStack(alignment: .leading, spacing: 13) {
            Divider()
            HStack {
                Text(idle ? "Last session" : "Recently heard").font(.system(size: 29, weight: .semibold))
                Spacer()
                Text("\(decodes.count) decodes  ·  \(mapped.count) grids")
                    .font(.system(size: 23)).monospacedDigit().foregroundStyle(.secondary)
            }
            ForEach(decodes.prefix(4)) { row in
                HStack {
                    Text(verbatim: Self.clock.string(from: row.time)).foregroundStyle(.secondary)
                    Text(row.station ?? row.message).lineLimit(1).truncationMode(.tail)
                    Spacer()
                    Text(row.grid ?? "—").foregroundStyle(Color.tvSky).frame(width: 130)
                    Text("\(row.snr) dB").frame(width: 120, alignment: .trailing)
                }
                .font(.system(size: 25, weight: .medium, design: .monospaced))
            }
            if let spot = farthest ?? mapped.first, let lat = spot.decode.latitude, let lon = spot.decode.longitude {
                let label = spot.kilometers.map { "Farthest  ·  \($0.formatted()) km" } ?? "Latest grid"
                Button {
                    center(lat, lon)
                } label: {
                    Label("\(label)  ·  \(spot.decode.station ?? spot.decode.grid ?? "")", systemImage: "scope")
                }.buttonStyle(TVButtonStyle())
            } else {
                Text("Waiting for a decoded grid.").font(.system(size: 24)).foregroundStyle(.secondary)
            }
        }
    }
}

private struct TVHomeGridEditor: View {
    @Binding var grid: String
    @State private var input = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let valid = SatelliteObserver.maidenhead(value) != nil
        VStack(spacing: 32) {
            Text("Home grid").font(.title2.bold()).foregroundStyle(.white)
            Text("Enter your receiver’s Maidenhead locator. This TV uses the center of your grid to estimate distances. It stays on this TV.")
                .multilineTextAlignment(.center).font(.system(size: 28)).foregroundStyle(.white.opacity(0.85))
            TextField("Example  FN20", text: $input)
                .autocorrectionDisabled()
                .onChange(of: input) { _, text in if text.count > 24 { input = String(text.prefix(24)) } }
            Text(!valid && !value.isEmpty ? "Check the grid letters and numbers." : "Use 4, 6 or 8 characters.")
                .font(.system(size: 25)).foregroundStyle(Color.tvSky)
            HStack(spacing: 24) {
                Button("Save grid") { grid = value; dismiss() }.disabled(!valid)
                if !grid.isEmpty { Button("Remove") { grid = ""; dismiss() } }
                Button("Cancel") { dismiss() }
            }.buttonStyle(TVButtonStyle())
        }
        .frame(width: 850)
        .onExitCommand { dismiss() }
        .onAppear { input = grid }
    }
}
