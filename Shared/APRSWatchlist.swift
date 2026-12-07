import Combine
import Foundation
import UserNotifications

struct APRSWatchAlert: Identifiable, Equatable, Sendable {
    let id = UUID()
    let callsign: String
    let receivedAt: Date
    let origin: APRSMessageOrigin
    let returning: Bool
    var sourceLabel: String {
        switch origin {
        case .bluetooth: "Bluetooth APRS"
        case .usb: "USB APRS"
        case .sdr: "SDR APRS"
        case .radtel: "Radtel APRS"
        case .aprsIS: "APRS-IS"
        }
    }
    var summary: String { "\(returning ? "Heard again after quiet" : "First heard since alerts started") · \(sourceLabel)" }
}

struct APRSWatchlistArchive: Codable {
    var version = 1
    var enabled = false
    var quietMinutes = 30
    var callsigns: [String] = []
    var valid: Bool {
        version == 1 && APRSWatchlist.quietChoices.contains(quietMinutes) && callsigns.count <= 100
            && Set(callsigns).count == callsigns.count
            && callsigns.allSatisfy { (try? APRSOutboundPacket.messageRecipient($0).text) == $0 }
    }
}

/// A device-local receive observer. It has no sender, radio, timers or history
/// replay API. Production Mac inputs share this instance to coalesce sightings.
@MainActor final class APRSWatchlist: ObservableObject {
    nonisolated static let storageKey = "aprsStationWatchlist.v1"
    nonisolated static let quietChoices = [5, 15, 30, 60]
    @Published private(set) var settings = APRSWatchlistArchive()
    @Published private(set) var loadIssue: String?
    @Published private(set) var notificationNotice: String?
    @Published private(set) var requestingPermission = false
    @Published private(set) var recent: [APRSWatchAlert] = []
    @Published private(set) var lastHeard: [String: Date] = [:]
    var writable: Bool { loadIssue == nil }
    private let preferences: UserDefaults
    private let preferenceKey: String
    private let now: () -> Date
    private let notify: (APRSWatchAlert) -> Void
    private let requestPermission: () async -> Bool
    private var permissionRevision = 0
    // Retain a short safety floor if the wall clock moves backwards or quiet
    // settings change; repeated/digipeated packets must not produce a burst.
    private var lastAlert: [String: Date] = [:]

    init(preferences: UserDefaults = .standard, now: @escaping () -> Date = Date.init,
         notify: @escaping (APRSWatchAlert) -> Void = { APRSWatchNotifications.post($0) },
         requestPermission: @escaping () async -> Bool = { await APRSMessageNotifications.requestPermission() },
         preferenceKey: String = APRSWatchlist.storageKey) {
        self.preferences = preferences; self.now = now; self.notify = notify; self.requestPermission = requestPermission
        self.preferenceKey = preferenceKey
        guard preferences.object(forKey: preferenceKey) != nil else { return }
        if let data = preferences.data(forKey: preferenceKey), data.count <= 16_384,
           let saved = try? JSONDecoder().decode(APRSWatchlistArchive.self, from: data), saved.valid {
            settings = saved
        } else {
            loadIssue = "Saved watchlist could not be read. Its data has been kept; reset it to save changes or enable alerts."
        }
    }

    func contains(_ callsign: String) -> Bool {
        guard let normalized = try? APRSOutboundPacket.messageRecipient(callsign).text else { return false }
        return settings.callsigns.contains(normalized)
    }
    func add(_ callsign: String) throws {
        let normalized = try APRSOutboundPacket.messageRecipient(callsign).text
        guard !settings.callsigns.contains(normalized) else { return }
        var updated = settings; updated.callsigns.append(normalized); updated.callsigns.sort()
        try commit(updated)
    }
    func remove(_ callsign: String) throws {
        guard let normalized = try? APRSOutboundPacket.messageRecipient(callsign).text else { return }
        var updated = settings; updated.callsigns.removeAll { $0 == normalized }
        try commit(updated)
        lastHeard[normalized] = nil; lastAlert[normalized] = nil
    }
    func setQuietMinutes(_ value: Int) throws {
        var updated = settings; updated.quietMinutes = value; try commit(updated)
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
            notificationNotice = allowed ? nil : "Allow Skywave notifications in system notification settings. Alerts remain off."
            var updated = settings; updated.enabled = allowed
            do { try commit(updated) } catch { notificationNotice = error.localizedDescription }
            lastHeard = [:]; lastAlert = [:]
        } else {
            requestingPermission = false
            var updated = settings; updated.enabled = false
            do { try commit(updated) } catch { notificationNotice = error.localizedDescription }
            lastHeard = [:]; lastAlert = [:]
        }
    }
    func resetUnreadable() throws {
        guard !writable else { return }
        try persist(APRSWatchlistArchive())
        permissionRevision += 1; requestingPermission = false
        lastHeard = [:]; lastAlert = [:]; recent = []; notificationNotice = nil
    }
    private func commit(_ updated: APRSWatchlistArchive) throws {
        guard writable else { throw APRSOperationError.invalid("Reset the unreadable watchlist before changing it.") }
        try persist(updated)
    }
    private func persist(_ updated: APRSWatchlistArchive) throws {
        guard updated.valid else { throw APRSOperationError.invalid("Use up to 100 unique station callsigns and a supported quiet interval.") }
        let data = try JSONEncoder().encode(updated)
        guard data.count <= 16_384 else { throw APRSOperationError.invalid("The watchlist is too large.") }
        preferences.set(data, forKey: preferenceKey); settings = updated; loadIssue = nil
    }

    /// Call only at a live, accepted receive boundary, never for saved history,
    /// samples, relay snapshots or outgoing submissions. Match the outer source
    /// only: paths, object names and wrapped origins are not direct sightings.
    func receive(_ packet: APRSPacket, origin: APRSMessageOrigin) {
        guard packet.receivedVia?.isRF != false, writable, settings.enabled,
              let call = try? APRSOutboundPacket.messageRecipient(packet.source).text,
              settings.callsigns.contains(call) else { return }
        let date = now()
        guard date.timeIntervalSince1970.isFinite else { return }
        let previous = lastHeard[call]
        if let previous, date < previous { return }
        lastHeard[call] = date
        let quiet = Double(settings.quietMinutes * 60)
        guard previous.map({ date.timeIntervalSince($0) >= quiet }) ?? true else { return }
        if let last = lastAlert[call], date.timeIntervalSince(last) < 300 { return }
        lastAlert[call] = date
        let alert = APRSWatchAlert(callsign: call, receivedAt: date, origin: origin, returning: previous != nil)
        recent.insert(alert, at: 0); recent = Array(recent.prefix(50))
        notify(alert)
    }
}

enum APRSWatchNotifications {
    static let category = "skywave.aprs.watchlist"
    static func content(_ alert: APRSWatchAlert) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = "APRS watchlist · \(alert.callsign)"
        content.body = "\(alert.summary). Packets may arrive through relays."
        content.sound = .default; content.categoryIdentifier = category
        content.userInfo = ["aprsSource": alert.callsign, "aprsOrigin": alert.origin.rawValue]
        return content
    }
    static func post(_ alert: APRSWatchAlert, radioID: UUID? = nil) {
        let message = content(alert)
        if let radioID { message.userInfo["aprsRadioID"] = radioID.uuidString }
        let request = UNNotificationRequest(identifier: "aprs-watch-\(alert.id)", content: message, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }
}
