import SwiftUI
import Combine
import CoreLocation
import UniformTypeIdentifiers

struct SatellitePlannerView: View {
    @ObservedObject var store: SatellitePlannerStore
    @ObservedObject var passAlerts = SatellitePassAlerts.shared
    #if os(macOS)
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    #elseif os(iOS)
    @Environment(\.studioMapDetail) private var studio
    @Environment(\.phoneLive) private var live
    @State private var previewID: UUID?
    #endif
    var macConnected = false
    var canDownload = false
    var downloading = false
    var download: (() -> Void)? = nil
    @State private var query = ""
    @State private var category = "Amateur"
    @State private var savedOnly = false
    @State private var favoritesOnly = false
    @State private var mode = "All modes"
    @State private var compatibleOnly = false
    @State private var locationSheet = false
    @State private var profileSheet = false
    @State private var reminderSheet = false
    @State private var showNotifiedPass = false
    @State private var notifiedPassID: UUID?
    @State private var handledNotification: UUID?
    @State private var selectedID: String?
    private var records: [SatelliteRecord] {
        store.library.catalog.filter { record in
            (category == "All" || record.category == category) &&
            (!favoritesOnly || store.library.favorites.contains(record.id)) &&
            record.matchesSearch(query) &&
            record.downlinks.contains { link in
                (mode == "All modes" || SatelliteRadioBand.normalize(link.mode) == mode) &&
                (!compatibleOnly || store.library.profiles.contains { $0.band(frequency: link.frequencyHz, mode: link.mode) != nil })
            }
        }
    }
    private var modes: [String] { ["All modes"] + Set(store.library.catalog.flatMap { $0.downlinks.map { SatelliteRadioBand.normalize($0.mode) } }).sorted() }

    var body: some View {
        #if os(macOS)
        NavigationSplitView {
            plannerList
                // Sidebar vibrancy derives its text from the desktop. Use
                // explicit ink on the opaque Studio rail in either appearance.
                .foregroundStyle(studio ? StudioDeskColors.text : Color.primary)
                .scrollContentBackground(studio ? .hidden : .automatic)
                .background { if studio { StudioDeskColors.rail } }
                .navigationSplitViewColumnWidth(min: 290, ideal: 330)
        } detail: {
            NavigationStack {
                if selectedID == "ranked:tonight" || selectedID == "ranked:all" {
                    SatelliteRecommendationsView(store: store, tonight: selectedID == "ranked:tonight").id(selectedID)
                } else if let selectedID, selectedID.hasPrefix("saved:"), let saved = store.library.saved.first(where: { "saved:\($0.id)" == selectedID }) {
                    SatellitePassView(satellite: saved.satellite, observer: saved.observer, pass: saved.pass, minimumElevation: saved.minimumElevation, store: store).id(saved.id)
                } else if let record = records.first(where: { "sat:\($0.id)" == selectedID }) {
                    SatelliteDetailView(record: record, store: store).id(record.id)
                } else if studio {
                    overview
                } else {
                    ContentUnavailableView {
                        Label("Satellite Pass Planner", image: "SatelliteIcon")
                    } description: {
                        Text("Set your observing location, refresh the catalog and select a satellite or saved pass.")
                    }
                }
            }
        }
        .sheet(isPresented: $locationSheet) { SatelliteLocationsView(store: store) }
        .sheet(isPresented: $profileSheet) { SatelliteProfilesView(store: store) }
        .sheet(isPresented: $reminderSheet) { SatellitePassAlertSettings(alerts: passAlerts) }
        .onAppear { openNotifiedPass(passAlerts.route) }
        .onChange(of: passAlerts.route) { _, route in openNotifiedPass(route) }
        .task(id: store.library.observer) { await store.resolveTimeZoneIfNeeded(for: store.library.observer) }
        .studioToolWindow()
        #else
        Group {
            #if os(iOS)
            if live {
                PhoneLiveSatellite(store: store, passAlerts: passAlerts, previewID: $previewID,
                                   macConnected: macConnected, canDownload: canDownload,
                                   downloading: downloading, download: download,
                                   editLocation: { locationSheet = true },
                                   notifications: { reminderSheet = true }) {
                    plannerList.studioDetailList(studio)
                }
            } else {
                plannerList.studioDetailList(studio)
            }
            #else
            plannerList
            #endif
        }
            .sheet(isPresented: $locationSheet) { SatelliteLocationsView(store: store) }
            .sheet(isPresented: $profileSheet) { SatelliteProfilesView(store: store) }
            .sheet(isPresented: $reminderSheet) { SatellitePassAlertSettings(alerts: passAlerts) }
            .navigationDestination(isPresented: $showNotifiedPass) {
                if let saved = store.library.saved.first(where: { $0.id == notifiedPassID }) {
                    SatellitePassView(satellite: saved.satellite, observer: saved.observer, pass: saved.pass, minimumElevation: saved.minimumElevation, store: store).id(saved.id)
                }
            }
            .onAppear { openNotifiedPass(passAlerts.route) }
            .onChange(of: passAlerts.route) { _, route in openNotifiedPass(route) }
            .task(id: store.library.observer) { await store.resolveTimeZoneIfNeeded(for: store.library.observer) }
        #endif
    }

