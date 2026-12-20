import MapKit
import SwiftUI

extension RemoteAircraftTrack {
    var flight: AirlineFlight? { AirlineFlight(callsign: callsign) }
}

struct TVAircraftView: View {
    @ObservedObject var client: TVClient
    @SceneStorage("SkywaveTV.aircraft.receiver") private var receiverID: String?
    @AppStorage("SkywaveTV.aircraft.flightWatch") private var watchCode = ""
    @State private var choosing = false
    @State private var editingWatch = false
    @State private var draft = ""
    @Namespace private var editor

    private var watch: FlightWatch? { FlightWatch(input: watchCode) }

    private var receivers: [RemoteAircraftReceiver] { client.aircraft?.receivers ?? [] }
    private var receiver: RemoteAircraftReceiver? {
        guard let receiverID else { return receivers.first }
        return receivers.first { $0.id == receiverID }
    }

    var body: some View {
        Group {
            if let state = client.aircraft, state.running {
                TVAircraftDashboard(state: state, pending: client.aircraftPending,
                                    message: client.aircraftMessage, stop: client.stopAircraft,
                                    watch: watch, editWatch: editWatch)
            } else {
                setup
            }
        }
        .onChange(of: client.aircraft?.running) { _, running in if running == true { choosing = false } }
        .fullScreenCover(isPresented: $choosing) {
            TVPickerScreen(title: "Aircraft receiver", options: receivers.map {
                TVChoice(id: $0.id, title: $0.name, detail: "1090 MHz")
            }, selectedID: receiver?.id,
            note: "Only free SDRs on your Mac appear here. Use Audio SDR to listen on a different receiver.",
            choose: { id in receiverID = id; choosing = false }, close: { choosing = false })
        }
        .fullScreenCover(isPresented: $editingWatch) { watchEditor }
    }

    private func editWatch() {
        draft = watch?.label ?? ""
        editingWatch = true
    }

    private var watchEditor: some View {
        let candidate = FlightWatch(input: draft)
        let invalid = candidate == nil && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 28) {
            Label("Flight alert", systemImage: "bell.fill").font(.system(size: 48, weight: .bold))
            Text("Keep Aircraft open and tracking active. This Apple TV will alert you when the flight appears on the map.")
            TextField("Flight number or callsign", text: $draft)
                .autocorrectionDisabled().textInputAutocapitalization(.characters)
                .prefersDefaultFocus(true, in: editor)
            Text("Use the operating airline’s flight number or callsign, like AA123 or AAL123. Enter 123 to match that number on any airline.")
                .foregroundStyle(invalid ? Color.orange : Color.tvSky)
            if let candidate {
                Label(candidate.summary, systemImage: "checkmark.circle").foregroundStyle(Color.tvMint)
            } else if invalid {
                Label("Check the flight number.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            HStack(spacing: 24) {
                Button("Save alert") {
                    guard let candidate else { return }
                    watchCode = candidate.code
                    editingWatch = false
                }.disabled(candidate == nil)
                if watch != nil {
                    Button("Clear alert") { watchCode = ""; editingWatch = false }
                }
                Button("Cancel") { editingWatch = false }
            }
            .buttonStyle(TVButtonStyle()).focusSection()
        }
        .font(.system(size: 28))
        .frame(width: 940).padding(56)
        .background(Color.tvPanel, in: RoundedRectangle(cornerRadius: 28))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(TVBackground()).preferredColorScheme(.dark)
        .focusScope(editor).onExitCommand { editingWatch = false }
    }

    private var setup: some View {
        VStack(spacing: 25) {
            Image(systemName: "airplane").font(.system(size: 86)).rotationEffect(.degrees(-30))
                .foregroundStyle(Color.tvSky).padding(.bottom, 10)
            Text("Live Aircraft").font(.system(size: 52, weight: .bold))
            if !client.supportsAircraft {
                Text("Update Skywave SDR on your Mac, then reconnect to see live aircraft.")
            } else if let state = client.aircraft {
                Text("Follow nearby aircraft using the ADS-B signals your Mac receives on 1090 MHz.")
                    .foregroundStyle(.secondary)
                if !receivers.isEmpty {
                    HStack(spacing: 24) {
                        TVChoiceButton(title: receiver?.name ?? "Choose another SDR",
                                       icon: "antenna.radiowaves.left.and.right") { choosing = true }
                            .frame(width: 580).disabled(client.aircraftPending)
                        Button {
                            if let receiver { client.startAircraft(receiverID: receiver.id) }
                        } label: {
                            Label(client.aircraftPending ? "Starting…" : "Start Tracking", systemImage: "play.fill")
                        }
                        .buttonStyle(TVButtonStyle(selected: true))
                        .disabled(receiver == nil || client.aircraftPending)
                    }.padding(.vertical, 12)
                }
                Text(client.aircraftMessage.isEmpty ? state.status : client.aircraftMessage)
                    .foregroundStyle(client.aircraftMessage.isEmpty ? Color.tvMint : .orange)
                    .lineLimit(3)
                TVFlightWatchButton(watch: watch, action: editWatch)
            } else {
                ProgressView("Checking aircraft reception on the Mac…")
            }
        }
        .font(.system(size: 28)).multilineTextAlignment(.center).padding(55)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.tvPanel, in: RoundedRectangle(cornerRadius: 28))
    }
}

