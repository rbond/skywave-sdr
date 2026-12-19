import SwiftUI
import Combine
import WidgetKit

@MainActor final class SatelliteWidgetPublisher: ObservableObject {
    static let shared = SatelliteWidgetPublisher(weather: .shared)
    @Published private(set) var problem: String?
    private var subscription: AnyCancellable?
    private weak var store: SatellitePlannerStore?
    private var published: SatelliteWidgetSnapshot?
    private let directory: () -> URL?
    private let reload: () -> Void
    private let weather: PlanningWeatherStore?
    private var weatherSubscription: AnyCancellable?

    init(directory: @escaping () -> URL? = SatelliteWidgetFile.sharedDirectory,
         reload: @escaping () -> Void = { WidgetCenter.shared.reloadTimelines(ofKind: SatelliteWidgetFile.kind) },
         weather: PlanningWeatherStore? = nil) {
        self.directory = directory; self.reload = reload; self.weather = weather
    }
    func start(store: SatellitePlannerStore) {
        if self.store === store { refresh(); return }
        self.store = store
        subscription = store.$library.sink { [weak self] library in self?.publish(library) }
        weatherSubscription = weather?.$revision.sink { [weak self] _ in self?.refresh() }
    }
    func refresh() {
        guard let store else { return }
        published = nil
        publish(store.library)
    }
    private func publish(_ library: SatelliteLibrary) {
        var snapshot = Self.snapshot(library)
        if let weather {
            let now = Date()
            for index in snapshot.passes.indices {
                let saved = library.saved.first { $0.id == snapshot.passes[index].id }!
                if saved.pass.end > now,
                   let forecast = weather.value(latitude: saved.observer.latitude, longitude: saved.observer.longitude),
                   let summary = forecast.summary(at: max(saved.pass.start, now), now: now) {
                    snapshot.passes[index].weather = summary
                    snapshot.weatherAttribution = forecast.attribution
                }
            }
        }
        // Catalog downloads and unrelated library edits should not consume the
        // widget's reload budget. Failed writes remain retryable on foreground.
        guard snapshot != published else { return }
        do {
            try SatelliteWidgetFile.write(snapshot, directory: directory())
            published = snapshot; problem = nil; reload()
        } catch { problem = error.localizedDescription }
    }
    static func snapshot(_ library: SatelliteLibrary) -> SatelliteWidgetSnapshot {
        .init(passes: library.saved.map { saved in
            var zone = saved.observer.timeZoneIdentifier
            if let current = library.observer, current.sameSite(as: saved.observer), let identifier = current.timeZoneIdentifier {
                zone = identifier
            } else if zone == nil {
                zone = library.savedLocations.first { $0.observer.sameSite(as: saved.observer) && $0.observer.timeZoneIdentifier != nil }?.observer.timeZoneIdentifier
            }
            return .init(id: saved.id, satellite: saved.satellite.name, site: saved.observer.name,
                timeZoneIdentifier: zone, start: saved.pass.start, end: saved.pass.end, maximumElevation: saved.pass.maximumElevation,
                map: .init(observer: .init(latitude: saved.observer.latitude, longitude: saved.observer.longitude),
                           track: SatelliteWidgetMap.sampleIndices(count: saved.pass.track.count).map {
                               .init(latitude: saved.pass.track[$0].latitude, longitude: saved.pass.track[$0].longitude)
                           }))
        }.sorted { $0.id.uuidString < $1.id.uuidString })
    }
}

struct SatelliteWidgetHelpView: View {
    @ObservedObject private var publisher = SatelliteWidgetPublisher.shared
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            List {
                Section("Add Saved Satellite Passes") {
                    Text("Touch and hold an empty area on your Home Screen, choose Edit → Add Widget (or +), then find Skywave Remote and select Saved Satellite Passes.")
                    Text("Small shows your next pass. Medium shows two. Large features the next pass with an offline ground-track map and your saved observing location. Tap a pass to open its offline details and Work This Pass.")
                }
                Section("From now onward") {
                    Text("A pass in progress appears first, followed by future saved passes in start-time order. Finished passes drop from the widget; they stay saved in the app until you delete them.")
                    Text("Each row uses that pass’s saved location and time zone. The widget works offline with the app closed. iOS controls refresh timing, so use the app for live tracking and existing pass reminders for alerts.")
                    Text("Saving, deleting or downloading passes updates the widget snapshot. Open Skywave once after installing the update to populate existing saved passes.")
                    Text("The large widget's map previews the whole selected pass with start/end markers. Open Work This Pass for the current predicted satellite position, antenna bearings and receive tuning.")
                    Text("When available online, the large widget adds Apple Weather’s hourly temperature, rain chance and wind for the pass’s saved site and time. Weather expires quickly and may disappear offline; the saved pass and map remain available. Tap the Apple Weather mark for its data sources. iOS schedules weather refreshes.")
                }
                if let problem = publisher.problem {
                    Section("Widget update") { Text(problem).foregroundStyle(.orange) }
                }
            }
            #if os(iOS)
            .studioDetailPage("Home Screen Widget", symbol: "square.grid.2x2",
                              subtitle: "Saved satellite passes on your Home Screen")
            #else
            .navigationTitle("Home Screen Widget")
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