    private var plannerList: some View {
        List(selection: $selectedID) {
            Section {
                #if os(macOS)
                if studio {
                    StudioToolHeading(title: "Sat Pass Planner", symbol: "satellite",
                                      subtitle: "Catalog \(store.library.catalog.count) · Saved \(store.library.saved.count)")
                        .padding(.vertical, 5)
                }
                #elseif os(iOS)
                if studio {
                    PhoneStudio.heading("Pass planner", symbol: "globe.americas",
                                        subtitle: "Catalog \(store.library.catalog.count) · Saved passes \(store.library.saved.count)")
                }
                #endif
                #if os(macOS)
                if studio {
                    plannerActions.buttonStyle(.plain).labelStyle(.titleAndIcon)
                } else { plannerActions }
                #else
                plannerActions
                #endif
                if store.busy || downloading { ProgressView() }
                Text(store.message).font(.caption).foregroundStyle(.secondary)
            }
            Section {
                #if os(macOS)
                Label("What Can I Work Tonight?", systemImage: "moon.stars").tag("ranked:tonight")
                Label("Ranked Passes", systemImage: "list.number").tag("ranked:all")
                #else
                NavigationLink { SatelliteRecommendationsView(store: store, tonight: true) } label: {
                    Label("What Can I Work Tonight?", systemImage: "moon.stars")
                }
                NavigationLink { SatelliteRecommendationsView(store: store) } label: {
                    Label("Ranked Passes", systemImage: "list.number")
                }
                #endif
            }
            Section {
                #if os(macOS)
                if studio {
                    StudioToolTabs("Browse", selection: $savedOnly, items: [false, true],
                                   title: { $0 ? "Saved Passes" : "Satellites" },
                                   symbol: { $0 ? "bookmark" : "globe" })
                } else { browsePicker }
                #else
                browsePicker
                #endif
            }
            if savedOnly {
                Section("Available offline · \(store.library.saved.count) \(store.library.saved.count == 1 ? "pass" : "passes")") {
                    ForEach(store.library.saved.sorted { $0.pass.start < $1.pass.start }) { saved in
                        #if os(macOS)
                        savedLabel(saved).tag("saved:\(saved.id)")
                            .contextMenu { Button("Delete Saved Pass", role: .destructive) { store.removeSaved(saved.id) } }
                        #else
                        NavigationLink {
                            SatellitePassView(satellite: saved.satellite, observer: saved.observer, pass: saved.pass, minimumElevation: saved.minimumElevation, store: store)
                        } label: { savedLabel(saved) }
                        .swipeActions { Button("Delete", role: .destructive) { store.removeSaved(saved.id) } }
                        #endif
                    }
                    if store.library.saved.isEmpty { Text("Open an individual pass and choose Save for Offline Use, or download passes saved on your Mac.").foregroundStyle(.secondary) }
                }
            } else {
                Section("Filters") {
                    #if os(macOS)
                    if studio {
                        plannerFilters.toggleStyle(.switch).controlSize(.small).buttonStyle(.plain)
                    } else { plannerFilters }
                    #else
                    plannerFilters
                    #endif
                }
                Section("\(records.count) \(records.count == 1 ? "satellite" : "satellites") · Predicted passes are not confirmed transmissions") {
                    ForEach(records) { record in
                        #if os(macOS)
                        satelliteLabel(record).tag("sat:\(record.id)")
                            .contextMenu { Button(store.library.favorites.contains(record.id) ? "Remove Favorite" : "Favorite") { store.favorite(record.id) } }
                        #else
                        NavigationLink { SatelliteDetailView(record: record, store: store) } label: { satelliteLabel(record) }
                            .swipeActions(edge: .leading) { Button("Favorite") { store.favorite(record.id) }.tint(.orange) }
                        #endif
                    }
                    if records.isEmpty { Text("No matching satellites. Refresh on the Mac, then download to your phone. Try changing the filters.").foregroundStyle(.secondary) }
                }
            }
            Section {
                Link("Satellite data: SatNOGS DB", destination: URL(string: "https://db.satnogs.org/")!)
                Link("Operating reports: AMSAT", destination: URL(string: "https://status.amsat.org/")!)
                Link("Orbits: SatelliteKit", destination: URL(string: "https://github.com/gavineadie/SatelliteKit")!)
                Text("Offline land outlines: Natural Earth, public domain. Predictions and receive worksheets do not control or program a radio.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .searchable(text: $query, prompt: "Satellite name or catalog number")
        .navigationTitle("Satellites")
    }

    private var plannerActions: some View {
        Group {
            Button { locationSheet = true } label: {
                Label(store.library.observer?.name ?? "Set observing location", systemImage: "location")
            }
            Button("Radio Profiles", systemImage: "radio") { profileSheet = true }
            Button("Pass Notifications", systemImage: "bell") { reminderSheet = true }
            #if os(macOS)
            Button("Refresh Satellite Catalog", systemImage: "arrow.clockwise") { Task { await store.refresh() } }
                .disabled(store.busy)
            #else
            Button(downloading ? "Downloading…" : "Download from Mac", systemImage: "arrow.down.circle") { download?() }
                .disabled(!macConnected || !canDownload || downloading)
            if !macConnected {
                Text("Saved passes work without your Mac. Connect to download satellites, radio profiles, saved locations and passes from the Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if !canDownload {
                Text("Update Skywave on the Mac to download satellite plans.").font(.caption).foregroundStyle(.secondary)
            }
            #endif
        }
    }

    private var plannerFilters: some View {
        Group {
            Picker("Category", selection: $category) { ForEach(["Amateur", "Weather", "All"], id: \.self) { Text($0) } }
            Picker("Downlink mode", selection: $mode) { ForEach(modes, id: \.self) { Text($0) } }
            Toggle("Favorites only", isOn: $favoritesOnly)
            Toggle("Compatible with my radio profiles", isOn: $compatibleOnly)
        }
    }

    private var browsePicker: some View {
        Picker("Browse", selection: $savedOnly) {
            Text("Satellites").tag(false)
            Text("Saved Passes").tag(true)
        }.pickerStyle(.segmented)
    }

    #if os(macOS)
    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                StudioToolHeading(title: "Plan a pass", symbol: "globe.americas",
                                  subtitle: store.library.observer.map { "\($0.name) · \($0.timeZoneLabel)" } ?? "Choose an observing site to calculate local passes.")
                VStack(alignment: .leading, spacing: 12) {
                    StudioSectionHeader(title: "Receive opportunities", symbol: "antenna.radiowaves.left.and.right")
                    if store.library.observer == nil {
                        Button("Set observing location", systemImage: "location") { locationSheet = true }
                    }
                    if store.library.catalog.isEmpty {
                        Text("Download orbital elements and downlinks to start predicting passes. Saved passes work offline.")
                            .foregroundStyle(StudioDeskColors.secondary)
                        Button("Refresh Satellite Catalog", systemImage: "arrow.clockwise") {
                            Task { await store.refresh() }
                        }.disabled(store.busy)
                    } else {
                        Text("Compare passes by elevation, time above the cutoff and compatibility with your radios.")
                            .foregroundStyle(StudioDeskColors.secondary)
                        ViewThatFits(in: .horizontal) {
                            HStack { rankingActions }.fixedSize()
                            VStack(alignment: .leading) { rankingActions }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading).studioPanel(padding: 16)
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    let next = store.library.saved.filter { $0.pass.end > context.date }.min { $0.pass.start < $1.pass.start }
                    VStack(alignment: .leading, spacing: 12) {
                        StudioSectionHeader(title: "Saved passes", symbol: "bookmark")
                        if let next {
                            savedLabel(next)
                            SatelliteOfflineMap(observer: next.observer, pass: next.pass, current: nil)
                                .frame(height: 245).id(next.id)
                            Button("Open saved pass", systemImage: "arrow.right.circle") {
                                savedOnly = true
                                selectedID = "saved:\(next.id)"
                            }
                        } else {
                            Text("No upcoming passes saved. Select a satellite, open a predicted pass and choose Save for Offline Use.")
                                .foregroundStyle(StudioDeskColors.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).studioPanel(padding: 16)
                }
                Label("Predictions describe the orbit. A transmitter may be off during a pass.", systemImage: "info.circle")
                    .font(.callout).foregroundStyle(StudioDeskColors.secondary)
            }.padding(18)
        }.studioDetailCanvas(true)
    }

    @ViewBuilder private var rankingActions: some View {
        Button("What Can I Work Tonight?", systemImage: "moon.stars") { selectedID = "ranked:tonight" }
            .buttonStyle(.borderedProminent)
        Button("Ranked Passes", systemImage: "list.number") { selectedID = "ranked:all" }
    }
    #endif

    private func openNotifiedPass(_ route: SatellitePassAlertRoute?) {
        guard let route, route.event != handledNotification else { return }
        handledNotification = route.event
        locationSheet = false; profileSheet = false; reminderSheet = false
        savedOnly = true; query = ""
        #if os(iOS)
        previewID = route.savedPassID
        if live { savedOnly = false }
        #endif
        if let id = route.savedPassID, store.library.saved.contains(where: { $0.id == id }) {
            selectedID = "saved:\(id)"; notifiedPassID = id
            #if os(iOS)
            showNotifiedPass = true
            #endif
        } else {
            selectedID = nil; notifiedPassID = nil; showNotifiedPass = false
        }
    }

    private func satelliteLabel(_ record: SatelliteRecord) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(record.name).font(.headline)
                if store.library.favorites.contains(record.id) { Image(systemName: "star.fill").foregroundStyle(.orange) }
            }
            Text("\(record.id) · \(Array(Set(record.downlinks.map(\.mode))).sorted().joined(separator: ", "))").font(.caption).foregroundStyle(.secondary)
            if !record.alternateNames.isEmpty { Text(record.alternateNames.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }
            if let report = record.operatingReport { Text(report).font(.caption).foregroundStyle(.secondary) }
            if let epoch = record.elements.epoch, abs(Date().timeIntervalSince(epoch)) > 3 * 86400 {
                Text("Older orbital elements").font(.caption).foregroundStyle(.orange)
            }
        }.padding(.vertical, 3)
    }
    private func savedLabel(_ saved: SatelliteSavedPass) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(saved.satellite.name).font(.headline)
            Text(store.observerForDisplay(saved.observer).format(saved.pass.start, time: .shortened)).font(.subheadline)
            Text(store.observerForDisplay(saved.observer).timeZoneLabel).font(.caption).foregroundStyle(.secondary)
            if passAlerts.reminderSelected(for: saved.id) {
                Label(passAlerts.scheduledIDs.contains(saved.id) ? "1-hour reminder scheduled" : "1-hour reminder selected", systemImage: "bell")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("\(saved.observer.name) · \(Int(saved.pass.maximumElevation))° maximum · \(saved.pass.end < Date() ? "Past pass" : "Saved offline")")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct SatelliteDetailView: View {
    let record: SatelliteRecord
    @ObservedObject var store: SatellitePlannerStore
    @Environment(\.studioMapDetail) private var studio
    @State private var days = 2
    @State private var minimumElevation = 10.0
    @State private var start = Date()
    @State private var passes: [SatellitePass] = []
    @State private var calculating = false
    @State private var problem: String?
    @State private var computedObserver: SatelliteObserver?
    @State private var computation: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var locationSheet = false
    private var clockObserver: SatelliteObserver? { (computedObserver ?? store.library.observer).map { store.observerForDisplay($0) } }
    private var timeZone: TimeZone { clockObserver?.timeZone ?? TimeZone(secondsFromGMT: 0)! }
    private var timeZoneLabel: String { clockObserver?.timeZoneLabel ?? "UTC · set observing location" }
    private func timestamp(_ date: Date, date dateStyle: Date.FormatStyle.DateStyle = .abbreviated,
                           time timeStyle: Date.FormatStyle.TimeStyle = .standard) -> String {
        date.formatted(Date.FormatStyle(date: dateStyle, time: timeStyle, timeZone: timeZone))
    }
    var body: some View {
        List {
            Section {
                #if os(macOS)
                if studio {
                    StudioToolHeading(title: record.name, symbol: "satellite",
                                      subtitle: "\(record.category) · Catalog \(record.id) · \(record.downlinks.count) downlinks")
                        .padding(.vertical, 6)
                } else { satelliteTitle }
                #elseif os(iOS)
                if studio {
                    PhoneStudio.heading("\(record.category) · Catalog \(record.id)", symbol: "globe.americas",
                                        subtitle: "Downlinks \(record.downlinks.count)")
                } else { satelliteTitle }
                #else
                satelliteTitle
                #endif
                if !record.alternateNames.isEmpty { Text("Also known as \(record.alternateNames.joined(separator: ", "))").font(.subheadline) }
                Button(store.library.favorites.contains(record.id) ? "Remove Favorite" : "Favorite", systemImage: "star") { store.favorite(record.id) }
                Button { locationSheet = true } label: { Label(store.library.observer?.name ?? "Set observing location", systemImage: "location") }
                Text(record.source).font(.caption)
                if let epoch = record.elements.epoch { Text("Orbit epoch \(timestamp(epoch, time: .shortened))").font(.caption) }
                Text("Catalog downloaded \(timestamp(record.fetchedAt, time: .shortened))").font(.caption)
                if let report = record.operatingReport {
                    Text("Latest available AMSAT report: \(report)")
                    if let date = record.operatingReportAt { Text("Observed \(timestamp(date, time: .shortened))").font(.caption) }
                } else { Text("No recent operating report in the downloaded data.").font(.caption) }
                Text("Reports concern a particular mode and observer; they do not confirm this downlink is operating during your pass.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Prediction") {
                DatePicker("Start", selection: $start)
                Picker("Look ahead", selection: $days) { ForEach([1, 2, 3, 7], id: \.self) { Text("\($0) days") } }
                HStack { Text("Minimum elevation"); Slider(value: $minimumElevation, in: 0...80, step: 5); Text("\(Int(minimumElevation))°").monospacedDigit() }
                Button("Calculate Passes", systemImage: "arrow.clockwise") { calculate() }.disabled(calculating || store.library.observer == nil)
                if calculating { ProgressView("Calculating passes…") }
                if let problem { Text(problem).foregroundStyle(.orange) }
            }
            Section("Upcoming passes · \(timeZoneLabel)") {
                if let observer = computedObserver {
                    ForEach(passes) { pass in
                        NavigationLink {
                            SatellitePassView(satellite: record, observer: observer, pass: pass, minimumElevation: minimumElevation, store: store)
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(timestamp(pass.start)).font(.headline)
                                Text("\(timestamp(pass.end, date: .omitted)) end · \(Int(pass.duration / 60))m \(Int(pass.duration) % 60)s · \(pass.maximumElevation.formatted(.number.precision(.fractionLength(1))))° max")
                                Text("\(Int(pass.track.first?.azimuth ?? 0))° → \(Int(pass.track.last?.azimuth ?? 0))° true · Peak \(timestamp(pass.peak, date: .omitted))").font(.caption).foregroundStyle(.secondary)
                                if let visibility = try? SatellitePrediction(record: record, observer: observer).visibility(at: pass.peak) {
                                    Label("\(visibility.illumination.rawValue) at peak", systemImage: visibility.illumination.symbol)
                                        .font(.caption).foregroundStyle(studio ? Color.primary : visibility.illumination.color, visibility.illumination.color)
                                    if visibility.potentiallyVisible { Text("Potential visual pass at peak").font(.caption).foregroundStyle(.secondary) }
                                }
                            }.frame(maxWidth: studio ? .infinity : nil, alignment: .leading)
                                .studioDetailPanel(studio)
                        }
                    }
                }
                if passes.isEmpty && !calculating { Text("No passes calculated for these settings. Set a location and calculate, or lower the elevation cutoff.").foregroundStyle(.secondary) }
            }
            Section("Downlinks") {
                ForEach(record.downlinks) { link in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(link.name).font(.headline)
                        Text("\(SatellitePassView.mhz(link.frequencyHz))\(link.isPassband ? "–" + SatellitePassView.mhz(link.upperHz!) : "") MHz · \(link.mode)")
                        Text("Tracking available · \(store.library.profiles.contains { $0.band(frequency: link.frequencyHz, mode: link.mode) != nil } ? "Receive profile available" : "No matching receive profile") · Decoder not part of this planner")
                            .font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: studio ? .infinity : nil, alignment: .leading)
                        .studioDetailPanel(studio)
                }
            }
        }
        .studioDetailList(studio)
        .environment(\.timeZone, timeZone)
        .navigationTitle(record.name)
        .sheet(isPresented: $locationSheet) { SatelliteLocationsView(store: store) }
        .onAppear { if passes.isEmpty { calculate() } }
        .onDisappear { computation?.cancel() }
        .onChange(of: store.library.observer) { _, next in
            if let previous = computedObserver, let next, previous.sameSite(as: next) { computedObserver = next }
            else { invalidate() }
        }
        .onChange(of: minimumElevation) { _, _ in invalidate() }
        .onChange(of: days) { _, _ in invalidate() }
        .onChange(of: start) { _, _ in invalidate() }
    }
    @ViewBuilder private var satelliteTitle: some View {
        Text(record.name).font(.title2.bold())
        Text("\(record.category) · Catalog \(record.id)").foregroundStyle(.secondary)
    }
    private func invalidate() { generation = UUID(); computation?.cancel(); calculating = false; passes = []; computedObserver = nil }
    private func calculate() {
        guard let observer = store.library.observer else { return }
        computation?.cancel(); generation = UUID(); let token = generation
        let record = record, days = days, minimum = minimumElevation, start = start
        calculating = true; problem = nil; passes = []; computedObserver = observer
        computation = Task {
            let worker = Task.detached(priority: .userInitiated) {
                try SatellitePrediction(record: record, observer: observer).passes(satelliteID: record.id, from: start, days: days, minimumElevation: minimum)
            }
            do {
                let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                guard !Task.isCancelled, generation == token else { return }
                passes = result; calculating = false
            } catch {
                guard !Task.isCancelled, generation == token else { return }
                problem = error.localizedDescription; calculating = false
            }
        }
    }
}

@MainActor private final class SatelliteLocationProvider: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    @Published var fix: CLLocation?
    @Published var message = ""
    private let manager = CLLocationManager()
    private var requesting = false
    private var timeout: Task<Void, Never>?
    override init() { super.init(); manager.delegate = self; manager.desiredAccuracy = kCLLocationAccuracyHundredMeters }
    func request() {
        requesting = true; message = "Getting current location…"
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: manager.requestLocation()
        case .notDetermined: manager.requestWhenInUseAuthorization()
        default: message = "Location access unavailable. Enter coordinates or a Maidenhead grid."; requesting = false
        }
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(25))
            if !Task.isCancelled, let self, requesting { message = "Location timed out. Enter coordinates or a grid."; cancel() }
        }
    }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard requesting else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: manager.requestLocation()
        case .denied, .restricted: message = "Location permission declined. Enter coordinates or a grid."; cancel()
        default: break
        }
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard requesting, let last = locations.last, last.horizontalAccuracy >= 0, abs(last.timestamp.timeIntervalSinceNow) < 120 else { return }
        fix = last; message = "Location acquired ±\(Int(last.horizontalAccuracy)) m"; cancel()
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) { message = error.localizedDescription; cancel() }
    func cancel() { requesting = false; timeout?.cancel(); manager.stopUpdatingLocation() }
}