private struct TVFlightWatchButton: View {
    let watch: FlightWatch?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 13) {
                Label(watch.map { "Watching \($0.label)" } ?? "Flight alert",
                      systemImage: watch == nil ? "bell" : "bell.fill")
                Image(systemName: "chevron.down").font(.system(size: 20, weight: .bold))
                    .accessibilityHidden(true)
            }
        }
        .buttonStyle(TVButtonStyle(selected: watch != nil, choice: true))
        .accessibilityHint(watch == nil ? "Set a flight alert." : "Edit or clear this flight alert.")
    }
}

private extension RemoteAircraftPosition {
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}

/// Store a short path only for fixes actually seen during this visit to the map.
struct TVAircraftNavigation {
    private(set) var selection: UInt32?
    private(set) var zoom = 1.0
    private var trails: [UInt32: [RemoteAircraftPosition]] = [:]

    mutating func select(_ id: UInt32?) {
        selection = id
        zoom = 1
    }

    mutating func scale(by factor: Double) {
        zoom = min(128, max(1.0 / 128, zoom * factor))
    }

    mutating func update(_ tracks: [RemoteAircraftTrack]) {
        if let selection, !tracks.contains(where: { $0.id == selection }) { select(nil) }
        var mapped = Set<UInt32>()
        for track in tracks {
            guard let fix = track.position else { continue }
            mapped.insert(track.id)
            if let last = trails[track.id]?.last {
                let gap = fix.receivedAt.timeIntervalSince(last.receivedAt)
                if gap < 0 || gap > 45 || abs(fix.longitude - last.longitude) > 180 {
                    trails[track.id] = nil
                } else if gap < 4 { continue }
            }
            trails[track.id, default: []].append(fix)
            if trails[track.id, default: []].count > 75 { trails[track.id]?.removeFirst() }
        }
        if let selection, trails[selection] != nil, !mapped.contains(selection) { zoom = 1 }
        trails = trails.filter { mapped.contains($0.key) }
    }

    func trail(for track: RemoteAircraftTrack) -> [CLLocationCoordinate2D] {
        guard let fix = track.position else { return [] }
        var points = trails[track.id] ?? []
        if points.last != fix { points.append(fix) }
        return points.map(\.coordinate)
    }

    func region(for tracks: [RemoteAircraftTrack]) -> MKCoordinateRegion? {
        let following = tracks.first { $0.id == selection && $0.position != nil }
        let visible = following.map { [$0] } ?? tracks
        let targets = visible.compactMap { track -> APRSMapTarget? in
            guard let fix = track.position else { return nil }
            return .init(id: track.address, position: .init(latitude: fix.latitude, longitude: fix.longitude))
        }
        guard var region = APRSMapNavigation.region(fitting: targets) else { return nil }
        // A lone aircraft needs regional context at normal cruising speeds.
        region.span.latitudeDelta = max(region.span.latitudeDelta, 0.8)
        region.span.longitudeDelta = max(region.span.longitudeDelta, 0.8)
        return APRSMapCameraPolicy.zoomed(region, factor: zoom)
    }
}

struct TVAircraftDashboard: View {
    let state: RemoteAircraftState
    let pending: Bool
    let message: String
    let stop: () -> Void
    var watch: FlightWatch?
    var editWatch: () -> Void = {}
    @State private var navigation = TVAircraftNavigation()
    @State private var camera = MapCameraPosition.automatic
    @State private var arrivals = FlightArrivals()

    private var selected: RemoteAircraftTrack? { state.tracks.first { $0.id == navigation.selection } }

