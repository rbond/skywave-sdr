import Combine
import MapKit
import SwiftUI

struct AviationWeatherView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @State private var updateTimer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

    @ObservedObject var session: RadioSession
    @StateObject private var directory: AviationAirportDirectory

    init(session: RadioSession, directory: AviationAirportDirectory? = nil) {
        self.session = session
        _directory = StateObject(wrappedValue: directory ?? AviationAirportDirectory())
    }

    @StateObject private var location = NearbyLocation()
    @StateObject private var kenwoodInput = KenwoodDigitalInput(monitorAudio: true)
    @ObservedObject private var kenwoodUse = KenwoodUseMonitor.shared
    @AppStorage("AviationWeatherSource") private var source = DigitalReceiverSource.sdr
    @AppStorage("AviationWeatherRadius") private var radius = 50.0
    @AppStorage("AviationWeatherLatitude") private var latitude = 999.0
    @AppStorage("AviationWeatherLongitude") private var longitude = 999.0
    @AppStorage("AviationWeatherLocationLabel") private var locationLabel = ""
    @AppStorage("KenwoodDeskPort") private var kenwoodPortID = ""
    @AppStorage("KenwoodDeskAudio") private var kenwoodAudioID = ""
    @State private var place = ""
    @State private var query = ""
    @State private var weatherOnly = false
    @State private var includeOtherSites = false
    @State private var nearby: [NearbyAviationAirport] = []
    @State private var selection: String?
    @State private var broadcastID: String?
    @State private var camera = MapCameraPosition.automatic
    @State private var receiverChoice = ServiceReceiverChoice()
    @State private var antenna = ReceiverAntenna.a
    @State private var starting = false
    @State private var listenTask: Task<Void, Never>?
    @State private var activeAirport: AviationAirport?
    @State private var activeBroadcast: AviationWeatherBroadcast?
    @State private var snapshot = RadioSnapshot()
    @State private var lastStatus = "Choose a nearby airport and weather broadcast, then Listen."

    private var usesKenwood: Bool { source == .kenwood }
    private var assignedReceiver: RadioDevice? { session.assignedReceiver(for: .aviationWeather) }
    private var active: Bool { starting || kenwoodInput.active || assignedReceiver != nil }
    private var results: [NearbyAviationAirport] {
        nearby.filter { row in
            (includeOtherSites || row.airport.type == "A") && (!weatherOnly || !row.airport.broadcasts.isEmpty) &&
            (query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
             [row.airport.code, row.airport.faaID, row.airport.name, row.airport.city, row.airport.state]
                .contains { $0.localizedStandardContains(query.trimmingCharacters(in: .whitespacesAndNewlines)) })
        }
    }
    private var airport: AviationAirport? { results.first { $0.id == selection }?.airport }
    private var broadcast: AviationWeatherBroadcast? { airport?.broadcasts.first { $0.id == broadcastID } }
    private var receiver: RadioDevice? {
        guard let broadcast else { return nil }
        if let assignedReceiver {
            return session.receptionIssue(broadcast.frequency, mode: .aviationAM, receiver: assignedReceiver, antenna: antenna) == nil ? assignedReceiver : nil
        }
        return session.receiverForDigitalReception(.aviationWeather, frequency: broadcast.frequency, mode: .aviationAM,
                                                   requestedID: receiverChoice.requestedID, antenna: antenna)
    }
    private var canListen: Bool {
        guard !starting, broadcast != nil else { return false }
        if usesKenwood {
            let use = kenwoodUse.use(for: kenwoodPortID)
            return !kenwoodPortID.isEmpty && !kenwoodAudioID.isEmpty && (use == nil || kenwoodInput.active)
        }
        return receiver != nil
    }
    private var selectedIsActive: Bool { active && activeAirport?.id == airport?.id && activeBroadcast?.id == broadcast?.id }
    private var status: String {
        if starting { return "Preparing the receiver…" }
        if usesKenwood, kenwoodInput.active { return kenwoodInput.status }
        if assignedReceiver != nil { return session.aviationWeatherStatus }
        if usesKenwood, let use = kenwoodUse.use(for: kenwoodPortID) { return "Kenwood is in use by \(use.owner.rawValue). Stop that session before listening here." }
        return lastStatus
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                if studio {
                    StudioMapTitle(title: "Aviation WX", symbol: "airplane",
                                   subtitle: "Nearby airports · ATIS / AWOS / ASOS · U.S. FAA directory",
                                   status: active ? "Listening" : "Idle", active: active)
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        Label("Aviation WX", systemImage: "airplane").font(.title2.bold())
                        Text("Nearby airports · ATIS / AWOS / ASOS · U.S. FAA directory").foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Link("FAA source", destination: AviationAirportSnapshot.source)
                Button(directory.busy ? "Refreshing…" : "Refresh Airports", action: directory.refresh).disabled(directory.busy)
            }
            locationControls.studioToolPanel(studio)
            HSplitView {
                airportMap.studioMapCanvas(studio).frame(minWidth: 300)
                airportTable.studioDetailList(studio).studioToolPanel(studio, padding: 5)
                    .padding(.leading, studio ? 6 : 0).frame(minWidth: studio ? 551 : 530)
            }.frame(minHeight: 240)
            receptionControls
            HStack {
                if let effective = directory.snapshot?.effectiveDate {
                    Text("FAA data effective \(effective) · \(directory.snapshot?.airports.count.formatted() ?? "0") open landing facilities")
                }
                Spacer()
                Text("Distance is not a reception guarantee.")
            }.font(.caption).foregroundStyle(.secondary)
        }
        .padding(studio ? 12 : 20).frame(minWidth: 1000, minHeight: 740)
        .task {
            if (-90...90).contains(latitude), (-180...180).contains(longitude) {
                location.fix = RadioLocation(latitude: latitude, longitude: longitude, label: locationLabel)
                updateArea()
            }
            antenna = session.selectedAntenna == .b ? .b : .a
            await directory.load()
            updateAirports()
        }
        .onChange(of: location.fix) { _, fix in
            if let fix { latitude = fix.latitude; longitude = fix.longitude; locationLabel = fix.label }
            updateArea()
        }
        .onChange(of: radius) { _, _ in updateArea() }
        .onChange(of: directory.snapshot?.effectiveDate) { _, _ in updateAirports() }
        .onChange(of: selection) { _, _ in broadcastID = airport?.broadcasts.first?.id }
        .onChange(of: source) { _, _ in lastStatus = "Choose an airport weather broadcast, then Listen." }
        .onReceive(updateTimer) { _ in
            if assignedReceiver != nil { snapshot = session.snapshot(for: .aviationWeather) }
            if !starting, activeAirport != nil, !kenwoodInput.active, assignedReceiver == nil {
                lastStatus = usesKenwood ? kenwoodInput.status : session.aviationWeatherStatus
                activeAirport = nil; activeBroadcast = nil
            }
        }
        .onDisappear(perform: stop)
        .studioToolWindow()
    }

    private var locationControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Button("Use My Location", action: location.useCurrent).disabled(location.busy)
                TextField("City, state or ZIP", text: $place).onSubmit { location.locate(place) }
                Button("Find Place") { location.locate(place) }.disabled(location.busy || place.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Picker("Radius", selection: $radius) {
                    ForEach([10.0, 25, 50, 100, 200], id: \.self) { Text("\(Int($0)) miles").tag($0) }
                }.frame(width: 180)
            }
            HStack {
                Text(location.fix?.label ?? location.status).font(.callout)
                if location.busy { ProgressView().controlSize(.small) }
                Spacer()
                Toggle("Weather broadcasts only", isOn: $weatherOnly)
                Toggle("Include other landing sites", isOn: $includeOtherSites)
            }
            HStack {
                TextField("Filter airports by name, code or city", text: $query).textFieldStyle(.roundedBorder)
                Text("\(results.count) of \(nearby.filter { includeOtherSites || $0.airport.type == "A" }.count) nearby \(includeOtherSites ? "facilities" : "airports")")
                    .font(.caption).foregroundStyle(.secondary).fixedSize()
            }
            if location.busy || location.fix == nil || location.status != "Location ready" && !location.status.hasPrefix("Choose") {
                Text(location.status).font(.caption).foregroundStyle(.secondary)
            }
            if !directory.status.isEmpty {
                Text(directory.status).font(.caption).foregroundStyle(directory.failed ? Color.orange : .secondary)
            }
            Text("Airport searches run locally. Apple resolves place names; location access is requested only when you choose Use My Location.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var airportMap: some View {
        Map(position: $camera, selection: $selection) {
            ForEach(results) { row in
                Marker(row.airport.code, systemImage: "airplane", coordinate: CLLocationCoordinate2D(latitude: row.airport.latitude, longitude: row.airport.longitude))
                    .tint(row.airport.broadcasts.isEmpty ? Color.gray : .cyan).tag(row.id)
            }
            if let fix = location.fix {
                Annotation("Search center", coordinate: CLLocationCoordinate2D(latitude: fix.latitude, longitude: fix.longitude)) {
                    Image(systemName: "scope").foregroundStyle(.blue).padding(4).background(.regularMaterial, in: Circle())
                }
            }
        }
        .mapControls { MapCompass(); MapScaleView() }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .topTrailing) {
            Button("Fit Area", systemImage: "arrow.up.left.and.arrow.down.right", action: fitArea)
                .buttonStyle(.bordered).padding(8).disabled(location.fix == nil)
        }
    }

    private var airportTable: some View {
        Table(results, selection: $selection) {
            TableColumn("Code") { Text($0.airport.code) }.width(70)
            TableColumn("Airport") { row in
                VStack(alignment: .leading) {
                    Text(row.airport.name).lineLimit(1).help(row.airport.name)
                    Text(row.airport.place).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }.width(min: 170, ideal: 230)
            TableColumn("Miles") { Text($0.miles, format: .number.precision(.fractionLength(1))) }.width(50)
            TableColumn("Weather") { row in
                let channels = row.airport.broadcasts
                Text(channels.first.map { "\($0.serviceLabel) \($0.frequencyLabel)\(channels.count > 1 ? " +\(channels.count - 1)" : "")" } ?? "None listed")
                    .foregroundStyle(channels.isEmpty ? Color.secondary : .primary).lineLimit(1)
                    .help(channels.isEmpty ? "No VHF/UHF weather broadcast is listed." : channels.map { "\($0.label) · \($0.frequencyLabel) MHz" }.joined(separator: "\n"))
            }.width(min: 150, ideal: 190)
        }
        .overlay {
            if results.isEmpty {
                ContentUnavailableView(location.fix == nil ? "Choose an Area" : "No Matching Airports", systemImage: "airplane", description: Text(location.fix == nil ? "Use your location or enter a city/ZIP." : "Try a wider radius or clear the filters. FAA coverage is U.S. only."))
            }
        }
    }

    private var receptionControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("Source", selection: $source) {
                    ForEach(DigitalReceiverSource.allCases) { Text($0.rawValue).tag($0) }
                }.fixedSize().disabled(active)
                Spacer()
                Toggle("Mute", isOn: usesKenwood ? $kenwoodInput.muted : session.usesSpareReceiver(for: .aviationWeather) ? $session.channelMuted : $session.muted)
                    .toggleStyle(.button).disabled(usesKenwood ? !kenwoodInput.active : assignedReceiver == nil)
                Slider(value: usesKenwood ? $kenwoodInput.volume : session.usesSpareReceiver(for: .aviationWeather) ? $session.channelVolume : $session.volume, in: 0...1)
                    .frame(width: 120).disabled(usesKenwood ? !kenwoodInput.active : assignedReceiver == nil)
                if usesKenwood {
                    PlaybackEqualizerButton(equalizer: kenwoodInput.playbackEqualizer)
                } else if let device = assignedReceiver ?? receiver {
                    PlaybackEqualizerButton(equalizer: session.playbackEqualizer(for: device))
                }
            }
            if usesKenwood {
                KenwoodDigitalControls(input: kenwoodInput, portID: $kenwoodPortID, audioID: $kenwoodAudioID, receiveMode: .am)
            } else {
                HStack {
                    ServiceReceiverPicker(session: session, choice: $receiverChoice, assigned: assignedReceiver) { device in
                        broadcast.map { session.receptionIssue($0.frequency, mode: .aviationAM, receiver: device, antenna: antenna) == nil } ?? true
                    }
                    if receiverChoice.showsSDRplayInput(in: session, assigned: assignedReceiver, candidate: receiver) {
                        SDRplayAntennaPicker(antenna: $antenna).disabled(active)
                    }
                    Spacer()
                    ReceiverSquelchButton(session: session, device: assignedReceiver ?? receiver, mode: .aviationAM)
                }
            }
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    MapSelectionTitle(title: airport.map { "\($0.code) · \($0.name)" } ?? "Select an airport",
                                      symbol: "antenna.radiowaves.left.and.right").lineLimit(1)
                    if let airport {
                        Text("\(airport.typeLabel) · \(airport.use == "PR" ? "Private use" : "Public use") · \(airport.place)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if let airport, !airport.broadcasts.isEmpty {
                    Picker("Broadcast", selection: $broadcastID) {
                        ForEach(airport.broadcasts) { Text("\($0.label) · \($0.frequencyLabel) MHz AM").tag(Optional($0.id)) }
                    }.labelsHidden().frame(maxWidth: 350)
                }
                Button(selectedIsActive ? "Listening" : active ? "Tune Selected" : "Listen", action: requestListen)
                    .buttonStyle(.borderedProminent).disabled(!canListen || selectedIsActive)
                if active { Button("Stop", action: stop) }
            }
            if airport?.broadcasts.isEmpty == true {
                Text("No VHF/UHF ATIS, AWOS or ASOS radio frequency is listed for this airport in the FAA directory.").font(.callout).foregroundStyle(.secondary)
            }
            if let broadcast, !broadcast.remarks.isEmpty { Text(broadcast.remarks).font(.caption).foregroundStyle(.secondary) }
            if let activeAirport, let activeBroadcast {
                let receiving = usesKenwood ? kenwoodInput.receiving : snapshot.receiving && snapshot.tunedFrequency == activeBroadcast.frequency
                Label("\(receiving ? "Receiving" : "Starting") · \(activeAirport.code) · \(activeBroadcast.label) · \(activeBroadcast.frequencyLabel) MHz AM", systemImage: "circle.fill")
                    .foregroundStyle(receiving ? Color.green : .orange).font(.callout)
            }
            Text(status).font(.caption).foregroundStyle(.secondary)
        }
        .padding(12).studioInsetBackground(studio, opacity: 0.25, radius: 8)
    }

    private func updateAirports() {
        guard let fix = location.fix, let snapshot = directory.snapshot else { nearby = []; return }
        nearby = snapshot.nearby(latitude: fix.latitude, longitude: fix.longitude, radius: radius, includeOtherSites: true)
        if !results.contains(where: { $0.id == selection }) { selection = results.first?.id }
        broadcastID = airport?.broadcasts.first?.id
    }
    private func updateArea() { updateAirports(); fitArea() }
    private func fitArea() {
        guard let fix = location.fix else { return }
        camera = .region(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: fix.latitude, longitude: fix.longitude),
            latitudinalMeters: radius * 1609.344 * 2.3, longitudinalMeters: radius * 1609.344 * 2.3))
    }
    private func requestListen() {
        guard canListen, let airport, let broadcast else { return }
        if usesKenwood { begin(airport, broadcast: broadcast, receiverID: nil) }
        else {
            receiverChoice.run(on: receiver, session: session, continuing: assignedReceiver != nil) { id in
                begin(airport, broadcast: broadcast, receiverID: id)
            }
        }
    }
    private func begin(_ airport: AviationAirport, broadcast: AviationWeatherBroadcast, receiverID: UInt32?) {
        guard !starting else { return }
        starting = true
        let kenwood = usesKenwood
        listenTask = Task {
            defer { starting = false; listenTask = nil }
            await kenwoodInput.stopAndWait()
            await session.stopAviationWeatherAndWait()
            guard !Task.isCancelled else { return }
            activeAirport = airport; activeBroadcast = broadcast
            if kenwood {
                kenwoodInput.start(session: session, owner: .aviationWeather, mode: "\(airport.code) \(broadcast.label)",
                    frequency: broadcast.frequency, portID: kenwoodPortID, audioID: kenwoodAudioID, receiveMode: .am) { _, _ in }
                if !kenwoodInput.active { lastStatus = kenwoodInput.status; activeAirport = nil; activeBroadcast = nil }
            } else if !session.startAviationWeather(frequency: broadcast.frequency, station: "\(airport.code) \(broadcast.label)", receiverID: receiverID, antenna: antenna) {
                lastStatus = session.aviationWeatherStatus; activeAirport = nil; activeBroadcast = nil
            }
        }
    }
    private func stop() {
        listenTask?.cancel()
        kenwoodInput.stop()
        session.stopAviationWeather()
        activeAirport = nil; activeBroadcast = nil
        lastStatus = "Reception stopped."
    }
}
