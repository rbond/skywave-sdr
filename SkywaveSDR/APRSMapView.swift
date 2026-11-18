import MapKit
import SwiftUI

@MainActor
struct APRSMapView: View {
    @State private var receiverChoice = ServiceReceiverChoice()
    @State private var antenna = ReceiverAntenna.a
    @ObservedObject var session: RadioSession
    @State private var stations: [String: Station] = [:]
    @State private var recent: [APRSPacket] = []
    @State private var selection: String?
    @State private var camera: MapCameraPosition = .automatic
    @State private var sample = false
    @State private var run: UUID?

    private struct Station {
        var packet: APRSPacket
        var position: APRSPosition?
        var weather: APRSWeather?
    }

    private var listening: Bool { session.receiverActivities.contains(.aprs) }
    private var device: RadioDevice? {
        session.receiverForDigitalReception(.aprs, frequency: APRSDecoder.frequency, mode: .amateurFM,
                                            requestedID: receiverChoice.requestedID, antenna: antenna)
    }
    private var mapped: [Station] {
        stations.values.filter { $0.position != nil }.sorted { $0.packet.time > $1.packet.time }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Local APRS Map", systemImage: "antenna.radiowaves.left.and.right").font(.title2.bold())
                    Text("144.390 MHz · North American VHF packet radio").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Load Sample Packets", action: loadSamples).disabled(listening)
                Button(listening ? "Stop Listening" : "Start Listening",
                       systemImage: listening ? "stop.fill" : "dot.radiowaves.left.and.right") {
                    if listening { session.stopAPRSListening() }
                    else {
                        let input = antenna
                        receiverChoice.run(on: device, session: session) { id in start(receiverID: id, antenna: input) }
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(!listening && device == nil)
            }
            HStack(spacing: 14) {
                let assigned = session.assignedReceiver(for: .aprs)
                ServiceReceiverPicker(session: session, choice: $receiverChoice, assigned: assigned)
                if (assigned ?? device)?.family == .sdrplay {
                    SDRplayAntennaPicker(antenna: $antenna).disabled(listening)
                }
            }
            Text(sample ? "Sample packets · preview only" : session.aprsStatus)
                .font(.callout).foregroundStyle(sample ? Color.orange : Color.secondary)
            HSplitView {
                map.frame(minWidth: 430)
                VStack(alignment: .leading, spacing: 9) {
                    if let selection, let station = stations[selection] { details(station) }
                    Text("Recent Packets").font(.headline)
                    List(recent) { packet in
                        Button { selection = packet.station } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(packet.station).font(.callout.weight(.semibold))
                                Text(packet.body).font(.caption.monospaced()).lineLimit(1)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .overlay {
                        if recent.isEmpty {
                            ContentUnavailableView("No Packets Yet", systemImage: "dot.radiowaves.left.and.right",
                                                   description: Text("Listen for nearby amateur radio stations."))
                        }
                    }
                }
                .frame(minWidth: 290, idealWidth: 320)
            }
            HStack {
                Text("\(stations.count) stations · \(mapped.count) mapped").monospacedDigit()
                Spacer()
                Button("Fit Stations") { camera = .automatic }.disabled(mapped.isEmpty)
            }
            .font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("Antenna and reception guide") {
                Text("Use a vertically polarized 2-meter antenna. Your attic VHF antenna is a good first test if it covers 144 MHz. A station can send its position and weather readings in separate packets.")
                    .font(.callout).foregroundStyle(.secondary).padding(.top, 7)
            }
        }
        .padding(18)
        .frame(minWidth: 800, minHeight: 590)
        .onAppear { antenna = session.selectedAntenna == .highZ ? .a : session.selectedAntenna }
        .onChange(of: listening) { _, listening in if !listening { run = nil } }
        .onChange(of: selection) { _, station in
            if let station, let location = stations[station]?.position {
                camera = .region(MKCoordinateRegion(center: coordinate(location),
                                                     latitudinalMeters: 18_000, longitudinalMeters: 18_000))
            }
        }
        .onDisappear { session.stopAPRSListening() }
    }

    private var map: some View {
        Map(position: $camera, selection: $selection) {
            ForEach(mapped.prefix(350), id: \.packet.station) { station in
                if let location = station.position {
                    Marker(station.packet.station, systemImage: station.weather == nil ? "antenna.radiowaves.left.and.right" : "cloud.sun.fill",
                           coordinate: coordinate(location))
                        .tint(station.weather == nil ? .cyan : .orange)
                        .tag(station.packet.station)
                }
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .mapControls { MapCompass(); MapScaleView() }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .topLeading) {
            if mapped.isEmpty {
                Text("Received coordinates appear on the map.").font(.caption).padding(8)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6)).padding(8)
                    .allowsHitTesting(false)
            }
        }
    }

    private func details(_ station: Station) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(station.packet.station).font(.headline)
            Text(station.packet.time, style: .time).font(.caption).foregroundStyle(.secondary)
            Text(station.packet.path.isEmpty ? "No relay path reported" : station.packet.path.joined(separator: " → "))
                .font(.caption.monospaced()).textSelection(.enabled)
            if let weather = station.weather {
                HStack {
                    if let value = weather.temperatureF { Label("\(value) °F", systemImage: "thermometer.medium") }
                    if let value = weather.humidity { Label("\(value)%", systemImage: "humidity") }
                    if let value = weather.windMPH { Label("\(value) mph", systemImage: "wind") }
                }
                .font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
    }

    private func coordinate(_ position: APRSPosition) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: position.latitude, longitude: position.longitude)
    }

    private func start(receiverID: UInt32?, antenna: ReceiverAntenna) {
        let token = UUID()
        let decoder = APRSDecoder { packet in
            Task { @MainActor in
                if run == token { receive(packet) }
            }
        }
        guard session.startAPRSListening(receiverID: receiverID, antenna: antenna,
                                        onAudio: { samples, date in decoder.append(samples, endingAt: date) }) else { return }
        if sample { clear() }
        sample = false
        run = token
    }

    private func receive(_ packet: APRSPacket) {
        let prior = stations[packet.station]
        if prior == nil, stations.count >= 500,
           let oldest = stations.min(by: { $0.value.packet.time < $1.value.packet.time }) {
            stations.removeValue(forKey: oldest.key)
        }
        stations[packet.station] = Station(packet: packet, position: packet.position ?? prior?.position,
                                          weather: packet.weather ?? prior?.weather)
        recent.insert(packet, at: 0)
        if recent.count > 400 { recent.removeLast() }
    }

    private func clear() {
        stations = [:]
        recent = []
        selection = nil
        camera = .automatic
    }

    private func loadSamples() {
        clear()
        sample = true
        for line in [
            "N0CALL>APRS,WIDE1-1:!3939.38N/10459.00W>Sample mobile position",
            "N0WX>APRS,K0DIGI*,WIDE2-1:!3941.50N/10452.75W_220/004g005t068h45",
            "N0TEST>APRS,WIDE1-1:!3944.70N/10505.50W-Sample fixed station"
        ] {
            if let packet = APRSPacket(tnc2: line) { receive(packet) }
        }
    }
}
