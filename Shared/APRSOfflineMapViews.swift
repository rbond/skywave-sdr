import MapKit
import SwiftUI

// The map and its nested sheets must use the same set of downloads. A test
// host can supply an empty store without opening the user's package directory.
extension EnvironmentValues {
    @Entry var aprsOfflineStore: APRSOfflineMapStore? = nil
}

/// A basemap-only switch. The caller continues to own filtered station display,
/// reception, source selection, history and every radio transmit permission.
@MainActor struct APRSOfflineMapContainer<Online: View>: View {
    @Binding var camera: MapCameraPosition
    @Binding var selection: String?
    let items: [APRSOfflineMapItem]
    var onUserGesture: () -> Void = {}
    var onVisibleRegionChange: (MKCoordinateRegion) -> Void = { _ in }
    @ViewBuilder let online: () -> Online
    @Environment(\.aprsOfflineStore) private var store

    var body: some View {
        APRSBasemap(store: store ?? .shared, camera: $camera, selection: $selection, items: items,
                    onUserGesture: onUserGesture, onVisibleRegionChange: onVisibleRegionChange, online: online)
    }
}

@MainActor private struct APRSBasemap<Online: View>: View {
    @ObservedObject var store: APRSOfflineMapStore
    @Binding var camera: MapCameraPosition
    @Binding var selection: String?
    let items: [APRSOfflineMapItem]
    let onUserGesture: () -> Void
    let onVisibleRegionChange: (MKCoordinateRegion) -> Void
    let online: () -> Online
    @State private var visibleRegion: MKCoordinateRegion?

    var body: some View {
        if store.useOfflineMaps {
            VStack(spacing: 0) {
                if store.sources.isEmpty {
                    ContentUnavailableView("No Downloaded Maps", systemImage: "map",
                        description: Text("Download an area in Offline Maps, or turn off Use Downloaded Maps to return to the online map."))
                } else {
                    APRSOfflineMap(camera: $camera, selection: $selection, items: items,
                        sources: store.sources, onUserGesture: onUserGesture,
                        onVisibleRegionChange: { visibleRegion = $0; onVisibleRegionChange($0) })
                }
                VStack(alignment: .leading, spacing: 3) {
                    Label(outsideCoverage ? "Outside downloaded areas" : "Downloaded maps · offline basemap",
                          systemImage: outsideCoverage ? "exclamationmark.triangle" : "arrow.down.circle.fill")
                        .foregroundStyle(outsideCoverage ? Color.orange : Color.secondary)
                    APRSOfflineAttribution()
                }
                .font(.caption2).frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8).padding(.vertical, 5).background(.background)
            }
        } else {
            online()
        }
    }

    private var outsideCoverage: Bool {
        guard let center = visibleRegion?.center else { return false }
        return !store.packages.contains { $0.bounds.containsMapCoordinate(center) }
    }
}

@MainActor struct APRSOfflineMapsButton: View {
    @Environment(\.aprsOfflineStore) private var store
    @Binding var camera: MapCameraPosition
    var initialRegion: MKCoordinateRegion?
    var onShowArea: () -> Void = {}
    @State private var showing = false

    var body: some View {
        Button("Offline Maps", systemImage: "arrow.down.circle") { showing = true }
            .sheet(isPresented: $showing) {
                APRSOfflineMapsView(store: store, initialRegion: initialRegion ?? camera.region) { region in
                    onShowArea()
                    camera = .region(region)
                }
            }
    }
}

