import AppKit
import MapKit
import SwiftUI

@MainActor
struct GPSSignalLabView: View {
    @State private var receiverChoice = ServiceReceiverChoice()
    @State private var antenna = ReceiverAntenna.a
    @State private var biasT = false
    @ObservedObject var session: RadioSession
    @StateObject private var receiver = GPSSignalReceiver()
    @AppStorage("GPSSignalPocketSDRPath") private var decoderPath = ""
    @State private var receiverSetup = false
    @State private var gain = 30.0
    @State private var fileSampleRate = 2.4
    @State private var fileFormat: GPSSignalIQFormat = .cs8
    @State private var selected: Int?
    @State private var mapCamera: MapCameraPosition = .automatic

    private var executable: URL? { GPSSignalPocketSDR.executable(preferredPath: decoderPath) }
    private var device: RadioDevice? {
        session.receiverForService(receiverChoice.requestedID) { GPSSignalReceiver.supports($0, in: session) }
    }
    private var selectedReceiver: RadioDevice? {
        session.externalReceiver(for: "GPS Signal Lab") ?? device
    }
    private var usesSDRplay: Bool { selectedReceiver?.family == .sdrplay }
    private var usesRTLWithBiasT: Bool {
        selectedReceiver?.family == .rtlSDR && selectedReceiver?.name == RTLReceiver.gpsBiasTProductName
    }
    private var canPowerAntenna: Bool { usesRTLWithBiasT || (usesSDRplay && antenna == .b) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                header
                utcReadout
                HStack(spacing: 14) {
                    ServiceReceiverPicker(session: session, choice: $receiverChoice,
                                          assigned: session.externalReceiver(for: "GPS Signal Lab"),
                                          compatible: { GPSSignalReceiver.supports($0, in: session) })
                    if usesSDRplay { SDRplayAntennaPicker(antenna: $antenna).disabled(receiver.busy) }
                    if usesSDRplay || usesRTLWithBiasT {
                        Toggle(usesSDRplay ? "Power active antenna (4.7 V)" : "Power active antenna (4.5 V)", isOn: $biasT)
                            .disabled(receiver.busy || !canPowerAntenna)
                            .help(usesSDRplay ? "Bias-T supplies power over the coax on Port B."
                                              : "Bias-T supplies power over the RTL-SDR Blog V4’s coax.")
                    }
                }
                status
                setup
                HStack(alignment: .top, spacing: 14) {
                    skyPanel.frame(minWidth: 350, maxWidth: .infinity)
                    VStack(alignment: .leading, spacing: 12) {
                        fixPanel
                        satellitePanel
                    }
                    .frame(minWidth: 350, maxWidth: .infinity)
                }
                GPSNavigationView(data: receiver.navigation)
                positionMap
                spectrumPanel
            }
            .padding(18)
        }
        .frame(minWidth: 810, minHeight: 620)
        .onAppear { antenna = session.selectedAntenna == .highZ ? .a : session.selectedAntenna }
        .onChange(of: antenna) { _, input in
            if usesSDRplay && input != .b { biasT = false }
        }
        .onChange(of: selectedReceiver?.identity) { _, _ in biasT = false }
        .onChange(of: receiver.fix) { previous, fix in
            guard let fix, previous == nil || !mapCamera.positionedByUser else { return }
            if previous?.latitude != fix.latitude || previous?.longitude != fix.longitude { centerMap(on: fix) }
        }
        .onDisappear { receiver.stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in receiver.stop() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Label("GPS Signal Lab", systemImage: "location.circle.fill").font(.title2.bold())
                Text("GPS L1 C/A · 1575.42 MHz · Direct RF reception")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            Spacer()
            Menu("Explore", systemImage: "square.and.arrow.down") {
                Button("Load Example", action: receiver.loadExample)
                Button("Open NMEA Log…") { chooseNMEA() }
                Button("Decode I/Q Recording…") { chooseIQ() }.disabled(executable == nil)
            }
            .disabled(receiver.busy)
            Button(receiver.busy ? "Stop" : "Start Listening",
                   systemImage: receiver.busy ? "stop.fill" : "dot.radiowaves.left.and.right") {
                if receiver.busy { receiver.stop() }
                else if let executable, let device {
                    let input = antenna
                    let powerAntenna = canPowerAntenna && biasT
                    receiverChoice.run(on: device, session: session) { id in
                        selected = nil
                        receiver.start(executable: executable, session: session, gain: Int(gain), receiverID: id,
                                       antenna: input, biasT: powerAntenna)
                    }
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!receiver.busy && (executable == nil || device == nil || session.scanning))
        }
    }

    private var status: some View {
        HStack(spacing: 8) {
            if receiver.busy { ProgressView().controlSize(.small) }
            else {
                Image(systemName: receiver.problem ? "exclamationmark.circle" : "antenna.radiowaves.left.and.right")
                    .foregroundStyle(receiver.problem ? Color.orange : Color.secondary)
            }
            Text(receiver.status)
                .foregroundStyle(receiver.problem ? Color.orange : Color.secondary)
            Spacer()
            if let source = receiver.source {
                Text(source.rawValue)
                    .font(.caption.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 3)
                    .background(.quaternary, in: Capsule())
            }
        }
        .font(.callout)
    }

    @ViewBuilder private var utcReadout: some View {
        if let clock = receiver.utcClock {
            TimelineView(.periodic(from: .now, by: 0.25)) { _ in
                let now = ContinuousClock.now
                let source = clock.satellite.map { "\($0) · satellite time" } ?? "UTC from the position fix"
                let holdover = !receiver.busy || !clock.isFresh(at: now)
                utcRow(clock.text(at: now), detail: holdover ? "Running from last GPS update · " + source : source)
            }
        } else {
            utcSnapshot
        }
    }

    private var utcSnapshot: some View {
        let offset = receiver.navigation.utcOffset
        let satellite = receiver.broadcastTime
        let transmittedUTC = satellite.flatMap { sample in offset.map { sample.utc(offset: $0) } }
        let fixUTC = receiver.fix?.utc
        let time = transmittedUTC ?? fixUTC.flatMap { $0.isEmpty ? nil : $0 }
        let detail: String
        if let satellite, transmittedUTC != nil {
            detail = "\(satellite.satellite) · last decoded subframe transmit time"
        } else {
            detail = time != nil ? "UTC from the position fix" : "Waiting for satellite time or a position fix"
        }
        return utcRow(time, detail: detail)
    }

    private func utcRow(_ time: String?, detail: String) -> some View {
        HStack(spacing: 14) {
            Label("GPS UTC", systemImage: "clock").font(.headline)
            Text(time ?? "—").font(.title2.monospacedDigit().bold()).textSelection(.enabled)
            Text(detail).font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(11)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
    }

    private var setup: some View {
        DisclosureGroup(isExpanded: $receiverSetup) {
            VStack(alignment: .leading, spacing: 9) {
                Text("Place a GPS L1 antenna where it has a clear view of the sky. For a compatible active antenna, use the receiver’s Bias-T or a compatible external bias tee. A first position fix can take several minutes.")
                    .foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    Button("Choose Pocket SDR Decoder…", action: chooseDecoder).disabled(receiver.busy)
                    if executable != nil { Label("Decoder ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
                    else if let url = URL(string: "https://github.com/tomojitakasu/PocketSDR") {
                        Link("Pocket SDR", destination: url)
                    }
                    Spacer()
                    if usesSDRplay {
                        Text("Automatic RF gain").foregroundStyle(.secondary)
                    } else {
                        Slider(value: $gain, in: 10...49, step: 1) { Text("RF Gain") }
                            .frame(width: 180).disabled(receiver.busy)
                        Text("\(Int(gain)) dB").monospacedDigit()
                    }
                }
                HStack(spacing: 10) {
                    Picker("Recording format", selection: $fileFormat) {
                        ForEach(GPSSignalIQFormat.allCases) { format in Text(format.label).tag(format) }
                    }
                    .fixedSize()
                    TextField("Rate", value: $fileSampleRate, format: .number)
                        .frame(width: 75).textFieldStyle(.roundedBorder)
                    Text("MS/s · recordings centered at 1575.42 MHz").foregroundStyle(.secondary)
                }
                .disabled(receiver.busy)
            }
            .padding(.top, 7)
        } label: {
            Label("Antenna and receiver setup", systemImage: "antenna.radiowaves.left.and.right")
                .font(.subheadline.weight(.semibold))
        }
        .font(.callout)
        .padding(10)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 9))
    }

    private var skyPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Satellite Sky Plot", systemImage: "scope").font(.headline)
            GPSSignalSkyPlot(satellites: receiver.satellites, selected: selected)
                .frame(minHeight: 300, idealHeight: 356)
                .accessibilityLabel("Polar chart of GPS satellite azimuth and elevation")
            Text(receiver.satellites.contains(where: { $0.azimuth != nil })
                 ? "The center is directly overhead. Orange satellites are used in the fix."
                 : "Satellite positions appear when the decoder can calculate their angles.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .background(.quaternary.opacity(0.17), in: RoundedRectangle(cornerRadius: 9))
    }

    private var fixPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Receiver Position", systemImage: "mappin.and.ellipse").font(.headline)
            if let fix = receiver.fix {
                Text(coordinates(fix)).font(.title3.monospacedDigit()).textSelection(.enabled)
                HStack(spacing: 12) {
                    if let altitude = fix.altitude { Text("\(altitude, format: .number.precision(.fractionLength(1))) m elevation") }
                    if let hdop = fix.hdop { Text("HDOP \(hdop, format: .number.precision(.fractionLength(1)))") }
                    Text("\(fix.satellitesUsed) used")
                }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if !fix.utc.isEmpty { Text(fix.utc).font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
            } else {
                Text("No position fix yet").font(.title3)
                Text("A fix needs usable timing and navigation data from at least four satellites.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.17), in: RoundedRectangle(cornerRadius: 9))
    }

    private var positionMap: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Position Map", systemImage: "map").font(.headline)
                Spacer()
                if let fix = receiver.fix {
                    Button("Center on Fix", systemImage: "scope") { centerMap(on: fix) }
                }
            }
            if let fix = receiver.fix {
                Map(position: $mapCamera, interactionModes: [.pan, .zoom]) {
                    Marker(receiver.source == .example ? "Example position" : "GPS fix", coordinate: coordinate(fix))
                        .tint(.orange)
                }
                .mapStyle(.standard(pointsOfInterest: .excludingAll))
                .mapControls { MapScaleView() }
                .frame(height: 320)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("GPS position map")
            } else {
                ContentUnavailableView("Waiting for a Position Fix", systemImage: "mappin.and.ellipse",
                                       description: Text("The map appears when the decoder reports a GPS position."))
                    .frame(height: 145)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.17), in: RoundedRectangle(cornerRadius: 9))
    }

    private func coordinate(_ fix: GPSSignalFix) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: fix.latitude, longitude: fix.longitude)
    }

    private func centerMap(on fix: GPSSignalFix) {
        mapCamera = .region(MKCoordinateRegion(center: coordinate(fix), latitudinalMeters: 2_000, longitudinalMeters: 2_000))
    }

    private var spectrumPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("GPS L1 Spectrum", systemImage: "waveform").font(.headline)
                Spacer()
                if let spectrum = receiver.spectrum, !spectrum.rows.isEmpty {
                    Text(receiver.busy ? "Relative dBFS" : "Last capture · Relative dBFS")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let spectrum = receiver.spectrum, let bins = spectrum.rows.first {
                SpectrumView(bins: bins, tuningPosition: 0.5)
                    .frame(height: 135)
                    .accessibilityLabel("GPS L1 spectrum")
                HStack {
                    let center = Double(GPSSignalPocketSDR.frequency)
                    let halfSpan = Double(spectrum.sampleRate) / 2
                    Text(String(format: "%.3f MHz", (center - halfSpan) / 1_000_000))
                    Spacer()
                    Text(String(format: "%.3f MHz", center / 1_000_000))
                    Spacer()
                    Text(String(format: "%.3f MHz", (center + halfSpan) / 1_000_000))
                }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Label("Waterfall · newest at the top", systemImage: "chart.bar.xaxis")
                    .font(.caption).foregroundStyle(.secondary)
                WaterfallView(rows: spectrum.rows, historyDepth: GPSSignalSpectrum.historyDepth)
                    .frame(height: 100)
                    .accessibilityLabel("GPS L1 waterfall")
            } else {
                Text(receiver.spectrum == nil ? "Start live GPS listening to see the spectrum and waterfall."
                     : "Waiting for I/Q samples from the receiver.")
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 6)
            }
            Text("Use these plots to see interference and changes in the noise floor. For individual GPS signals, check satellite strength in dB-Hz above.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.quaternary.opacity(0.17), in: RoundedRectangle(cornerRadius: 9))
    }

    private var satellitePanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("GPS Satellites", systemImage: "satellite").font(.headline)
                Spacer()
                Text("\(receiver.satellites.count) detected").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            if receiver.satellites.isEmpty {
                ContentUnavailableView("No Satellites Yet", systemImage: "dot.radiowaves.left.and.right",
                                       description: Text("Start listening or load the example."))
                    .frame(height: 205)
            } else {
                HStack(spacing: 8) {
                    Text("PRN").frame(width: 45, alignment: .leading)
                    Text("Strength · dB-Hz").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Doppler").frame(width: 70, alignment: .trailing)
                    Text("Closing Speed").frame(width: 95, alignment: .trailing)
                }
                .padding(.horizontal, 3)
                .font(.caption).foregroundStyle(.secondary)
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(receiver.satellites) { satellite in
                            Button { selected = selected == satellite.id ? nil : satellite.id } label: {
                                satelliteRow(satellite)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: 192)
                Text("Estimated from raw Doppler · + closing · − moving away")
                    .font(.caption).foregroundStyle(.secondary)
                    .help("The SDR’s frequency error can shift the estimated line-of-sight speed.")
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.17), in: RoundedRectangle(cornerRadius: 9))
    }

    private func satelliteRow(_ satellite: GPSSignalSatellite) -> some View {
        let closingSpeed = satellite.doppler.map { Int(($0 * 299_792_458 / Double(GPSSignalPocketSDR.frequency)).rounded()) }
        return HStack(spacing: 8) {
            Text(String(format: "G%02d", satellite.id))
                .foregroundStyle(satellite.used ? Color.orange : Color.primary)
                .frame(width: 45, alignment: .leading)
            if let strength = satellite.strength {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary)
                        Capsule().fill(satellite.used ? Color.orange : Color.cyan)
                            .frame(width: proxy.size.width * min(1, max(0, strength / 60)))
                    }
                }
                .frame(height: 5)
                Text(strength, format: .number.precision(.fractionLength(1))).frame(width: 34, alignment: .trailing)
            } else { Text("—").frame(maxWidth: .infinity, alignment: .leading) }
            Text(satellite.doppler.map { "\(Int($0.rounded())) Hz" } ?? "—")
                .frame(width: 70, alignment: .trailing).foregroundStyle(.secondary)
            Text(closingSpeed.map { "\($0.formatted(.number.sign(strategy: .always(includingZero: false)))) m/s" } ?? "—")
                .frame(width: 95, alignment: .trailing).foregroundStyle(.secondary)
        }
        .font(.caption.monospacedDigit()).padding(.vertical, 5).padding(.horizontal, 3)
        .contentShape(Rectangle())
        .background(selected == satellite.id ? Color.cyan.opacity(0.16) : .clear,
                    in: RoundedRectangle(cornerRadius: 4))
    }

    private func coordinates(_ fix: GPSSignalFix) -> String {
        String(format: "%.6f°, %.6f°", fix.latitude, fix.longitude)
    }

    private func chooseDecoder() {
        guard let url = pick(title: "Choose the Pocket SDR pocket_trk executable") else { return }
        guard url.lastPathComponent == "pocket_trk", FileManager.default.isExecutableFile(atPath: url.path) else {
            receiver.showError("Select the executable named pocket_trk.")
            return
        }
        decoderPath = url.path
    }

    private func chooseNMEA() {
        if let url = pick(title: "Open a GPS NMEA log") {
            selected = nil
            receiver.importNMEA(url)
        }
    }

    private func chooseIQ() {
        guard let executable, let url = pick(title: "Open a GPS L1 I/Q recording") else { return }
        selected = nil
        receiver.start(executable: executable, session: session, input: url, format: fileFormat, rate: fileSampleRate)
    }

    private func pick(title: String) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }
}

