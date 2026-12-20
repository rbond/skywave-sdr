import AppKit
import Combine
import MapKit
import SwiftUI

struct AircraftMapView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    @State private var showsAircraft = true
    private var studio: Bool { layout == .studio }
    @State private var receiverChoice = ServiceReceiverChoice()
    @State private var antenna = ReceiverAntenna.a
    @ObservedObject var session: RadioSession
    @State private var tracks: [AircraftTrack] = []
    @State private var messageCount = 0
    @State private var selected: UInt32?
    @State private var camera: MapCameraPosition = .automatic
    @State private var fittedFirstPosition = false
    @State private var showingSignalControls = false
    @State private var registryResult: RegistryResult?
    @AppStorage("Aircraft.flightWatch") private var watchCode = ""
    @State private var editingWatch = false
    @State private var arrivals = FlightArrivals()
    private var watch: FlightWatch? { FlightWatch(input: watchCode) }

    private struct RegistryResult {
        let address: UInt32
        let result: Result<AircraftRegistration?, Error>
    }

    private let refresh = Timer.publish(every: 0.4, on: .main, in: .common).autoconnect()
    private var running: Bool { session.receiverActivities.contains(.aircraft) }
    private var device: RadioDevice? {
        session.receiverForDigitalReception(.aircraft, frequency: AircraftSignalDecoder.frequency, mode: .adsb,
                                            requestedID: receiverChoice.requestedID, antenna: antenna)
    }
    private var positioned: [AircraftTrack] { tracks.filter { $0.position != nil } }
    private var selectedTrack: AircraftTrack? { tracks.first { $0.id == selected } }

    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 10 : 14) {
            HStack {
                if studio {
                    StudioMapTitle(title: "Live Aircraft Map", symbol: "airplane", subtitle: "1090 MHz · ADS-B",
                                   status: running ? "Tracking" : "Idle", active: running)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Live Aircraft Map", systemImage: "airplane").font(.title2.bold())
                        Text("1090 MHz · ADS-B from your antenna").foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if studio {
                    StudioIconButton(showsAircraft ? "Hide aircraft list" : "Show aircraft list",
                                     "sidebar.right", active: showsAircraft) { showsAircraft.toggle() }
                }
                if let receiver = session.assignedReceiver(for: .aircraft) {
                    Button("Signal Controls", systemImage: "slider.horizontal.3") {
                        showingSignalControls.toggle()
                    }
                    .popover(isPresented: $showingSignalControls, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 10) {
                            if studio {
                                StudioSectionHeader(title: receiver.name, symbol: "antenna.radiowaves.left.and.right")
                                    .foregroundStyle(StudioDeskColors.highlight)
                            } else {
                                Text(receiver.name).font(.subheadline).foregroundStyle(.secondary)
                            }
                            AircraftSignalControls(session: session, receiver: receiver)
                                .studioMapPanel(studio)
                        }
                        .frame(width: studio ? 550 : 500).padding()
                        .studioDetailCanvas(studio)
                    }
                }
                Button("Fit Aircraft", systemImage: "arrow.up.left.and.arrow.down.right") {
                    selected = nil
                    camera = .automatic
                }
                .disabled(positioned.isEmpty)
                Button(running ? "Stop Tracking" : "Start Tracking", systemImage: running ? "stop.fill" : "dot.radiowaves.left.and.right") {
                    if running {
                        session.stopAircraftTracking()
                    } else {
                        let input = antenna
                        receiverChoice.run(on: device, session: session) { id in
                            session.startAircraftTracking(receiverID: id, antenna: input)
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(studio ? (running ? Color.red : StudioDeskColors.accent) : nil)
                .disabled(!running && device == nil)
            }
            VStack(alignment: .leading, spacing: studio ? 6 : 14) {
                HStack(spacing: 14) {
                    let assigned = session.assignedReceiver(for: .aircraft)
                    ServiceReceiverPicker(session: session, choice: $receiverChoice, assigned: assigned)
                    if receiverChoice.showsSDRplayInput(in: session, assigned: assigned, candidate: device) {
                        let input = session.aircraftReception?.antenna
                        SDRplayAntennaPicker(antenna: input.map { Binding.constant($0) } ?? $antenna)
                            .disabled(running)
                    }
                }
                HStack {
                    Text(session.aircraftStatus).font(.callout).foregroundStyle(.secondary)
                    if session.aircraftReception?.owner != nil {
                        Label("Started on TV", systemImage: "tv").font(.callout)
                            .help("Closing the map keeps TV tracking active. Stop Tracking ends it on both screens.")
                    }
                    Spacer(minLength: 8)
                    Button(watch.map { "Watching \($0.label)" } ?? "Flight alert",
                           systemImage: watch == nil ? "bell" : "bell.fill") {
                        editingWatch = true
                    }
                    .fixedSize()
                    .help(watch == nil ? "Set a flight alert" : "Edit or clear the flight alert")
                    .popover(isPresented: $editingWatch, arrowEdge: .bottom) {
                        AircraftWatchEditor(watch: watch) { newWatch in
                            watchCode = newWatch?.code ?? ""
                            editingWatch = false
                        }
                    }
                    if studio {
                        StudioMapGuide { AntennaGuideView(topic: .aircraft).contents }
                    }
                }
            }
            .studioMapPanel(studio)
            if !studio { AntennaGuideView(topic: .aircraft) }
            HStack(spacing: studio ? 10 : 14) {
                map.studioMapCanvas(studio)
                if !studio || showsAircraft {
                    VStack(alignment: .leading, spacing: 10) {
                        if let selectedTrack {
                            StudioMapDetails { aircraftDetails(selectedTrack) }
                        }
                        aircraftList
                    }
                    .frame(width: 294)
                    .studioMapPanel(studio)
                }
            }
            HStack(spacing: studio ? 16 : nil) {
                if studio {
                    StudioMapMetric(title: "heard", value: tracks.count, symbol: "airplane")
                    StudioMapMetric(title: "mapped", value: positioned.count, symbol: "mappin.and.ellipse")
                    StudioMapMetric(title: "messages", value: messageCount, symbol: "waveform")
                } else {
                    Text("\(tracks.count) heard · \(positioned.count) positioned · \(messageCount) messages")
                        .font(.caption.monospacedDigit())
                }
                Spacer()
                Text("Traffic is received locally. For hobby monitoring only.")
                    .font(.caption)
            }
            .foregroundStyle(.secondary)
        }
        .padding(studio ? 14 : 18)
        .frame(minWidth: 860, minHeight: 590)
        .studioMapWindow(studio)
        .onAppear { antenna = session.selectedAntenna == .highZ ? .a : session.selectedAntenna }
        .onReceive(refresh) { _ in refreshTracks() }
        .onChange(of: watchCode) { _, _ in
            arrivals = FlightArrivals()
            refreshTracks()
        }
        .onChange(of: running) { _, active in
            arrivals = FlightArrivals()
            guard active else { showingSignalControls = false; return }
            tracks = []
            messageCount = 0
            selected = nil
            fittedFirstPosition = false
        }
        .onChange(of: selected) { _, value in
            if let position = tracks.first(where: { $0.id == value })?.position { center(on: position) }
        }
        .task(id: selected) { await lookupRegistration(selected) }
        .onDisappear {
            if session.aircraftReception?.owner == nil { session.stopAircraftTracking() }
        }
    }

    private func center(on position: AircraftPosition) {
        camera = .region(MKCoordinateRegion(center: position.coordinate, latitudinalMeters: 100_000,
                                            longitudinalMeters: 100_000))
    }

    private func aircraftDetails(_ track: AircraftTrack) -> some View {
        let flight = track.flight
        let lookup = registryResult.flatMap { $0.address == track.id ? $0.result : nil }
        let registration = lookup.flatMap { try? $0.get() }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Aircraft Details").font(.caption).foregroundStyle(.secondary)
                    MapSelectionTitle(title: flight?.title ?? track.title, symbol: "airplane")
                }
                Spacer()
                Button {
                    selected = nil
                } label: {
                    Label("Close aircraft details", systemImage: "xmark.circle").labelStyle(.iconOnly)
                }
                .buttonStyle(.borderless)
            }
            VStack(spacing: 4) {
                if let flight, flight.number != track.title { detailRow("ADS-B callsign", track.title) }
                detailRow("ICAO address", track.address)
                if let altitude = track.altitudeFeet {
                    detailRow(track.altitudeIsGNSS ? "GNSS altitude" : "Pressure altitude", "\(altitude.formatted()) ft")
                }
                if let speed = track.groundSpeedKnots {
                    detailRow("Ground speed", "\(Int(speed.rounded()).formatted()) kt")
                }
                if let trackDegrees = track.trueTrackDegrees {
                    detailRow("True track", "\(Int(trackDegrees.rounded()) % 360)°")
                }
                if let rate = track.verticalRateFeetPerMinute {
                    detailRow(track.verticalRateIsGNSS ? "GNSS climb rate" : "Barometric climb rate",
                              String(format: "%+d ft/min", rate))
                }
                if let position = track.position {
                    detailRow("Position", String(format: "%.4f°, %.4f°", position.latitude, position.longitude))
                }
                detailRow("Last heard", track.lastSeen.formatted(date: .omitted, time: .standard))
            }
            Divider()
            if let registration {
                Text("FAA registry · offline").font(.caption).foregroundStyle(.secondary)
                detailRow("Tail number", registration.tailNumber)
                let aircraftType = [registration.manufacturer, registration.model].compactMap { $0 }.joined(separator: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !aircraftType.isEmpty { detailRow("Aircraft", aircraftType) }
                if let year = registration.year { detailRow("Built", String(year)) }
            } else {
                switch lookup {
                case nil: Text("Looking up U.S. registration…").font(.caption).foregroundStyle(.secondary)
                case .some(.success): Text("No match in the U.S. aircraft registry.").font(.caption).foregroundStyle(.secondary)
                case .some(.failure): Text("The FAA aircraft index could not be read.").font(.caption).foregroundStyle(.orange)
                }
            }
            if let url = flightTrackerURL(callsign: track.callsign, tail: registration?.tailNumber) {
                Link(destination: url) {
                    Label("Open Flight Tracker", systemImage: "arrow.up.right.square")
                }
                .help("Open FlightAware in your browser")
            }
        }
        .padding(11)
        .mapSelectionBackground(studio)
    }

    private func detailRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value).multilineTextAlignment(.trailing).monospacedDigit().textSelection(.enabled)
        }
        .font(.caption)
    }

    private func lookupRegistration(_ address: UInt32?) async {
        guard !Task.isCancelled, selected == address else { return }
        registryResult = nil
        guard let address else { return }
        let result = await Task.detached(priority: .utility) {
            Result { try AircraftRegistry.lookup(address: address) }
        }.value
        guard !Task.isCancelled, selected == address else { return }
        registryResult = RegistryResult(address: address, result: result)
    }

    private func flightTrackerURL(callsign: String?, tail: String?) -> URL? {
        let identifier = [callsign, tail].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
            .first { $0.range(of: "^[A-Z0-9]{2,8}$", options: .regularExpression) != nil }
        guard let identifier else { return nil }
        return URL(string: "https://www.flightaware.com/live/flight/\(identifier)")
    }

    private var map: some View {
        let watch = self.watch
        return Map(position: $camera, selection: $selected) {
            ForEach(positioned) { track in
                if let position = track.position {
                    let route = route(for: track, endingAt: position)
                    if route.count > 1 {
                        MapPolyline(coordinates: route)
                            .stroke(track.id == selected ? Color.orange : Color.cyan.opacity(0.65), lineWidth: 2)
                    }
                    let title = track.flight?.title ?? track.title
                    if watch?.matches(track.callsign) == true {
                        Annotation(title, coordinate: position.coordinate) {
                            FlightAlertMarker(title: title, trackDegrees: track.trueTrackDegrees,
                                              diameter: track.id == selected ? 40 : 32)
                        }
                        .tag(track.id)
                    } else {
                        Marker(title, systemImage: "airplane", coordinate: position.coordinate)
                            .tint(track.id == selected ? .orange : .blue)
                            .tag(track.id)
                    }
                }
            }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .mapControls {
            MapCompass()
            MapScaleView()
        }
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(alignment: .top) {
            if running, let id = arrivals.pending.first,
               let track = tracks.first(where: { $0.id == id }), let fix = track.position {
                AircraftArrivalBanner(title: track.flight?.title ?? track.title, show: {
                    showsAircraft = true
                    if selected == id { center(on: fix) }
                    else { selected = id }
                    arrivals.dismiss(id)
                }, dismiss: { arrivals.dismiss(id) })
                .padding(12)
            }
        }
        .overlay(alignment: .topLeading) {
            if positioned.isEmpty {
                Text(running ? "Waiting for matching airborne position messages…" : "Start tracking to see aircraft near your receiver.")
                    .font(.callout)
                    .padding(8)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                    .padding(8)
                    .allowsHitTesting(false)
            } else if !running {
                Label("Last reception", systemImage: "pause.circle.fill")
                    .font(.callout)
                    .padding(8)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
    }

    private var aircraftList: some View {
        let watch = self.watch
        return VStack(alignment: .leading, spacing: 8) {
            if studio { StudioMapListHeader(title: "Aircraft Heard", count: tracks.count, symbol: "airplane") }
            else { Text("Aircraft Heard").font(.headline) }
            if tracks.isEmpty {
                ContentUnavailableView("No Aircraft Yet", systemImage: "airplane.circle",
                                       description: Text("A 1090 MHz antenna with a clear view of the sky can help."))
                    .frame(maxHeight: .infinity)
            } else {
                List(tracks, selection: $selected) { track in
                    let flight = track.flight
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            if track.position != nil && watch?.matches(track.callsign) == true {
                                Image(systemName: "bell.fill").foregroundStyle(.red)
                                    .accessibilityLabel("Watched flight")
                            }
                            Text(flight?.number ?? track.title).fontWeight(.semibold)
                            Spacer(minLength: 4)
                            if let feet = track.altitudeFeet {
                                Text("\(feet.formatted()) ft")
                                    .font(.caption.monospacedDigit())
                                    .help(track.altitudeIsGNSS ? "GNSS height above the ellipsoid" : "Reported barometric pressure altitude")
                            }
                        }
                        if let flight { Text(flight.airline).font(.callout).lineLimit(1) }
                        Text(track.position == nil ? "\(track.address) · position unavailable" : "\(track.address) · \(track.altitudeIsGNSS ? "GNSS" : "ADS-B")")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 3)
                    .tag(track.id)
                }
                .listStyle(.inset)
                .scrollContentBackground(studio ? .hidden : .automatic)
            }
        }
    }

    private func refreshTracks() {
        guard running, !session.aircraftStopping else { return }
        let snapshot = session.snapshot(for: .aircraft)
        guard session.isLiveAircraftSnapshot(snapshot) else {
            tracks = []
            arrivals = FlightArrivals()
            return
        }
        tracks = snapshot.aircraft
        messageCount = snapshot.aircraftMessages
        if let watch {
            let matches = arrivals.update(watch: watch, mapped: positioned.map { (id: $0.id, callsign: $0.callsign) })
            if !matches.isEmpty {
                NSSound(named: "Glass")?.play()
                NSApp.requestUserAttention(.informationalRequest)
            }
        }
        if let selected, !tracks.contains(where: { $0.id == selected }) { self.selected = nil }
        if !fittedFirstPosition && !positioned.isEmpty {
            fittedFirstPosition = true
            camera = .automatic
        }
    }

    private func route(for track: AircraftTrack, endingAt position: AircraftPosition) -> [CLLocationCoordinate2D] {
        var trail = track.trail
        if trail.last != position { trail.append(position) }
        // Start a new visible segment if a trail crosses the antimeridian.
        if let crossing = trail.indices.dropFirst().last(where: { abs(trail[$0].longitude - trail[$0 - 1].longitude) > 180 }) {
            trail = Array(trail[crossing...])
        }
        return trail.map(\.coordinate)
    }
}