struct SatelliteLocationDraft: Identifiable {
    let id = UUID()
    var savedID: UUID? = nil
    var observer: SatelliteObserver? = nil
    var requestCurrent = false
    var useForPlanning = false
}

struct SatelliteLocationsView: View {
    @ObservedObject var store: SatellitePlannerStore
    @Environment(\.studioMapDetail) private var studio
    @Environment(\.dismiss) private var dismiss
    @State private var editing: SatelliteLocationDraft?
    @State private var deleting: SatelliteSavedLocation?
    @State private var problem: String?
    var body: some View {
        NavigationStack {
            List {
                Section("Current observing site") {
                    if let observer = store.library.observer {
                        siteLabel(observer)
                        Button("Save or Edit Current Site") {
                            editing = .init(savedID: store.library.selectedLocationID, observer: observer, useForPlanning: true)
                        }
                    } else { Text("Choose a saved location or add your observing site.").foregroundStyle(.secondary) }
                }
                Section {
                    Button("Save My Current Position", systemImage: "location.fill") {
                        editing = .init(requestCurrent: true, useForPlanning: true)
                    }
                    Button("Add Coordinates", systemImage: "plus") { editing = .init() }
                    Text("Prepare future sites without changing the current plan. Locations and their time zones remain available offline. Download from Mac also copies its saved locations to iPhone.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let problem { Text(problem).foregroundStyle(.orange) }
                }
                Section("Saved locations") {
                    ForEach(store.library.savedLocations.sorted { $0.observer.name.localizedStandardCompare($1.observer.name) == .orderedAscending }) { location in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .top) {
                                siteLabel(location.observer)
                                Spacer()
                                if store.library.selectedLocationID == location.id { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Selected for planning") }
                            }
                            HStack {
                                Button("Use for Planning") { perform { try store.selectLocation(location.id) } }
                                Button("Edit") { editing = .init(savedID: location.id, observer: location.observer, useForPlanning: store.library.selectedLocationID == location.id) }
                                Button("Delete", role: .destructive) { deleting = location }
                            }.buttonStyle(.borderless)
                        }.padding(.vertical, 4).studioDetailPanel(studio)
                    }
                    if store.library.savedLocations.isEmpty { Text("No saved locations yet.").foregroundStyle(.secondary) }
                }
            }
            .studioDetailPage("Observing Locations", symbol: "location",
                              subtitle: "Choose the site and time zone for your pass predictions.")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $editing) { draft in SatelliteLocationEditor(store: store, draft: draft) }
            .alert("Delete saved location?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                Button("Cancel", role: .cancel) { deleting = nil }
                Button("Delete", role: .destructive) {
                    if let deleting { perform { try store.removeLocation(deleting.id) } }
                    deleting = nil
                }
            } message: { Text("Previously saved passes and the current observing coordinates will be retained.") }
            .task {
                for location in store.library.savedLocations where location.observer.timeZoneIdentifier == nil {
                    guard !Task.isCancelled else { return }
                    await store.resolveTimeZoneIfNeeded(for: location.observer)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 620, minHeight: 600)
        #endif
    }
    private func perform(_ action: () throws -> Void) {
        do { try action(); problem = nil } catch { problem = error.localizedDescription }
    }
    private func siteLabel(_ observer: SatelliteObserver) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(observer.name).font(.headline)
            Text("Latitude \(observer.latitude.formatted(.number.precision(.fractionLength(5)))) · Longitude \(observer.longitude.formatted(.number.precision(.fractionLength(5))))")
                .font(.caption)
            Text("Altitude \(observer.altitudeMeters.formatted(.number.precision(.fractionLength(1)))) m · \(observer.timeZoneLabel)")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct SatelliteLocationEditor: View {
    @ObservedObject var store: SatellitePlannerStore
    let draft: SatelliteLocationDraft
    @Environment(\.dismiss) private var dismiss
    @StateObject private var location = SatelliteLocationProvider()
    @State private var name = ""
    @State private var latitude = ""
    @State private var longitude = ""
    @State private var altitude = "0"
    @State private var grid = ""
    @State private var timeZoneIdentifier = ""
    @State private var automaticZone: String?
    @State private var automaticZoneKey = ""
    @State private var zoneStatus = ""
    @State private var useForPlanning = false
    @State private var problem: String?
    private var lookupKey: String { "\(latitude)|\(longitude)|\(timeZoneIdentifier)" }
    var body: some View {
        NavigationStack {
            Form {
                Section("Location") {
                    field("Location name", text: $name)
                    Button("Use My Current Location", systemImage: "location.fill") { location.request() }
                    if !location.message.isEmpty { Text(location.message).font(.caption).foregroundStyle(.secondary) }
                    field("Latitude (north positive)", text: Binding(get: { latitude }, set: { latitude = $0; timeZoneIdentifier = ""; automaticZone = nil }))
                    field("Longitude (east positive)", text: Binding(get: { longitude }, set: { longitude = $0; timeZoneIdentifier = ""; automaticZone = nil }))
                    field("Altitude (meters above sea level)", text: $altitude)
                    field("Maidenhead grid (optional)", text: $grid)
                    Button("Use Grid Center") {
                        if let value = SatelliteObserver.maidenhead(grid) {
                            latitude = String(value.latitude); longitude = String(value.longitude); timeZoneIdentifier = ""; automaticZone = nil
                            if name.isEmpty { name = value.name }
                        } else { problem = "Enter a valid 4, 6 or 8 character Maidenhead locator." }
                    }
                }
                Section("Time zone") {
                    Picker("Site time zone", selection: $timeZoneIdentifier) {
                        Text("Automatic from coordinates").tag("")
                        Text("UTC").tag("UTC")
                        ForEach(TimeZone.knownTimeZoneIdentifiers.filter { $0 != "UTC" }, id: \.self) { Text($0).tag($0) }
                    }
                    if timeZoneIdentifier.isEmpty { Text(zoneStatus).font(.caption).foregroundStyle(.secondary) }
                    Text("Automatic lookup uses latitude and longitude and may need internet. Select a time zone manually when offline. Saved sites retain their time zone, including daylight saving rules.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    Toggle("Use for pass planning now", isOn: $useForPlanning)
                    Text("Leave this off to prepare a future site. Previously saved passes keep their original coordinates.")
                        .font(.caption).foregroundStyle(.secondary)
                    if let problem { Text(problem).foregroundStyle(.orange) }
                }
            }
            .formStyle(.grouped)
            .studioDetailPage(draft.savedID == nil ? "Save Location" : "Edit Location",
                              symbol: "mappin.and.ellipse", subtitle: "Set coordinates manually, from a grid square or from your device.")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 680)
        #endif
        .onAppear {
            useForPlanning = draft.useForPlanning
            if let observer = draft.observer {
                name = observer.name; latitude = String(observer.latitude); longitude = String(observer.longitude)
                altitude = String(observer.altitudeMeters); timeZoneIdentifier = observer.timeZoneIdentifier ?? ""
            }
            if draft.requestCurrent { location.request() }
        }
        .onChange(of: location.fix) { _, fix in
            if let fix {
                if name.isEmpty { name = "Current location" }
                latitude = String(fix.coordinate.latitude); longitude = String(fix.coordinate.longitude)
                timeZoneIdentifier = ""
                if fix.verticalAccuracy >= 0 { altitude = String(max(-500, min(9000, fix.altitude))) }
            }
        }
        .task(id: lookupKey) {
            automaticZone = nil
            guard timeZoneIdentifier.isEmpty, let lat = Double(latitude), let lon = Double(longitude),
                  (-90...90).contains(lat), (-180...180).contains(lon) else {
                zoneStatus = "Enter coordinates to detect the site’s time zone."; return
            }
            zoneStatus = "Detecting time zone…"
            do {
                try await Task.sleep(for: .milliseconds(700))
                let zone = try await SatelliteTimeZone.resolve(.init(latitude: lat, longitude: lon))
                try Task.checkCancellation()
                automaticZone = zone; automaticZoneKey = lookupKey; zoneStatus = "Detected: \(zone)"
            } catch {
                if !Task.isCancelled { zoneStatus = "Time zone unavailable. Choose it manually, or save and retry with internet. Times use UTC until resolved." }
            }
        }
        .onDisappear { location.cancel() }
    }
    private func field(_ title: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(title, text: text).labelsHidden()
        }
    }
    private func save() {
        guard let lat = Double(latitude), let lon = Double(longitude), let height = Double(altitude) else { problem = "Enter numeric latitude, longitude and altitude."; return }
        let observer = SatelliteObserver(name: name.trimmingCharacters(in: .whitespacesAndNewlines), latitude: lat, longitude: lon,
                                         altitudeMeters: height, timeZoneIdentifier: timeZoneIdentifier.isEmpty ? (automaticZoneKey == lookupKey ? automaticZone : nil) : timeZoneIdentifier)
        do {
            try store.saveLocation(.init(id: draft.savedID ?? UUID(), observer: observer), useForPlanning: useForPlanning)
            let store = store
            Task { await store.resolveTimeZoneIfNeeded(for: observer) }
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}

struct SatelliteProfilesView: View {
    @ObservedObject var store: SatellitePlannerStore
    @Environment(\.studioMapDetail) private var studio
    @Environment(\.dismiss) private var dismiss
    @State private var editing: SatelliteRadioProfile?
    @State private var importing = false
    @State private var exporting = false
    @State private var exportDocument = SatelliteProfileDocument(text: "")
    @State private var problem: String?

    private var profileActions: AnyLayout {
        #if os(iOS)
        if studio { return AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) }
        #endif
        return AnyLayout(HStackLayout())
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Profiles describe receive bands, modes and tuning grids. Edit a starter or add any radio; satellite predictions do not depend on the radio model.").font(.callout)
                    Button("Add Radio", systemImage: "plus") { editing = .init() }
                    Button("Import Profile JSON", systemImage: "square.and.arrow.down") { importing = true }
                    if let problem { Text(problem).foregroundStyle(.orange) }
                }
                ForEach(store.library.profiles) { profile in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(profile.name).font(.headline)
                        if studio {
                            Text("\(profile.bands.count) receive bands · \(profile.memoryCapacity) memories")
                                .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        profileActions {
                            Button("Edit") { editing = profile }
                            Button("Duplicate") { var copy = profile; copy.id = UUID(); copy.name += " copy"; editing = copy }
                            ShareLink(item: String(decoding: (try? JSONEncoder().encode(profile)) ?? Data(), as: UTF8.self)) { Text("Share JSON") }
                            Button("Export JSON") {
                                let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                                exportDocument = .init(text: String(decoding: (try? encoder.encode(profile)) ?? Data(), as: UTF8.self))
                                exporting = true
                            }
                            Button("Delete", role: .destructive) {
                                do { try store.removeProfile(profile.id) } catch { problem = error.localizedDescription }
                            }
                        }.buttonStyle(.borderless)
                    }.frame(maxWidth: studio ? .infinity : nil, alignment: .leading)
                        .studioDetailPanel(studio)
                }
            }
            .studioDetailPage("Radio Profiles", symbol: "radio", subtitle: "Match downlinks to your radios and prepare tuning worksheets.")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $editing) { profile in SatelliteProfileEditor(profile: profile, store: store) }
            .fileExporter(isPresented: $exporting, document: exportDocument, contentType: .json, defaultFilename: "Skywave-Radio-Profile") { result in
                if case .failure(let error) = result { problem = error.localizedDescription }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .plainText]) { result in
                do {
                    let url = try result.get(), scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                    guard size <= 100_000 else { throw SatellitePlannerError.invalid("Profile file is too large.") }
                    var profile = try JSONDecoder().decode(SatelliteRadioProfile.self, from: Data(contentsOf: url))
                    profile.id = UUID(); try store.saveProfile(profile)
                } catch { problem = error.localizedDescription }
            }
        }
        #if os(macOS)
        .frame(minWidth: 580, minHeight: 500)
        #endif
    }
}

