import SwiftUI

struct SatelliteRecommendationsView: View {
    @ObservedObject var store: SatellitePlannerStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.studioMapDetail) private var studio
    @State private var window: String
    @State private var anchor = Date()
    @State private var customStart = Date()
    @State private var customEnd = Date().addingTimeInterval(4 * 3600)
    @State private var minimumElevation = 10.0
    @State private var category = "Amateur"
    @State private var mode = "All modes"
    @State private var profileID: UUID?
    @State private var compatibleOnly = true
    @State private var favoritesOnly = false
    @State private var chronological = false
    @State private var result: SatelliteRecommendationResult?
    @State private var calculating = false
    @State private var problem: String?
    @State private var locationSheet = false
    @State private var profileSheet = false
    @State private var visibleCount = 100

    init(store: SatellitePlannerStore, tonight: Bool = false) {
        self.store = store
        _window = State(initialValue: tonight ? "Tonight" : "Next 24 hours")
    }

    private struct Request: Equatable, Sendable {
        let records: [SatelliteRecord]
        let observer: SatelliteObserver
        let profiles: [SatelliteRadioProfile]
        let interval: DateInterval
        let minimumElevation: Double
        let mode: String?
        let compatibleOnly: Bool
    }

    private var observer: SatelliteObserver? { store.library.observer.map { store.observerForDisplay($0) } }
    private var interval: DateInterval? {
        if window == "Tonight" {
            guard let observer, observer.timeZoneIdentifier != nil else { return nil }
            return SatellitePlanningWindow.tonight(now: anchor, timeZone: observer.timeZone)
        }
        if window == "Next 24 hours" { return DateInterval(start: anchor, duration: 86400) }
        guard customStart < customEnd, customEnd.timeIntervalSince(customStart) <= 7 * 86400 else { return nil }
        return DateInterval(start: customStart, end: customEnd)
    }
    private var request: Request? {
        guard let observer, let interval else { return nil }
        return .init(records: store.library.catalog.filter {
            (category == "All" || $0.category == category) && (!favoritesOnly || store.library.favorites.contains($0.id))
        }, observer: observer, profiles: store.library.profiles.filter { profileID == nil || $0.id == profileID },
                     interval: interval, minimumElevation: minimumElevation,
                     mode: mode == "All modes" ? nil : mode, compatibleOnly: compatibleOnly)
    }
    private var sortedPasses: [SatelliteRankedPass] {
        let passes = result?.passes ?? []
        return chronological ? passes.sorted {
            $0.pass.start == $1.pass.start ? $0.id < $1.id : $0.pass.start < $1.pass.start
        } : passes
    }
    private var modes: [String] {
        ["All modes"] + Set(store.library.catalog.flatMap { $0.downlinks.map { SatelliteRadioBand.normalize($0.mode) } }).sorted()
    }

    var body: some View {
        List {
            Section {
                rankingTitle
                Button { locationSheet = true } label: { Label(observer?.name ?? "Set observing location", systemImage: "location") }
                if let observer { Text("Times: \(observer.timeZoneLabel)").font(.caption).foregroundStyle(.secondary) }
                Text("Find promising receive opportunities across your satellite catalog. Rankings use elevation, time above your cutoff and your editable receive profiles. Repeater activity and two-way contacts are not guaranteed.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Plan an outing") {
                Picker("When", selection: $window) {
                    ForEach(["Tonight", "Next 24 hours", "Custom"], id: \.self) { Text($0) }
                }
                if window == "Tonight" {
                    Text("Tonight means 6 PM–6 AM at the observing location. An evening already underway starts now.")
                        .font(.caption).foregroundStyle(.secondary)
                    if observer?.timeZoneIdentifier == nil {
                        Text("Set this location’s time zone in Saved Locations to plan tonight.").foregroundStyle(.orange)
                    }
                }
                if window == "Custom" {
                    DatePicker("From", selection: $customStart)
                    DatePicker("Until", selection: $customEnd)
                    if interval == nil { Text("Choose an end after the start, within seven days.").foregroundStyle(.orange) }
                }
                if let interval, let observer {
                    Text("\(observer.format(interval.start, time: .shortened)) – \(observer.format(interval.end, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                DisclosureGroup("Receive and pass filters") {
                Picker("Category", selection: $category) {
                    ForEach(["Amateur", "Weather", "All"], id: \.self) { Text($0) }
                }
                Picker("Downlink mode", selection: $mode) { ForEach(modes, id: \.self) { Text($0) } }
                Picker("Receive profiles", selection: $profileID) {
                    Text("Any of my radios").tag(nil as UUID?)
                    ForEach(store.library.profiles) { Text($0.name).tag(Optional($0.id)) }
                }
                Button("Edit Radio Profiles", systemImage: "radio") { profileSheet = true }
                Toggle("Compatible receive passes only", isOn: $compatibleOnly)
                Toggle("Favorites only", isOn: $favoritesOnly)
                HStack {
                    Text("Elevation cutoff")
                    Slider(value: $minimumElevation, in: 0...80, step: 5)
                    Text("\(Int(minimumElevation))°").monospacedDigit()
                }
                }
                Text("\(category) · \(profileID.flatMap { id in store.library.profiles.first { $0.id == id }?.name } ?? "Any of my radios") · \(Int(minimumElevation))° cutoff\(compatibleOnly ? " · Compatible receive passes" : "")\(favoritesOnly ? " · Favorites" : "")\(mode == "All modes" ? "" : " · " + mode)")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Refresh Rankings", systemImage: "arrow.clockwise") { anchor = Date() }
                    .disabled(observer == nil || interval == nil)
            }
            Section("Ranked passes") {
                if calculating { ProgressView("Comparing satellite passes…") }
                if let problem { Text(problem).foregroundStyle(.orange) }
                if let result {
                    passOrder(limited: result.matchedPasses > result.passes.count)
                    Text("\(result.matchedPasses) passes · \(result.eligibleSatellites) eligible satellites")
                        .font(.caption).foregroundStyle(.secondary)
                    if result.matchedPasses > result.passes.count {
                        Text("Showing the best \(result.passes.count) matches. Narrow your time window or filters to explore more.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if result.failedSatellites > 0 {
                        Text("\(result.failedSatellites) satellites could not be predicted for this window. Refresh orbital data on the Mac and download it before leaving.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    ForEach(Array(sortedPasses.prefix(visibleCount))) { item in
                        NavigationLink {
                            SatellitePassView(satellite: item.satellite, observer: item.observer, pass: item.pass,
                                minimumElevation: item.minimumElevation, store: store,
                                initialProfileID: item.choice.profileID, initialDownlinkID: item.choice.downlinkID,
                                initialNominalHz: item.choice.nominalHz)
                        } label: { recommendation(item) }
                    }
                    if result.passes.count > visibleCount { Button("Show More Passes") { visibleCount += 100 } }
                    if result.passes.isEmpty {
                        Text("No matching passes in this window. Try a lower elevation cutoff, another time, or different receive filters. Download a catalog from the Mac if this device has none.")
                            .foregroundStyle(.secondary)
                    }
                    Text("Score out of 100: elevation up to 60 points, duration up to 25 (15 minutes), receive compatibility 15. Orbital elements older than three days lose 10 points. The score describes geometry and receive tuning, not signal strength or transmitter activity.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .studioDetailList(studio)
        .navigationTitle("Ranked Passes")
        .environment(\.timeZone, observer?.timeZone ?? TimeZone(secondsFromGMT: 0)!)
        .sheet(isPresented: $locationSheet) { SatelliteLocationsView(store: store) }
        .sheet(isPresented: $profileSheet) { SatelliteProfilesView(store: store) }
        .task(id: request) { await calculate(request) }
        .onChange(of: scenePhase) { _, phase in if phase == .active { anchor = Date() } }
    }

    @ViewBuilder private var rankingTitle: some View {
        let title = window == "Tonight" ? "What can I work tonight?" : "Find your next pass"
        #if os(macOS)
        if studio {
            StudioToolHeading(title: title, symbol: window == "Tonight" ? "moon.stars" : "list.number",
                              subtitle: "Catalog \(store.library.catalog.count) · Radio profiles \(store.library.profiles.count)")
                .padding(.vertical, 6)
        } else { Text(title).font(.title2.bold()) }
        #elseif os(iOS)
        if studio {
            PhoneStudio.heading(title, symbol: window == "Tonight" ? "moon.stars" : "list.number",
                                subtitle: "Catalog \(store.library.catalog.count) · Radio profiles \(store.library.profiles.count)")
        } else { Text(title).font(.title2.bold()) }
        #else
        Text(title).font(.title2.bold())
        #endif
    }

    @ViewBuilder private func passOrder(limited: Bool) -> some View {
        let earliest = limited ? "Earliest of these" : "Earliest first"
        let picker = Picker("Order", selection: $chronological) {
            Text("Best opportunities").tag(false)
            Text(earliest).tag(true)
        }.pickerStyle(.segmented)
        #if os(macOS)
        if studio {
            StudioToolTabs("Order", selection: $chronological, items: [false, true],
                           title: { $0 ? earliest : "Best opportunities" },
                           symbol: { $0 ? "clock" : "star" })
        } else { picker }
        #else
        picker
        #endif
    }

    private func recommendation(_ item: SatelliteRankedPass) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(item.satellite.name).font(.headline)
                Spacer()
                Text("\(item.score)/100").font(.headline.monospacedDigit()).foregroundStyle(SatelliteColors.accent(studio))
                    .padding(.horizontal, studio ? 8 : 0).padding(.vertical, studio ? 3 : 0)
                    .background { if studio { Capsule().fill(SatelliteColors.accent(studio).opacity(0.1)) } }
            }
            Text(item.observer.format(item.pass.start, time: .shortened))
            Text("\(Int(item.pass.maximumElevation))° maximum · \(SatelliteOperatingSnapshot.countdown(item.pass.duration)) above \(Int(item.minimumElevation))°")
                .font(.subheadline)
            if let link = item.satellite.downlinks.first(where: { $0.id == item.choice.downlinkID }) {
                Text("\(link.name) · \(link.mode)").font(.caption)
                if link.isPassband { Text("Passband preview: \(SatellitePassView.mhz(item.choice.nominalHz)) MHz · choose your signal in pass details").font(.caption).foregroundStyle(.secondary) }
            }
            if item.compatible, let radio = store.library.profiles.first(where: { $0.id == item.choice.profileID }) {
                Label("Receive: \(radio.name)", systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary)
            } else { Text("Tracking available · no profile covers receive tuning for this whole pass").font(.caption).foregroundStyle(.orange) }
            if item.olderElements { Label("Older orbital elements · refresh before your outing", systemImage: "clock.badge.exclamationmark").font(.caption).foregroundStyle(.orange) }
            if item.pass.startsBeforeWindow || item.pass.endsAfterWindow {
                Text("Partial pass at planning-window boundary; duration and score cover only this window.").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(.vertical, 4).studioDetailPanel(studio)
    }

    @MainActor private func calculate(_ request: Request?) async {
        result = nil; problem = nil; visibleCount = 100; calculating = false
        guard let request else { return }
        calculating = true
        let worker = Task.detached(priority: .userInitiated) {
            try SatellitePassRecommendations.calculate(records: request.records, observer: request.observer,
                profiles: request.profiles, interval: request.interval, minimumElevation: request.minimumElevation,
                mode: request.mode, compatibleOnly: request.compatibleOnly)
        }
        do {
            let value = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            result = value; calculating = false
        } catch {
            guard !Task.isCancelled else { return }
            problem = error.localizedDescription; calculating = false
        }
    }
}
