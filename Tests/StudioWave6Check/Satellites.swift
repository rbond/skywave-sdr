import SwiftUI
@testable import SkywaveSDR

@MainActor private final class PhoneReminders: SatelliteReminderClient {
    private(set) var writes = 0
    func permission() async -> SatelliteReminderPermission { .init(state: .notDetermined) }
    func authorize() async throws -> Bool { writes += 1; return false }
    func pending() async -> [SatellitePendingReminder] { [] }
    func deliveredIdentifiers() async -> [String] { [] }
    func add(_ reminder: SatellitePassReminder) async throws { writes += 1 }
    func removePending(_ identifiers: [String]) { writes += identifiers.count }
    func removeDelivered(_ identifiers: [String]) { writes += identifiers.count }
}

private actor PhoneOfflineForecast: PlanningWeatherClient {
    private(set) var requests = 0
    func forecast(latitude: Double, longitude: Double, now: Date) async throws -> PlanningWeatherForecast {
        requests += 1
        throw URLError(.notConnectedToInternet)
    }
}

// The extracted navigation destinations use the same isolated services as the
// top-level captures, even if the host eagerly constructs a destination.
@MainActor enum PhoneSatelliteFixtures {
    static let suite = "Skywave.PhoneSatelliteTest.\(UUID().uuidString)"
    static let preferences = UserDefaults(suiteName: suite)!
    static let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
    fileprivate static let reminders = PhoneReminders()
    fileprivate static let forecast = PhoneOfflineForecast()
    static let alerts = SatellitePassAlerts(client: reminders, preferences: preferences)
    static let weather = PlanningWeatherStore(client: forecast, directory: root)
    static var idleTimerDisabled = false

    static func resolve(_ observer: SatelliteObserver) async throws -> String {
        preconditionFailure("Unexpected geocoder request")
    }
}

// Move the Vallado test orbit to this UTC day so the real ranking, pointing
// and Doppler code works without fetching current elements.
private func phoneOrbit(_ date: Date) -> SatelliteElements {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let year = calendar.component(.year, from: date)
    let january = calendar.date(from: DateComponents(year: year, month: 1, day: 1))!
    let epoch = String(format: "%02d%012.8f", year % 100, date.timeIntervalSince(january) / 86400 + 1)
    var line = Array("1 00005U 58002B   00179.78495062  .00000023  00000-0  28098-4 0  4753".utf8)
    line.replaceSubrange(18..<32, with: epoch.utf8)
    let check = line.prefix(68).reduce(0) { $0 + ((48...57).contains($1) ? Int($1 - 48) : $1 == 45 ? 1 : 0) }
    line[68] = UInt8(check % 10 + 48)
    return SatelliteElements(line1: String(decoding: line, as: UTF8.self),
                             line2: "2 00005  34.2682 348.7242 1859667 331.7664  19.3264 10.82419157413667")
}

@MainActor func checkPhoneSatellites() async throws {
    typealias Fixtures = PhoneSatelliteFixtures
    let root = Fixtures.root
    defer {
        Fixtures.preferences.removePersistentDomain(forName: Fixtures.suite)
        try? FileManager.default.removeItem(at: root)
    }
    let now = Date()
    let store = SatellitePlannerStore(directory: root)
    let site = SatelliteObserver(name: "Atlanta", latitude: 33.75, longitude: -84.39,
                                 altitudeMeters: 320, timeZoneIdentifier: "America/New_York")
    let location = SatelliteSavedLocation(observer: site)
    let link = SatelliteDownlink(id: "voice", name: "Voice", frequencyHz: 435_000_000, mode: "FM",
                                 source: "Simulated downlink", reportedStatus: "Simulation", updated: now)
    let record = SatelliteRecord(id: 5, name: "Vanguard · Simulation", category: "Amateur",
        elements: phoneOrbit(now), downlinks: [link], source: "Reference orbit with current epoch", fetchedAt: now)
    let engine = try SatellitePrediction(record: record, observer: site)
    let passes = try engine.passes(satelliteID: record.id, from: now.addingTimeInterval(3600), days: 2)
    guard let pass = passes.filter({ !$0.startsBeforeWindow && !$0.endsAfterWindow })
        .max(by: { $0.maximumElevation < $1.maximumElevation }),
        let profile = store.library.profiles.first, !SatelliteOfflineMap.outlines.isEmpty else {
        throw SatellitePlannerError.invalid("Missing simulated pass, receive profile or bundled land outlines")
    }
    let saved = SatelliteSavedPass(satellite: record, observer: site, minimumElevation: 10, pass: pass)
    try store.commit(SatelliteLibrary(catalog: [record], saved: [saved], favorites: [record.id],
                                      observer: site, locations: [location], selectedLocationID: location.id))
    let initial = try Data(contentsOf: store.fileURL)
    store.message = "Satellite catalog available offline."
    let alerts = Fixtures.alerts
    alerts.start(store: store, monitorChanges: false)
    try await capturePhone(NavigationStack { SatellitePlannerView(store: store) }, "satellite")
    try await capturePhone(NavigationStack { SatelliteDetailView(record: record, store: store) }, "satellite-prediction")
    try await capturePhone(NavigationStack { SatelliteRecommendationsView(store: store) }, "satellite-ranked")
    try await capturePhone(NavigationStack { SatelliteRecommendationsView(store: store, tonight: true) }, "satellite-tonight")
    let selected = SatellitePassView(satellite: record, observer: site, pass: pass, minimumElevation: 10,
                                     store: store, initialProfileID: profile.id, initialDownlinkID: link.id,
                                     initialNominalHz: link.frequencyHz, passAlerts: alerts, weather: Fixtures.weather)
    try await capturePhone(NavigationStack { selected }, "satellite-pass", height: 1120)
    try await capturePhone(SatelliteOperatingView(satellite: record, observer: site, pass: pass,
        minimumElevation: 10, store: store, profileID: .constant(profile.id), downlinkID: .constant(link.id),
        frequencyText: .constant("435.000000")), "satellite-tracking", height: 1120)
    try await capturePhone(SatelliteLocationsView(store: store), "satellite-sites")
    let draft = SatelliteLocationDraft(savedID: location.id, observer: site, useForPlanning: true)
    try await capturePhone(SatelliteLocationEditor(store: store, draft: draft), "satellite-site-editor")
    try await capturePhone(SatelliteProfilesView(store: store), "satellite-profiles")
    try await capturePhone(SatelliteProfileEditor(profile: profile, store: store), "satellite-profile-editor")
    try await capturePhone(SatellitePassAlertSettings(alerts: alerts), "satellite-alerts")
    alerts.openNotification(savedPassID: nil)
    try await capturePhone(NavigationStack { SatellitePlannerView(store: store) }, "satellite-saved")
    await alerts.waitForScheduling()
    guard await Fixtures.forecast.requests > 0, Fixtures.reminders.writes == 0, !Fixtures.idleTimerDisabled,
          try Data(contentsOf: store.fileURL) == initial else {
        throw SatellitePlannerError.invalid("Phone preview skipped offline weather or changed reminders, wake state or the planner library")
    }
}