struct SatelliteProfileEditor: View {
    @State var profile: SatelliteRadioProfile
    @ObservedObject var store: SatellitePlannerStore
    @Environment(\.dismiss) private var dismiss
    @State private var problem: String?
    var body: some View {
        NavigationStack {
            Form {
                TextField("Radio name", text: $profile.name)
                TextField("Memory name prefix", text: $profile.memoryPrefix)
                Stepper("Memory name length: \(profile.memoryNameLength)", value: $profile.memoryNameLength, in: 1...32)
                TextField("First memory number", value: $profile.memoryStart, format: .number)
                TextField("Memories available for this worksheet", value: $profile.memoryCapacity, format: .number)
                ForEach($profile.bands) { $band in
                    Section("Receive band") {
                        TextField("Minimum MHz", value: $band.minimumMHz, format: .number)
                        TextField("Maximum MHz", value: $band.maximumMHz, format: .number)
                        TextField("Modes, separated by commas", text: $band.modes)
                        TextField("Tuning step in Hz", value: $band.stepHz, format: .number)
                        TextField("Tuning grid origin in Hz", value: $band.gridOriginHz, format: .number)
                        Text("For example: FM,NFM or USB,LSB,CW. An origin of 0 rounds to multiples of the step.").font(.caption)
                        Button("Remove Band", role: .destructive) { profile.bands.removeAll { $0.id == band.id } }
                    }
                }
                Button("Add Receive Band") { profile.bands.append(.init()) }
                TextField("Notes and source", text: $profile.notes, axis: .vertical)
                if let problem { Text(problem).foregroundStyle(.orange) }
            }
            .formStyle(.grouped)
            .padding()
            .studioDetailPage("Edit Radio Profile", symbol: "slider.horizontal.3",
                              subtitle: "Set memory limits, supported modes and tuning steps.")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { do { try store.saveProfile(profile); dismiss() } catch { problem = error.localizedDescription } }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 530, minHeight: 650)
        #endif
    }
}

struct SatelliteProfileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    var text: String
    init(text: String) { self.text = text }
    init(configuration: ReadConfiguration) throws { text = String(decoding: configuration.file.regularFileContents ?? Data(), as: UTF8.self) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: Data(text.utf8)) }
}
