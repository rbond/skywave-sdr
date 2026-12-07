import Foundation
import Combine
import UserNotifications

enum APRSStationFilter: String, CaseIterable, Identifiable {
    case recent = "Recent", today = "Today", moving = "Moving", favorites = "Favorites"
    var id: Self { self }
}

/// Receive-side tools are independent of transport and transmit capabilities.
@MainActor protocol APRSStationToolsSource: ObservableObject {
    var history: APRSStationHistory { get }
    var packetCount: Int { get }
    var lastPacketAt: Date? { get }
    var favorites: Set<String> { get }
    var storageError: String? { get }
    var watchlist: APRSWatchlist { get }
    var historyScopeDescription: String? { get }
    func toggleFavorite(_ station: String)
    func clearSavedHistory()
    func stations(filter: APRSStationFilter, search: String, at date: Date) -> [APRSStationHistory.Station]
}

extension APRSStationToolsSource {
    var historyScopeDescription: String? { nil }
}

/// A single saved archive can serve multiple transports without sharing live health.
@MainActor final class APRSSavedHistory: ObservableObject {
    @Published private(set) var history = APRSStationHistory()
    @Published private(set) var packetCount = 0
    @Published private(set) var storageError: String?
    var lastPacketAt: Date? { history.recent.first?.time }
    let didClear = PassthroughSubject<Void, Never>()
    var scopeDescription: String?
    private let preferences: UserDefaults
    private let key: String
    private var writable = true
    private var pendingLegacyKeys: Set<String> = []
    private var saveTask: Task<Void, Never>?

    init(preferences: UserDefaults, key: String) {
        self.preferences = preferences; self.key = key
        if let data = preferences.data(forKey: key) {
            if let archive = Self.decode(data) {
                history = archive.history; packetCount = archive.packetCount
            } else { markUnreadable() }
        }
    }
    deinit { saveTask?.cancel() }

    private static func decode(_ data: Data) -> APRSDirectArchive? {
        guard data.count <= 4_000_000,
              let archive = try? JSONDecoder().decode(APRSDirectArchive.self, from: data), archive.valid else { return nil }
        return archive
    }
    private func markUnreadable() {
        writable = false
        storageError = "Saved history could not be loaded. Export current observations, then Clear Saved Station History to replace the damaged archive."
    }
    /// Keep the old archive as a backup, but never import it again after a clear/restart.
    func mergeLegacyArchive(forKey legacyKey: String, current: APRSDirectArchive? = nil) {
        guard !preferences.bool(forKey: key + ".merged." + legacyKey) else { return }
        pendingLegacyKeys.insert(legacyKey)
        let stored = preferences.data(forKey: legacyKey)
        if let stored, Self.decode(stored) == nil { markUnreadable(); return }
        if let archive = current ?? stored.flatMap(Self.decode), archive.valid {
            let overlap = Set(history.recent.map(\.id)).intersection(archive.history.recent.map(\.id)).count
            history.merge(archive.history)
            packetCount = max(history.recent.count, min(1_000_000_000, packetCount + archive.packetCount - overlap))
        }
        flush()
    }
    func receive(_ packet: APRSPacket) {
        history.receive(packet); packetCount = min(1_000_000_000, packetCount + 1)
        guard saveTask == nil else { return }
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }
    func clear() {
        history = APRSStationHistory(); packetCount = 0; writable = true; flush(); didClear.send()
    }
    func flush() {
        saveTask?.cancel(); saveTask = nil
        guard writable else { return }
        do {
            let archive = APRSDirectArchive(version: 1, history: history, packetCount: packetCount)
            guard archive.valid else { throw APRSOperationError.invalid("Invalid APRS history") }
            let data = try JSONEncoder().encode(archive)
            guard data.count <= 4_000_000 else { throw APRSOperationError.invalid("APRS history exceeds its storage bound") }
            preferences.set(data, forKey: key)
            for legacyKey in pendingLegacyKeys { preferences.set(true, forKey: key + ".merged." + legacyKey) }
            pendingLegacyKeys.removeAll(); storageError = nil
        } catch { storageError = "Could not save APRS history. Export current observations before closing the app." }
    }
}

extension APRSStationHistory {
    func filteredStations(_ filter: APRSStationFilter, favorites: Set<String>, search: String, at date: Date) -> [Station] {
        stations.values.filter { station in
            (search.isEmpty || station.id.localizedCaseInsensitiveContains(search)) && {
                switch filter {
                case .recent: true
                case .today: Calendar.current.isDate(station.packet.time, inSameDayAs: date)
                case .moving: station.moving(at: date)
                case .favorites: favorites.contains(station.id)
                }
            }()
        }.sorted { $0.packet.time > $1.packet.time }
    }
}