private struct GPSSignalSkyPlot: View {
    let satellites: [GPSSignalSatellite]
    let selected: Int?

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = max(0, min(size.width, size.height) / 2 - 25)
            for ring in [1.0 / 3.0, 2.0 / 3.0, 1] {
                let r = radius * ring
                let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
                context.stroke(Path(ellipseIn: rect), with: .color(.secondary.opacity(0.45)), lineWidth: 1)
            }
            var axes = Path()
            axes.move(to: CGPoint(x: center.x - radius, y: center.y))
            axes.addLine(to: CGPoint(x: center.x + radius, y: center.y))
            axes.move(to: CGPoint(x: center.x, y: center.y - radius))
            axes.addLine(to: CGPoint(x: center.x, y: center.y + radius))
            context.stroke(axes, with: .color(.secondary.opacity(0.28)), lineWidth: 1)
            for (label, x, y) in [("N", 0.0, -1.0), ("E", 1, 0), ("S", 0, 1), ("W", -1, 0)] {
                let point = CGPoint(x: center.x + x * (radius + 13), y: center.y + y * (radius + 13))
                context.draw(Text(label).font(.caption.weight(.semibold)).foregroundColor(.secondary), at: point)
            }
            for satellite in satellites {
                guard let azimuth = satellite.azimuth, let elevation = satellite.elevation else { continue }
                let angle = azimuth * .pi / 180
                let r = radius * (1 - elevation / 90)
                let point = CGPoint(x: center.x + r * sin(angle), y: center.y - r * cos(angle))
                let size = satellite.id == selected ? 22.0 : 17.0
                let rect = CGRect(x: point.x - size / 2, y: point.y - size / 2, width: size, height: size)
                context.fill(Path(ellipseIn: rect), with: .color(satellite.used ? .orange : .cyan))
                context.draw(Text("\(satellite.id)").font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundColor(.black), at: point)
            }
        }
    }
}
