import AppKit
import SwiftUI
@testable import SkywaveSDR

@MainActor private final class PlannerReminders: SatelliteReminderClient {
    private(set) var writes = 0
    func permission() async -> SatelliteReminderPermission { .init(state: .notDetermined) }
    func authorize() async throws -> Bool { writes += 1; return false }
    func pending() async -> [SatellitePendingReminder] { [] }
    func deliveredIdentifiers() async -> [String] { [] }
    func add(_ reminder: SatellitePassReminder) async throws { writes += 1 }
    func removePending(_ identifiers: [String]) { writes += identifiers.count }
    func removeDelivered(_ identifiers: [String]) { writes += identifiers.count }
}

// No WeatherKit request or production cache. An uncached result also lets us
// detect a second .task if a layout switch accidentally remounts the pass.
private actor OfflineForecast: PlanningWeatherClient {
    private(set) var requests = 0
    func forecast(latitude: Double, longitude: Double, now: Date) async throws -> PlanningWeatherForecast {
        requests += 1
        throw URLError(.notConnectedToInternet)
    }
}

// Advance the Vallado reference orbit to today's epoch so the real planner,
// countdown and predictions can all run against the system clock.
private func sampleOrbit(_ now: Date) -> SatelliteElements {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let year = calendar.component(.year, from: now)
    let start = calendar.date(from: DateComponents(year: year, month: 1, day: 1))!
    let epoch = String(format: "%02d%012.8f", year % 100, now.timeIntervalSince(start) / 86400 + 1)
    var line = Array("1 00005U 58002B   00179.78495062  .00000023  00000-0  28098-4 0  4753".utf8)
    line.replaceSubrange(18..<32, with: epoch.utf8)
    let sum = line.prefix(68).reduce(0) { $0 + ((48...57).contains($1) ? Int($1 - 48) : $1 == 45 ? 1 : 0) }
    line[68] = UInt8(sum % 10 + 48)
    return SatelliteElements(line1: String(decoding: line, as: UTF8.self),
        line2: "2 00005  34.2682 348.7242 1859667 331.7664  19.3264 10.82419157413667")
}

@MainActor func checkSatellite(_ session: RadioSession, root: URL, prefs: UserDefaults) async throws {
    let now = Date()
    let folder = root.appendingPathComponent("satellite", isDirectory: true)
    let store = SatellitePlannerStore(directory: folder)
    let reminders = PlannerReminders()
    let alerts = SatellitePassAlerts(client: reminders, preferences: prefs)
    let forecast = OfflineForecast()
    let weather = PlanningWeatherStore(client: forecast, directory: folder)
    let site = SatelliteObserver(name: "Atlanta", latitude: 33.75, longitude: -84.39,
                                 altitudeMeters: 320, timeZoneIdentifier: "America/New_York")
    let location = SatelliteSavedLocation(observer: site)
    let link = SatelliteDownlink(id: "voice", name: "Voice", frequencyHz: 435_000_000, mode: "FM",
                                 source: "Simulated downlink", reportedStatus: "Simulation", updated: now)
    let record = SatelliteRecord(id: 5, name: "Vanguard · Simulation", category: "Amateur",
        elements: sampleOrbit(now), downlinks: [link], source: "Reference orbit with current epoch", fetchedAt: now)
    let engine = try SatellitePrediction(record: record, observer: site)
    let passes = try engine.passes(satelliteID: record.id, from: now.addingTimeInterval(3600), days: 2)
    guard let pass = passes.filter({ !$0.startsBeforeWindow && !$0.endsAfterWindow })
        .max(by: { $0.maximumElevation < $1.maximumElevation }),
        let profile = store.library.profiles.first, !SatelliteOfflineMap.outlines.isEmpty else {
        throw RadioError.message("Missing satellite pass, radio profile or offline map")
    }
    let saved = SatelliteSavedPass(satellite: record, observer: site, minimumElevation: 10, pass: pass)
    let library = SatelliteLibrary(catalog: [record], saved: [saved], favorites: [record.id],
                                   observer: site, locations: [location], selectedLocationID: location.id)
    try store.commit(library)
    let initial = try Data(contentsOf: store.fileURL)
    store.message = "Satellite catalog available offline."
    alerts.start(store: store, monitorChanges: false)

    try await render(SatellitePlannerView(store: store, passAlerts: alerts), "satellite",
                     width: 1150, height: 850, compare: true, rootWindow: true)
    try await render(SatellitePlannerView(store: store, passAlerts: alerts), "satellite-compact",
                     width: 800, height: 610, rootWindow: true)
    try await render(NavigationStack { SatelliteDetailView(record: record, store: store) },
                     "satellite-prediction", width: 800, height: 830, compare: true)
    try await render(NavigationStack { SatelliteRecommendationsView(store: store) },
                     "satellite-ranked", width: 800, height: 830, compare: true)
    try await render(NavigationStack { SatelliteRecommendationsView(store: store, tonight: true) },
                     "satellite-tonight", width: 650, height: 720)
    let selected = SatellitePassView(satellite: record, observer: site, pass: pass, minimumElevation: 10,
                                     store: store, passAlerts: alerts, weather: weather)
    try await render(NavigationStack { selected }, "satellite-pass", width: 800, height: 920, compare: true)
    try await render(SatelliteOperatingView(satellite: record, observer: site, pass: pass,
        minimumElevation: 10, store: store, profileID: .constant(profile.id), downlinkID: .constant(link.id),
        frequencyText: .constant("435.000000")), "satellite-tracking", width: 870, height: 860, compare: true)
    try await render(SatelliteLocationsView(store: store), "satellite-sites", width: 620, height: 600, compare: true)
    let draft = SatelliteLocationDraft(savedID: location.id, observer: site, useForPlanning: true)
    try await render(SatelliteLocationEditor(store: store, draft: draft),
                     "satellite-site-editor", width: 560, height: 680, compare: true)
    try await render(SatelliteProfilesView(store: store), "satellite-profiles", width: 580, height: 500, compare: true)
    try await render(SatelliteProfileEditor(profile: profile, store: store),
                     "satellite-profile-editor", width: 530, height: 650, compare: true)
    try await render(SatellitePassAlertSettings(alerts: alerts), "satellite-alerts", width: 520, height: 650, compare: true)
    // A generic reminder opens the saved-passes tab without selecting a pass.
    alerts.openNotification(savedPassID: nil)
    try await render(SatellitePlannerView(store: store, passAlerts: alerts), "satellite-saved",
                     width: 990, height: 720, rootWindow: true)
    guard await forecast.requests == 1, reminders.writes == 0, try Data(contentsOf: store.fileURL) == initial else {
        throw RadioError.message("Changing layouts restarted the forecast, modified reminders or changed saved passes")
    }
}