@MainActor struct APRSOfflineMapsView: View {
    @ObservedObject private var store: APRSOfflineMapStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.studioMapDetail) private var studio
    @State private var previewCamera: MapCameraPosition
    @State private var previewRegion: MKCoordinateRegion?
    @State private var selectedBounds: APRSOfflineBounds?
    @State private var name = ""
    @State private var detail = APRSOfflineDetail.overview
    @State private var south = ""
    @State private var north = ""
    @State private var west = ""
    @State private var east = ""
    @State private var coordinateFields = false
    @State private var localError: String?
    @State private var pendingDeleteID: UUID?
    @State private var pendingRename: APRSOfflineMapPackage?
    @State private var renamed = ""
    @State private var downloadLocationID: String
    let locations: [APRSOfflineMapLocation]
    let purpose: APRSOfflineMapPurpose
    let showArea: (MKCoordinateRegion) -> Void

    init(store: APRSOfflineMapStore? = nil, initialRegion: MKCoordinateRegion?,
         locations: [APRSOfflineMapLocation] = [], initialLocationID: String? = nil,
         purpose: APRSOfflineMapPurpose = .aprs, showArea: @escaping (MKCoordinateRegion) -> Void) {
        self.showArea = showArea
        var seen: Set<String> = []
        self.locations = locations.filter { $0.valid && seen.insert($0.id).inserted }
        self.purpose = purpose
        _downloadLocationID = State(initialValue: self.locations.first(where: { $0.id == initialLocationID })?.id ?? "")
        _store = ObservedObject(wrappedValue: store ?? .shared)
        _previewCamera = State(initialValue: initialRegion.map(MapCameraPosition.region) ?? .automatic)
        _previewRegion = State(initialValue: initialRegion)
        let bounds = initialRegion.flatMap { APRSOfflineBounds(mapRegion: $0) }
        _selectedBounds = State(initialValue: bounds)
        _south = State(initialValue: bounds.map { Self.coordinate($0.south) } ?? "")
        _north = State(initialValue: bounds.map { Self.coordinate($0.north) } ?? "")
        _west = State(initialValue: bounds.map { Self.coordinate($0.west) } ?? "")
        _east = State(initialValue: bounds.map { Self.coordinate($0.east) } ?? "")
    }

    private var plan: APRSOfflineMapPlan? {
        guard let selectedBounds else { return nil }
        return try? APRSOfflineMapPlan.make(bounds: selectedBounds, detail: detail)
    }

    private var planIssue: String? {
        guard let selectedBounds else { return "Choose a map area, then tap Use Visible Area." }
        do { _ = try APRSOfflineMapPlan.make(bounds: selectedBounds, detail: detail); return nil }
        catch { return error.localizedDescription }
    }

    private var mapStatus: String {
        let mode = store.useOfflineMaps ? "Downloaded maps selected" : "Online map selected"
        return "\(mode) · \(store.packages.count) saved \(store.packages.count == 1 ? "area" : "areas")"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Map display") {
                    Toggle("Use Downloaded Maps", isOn: $store.useOfflineMaps)
                        .disabled(store.packages.isEmpty && !store.useOfflineMaps)
                    Text(purpose == .hdWeather
                         ? "Saved areas are shared with APRS maps on this Mac. They provide roads, water and place labels beneath received weather and traffic images."
                         : "Saved areas are available to every APRS map on this device. Radio reception and Internet feeds keep their own connections.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Download an area") {
                    Map(position: $previewCamera) {
                        if let selectedBounds {
                            MapPolygon(coordinates: selectedBounds.mapCorners)
                                .foregroundStyle(.blue.opacity(0.12)).stroke(.blue, lineWidth: 2)
                        }
                    }
                    .mapStyle(.standard(pointsOfInterest: .excludingAll))
                    .onMapCameraChange(frequency: .onEnd) { context in previewRegion = context.region }
                    .frame(height: 220)
                    #if os(macOS)
                    .studioMapCanvas(studio)
                    #endif
                    Button("Use Visible Area", systemImage: "viewfinder") { useVisibleArea() }
                        .disabled(previewRegion == nil || store.downloadProgress != nil)
                    TextField("Map name", text: $name)
                    if !locations.isEmpty {
                        Picker("Location", selection: $downloadLocationID) {
                            Text("No location").tag("")
                            ForEach(locations) { Text($0.name).tag($0.id) }
                        }
                        Text("Associate this area with a saved location. Use Manage Profiles in HD Weather/Traffic or Receiver Desk to create or rename locations.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Picker("Detail", selection: $detail) {
                        ForEach(APRSOfflineDetail.allCases) { Text($0.label).tag($0) }
                    }
                    DisclosureGroup("Area coordinates", isExpanded: $coordinateFields) {
                        coordinateField("South latitude", text: $south)
                        coordinateField("North latitude", text: $north)
                        coordinateField("West longitude", text: $west)
                        coordinateField("East longitude", text: $east)
                        Button("Use These Coordinates") { useCoordinates() }
                    }
                    if let plan {
                        if studio {
                            HStack {
                                Label("\(plan.tiles.count) tiles", systemImage: "square.grid.3x3")
                                Spacer()
                                Label("Estimated download · \(Self.bytes(plan.estimatedBytes))", systemImage: "arrow.down.circle")
                            }
                            .font(.callout.monospacedDigit())
                            .studioDetailPanel(studio)
                        } else {
                            LabeledContent("Tiles", value: "\(plan.tiles.count)")
                            LabeledContent("Estimated download", value: Self.bytes(plan.estimatedBytes))
                        }
                        Text("Actual size varies. Each download is limited to 3,000 tiles and 50 MB; choose a smaller area or lower detail if needed.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if let planIssue {
                        Text(planIssue).font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Download Map", systemImage: "arrow.down.circle") { startDownload() }
                        .disabled(plan == nil || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || store.downloadProgress != nil)
                    Text("Downloads use OpenFreeMap and include roads, water and place labels. Downloading is explicit; browsing saved maps does not request more tiles.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let progress = store.downloadProgress {
                    Section("Downloading \(progress.name)") {
                        ProgressView(value: Double(progress.completedTiles), total: Double(max(1, progress.totalTiles)))
                        Text("\(progress.completedTiles) of \(progress.totalTiles) tiles · \(Self.bytes(progress.bytes))")
                            .font(.caption).monospacedDigit()
                        Button("Cancel Download", role: .cancel) { store.cancelDownload() }
                    }
                }
                if let error = localError ?? store.error {
                    Section { Text(error).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
                }
                Section("Downloaded areas · \(Self.bytes(store.totalBytes))") {
                    if store.packages.isEmpty && store.unreadablePackageIDs.isEmpty {
                        Text("No downloaded areas yet.").foregroundStyle(.secondary)
                    }
                    ForEach(store.unreadablePackageIDs, id: \.self) { id in
                        VStack(alignment: .leading, spacing: 5) {
                            Label("Unreadable saved area", systemImage: "exclamationmark.triangle")
                            Text("Its map files could not be read. Delete this area before downloading it again.")
                                .font(.caption).foregroundStyle(.secondary)
                            Button("Delete Unreadable Area", role: .destructive) { pendingDeleteID = id }
                        }
                    }
                    ForEach(store.packages) { package in
                        VStack(alignment: .leading, spacing: 7) {
                            Text(package.name).font(.headline)
                            packageLocation(package)
                            Text("\(Self.bytes(package.byteCount)) · \(package.tileCount) tiles · downloaded \(package.downloadedAt.formatted(date: .abbreviated, time: .omitted))")
                                .font(.caption).foregroundStyle(.secondary)
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 12) { packageActions(package) }
                                VStack(alignment: .leading, spacing: 8) { packageActions(package) }
                            }
                        }.padding(.vertical, 4)
                    }
                }
                Section {
                    APRSOfflineAttribution()
                    Text(purpose == .hdWeather
                         ? "Downloaded maps provide geography beneath images received over the air. They do not download weather or traffic data. Saved maps do not synchronize between devices."
                         : "Offline maps provide a basemap for received or retained stations. Live APRS-IS reception still requires Internet access. Saved maps do not synchronize between devices.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .studioDetailPage(purpose == .hdWeather ? "HD Weather/Traffic Offline Maps" : "Offline APRS Maps",
                symbol: "map", subtitle: mapStatus) { dismiss() }
            .toolbar {
                if !studio { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            }
            .alert("Delete Downloaded Map?", isPresented: Binding(get: { pendingDeleteID != nil }, set: { if !$0 { pendingDeleteID = nil } })) {
                Button("Delete", role: .destructive) {
                    if let id = pendingDeleteID { perform { try store.remove(id: id) } }
                    pendingDeleteID = nil
                }
                Button("Cancel", role: .cancel) { pendingDeleteID = nil }
            } message: {
                Text(purpose == .hdWeather
                     ? "The saved map can be downloaded again. Received images and radio connections are kept separately. This also removes the saved area from APRS maps on this Mac."
                     : "The saved map can be downloaded again. APRS history, favourites and radio connections are kept separately.")
            }
            .alert("Rename Downloaded Map", isPresented: Binding(get: { pendingRename != nil }, set: { if !$0 { pendingRename = nil } })) {
                TextField("Map name", text: $renamed)
                Button("Save") {
                    if let package = pendingRename { perform { try store.rename(id: package.id, name: renamed) } }
                    pendingRename = nil
                }
                Button("Cancel", role: .cancel) { pendingRename = nil }
            }
        }
        #if os(macOS)
        .frame(minWidth: 540, idealWidth: 650, minHeight: 650, idealHeight: 850)
        #endif
    }

    @ViewBuilder private func packageActions(_ package: APRSOfflineMapPackage) -> some View {
        Button("Show on Map", systemImage: "map") {
            store.useOfflineMaps = true; showArea(package.bounds.mapRegion); dismiss()
        }
        Button("Rename") { renamed = package.name; pendingRename = package }
        Button("Delete", role: .destructive) { pendingDeleteID = package.id }
    }

    @ViewBuilder private func packageLocation(_ package: APRSOfflineMapPackage) -> some View {
        if !locations.isEmpty {
            Picker("Location", selection: Binding(get: { package.location?.id ?? "" }, set: { id in
                let location = locations.first { $0.id == id } ?? (package.location?.id == id ? package.location : nil)
                perform { try store.setLocation(id: package.id, location: location) }
            })) {
                Text("No location").tag("")
                ForEach(locations) { Text($0.name).tag($0.id) }
                if let saved = package.location, !locations.contains(where: { $0.id == saved.id }) {
                    Text("\(saved.name) · unavailable location").tag(saved.id)
                }
            }
            .accessibilityLabel("Location for \(package.name)")
        } else if let location = package.location {
            Label("Location: \(location.name)", systemImage: "mappin.and.ellipse")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func coordinateField(_ title: String, text: Binding<String>) -> some View {
        TextField(title, text: text).textFieldStyle(.roundedBorder)
            .accessibilityLabel(title)
    }

    private func useVisibleArea() {
        guard let previewRegion, let bounds = APRSOfflineBounds(mapRegion: previewRegion) else {
            localError = "Zoom in to a valid map area before selecting it."; return
        }
        selectedBounds = bounds
        south = Self.coordinate(bounds.south); north = Self.coordinate(bounds.north)
        west = Self.coordinate(bounds.west); east = Self.coordinate(bounds.east)
        localError = nil
    }

    private func useCoordinates() {
        guard let south = Double(south), let north = Double(north), let west = Double(west), let east = Double(east) else {
            localError = "Enter decimal latitude and longitude for all four area edges."; return
        }
        let bounds = APRSOfflineBounds(south: south, north: north, west: west, east: east)
        guard bounds.valid else { localError = "The area coordinates are invalid."; return }
        selectedBounds = bounds; previewCamera = .region(bounds.mapRegion); localError = nil
    }

    private func startDownload() {
        guard let selectedBounds else { return }
        let location = locations.first { $0.id == downloadLocationID }
        perform { try store.startDownload(name: name, bounds: selectedBounds, detail: detail, location: location) }
    }
    private func perform(_ action: () throws -> Void) {
        do { try action(); localError = nil }
        catch { localError = error.localizedDescription }
    }
    private static func coordinate(_ value: Double) -> String { String(format: "%.5f", locale: Locale(identifier: "en_US_POSIX"), value) }
    private static func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: count, countStyle: .file) }
}

struct APRSOfflineAttribution: View {
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 5) { sources }
            VStack(alignment: .leading, spacing: 3) { sources }
        }.font(.caption2)
    }
    @ViewBuilder private var sources: some View {
        Link("OpenFreeMap", destination: URL(string: "https://openfreemap.org/")!)
        Link("© OpenMapTiles", destination: URL(string: "https://openmaptiles.org/")!)
        Link("Data © OpenStreetMap contributors", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
    }
}

extension APRSOfflineBounds {
    init?(mapRegion: MKCoordinateRegion) {
        guard mapRegion.center.latitude.isFinite, mapRegion.center.longitude.isFinite,
              mapRegion.span.latitudeDelta.isFinite, mapRegion.span.longitudeDelta.isFinite,
              mapRegion.span.latitudeDelta > 0, mapRegion.span.longitudeDelta > 0,
              mapRegion.span.longitudeDelta < 360 else { return nil }
        func longitude(_ value: Double) -> Double {
            let wrapped = (value + 180).truncatingRemainder(dividingBy: 360)
            return (wrapped < 0 ? wrapped + 360 : wrapped) - 180
        }
        self.init(south: max(-85.05112878, mapRegion.center.latitude - mapRegion.span.latitudeDelta / 2),
                  north: min(85.05112878, mapRegion.center.latitude + mapRegion.span.latitudeDelta / 2),
                  west: longitude(mapRegion.center.longitude - mapRegion.span.longitudeDelta / 2),
                  east: longitude(mapRegion.center.longitude + mapRegion.span.longitudeDelta / 2))
        guard valid else { return nil }
    }
    var mapRegion: MKCoordinateRegion {
        let span = west <= east ? east - west : east + 360 - west
        var longitude = west + span / 2
        if longitude > 180 { longitude -= 360 }
        return .init(center: .init(latitude: (south + north) / 2, longitude: longitude),
                     span: .init(latitudeDelta: north - south, longitudeDelta: span))
    }
    fileprivate var mapCorners: [CLLocationCoordinate2D] {
        [.init(latitude: south, longitude: west), .init(latitude: north, longitude: west),
         .init(latitude: north, longitude: east), .init(latitude: south, longitude: east)]
    }
    fileprivate func containsMapCoordinate(_ coordinate: CLLocationCoordinate2D) -> Bool {
        guard coordinate.latitude >= south, coordinate.latitude <= north else { return false }
        return west <= east ? (west...east).contains(coordinate.longitude) : coordinate.longitude >= west || coordinate.longitude <= east
    }
}
