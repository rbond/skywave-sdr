import SwiftUI
import Combine
import AppKit
import MapKit

struct HDWeatherView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @State private var updateTimer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()
    enum ImageKind: String, CaseIterable { case weather = "Weather", traffic = "Traffic" }
    enum Display: String, CaseIterable { case map = "Map", image = "Image Only" }
    @State private var receiverChoice = ServiceReceiverChoice()
    @ObservedObject var session: RadioSession
    @ObservedObject private var maps: APRSOfflineMapStore
    @State private var state = RadioSnapshot()
    @State private var frequency = "94.900"
    @State private var selected = 0
    @State private var imageKind = ImageKind.weather
    @State private var display = Display.map
    @State private var playing = false
    @State private var error: String?
    @State private var tick = 0
    @State private var now = Date()
    @State private var fitRequest = 0
    @State private var visibleRegion: MKCoordinateRegion?
    @State private var requestedRegion: MKCoordinateRegion?
    @State private var showingMaps = false
    @State private var searchExpanded = false
    // Keep the receiver ownership key stable across the display-name change.
    private let owner = "HD Radio Weather"
    private var searching: Bool { session.activeBand == .weather }
    private var secondary: Bool { session.channelReceiver(owner: owner) != nil }
    private var frames: [HDWeatherFrame] { imageKind == .weather ? state.hd.weather.frames : state.hd.weather.trafficFrames }
    private var frame: HDWeatherFrame? { frames.isEmpty ? nil : frames[min(selected, frames.count - 1)] }
    private var mapFrames: [HDWeatherFrame] { imageKind == .traffic ? frames : frame.map { [$0] } ?? [] }
    private var locationID: String { "receiver-profile:\(session.activeProfileID)" }
    private var mapLocations: [APRSOfflineMapLocation] {
        session.locationProfiles.map { .init(id: "receiver-profile:\($0.id)", name: $0.name) }
    }
    private var offlineSources: [APRSOfflineTileSource]? {
        // Associations organize downloads; every saved area remains available
        // when Show on Map moves to a location other than the active profile.
        maps.useOfflineMaps ? maps.sources : nil
    }

    init(session: RadioSession, maps: APRSOfflineMapStore? = nil, imageKind: ImageKind = .weather,
         display: Display = .map, searchExpanded: Bool = false) {
        _session = ObservedObject(wrappedValue: session)
        _maps = ObservedObject(wrappedValue: maps ?? .shared)
        _imageKind = State(initialValue: imageKind)
        _display = State(initialValue: display)
        _searchExpanded = State(initialValue: searchExpanded)
    }

    private var receiving: Bool { state.mode == .hdRadio && state.running }
    private var receptionStatus: String {
        receiving ? (state.hd.synchronized ? "Digital lock" : "Acquiring digital signal…") : "HD reception stopped"
    }

    // Change the grouping while keeping the receiver picker and the open profile editor mounted.
    private var stationLayout: AnyLayout {
        studio ? AnyLayout(HStackLayout(alignment: .top, spacing: 12))
               : AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
    }

    private var tuningLayout: AnyLayout {
        studio ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
               : AnyLayout(HStackLayout())
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: studio ? 10 : 12) {
                    HStack {
                        if studio {
                            StudioToolHeading(title: "HD Weather/Traffic", symbol: "cloud.rain",
                                              subtitle: "HERE images · Over-the-air HD Radio")
                            Spacer()
                            StudioStatus(label: receptionStatus, color: receiving && state.hd.synchronized ? .green : .secondary)
                        } else {
                            Text("HD Weather/Traffic").font(.title2.bold())
                            Spacer()
                            Text(receptionStatus).foregroundStyle(.secondary)
                        }
                    }
                    stationControls
                    searchControls
                    imageControls
                    if let frame {
                        imageContent(frame, height: max(300, geometry.size.height - 490))
                    } else if display == .map {
                        Text("No \(imageKind.rawValue.lowercased()) images received yet. The basemap is available while you wait for HERE data.")
                            .font(.callout).foregroundStyle(.secondary)
                        mapCanvas.frame(height: max(300, geometry.size.height - 490))
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .studioMapCanvas(studio)
                    } else {
                        VStack(spacing: 14) {
                            Image(systemName: imageKind == .weather ? "cloud.rain" : "car.2").font(.system(size: 54)).foregroundStyle(.secondary)
                            Text("No \(imageKind.rawValue.lowercased()) images received yet").font(.headline)
                            Text("Stay tuned with digital lock. Images may take several minutes; not every HD station carries them.").foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, minHeight: 300)
                        .studioToolPanel(studio)
                    }
                    if display == .map {
                        Text(maps.useOfflineMaps
                             ? "Basemap: downloaded maps · shared with APRS maps on this Mac. Locations organize saved areas; gaps show Map not downloaded."
                             : "Basemap: Apple Maps · may need Internet access. Use Offline Maps to download an area for offline viewing.")
                            .font(.caption).foregroundStyle(.secondary)
                        if maps.useOfflineMaps { APRSOfflineAttribution() }
                    }
                    if studio {
                        HStack(spacing: 14) {
                            StudioMapMetric(title: "weather frames", value: state.hd.weather.frames.count, symbol: "cloud.rain")
                            StudioMapMetric(title: "traffic images", value: state.hd.weather.trafficImages, symbol: "car")
                            StudioMapMetric(title: "tiles kept", value: state.hd.weather.trafficFrames.count, symbol: "square.grid.2x2")
                            StudioMapMetric(title: "rejected", value: state.hd.weather.rejected, symbol: "xmark.circle")
                        }
                    } else {
                        Text("Weather frames \(state.hd.weather.frames.count) · traffic images \(state.hd.weather.trafficImages) received / \(state.hd.weather.trafficFrames.count) retained tiles · rejected images \(state.hd.weather.rejected)")
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    Text("Weather and traffic images are received over the air; no Internet weather or traffic feed is substituted. Images stay in memory for this station; retuning clears them. Not a live emergency-alert service.")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(studio ? 16 : 20)
            }
        }
        .frame(minWidth: 950, minHeight: 650)
        .sheet(isPresented: $showingMaps) {
            APRSOfflineMapsView(store: maps, initialRegion: visibleRegion ?? receivedRegion,
                locations: mapLocations, initialLocationID: locationID, purpose: .hdWeather) { region in
                    display = .map
                    requestedRegion = region
                }
        }
        .onChange(of: imageKind) { _, _ in
            playing = false; selected = max(0, frames.count - 1); requestedRegion = nil; fitRequest += 1
        }
        .onReceive(updateTimer) { _ in
            let next = searching ? session.snapshot(for: .weather) : session.channelSnapshot(owner: owner)
            let oldCount = frames.count
            let latestID = frames.last?.id
            state = next; now = Date(); tick += 1
            if !playing && frames.last?.id != latestID { selected = max(0, frames.count - 1) }
            if selected >= frames.count { selected = max(0, frames.count - 1) }
            if playing && tick % 3 == 0, let region = frame {
                let matches = frames.indices.filter { frames[$0].north == region.north && frames[$0].west == region.west && frames[$0].south == region.south && frames[$0].east == region.east }
                if let index = matches.firstIndex(of: selected), !matches.isEmpty { selected = matches[(index + 1) % matches.count] }
            }
            if oldCount > 0 && frames.isEmpty { playing = false }
        }
        .onDisappear { if searching || secondary { session.cancelScan() } }
        .onAppear {
            state = session.radio.snapshot()
            if state.mode == .hdRadio && state.tunedFrequency > 0 { frequency = String(format: "%.3f", Double(state.tunedFrequency) / 1_000_000) }
        }
        .studioToolWindow()
    }

    private var stationControls: some View {
        stationLayout {
            HDWeatherStationControls(session: session,
                frequency: state.mode == .hdRadio ? state.tunedFrequency : 0,
                stationName: state.hd.station,
                canTune: !session.scanning || secondary) { value in
                    frequency = String(format: "%.3f", Double(value) / 1_000_000)
                    tune()
                }
            .frame(maxWidth: studio ? 425 : nil, alignment: .leading)
            VStack(alignment: .leading, spacing: studio ? 7 : 12) {
                ServiceReceiverPicker(session: session, choice: $receiverChoice,
                                      assigned: searching || secondary ? session.assignedReceiver : nil)
                tuningLayout {
                    HStack {
                        TextField("HD station MHz", text: $frequency).frame(width: 120).onSubmit { tune() }
                        Text("MHz")
                        Button("Tune HD Station") { tune() }.disabled((session.scanning && !secondary) || session.availableReceivers.isEmpty)
                        if secondary { Button("Stop Listening") { session.stopChannel(owner: owner) } }
                    }
                    HStack {
                        if !studio { Spacer() }
                        Text(state.hd.station).font(.headline)
                        if studio { Spacer() }
                        Toggle("Mute audio", isOn: secondary ? $session.channelMuted : $session.muted).toggleStyle(.button)
                    }
                }
                Text(error ?? "Tune a local HD station carrying HERE images. Transparent weather and traffic layers are placed over the map using their broadcast bounds.")
                    .font(.callout).foregroundStyle(error == nil ? Color.secondary : Color.orange)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .studioToolPanel(studio)
        }
    }

    private func imageTitle(_ kind: ImageKind) -> String {
        switch kind {
        case .weather: "Weather (\(state.hd.weather.frames.count))"
        case .traffic: "Traffic (\(state.hd.weather.trafficFrames.count) tiles)"
        }
    }

    private var imageControls: some View {
        HStack {
            if studio {
                StudioToolTabs("Images", selection: $imageKind, items: ImageKind.allCases,
                               title: imageTitle, symbol: { $0 == .weather ? "cloud.rain" : "car" })
                    .frame(maxWidth: 350)
                StudioToolTabs("Display", selection: $display, items: Display.allCases,
                               title: { $0.rawValue }, symbol: { $0 == .map ? "map" : "photo" })
                    .frame(maxWidth: 235)
            } else {
                HStack(spacing: 8) {
                    Text("Images").fixedSize().accessibilityHidden(true)
                    Picker("Images", selection: $imageKind) {
                        ForEach(ImageKind.allCases, id: \.self) { Text(imageTitle($0)).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 260)
                }
                HStack(spacing: 8) {
                    Text("Display").fixedSize().accessibilityHidden(true)
                    Picker("Display", selection: $display) {
                        ForEach(Display.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 190)
                }
            }
            Spacer()
            Button("Offline Maps", systemImage: "arrow.down.circle") {
                requestedRegion = nil
                showingMaps = true
            }
        }
    }

    private var searchControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(searching ? "Stop Weather Reception" : "Find Weather Station") {
                    if searching { session.cancelScan() }
                    else {
                        receiverChoice.tune(98_000_000, mode: .hdRadio, session: session) { id in
                            playing = false
                            session.findWeatherStation(receiverID: id)
                        }
                    }
                }.disabled((session.scanning && !searching) || session.availableReceivers.isEmpty)
                if let preset = session.weatherPreset {
                    Button(String(format: "Saved Weather · %.1f MHz", Double(preset) / 1_000_000)) {
                        frequency = String(format: "%.3f", Double(preset) / 1_000_000)
                        tune()
                    }.disabled(session.scanning && !secondary)
                }
                Spacer()
                if searching { ProgressView(value: session.weatherSearchProgress).frame(width: 180) }
            }
            DisclosureGroup(isExpanded: $searchExpanded) {
                Text(session.weatherSearchStatus).font(.callout).foregroundStyle(.secondary)
                Text("Search checks 100 FM channels, allowing 8 seconds for HD lock and 2 minutes for weather on each locked station. It can take 15 minutes or longer. Search audio is muted; finding an image leaves that station tuned.")
                    .font(.caption).foregroundStyle(.secondary)
            } label: {
                if studio { StudioSectionHeader(title: "Weather station search details", symbol: "magnifyingglass") }
                else { Text("Weather station search details") }
            }
        }
        .studioToolPanel(studio)
    }

    @ViewBuilder private func imageContent(_ frame: HDWeatherFrame, height: CGFloat) -> some View {
        HStack {
            if imageKind == .traffic && display == .map {
                Text("Traffic mosaic · \(frames.count) received tiles")
                Spacer()
                let stale = frames.filter { $0.stale(at: now) }.count
                Text(stale > 0 ? "\(stale) stale tiles · over 20 minutes old or invalid time" : "Latest received tile for each area")
                    .foregroundStyle(stale > 0 ? Color.orange : Color.secondary)
            } else {
                Text("Broadcast: \(frame.broadcast.formatted(date: .abbreviated, time: .standard))")
                Spacer()
                Text(frame.stale(at: now) ? "STALE — over 20 minutes old or invalid time" : "Received \(imageKind.rawValue.lowercased()) image")
                    .foregroundStyle(frame.stale(at: now) ? Color.orange : Color.green)
            }
        }.font(.caption)
        Group {
            if display == .map {
                mapCanvas
            } else {
                HDWeatherImageView(frame: frame)
            }
        }
        .frame(height: height).clipShape(RoundedRectangle(cornerRadius: 8))
        .studioMapCanvas(studio)
        HStack {
            if imageKind == .weather || display == .image {
                Button("Previous") { playing = false; selected = max(0, selected - 1) }.disabled(selected == 0)
                if imageKind == .weather {
                    Button(playing ? "Pause" : "Animate") { playing.toggle() }.disabled(frames.count < 2)
                }
                Button("Next") { playing = false; selected = min(frames.count - 1, selected + 1) }.disabled(selected >= frames.count - 1)
                Button("Latest") { playing = false; selected = frames.count - 1 }
                Text("\(selected + 1) / \(frames.count) \(imageKind == .weather ? "frames" : "tiles")").font(.caption)
            }
            Spacer()
            if display == .map {
                Button("Fit Received Images", systemImage: "viewfinder") { requestedRegion = nil; fitRequest += 1 }
            }
        }
        .studioToolPanel(studio, padding: 8)
        if imageKind == .weather || display == .image {
            Text(HDWeatherImageView.description(of: frame)).font(.caption).foregroundStyle(.secondary)
            Text(String(format: "Bounds: N %.3f · W %.3f · S %.3f · E %.3f", frame.north, frame.west, frame.south, frame.east)).font(.caption.monospaced())
            Text("Received \(frame.received.formatted(date: .abbreviated, time: .standard)) · \(frame.name)").font(.caption).foregroundStyle(.secondary)
        } else if let oldest = frames.first, let latest = frames.last {
            Text("Tile broadcast times: \(oldest.broadcast.formatted(date: .abbreviated, time: .standard)) – \(latest.broadcast.formatted(date: .omitted, time: .standard)). Outlined areas show received coverage; missing tiles do not establish traffic conditions.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var receivedRegion: MKCoordinateRegion? {
        guard let frame else { return nil }
        let bounds = APRSOfflineBounds(south: frame.south, north: frame.north, west: frame.west, east: frame.east)
        return bounds.valid ? bounds.mapRegion : nil
    }

    private var mapCanvas: some View {
        HDWeatherMapView(frames: mapFrames, fitRequest: fitRequest,
            offlineSources: offlineSources, requestedRegion: requestedRegion,
            onVisibleRegionChange: { visibleRegion = $0 })
    }

    private func tune() {
        guard let mhz = Double(frequency), mhz.isFinite, mhz >= 87.5, mhz <= 108 else { error = "Enter an FM station frequency from 87.5 to 108 MHz."; return }
        guard !session.scanning || secondary else { return }
        let value = UInt32((mhz * 1_000_000).rounded())
        let device = session.receiverForChannel(value, mode: .hdRadio, owner: owner, requestedID: receiverChoice.requestedID)
        receiverChoice.run(on: device, session: session, continuing: secondary) { id in
            error = nil
            playing = false
            session.listenOnChannel(value, mode: .hdRadio, owner: owner, receiverID: id)
            error = session.receiverRequestError
        }
    }
}