private extension AircraftTrack {
    var flight: AirlineFlight? { AirlineFlight(callsign: callsign) }
}

private struct AircraftWatchEditor: View {
    let watch: FlightWatch?
    let save: (FlightWatch?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        let candidate = FlightWatch(input: draft)
        VStack(alignment: .leading, spacing: 12) {
            Label("Flight alert", systemImage: "bell.fill").font(.headline)
            Text("Keep this map open and tracking active. You’ll hear a chime and see a red plane when the flight appears.")
            TextField("Flight number or callsign", text: $draft, prompt: Text("AA123 or AAL123"))
                .textFieldStyle(.roundedBorder).focused($focused)
                .onSubmit { if let candidate { save(candidate) } }
            if candidate == nil && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("Check the flight number. Try AA123, AAL123 or 123.").foregroundStyle(.orange)
            } else if let candidate {
                Label(candidate.summary, systemImage: "checkmark.circle").foregroundStyle(.secondary)
            } else {
                Text("Enter just the number to match any airline.").foregroundStyle(.secondary)
            }
            HStack {
                if watch != nil { Button("Clear alert") { save(nil) } }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save alert") { if let candidate { save(candidate) } }
                    .disabled(candidate == nil).keyboardShortcut(.defaultAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: 330).padding(16)
        .onAppear { draft = watch?.label ?? ""; focused = true }
    }
}

private struct AircraftArrivalBanner: View {
    let title: String
    let show: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "bell.badge.fill").font(.title2).foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 2) {
                Text("Flight on the map").font(.caption).foregroundStyle(.secondary)
                Text(title).font(.headline)
            }
            .accessibilityElement(children: .combine)
            Button("Show", action: show).buttonStyle(.borderedProminent)
            Button("Dismiss", systemImage: "xmark.circle.fill", action: dismiss)
                .buttonStyle(.plain).labelStyle(.iconOnly).help("Dismiss alert")
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.red, lineWidth: 1.5))
        .shadow(radius: 4)
    }
}

private extension AircraftPosition {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}