    var body: some View {
        let mapped = state.tracks.filter { $0.position != nil }
        VStack(spacing: 22) {
            HStack(spacing: 22) {
                VStack(alignment: .leading, spacing: 4) {
                    Label("ADS-B   ·   1090 MHz", systemImage: "antenna.radiowaves.left.and.right")
                        .font(.system(size: 28, weight: .semibold)).foregroundStyle(state.receiving ? Color.tvMint : .tvSky)
                    Text(message.isEmpty ? state.receiver : message).font(.system(size: 23))
                        .foregroundStyle(message.isEmpty ? Color.secondary : .orange)
                }.lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 10)
                TVFlightWatchButton(watch: watch, action: editWatch)
                if state.canStop {
                    Button(action: stop) {
                        Label(pending ? "Stopping…" : "Stop Tracking", systemImage: "stop.fill")
                    }.disabled(pending)
                } else if state.receiving {
                    Label("Viewing only", systemImage: "eye").font(.system(size: 24)).foregroundStyle(.secondary)
                }
                Button { select(nil) } label: { Label("Fit all", systemImage: "viewfinder") }
                    .disabled(mapped.isEmpty && selected == nil)
                Button { scale(2) } label: { Image(systemName: "minus.magnifyingglass") }
                    .accessibilityLabel("Zoom out").disabled(mapped.isEmpty || navigation.zoom >= 128)
                Button { scale(0.5) } label: { Image(systemName: "plus.magnifyingglass") }
                    .accessibilityLabel("Zoom in").disabled(mapped.isEmpty || navigation.zoom <= 1.0 / 128)
            }.buttonStyle(TVButtonStyle()).focusSection()

            HStack(spacing: 26) {
                VStack(spacing: 15) {
                    if mapped.isEmpty {
                        waiting
                    } else {
                        map(mapped).overlay(alignment: .top) {
                            if let id = arrivals.pending.first, let track = mapped.first(where: { $0.id == id }) {
                                TVFlightArrivalBanner(track: track, follow: {
                                    navigation.select(id)
                                    frame()
                                    arrivals.dismiss(id)
                                }, dismiss: { arrivals.dismiss(id) })
                                .padding(18)
                            }
                        }
                    }
                    if let selected {
                        TVAircraftDetails(track: selected)
                    } else if !state.tracks.isEmpty {
                        HStack {
                            Text("Select an aircraft to see its details and follow its flight.")
                            Spacer()
                            Text("For hobby monitoring only.")
                        }.foregroundStyle(.secondary).font(.system(size: 23))
                    }
                }
                if !state.tracks.isEmpty { aircraftList(mappedCount: mapped.count) }
            }
        }
        .onChange(of: state.tracks, initial: true) { _, tracks in
            navigation.update(tracks)
            frame()
            updateArrivals()
        }
        .onChange(of: watch?.code) { _, _ in
            updateArrivals()
        }
    }

    private func updateArrivals() {
        let mapped = state.receiving ? state.tracks.filter { $0.position != nil } : []
        arrivals.update(watch: watch, mapped: mapped.map { (id: $0.id, callsign: $0.callsign) })
    }

    private var waiting: some View {
        let empty = state.tracks.isEmpty
        return VStack(spacing: 22) {
            Image(systemName: "airplane.circle").font(.system(size: 80)).foregroundStyle(Color.tvSky)
            Text(state.receiving ? (empty ? "Listening for aircraft" : "Waiting for positions") : state.status)
                .font(.system(size: 43, weight: .bold))
            if state.receiving {
                Text(empty ? "A 1090 MHz antenna with a clear view of the sky can help." :
                    "Aircraft appear here when the Mac receives matching airborne position reports.")
                    .font(.system(size: 28)).foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center).padding(55)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.tvPanel, in: RoundedRectangle(cornerRadius: 25))
    }

    private func frame() {
        if let region = navigation.region(for: state.tracks) { camera = .region(region) }
    }

    private func select(_ id: UInt32?) {
        navigation.select(navigation.selection == id ? nil : id)
        frame()
    }

    private func scale(_ factor: Double) {
        navigation.scale(by: factor)
        frame()
    }

    private func aircraftList(mappedCount: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(state.tracks.count) heard")
                Spacer()
                Text("\(mappedCount) mapped").foregroundStyle(Color.tvMint)
            }.font(.system(size: 29, weight: .semibold))
            Text("\(state.messages) messages").foregroundStyle(.secondary).font(.system(size: 23))
            ScrollView {
                LazyVStack(spacing: 15) {
                    ForEach(state.tracks) { track in
                        let chosen = navigation.selection == track.id
                        let flight = track.flight
                        let watched = watch?.matches(track.callsign) == true && track.position != nil
                        Button { select(track.id) } label: {
                            HStack(spacing: 12) {
                                if watched {
                                    Image(systemName: "bell.fill").foregroundStyle(.red).frame(width: 32)
                                } else {
                                    Image(systemName: track.position == nil ? "mappin.slash" : "airplane")
                                        .frame(width: 32)
                                }
                                VStack(alignment: .leading, spacing: 0) {
                                    HStack {
                                        Text(flight?.number ?? track.title)
                                        Spacer()
                                        if let feet = track.altitudeFeet { Text("\(feet) ft") }
                                    }
                                    if let flight {
                                        Text(flight.airline).font(.system(size: 20, weight: .medium)).opacity(0.85)
                                    }
                                }
                            }
                        }
                        .buttonStyle(TVButtonStyle(selected: chosen))
                        .accessibilityValue(flight != nil && flight?.number != track.title ? "Callsign \(track.title)" : "")
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                        .accessibilityHint(track.position == nil ? "Position unavailable. Show details." : "Follow aircraft.")
                    }
                }.padding(13)
            }
        }
        .monospacedDigit().padding(24).frame(width: 480)
        .background(Color.tvPanel, in: RoundedRectangle(cornerRadius: 25))
        .focusSection()
    }

    private func map(_ mapped: [RemoteAircraftTrack]) -> some View {
        Map(position: $camera, interactionModes: []) {
            if let selected {
                let path = navigation.trail(for: selected)
                if path.count > 1 { MapPolyline(coordinates: path).stroke(Color.tvMint, lineWidth: 5) }
            }
            ForEach(mapped) { track in
                if let fix = track.position {
                    let chosen = navigation.selection == track.id
                    let watched = watch?.matches(track.callsign) == true
                    let title = track.flight?.title ?? track.title
                    Annotation(title, coordinate: fix.coordinate) {
                        if watched {
                            FlightAlertMarker(title: title, trackDegrees: track.trueTrackDegrees,
                                              diameter: chosen ? 54 : 42)
                        } else {
                            Image(systemName: track.trueTrackDegrees == nil ? "circle.fill" : "airplane")
                                .font(.system(size: chosen ? 29 : 22, weight: .bold))
                                .rotationEffect(.degrees((track.trueTrackDegrees ?? 90) - 90))
                                .foregroundStyle(Color.tvInk).frame(width: chosen ? 54 : 42, height: chosen ? 54 : 42)
                                .background(chosen ? .orange : Color.tvSky, in: Circle())
                                .overlay(Circle().stroke(.white, lineWidth: 2)).shadow(radius: 4)
                        }
                    }
                }
            }
        }
        .mapStyle(.standard(emphasis: .muted, pointsOfInterest: .excludingAll))
        .clipShape(RoundedRectangle(cornerRadius: 25)).allowsHitTesting(false)
    }
}

