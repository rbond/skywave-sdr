import Combine
import MapKit
import SwiftUI

struct AISMapView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    @State private var showsVessels = true
    @State private var compactSource = false
    private var studio: Bool { layout == .studio }
    @AppStorage("aisReceiverSource") private var inputSource = DigitalReceiverSource.sdr
    @AppStorage("KenwoodDeskPort") private var kenwoodPortID = ""
    @AppStorage("KenwoodDeskAudio") private var kenwoodAudioID = ""
    @StateObject private var kenwoodInput = KenwoodDigitalInput()
    @State private var kenwoodChannel = 0
    @State private var kenwoodDecoder: AISDetectedAudioDecoder?
    private var usesKenwood: Bool { inputSource == .kenwood }
    private var kenwoodFrequency: UInt32 { kenwoodChannel == 0 ? 161_975_000 : 162_025_000 }
    private var canStart: Bool {
        usesKenwood ? !kenwoodPortID.isEmpty && !kenwoodAudioID.isEmpty && kenwoodInput.startBlocker(portID: kenwoodPortID) == nil : device != nil
    }
    private var status: String { usesKenwood ? kenwoodInput.status : session.aisStatus }

    @State private var receiverChoice = ServiceReceiverChoice()
    @State private var antenna = ReceiverAntenna.a
    @ObservedObject var session: RadioSession
    @State private var vessels: [AISVessel] = []
    @State private var counts = [0, 0]
    @State private var selected: UInt32?
    @State private var camera: MapCameraPosition = .automatic
    @State private var fitted = false
    private let refresh = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    private var running: Bool { usesKenwood ? kenwoodInput.active : session.receiverActivities.contains(.ais) }
    private var device: RadioDevice? {
        session.receiverForDigitalReception(.ais, frequency: AISSignalDecoder.frequency, mode: .ais,
                                  requestedID: receiverChoice.requestedID, antenna: antenna)
    }
    private var positioned: [AISVessel] { vessels.filter { $0.position != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 10 : 14) {
            HStack {
                let frequencies = usesKenwood ? "AIS \(kenwoodChannel == 0 ? "A · 161.975" : "B · 162.025") MHz · single channel" : "AIS A · 161.975 MHz   |   AIS B · 162.025 MHz"
                if studio {
                    StudioMapTitle(title: "Live Ship Map", symbol: "ferry.fill", subtitle: frequencies,
                                   status: running ? "Tracking" : "Idle", active: running)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Live Ship Map", systemImage: "ferry").font(.title2.bold())
                        Text(frequencies).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if studio {
                    StudioIconButton(showsVessels ? "Hide vessel list" : "Show vessel list",
                                     "sidebar.right", active: showsVessels) { showsVessels.toggle() }
                }
                Button("Fit Vessels", systemImage: "arrow.up.left.and.arrow.down.right") {
                    selected = nil
                    camera = .automatic
                }.disabled(positioned.isEmpty)
                Button(running ? "Stop Tracking" : "Start Tracking",
                       systemImage: running ? "stop.fill" : "dot.radiowaves.left.and.right") {
                    if running {
                        if usesKenwood { kenwoodInput.stop() } else { session.stopAISTracking() }
                    } else if usesKenwood {
                        let decoder = AISDetectedAudioDecoder(channel: kenwoodChannel)
                        kenwoodDecoder = decoder
                        kenwoodInput.start(session: session, owner: .ais, mode: "AIS \(kenwoodChannel == 0 ? "A" : "B") · Detect",
                            frequency: kenwoodFrequency, portID: kenwoodPortID, audioID: kenwoodAudioID,
                            receiveMode: .fm, output: .detect) { samples, time in decoder.append(samples, at: time) }
                        if kenwoodInput.active { clearTracks() }
                    } else {
                        let input = antenna
                        receiverChoice.run(on: device, session: session) { id in
                            session.startAISTracking(receiverID: id, antenna: input)
                            if running {
                                clearTracks()
                            }
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(studio ? (running ? Color.red : StudioDeskColors.accent) : nil)
                .disabled(!running && !canStart)
            }
            sourceControls
            if !studio {
                DisclosureGroup {
                    antennaGuideText.padding(.top, 7)
                } label: {
                    Label("Antenna and reception guide", systemImage: "antenna.radiowaves.left.and.right").font(.subheadline.weight(.semibold))
                }
                .font(.callout)
                .padding(9)
                .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
            }
            HStack(spacing: studio ? 10 : 14) {
                map.studioMapCanvas(studio)
                if !studio || showsVessels {
                    VStack(alignment: .leading, spacing: 10) {
                        if let vessel = vessels.first(where: { $0.id == selected }) {
                            if studio { StudioMapDetails { details(vessel) } }
                            else { details(vessel) }
                        }
                        vesselList
                    }
                    .frame(width: 290)
                    .studioMapPanel(studio)
                }
            }
            if studio {
                HStack(spacing: 16) {
                    StudioMapMetric(title: "vessels", value: vessels.count, symbol: "ferry.fill")
                    StudioMapMetric(title: "mapped", value: positioned.count, symbol: "mappin.and.ellipse")
                    Spacer()
                    StudioMapMetric(title: "AIS A packets", value: counts[0], symbol: "waveform")
                    StudioMapMetric(title: "AIS B packets", value: counts[1], symbol: "waveform")
                }
            } else {
                HStack {
                    Text("\(vessels.count) vessels · \(positioned.count) mapped")
                    Spacer()
                    Text("Channel A  \(counts[0])  ·  Channel B  \(counts[1]) valid packets")
                }
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(studio ? 14 : 18)
        .frame(minWidth: 850, minHeight: 580)
        .studioMapWindow(studio)
        .onGeometryChange(for: Bool.self) { $0.size.width < 990 } action: { compactSource = $0 }
        .onAppear { antenna = session.selectedAntenna == .highZ ? .a : session.selectedAntenna }
        .onReceive(refresh) { _ in refreshTracks() }
        .onChange(of: selected) { _, id in
            if let vessel = vessels.first(where: { $0.id == id }), let point = vessel.position {
                focus(point)
            }
        }
        .onDisappear { kenwoodInput.stop(); session.stopAISTracking() }
        .onChange(of: kenwoodInput.active) { _, active in if !active { kenwoodDecoder = nil } }
    }

    private var sourceControls: some View {
        // Reflow the existing picker in place to preserve discovery and any
        // pending interruption confirmation when the window gets narrower.
        let arrangement = studio && compactSource && !usesKenwood
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: studio ? 10 : 14))
        return VStack(alignment: .leading, spacing: studio ? 6 : 14) {
            arrangement {
                Picker("Source", selection: $inputSource) {
                    Text("SDR receiver").tag(DigitalReceiverSource.sdr)
                    Text("Kenwood TH-D74 · USB Detect").tag(DigitalReceiverSource.kenwood)
                }.fixedSize().disabled(running)
                if usesKenwood {
                    Picker("Channel", selection: $kenwoodChannel) {
                        Text("AIS A · 161.975 MHz").tag(0)
                        Text("AIS B · 162.025 MHz").tag(1)
                    }.fixedSize().disabled(running)
                } else {
                    let assigned = session.assignedReceiver(for: .ais)
                    HStack(spacing: 14) {
                        ServiceReceiverPicker(session: session, choice: $receiverChoice, assigned: assigned)
                        if receiverChoice.showsSDRplayInput(in: session, assigned: assigned, candidate: device) {
                            SDRplayAntennaPicker(antenna: $antenna).disabled(running)
                        }
                    }
                }
            }
            if usesKenwood {
                KenwoodDigitalControls(input: kenwoodInput, portID: $kenwoodPortID, audioID: $kenwoodAudioID, receiveMode: .fm, output: .detect)
                Text("Single-channel AIS using Band B Detect output. Both SDRs remain available. Live radio compatibility still needs on-air verification. Detect signals may be audible from the handheld speaker; lower its volume if needed.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Text(status).font(.callout).foregroundStyle(.secondary)
                if studio {
                    Spacer(minLength: 8)
                    StudioMapGuide { antennaGuideText }
                }
            }
        }
        .studioMapPanel(studio)
    }

    private var antennaGuideText: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Use a vertically polarized marine VHF antenna rated for 156–163 MHz, or try your attic VHF antenna if it covers 162 MHz. A quarter-wave whip for AIS is about 46 cm (18 in).")
            Text("Height and a clear path toward the water help. Position reports can arrive before the ship’s name or destination, which are broadcast less often.")
                .foregroundStyle(.secondary)
        }
    }

    private var map: some View {
        Map(position: $camera, selection: $selected) {
            ForEach(positioned) { vessel in
                if let point = vessel.position {
                    if vessel.trail.count > 1 {
                        MapPolyline(coordinates: vessel.trail.map(\.coordinate), contourStyle: .geodesic)
                            .stroke(vessel.id == selected ? .orange : .cyan.opacity(0.65), lineWidth: 2)
                    }
                    Marker(vessel.title, systemImage: "ferry.fill", coordinate: point.coordinate)
                        .tint(vessel.id == selected ? .orange : .teal).tag(vessel.id)
                }
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .mapControls { MapCompass(); MapScaleView() }
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(alignment: .topLeading) {
            if positioned.isEmpty || !running {
                Text(positioned.isEmpty ? (running ? "Waiting for ship position reports…" : "Start tracking to listen for nearby vessels.") : "Last reception")
                    .font(.callout).padding(8)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                    .padding(8).allowsHitTesting(false)
            }
        }
    }

    private var vesselList: some View {
        VStack(alignment: .leading, spacing: 7) {
            if studio { StudioMapListHeader(title: "Vessels Heard", count: vessels.count, symbol: "ferry.fill") }
            else { Text("Vessels Heard").font(.headline) }
            if vessels.isEmpty {
                ContentUnavailableView("No Vessels Yet", systemImage: "ferry",
                                       description: Text("Received vessels appear here by MMSI or ship name."))
            } else {
                List(vessels.sorted { $0.lastSeen > $1.lastSeen }, selection: $selected) { vessel in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(vessel.title).fontWeight(.semibold).lineLimit(1)
                        Text("\(vessel.mmsi) · AIS \(vessel.channel) · \(vessel.position == nil ? "Position unavailable" : "On map")")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .tag(vessel.id)
                }
                .scrollContentBackground(studio ? .hidden : .automatic)
                .clipShape(RoundedRectangle(cornerRadius: 7))
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private func details(_ vessel: AISVessel) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                MapSelectionTitle(title: vessel.title, symbol: "ferry.fill")
                Spacer()
                Button { selected = nil } label: {
                    Label("Close vessel details", systemImage: "xmark.circle").labelStyle(.iconOnly)
                }.buttonStyle(.borderless)
            }
            row("MMSI", vessel.mmsi)
            if let transponder = vessel.transponder { row("Transponder", transponder) }
            if let callsign = vessel.callsign { row("Call sign", callsign) }
            if let imo = vessel.imo { row("IMO number", String(imo)) }
            if let destination = vessel.destination { row("Destination", destination) }
            if let status = vessel.navigationStatus, let text = Self.navigationStatuses[status] { row("Navigation", text) }
            if let speed = vessel.speed { row("Speed over ground", String(format: "%@%.1f kt", speed == 102.2 ? "≥" : "", speed)) }
            if let course = vessel.course { row("Course over ground", String(format: "%.1f°", course)) }
            if let heading = vessel.heading { row("True heading", "\(heading)°") }
            if let point = vessel.position {
                row("Position", String(format: "%.4f°, %.4f°", point.latitude, point.longitude))
                row("Position time", point.receivedAt.formatted(date: .omitted, time: .standard))
            }
            row("Last heard", vessel.lastSeen.formatted(date: .omitted, time: .standard))
        }
        .padding(10)
        .mapSelectionBackground(studio)
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 5)
            Text(value).multilineTextAlignment(.trailing).monospacedDigit().textSelection(.enabled)
        }.font(.caption)
    }

    private func clearTracks() { vessels = []; counts = [0, 0]; selected = nil; fitted = false }

    private func refreshTracks() {
        guard running else { return }
        if usesKenwood {
            guard let snapshot = kenwoodDecoder?.snapshot(at: .now) else { return }
            vessels = snapshot.vessels; counts = snapshot.counts
        } else {
            let snapshot = session.snapshot(for: .ais)
            guard snapshot.mode == .ais, snapshot.running else { return }
            vessels = snapshot.aisVessels; counts = snapshot.aisChannelCounts
        }
        if let selected, !vessels.contains(where: { $0.id == selected }) { self.selected = nil }
        if !fitted, let point = positioned.first?.position {
            fitted = true
            focus(point)
        }
    }

    private func focus(_ point: AISPosition) {
        camera = .region(MKCoordinateRegion(center: point.coordinate, latitudinalMeters: 38_000, longitudinalMeters: 38_000))
    }

    private static let navigationStatuses: [Int: String] = [
        0: "Under way using engine", 1: "At anchor", 2: "Not under command", 3: "Restricted maneuverability",
        4: "Constrained by draught", 5: "Moored", 6: "Aground", 7: "Fishing", 8: "Under way sailing",
        11: "Towing astern", 12: "Pushing or towing alongside", 14: "AIS-SART active"
    ]
}

private extension AISPosition {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}
