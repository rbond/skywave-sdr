import Combine
import Foundation
import UserNotifications

struct APRSISWatchlistArchive: Codable, Equatable {
    var version = 1
    var enabled = false
    var quietMinutes = 30
    var callsigns: [String] = []
    var valid: Bool {
        version == 1 && APRSISWatchlist.quietChoices.contains(quietMinutes)
            && callsigns.count <= APRSISWatchlist.maximumStations
            && Set(callsigns).count == callsigns.count
            && callsigns.allSatisfy { (try? APRSISCallsign.normalized($0)) == $0 }
    }
}

/// Device-local Internet sightings. Call receive only at an accepted live
/// APRS-IS receive boundary, never from an archive or a Through Mac snapshot.
/// There is no sender, radio owner, feed writer or saved-history replay API.
@MainActor final class APRSISWatchlist: ObservableObject {
    nonisolated static let maximumStations = 100
    nonisolated static let quietChoices = [5, 15, 30, 60]
    @Published private(set) var settings = APRSISWatchlistArchive()
    @Published private(set) var loadIssue: String?
    @Published private(set) var notificationNotice: String?
    @Published private(set) var requestingPermission = false
    @Published private(set) var recent: [APRSWatchAlert] = []
    @Published private(set) var lastSeen: [String: Date] = [:]
    var writable: Bool { loadIssue == nil }

    private let preferences: UserDefaults
    private let preferenceKey: String
    private let now: () -> Date
    private let notify: (APRSWatchAlert) -> Void
    private let requestPermission: () async -> Bool
    private var permissionRevision = 0
    private var alertObservations: [String: Date] = [:]
    private var lastAlert: [String: Date] = [:]

    init(preferences: UserDefaults = .standard, preferenceKey: String,
         now: @escaping () -> Date = Date.init,
         notify: @escaping (APRSWatchAlert) -> Void = { APRSISWatchNotifications.post($0) },
         requestPermission: @escaping () async -> Bool = { await APRSMessageNotifications.requestPermission() }) {
        self.preferences = preferences; self.preferenceKey = preferenceKey
        self.now = now; self.notify = notify; self.requestPermission = requestPermission
        guard preferences.object(forKey: preferenceKey) != nil else { return }
        if let data = preferences.data(forKey: preferenceKey), data.count <= 16_384,
           let saved = try? JSONDecoder().decode(APRSISWatchlistArchive.self, from: data), saved.valid {
            settings = saved
        } else {
            loadIssue = "Saved APRS-IS watchlist could not be read. Its data has been kept; reset it to make changes or enable alerts."
        }
    }

    func contains(_ callsign: String) -> Bool {
        guard let call = try? APRSISCallsign.normalized(callsign) else { return false }
        return settings.callsigns.contains(call)
    }
    func add(_ callsign: String) throws {
        let call = try APRSISCallsign.normalized(callsign)
        guard !settings.callsigns.contains(call) else { return }
        var updated = settings; updated.callsigns.append(call); updated.callsigns.sort()
        try persist(updated)
    }
    func remove(_ callsign: String) throws {
        guard let call = try? APRSISCallsign.normalized(callsign) else { return }
        var updated = settings; updated.callsigns.removeAll { $0 == call }
        try persist(updated)
        lastSeen[call] = nil; alertObservations[call] = nil; lastAlert[call] = nil
    }
    func setQuietMinutes(_ value: Int) throws {
        var updated = settings; updated.quietMinutes = value; try persist(updated)
    }
    func setEnabled(_ enabled: Bool) async {
        permissionRevision += 1
        let revision = permissionRevision
        guard writable else { return }
        if enabled {
            requestingPermission = true
            let allowed = await requestPermission()
            guard revision == permissionRevision else { return }
            requestingPermission = false
            notificationNotice = allowed ? nil : "Allow Skywave notifications in system notification settings. APRS-IS alerts remain off."
            var updated = settings; updated.enabled = allowed
            do { try persist(updated) } catch { notificationNotice = error.localizedDescription }
        } else {
            requestingPermission = false
            var updated = settings; updated.enabled = false
            do { try persist(updated); notificationNotice = nil } catch { notificationNotice = error.localizedDescription }
        }
        // Keep display observations; enabling begins a fresh alert window.
        alertObservations = [:]; lastAlert = [:]
    }
    func resetUnreadable() throws {
        guard !writable else { return }
        try write(APRSISWatchlistArchive())
        permissionRevision += 1; requestingPermission = false
        lastSeen = [:]; alertObservations = [:]; lastAlert = [:]; recent = []; notificationNotice = nil
    }
    private func persist(_ updated: APRSISWatchlistArchive) throws {
        guard writable else { throw APRSISConfigurationError.invalid("Reset the unreadable APRS-IS watchlist before making changes.") }
        try write(updated)
    }
    private func write(_ updated: APRSISWatchlistArchive) throws {
        guard updated.valid else { throw APRSISConfigurationError.invalid("Use up to 100 unique APRS-IS callsigns and a supported quiet interval.") }
        let data = try JSONEncoder().encode(updated)
        guard data.count <= 16_384 else { throw APRSISConfigurationError.invalid("The APRS-IS watchlist is too large.") }
        preferences.set(data, forKey: preferenceKey); settings = updated; loadIssue = nil
    }

    func receive(_ packet: APRSPacket) {
        guard packet.receivedVia?.kind == .aprsIS, writable,
              let call = try? APRSISCallsign.normalized(packet.source), settings.callsigns.contains(call) else { return }
        let date = now()
        guard date.timeIntervalSince1970.isFinite else { return }
        if let previous = lastSeen[call], date < previous { return }
        lastSeen[call] = date
        guard settings.enabled else { return }
        let previous = alertObservations[call]
        alertObservations[call] = date
        guard previous.map({ date.timeIntervalSince($0) >= Double(settings.quietMinutes * 60) }) ?? true else { return }
        // A short floor protects against backwards clocks and interval edits.
        if let last = lastAlert[call], date.timeIntervalSince(last) < 300 { return }
        lastAlert[call] = date
        let alert = APRSWatchAlert(callsign: call, receivedAt: date, origin: .aprsIS, returning: previous != nil)
        recent.insert(alert, at: 0); recent = Array(recent.prefix(50)); notify(alert)
    }
}

enum APRSISWatchNotifications {
    static let category = "skywave.aprs.internetWatchlist"
    static func summary(_ alert: APRSWatchAlert) -> String {
        alert.returning ? "Seen again on APRS-IS after quiet" : "First seen on APRS-IS since alerts started"
    }
    static func content(_ alert: APRSWatchAlert) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = "APRS-IS watchlist · \(alert.callsign)"
        content.body = "\(summary(alert)). Internet reception does not establish local RF reception."
        content.sound = .default; content.categoryIdentifier = category
        content.userInfo = ["aprsSource": alert.callsign, "aprsOrigin": APRSMessageOrigin.aprsIS.rawValue]
        return content
    }
    static func post(_ alert: APRSWatchAlert) {
        let request = UNNotificationRequest(identifier: "aprs-is-watch-\(alert.id)", content: content(alert), trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }
}