struct TVFlightArrivalBanner: View {
    let track: RemoteAircraftTrack
    let follow: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 22) {
            Image(systemName: "bell.badge.fill").font(.system(size: 40)).foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 3) {
                Text("Flight detected").font(.system(size: 23, weight: .semibold)).foregroundStyle(Color.tvMint)
                Text(track.flight?.title ?? track.title).font(.system(size: 32, weight: .bold))
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            Button(action: follow) { Label("Follow", systemImage: "scope") }
                .buttonStyle(TVButtonStyle(selected: true))
                .accessibilityLabel("Follow \(track.flight?.title ?? track.title)")
            Button("Dismiss", action: dismiss).buttonStyle(TVButtonStyle())
        }
        .padding(.horizontal, 28).padding(.vertical, 16)
        .background(Color.tvPanel, in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).stroke(Color.red, lineWidth: 3))
        .shadow(radius: 10).focusSection()
    }
}

struct TVAircraftDetails: View {
    let track: RemoteAircraftTrack
    var body: some View {
        let flight = track.flight
        VStack(spacing: 12) {
            HStack {
                Label(flight?.title ?? track.title, systemImage: track.position == nil ? "airplane" : "scope")
                    .font(.system(size: 30, weight: .bold)).foregroundStyle(Color.tvMint)
                if let flight, flight.number != track.title { Text(track.title) }
                if track.callsign != nil { Text("ICAO \(track.address)").foregroundStyle(.secondary) }
                Spacer()
                if let fix = track.position {
                    Text("Position  \(fix.receivedAt.formatted(date: .omitted, time: .standard))")
                } else {
                    Text("No position").foregroundStyle(.orange)
                }
                Text("Heard  \(track.lastSeen.formatted(date: .omitted, time: .standard))").padding(.leading, 16)
            }
            HStack {
                if let feet = track.altitudeFeet {
                    Text("Altitude \(feet) ft (\(track.altitudeIsGNSS ? "GNSS" : "Barometric"))")
                }
                if let knots = track.groundSpeedKnots { Spacer(); Text("Speed  \(Int(knots.rounded())) kt") }
                if let degrees = track.trueTrackDegrees { Spacer(); Text("Track  \(Int(degrees.rounded()) % 360)°") }
                if let rate = track.verticalRateFeetPerMinute {
                    Spacer()
                    Text("\(rate > 0 ? "+" : "")\(rate) ft/min")
                }
            }
        }
        .font(.system(size: 24, weight: .medium)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.82)
        .padding(.horizontal, 25).padding(.vertical, 18)
        .background(Color.tvPanel, in: RoundedRectangle(cornerRadius: 22))
    }
}