struct APRSDirectArchive: Codable {
    let version: Int
    let history: APRSStationHistory
    let packetCount: Int
    var valid: Bool { version == 1 && packetCount >= history.recent.count && packetCount <= 1_000_000_000 && history.validArchive }
}

extension APRSStationHistory {
    var validArchive: Bool {
        func valid(_ packet: APRSPacket) -> Bool {
            packet.time.timeIntervalSince1970.isFinite && packet.source.utf8.count <= 40
                && packet.destination.utf8.count <= 40
                // APRS-IS q/trace entries are Internet routing metadata, beyond
                // the RF digipeater limit. Only the actual input widens this bound.
                && packet.path.count <= (packet.receivedVia?.kind == .aprsIS ? 16 : 8)
                && packet.path.allSatisfy { $0.utf8.count <= 40 } && packet.body.utf8.count <= 512
                && (packet.position?.valid ?? true) && (packet.object?.utf8.count ?? 0) <= 80
        }
        return stations.count <= 500 && recent.count <= 400 && recent.allSatisfy(valid)
            && stations.allSatisfy { key, station in
                key == station.id && key.utf8.count <= 160 && valid(station.packet)
                    && (station.position?.valid ?? true) && station.validPositions
                    && (station.lastRFHeardAt?.timeIntervalSince1970.isFinite ?? true)
                    && (station.lastInternetHeardAt?.timeIntervalSince1970.isFinite ?? true)
                    && station.trail.allSatisfy { $0.position.valid && $0.time.timeIntervalSince1970.isFinite }
            }
    }
    var tnc2Export: String {
        recent.reversed().map { "\($0.source)>\($0.destination)\($0.path.map { "," + $0 }.joined()):\($0.body)" }.joined(separator: "\n") + "\n"
    }
    var stationCSV: String {
        func field(_ text: String, protectFormula: Bool = true) -> String {
            // Also prevent spreadsheet formula execution when opening a station's comment.
            let safe = protectFormula && ["=", "+", "-", "@", "\t", "\r"].contains(String(text.prefix(1))) ? "'" + text : text
            return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        let date = ISO8601DateFormatter()
        let header = "Station,Last heard UTC,Latitude,Longitude,Weather,Latest packet,Input,Last RF reception UTC,Last Internet reception UTC\n"
        let rows = stations.values.sorted { $0.id < $1.id }.map { station -> String in
            let latitude = station.position.map { String($0.latitude) } ?? ""
            let longitude = station.position.map { String($0.longitude) } ?? ""
            let rfDate = station.lastRFHeardAt.map { date.string(from: $0) } ?? ""
            let internetDate = station.lastInternetHeardAt.map { date.string(from: $0) } ?? ""
            let fields: [String] = [station.id, date.string(from: station.packet.time), latitude, longitude,
                station.weatherSummary, station.packet.body, station.packet.receivedVia?.label ?? "Not recorded", rfDate, internetDate]
            return fields.enumerated().map { field($0.element, protectFormula: $0.offset != 2 && $0.offset != 3) }.joined(separator: ",")
        }
        return header + rows.joined(separator: "\n") + "\n"
    }
}

enum APRSMessageOrigin: String, Sendable {
    case bluetooth, usb, sdr, radtel, aprsIS
}

enum APRSMessageNotifications {
    static let category = "skywave.aprs.message"
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }
    static func post(_ record: APRSMessageRecord, origin: APRSMessageOrigin = .bluetooth, radioID: UUID? = nil) {
        guard notificationCopies.accept(from: record.source, to: record.addressee,
            text: record.text, identifier: record.identifier) else { return }
        let content = UNMutableNotificationContent()
        content.title = "APRS · \(record.source)"
        content.body = record.text
        content.sound = .default
        content.categoryIdentifier = category
        content.userInfo = ["aprsSource": record.source, "aprsOrigin": origin.rawValue]
        if let radioID { content.userInfo["aprsRadioID"] = radioID.uuidString }
        let request = UNNotificationRequest(identifier: "aprs-\(origin.rawValue)-\(record.id)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }
    private static let notificationCopies = APRSMessageNotificationCopies()
}

@MainActor final class APRSMessageRoute: ObservableObject {
    enum Destination { case messages, stations }
    static let shared = APRSMessageRoute()
    @Published private(set) var event: UUID?
    private(set) var source = ""
    private(set) var origin = APRSMessageOrigin.bluetooth
    private(set) var destination = Destination.messages
    private(set) var radioID: UUID?
    func open(_ source: String, origin: APRSMessageOrigin = .bluetooth, destination: Destination = .messages, radioID: UUID? = nil) {
        guard let address = try? APRSAddress(source) else { return }
        self.source = address.text; self.origin = origin; self.destination = destination; self.radioID = radioID; event = UUID()
    }
    func clear() { event = nil }
}
