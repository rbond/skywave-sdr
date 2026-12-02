#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Combine
import Foundation

/// Persistent receive-side state. USB and SDR use separate archives/inboxes;
/// neither this model nor the shared station/history views can tune or transmit.
@MainActor final class APRSLocalToolsStore: ObservableObject, APRSStationToolsSource {
    @Published private(set) var history = APRSStationHistory()
    @Published private(set) var packetCount = 0
    @Published private(set) var lastPacketAt: Date?
    @Published private(set) var favorites: Set<String>
    @Published private(set) var storageError: String?
    @Published private(set) var messageNotifications: Bool
    @Published private(set) var notificationNotice: String?
    @Published private(set) var isReceiving = false
    @Published private(set) var sessionPacketCount = 0
    @Published private(set) var lastLivePacketAt: Date?
    @Published private(set) var startedAt: Date?
    let inbox: APRSMessageInbox
    let origin: APRSMessageOrigin
    let watchlist: APRSWatchlist
    var onClearHistory: (() -> Void)?
    var localCallsign: (() -> String)?
    private let preferences: UserDefaults
    private let prefix: String
    private let now: () -> Date
    private var packetTimes: [Date] = []
    private var archiveTask: Task<Void, Never>?
    private var observers: Set<AnyCancellable> = []
    private var archiveWritable = true
    private let notify: (APRSMessageRecord, APRSMessageOrigin) -> Void
    private let requestNotifications: () async -> Bool

    init(origin: APRSMessageOrigin, inbox: APRSMessageInbox, preferences: UserDefaults = .standard,
         observesLifecycle: Bool = true, now: @escaping () -> Date = Date.init,
         notify: @escaping (APRSMessageRecord, APRSMessageOrigin) -> Void = { APRSMessageNotifications.post($0, origin: $1) },
         requestNotifications: @escaping () async -> Bool = { await APRSMessageNotifications.requestPermission() },
         watchlist: APRSWatchlist? = nil, storageNamespace: String? = nil) {
        precondition(origin != .bluetooth)
        self.origin = origin; self.inbox = inbox; self.preferences = preferences; self.now = now
        self.watchlist = watchlist ?? APRSWatchlist(preferences: preferences, now: now)
        self.notify = notify; self.requestNotifications = requestNotifications
        prefix = "localAPRS.\(storageNamespace ?? origin.rawValue)."
        favorites = Set((preferences.stringArray(forKey: prefix + "favorites") ?? []).prefix(500))
        messageNotifications = preferences.bool(forKey: prefix + "messageNotifications")
        if let data = preferences.data(forKey: prefix + "history") {
            if data.count <= 4_000_000, let saved = try? JSONDecoder().decode(APRSDirectArchive.self, from: data), saved.valid {
                history = saved.history; packetCount = saved.packetCount; lastPacketAt = saved.history.recent.first?.time
            } else {
                archiveWritable = false
                storageError = "Saved history could not be loaded. Export current observations, then Clear Saved Station History to replace the damaged archive."
            }
        }
        inbox.recoverTerminatedMessages(from: history.recent)
        inbox.onNewMessage = { [weak self] record in
            guard let self, self.messageNotifications, self.isReceiving, record.kind == .text,
                  let local = try? APRSAddress(self.localCallsign?() ?? self.preferences.string(forKey: "aprsStationCallsign") ?? "").text,
                  record.addressee == local, record.source != local else { return }
            self.notify(record, self.origin)
        }
        if observesLifecycle {
            #if os(macOS)
            NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
                .sink { [weak self] _ in self?.flushHistory() }.store(in: &observers)
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)
                .sink { [weak self] _ in self?.flushHistory() }.store(in: &observers)
            #else
            for name in [UIApplication.willTerminateNotification, UIApplication.didEnterBackgroundNotification] {
                NotificationCenter.default.publisher(for: name)
                    .sink { [weak self] _ in self?.flushHistory() }.store(in: &observers)
            }
            #endif
        }
    }
    deinit { archiveTask?.cancel() }

    func beginSession() {
        isReceiving = true; sessionPacketCount = 0; lastLivePacketAt = nil
        packetTimes = []; startedAt = now()
    }
    func endSession() {
        isReceiving = false
        flushHistory()
    }
    func receive(_ packet: APRSPacket) {
        guard isReceiving else { return }
        watchlist.receive(packet, origin: origin)
        history.receive(packet); packetCount = min(1_000_000_000, packetCount + 1)
        lastPacketAt = packet.time; lastLivePacketAt = packet.time; sessionPacketCount += 1
        packetTimes = Array((packetTimes + [packet.time]).filter { now().timeIntervalSince($0) >= 0 && now().timeIntervalSince($0) < 60 }.suffix(6_000))
        if archiveTask == nil {
            archiveTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled else { return }
                self?.archiveTask = nil; self?.flushHistory()
            }
        }
    }
    func packetsPerMinute(at date: Date) -> Int {
        guard isReceiving else { return 0 }
        return packetTimes.filter { date.timeIntervalSince($0) >= 0 && date.timeIntervalSince($0) < 60 }.count
    }
    func toggleFavorite(_ station: String) {
        guard station.utf8.count <= 160 else { return }
        if favorites.contains(station) { favorites.remove(station) }
        else if favorites.count < 500 { favorites.insert(station) }
        preferences.set(favorites.sorted(), forKey: prefix + "favorites")
    }
    func stations(filter: APRSStationFilter, search: String = "", at date: Date = .now) -> [APRSStationHistory.Station] {
        history.filteredStations(filter, favorites: favorites, search: search, at: date)
    }
    func clearSavedHistory() {
        history = APRSStationHistory(); packetCount = 0; lastPacketAt = nil
        archiveWritable = true; flushHistory()
        onClearHistory?()
        // Current-session health, favorites and inbox survive this display action.
    }
    func flushHistory() {
        archiveTask?.cancel(); archiveTask = nil
        guard archiveWritable else { return }
        do {
            let saved = APRSDirectArchive(version: 1, history: history, packetCount: packetCount)
            guard saved.valid else { throw APRSOperationError.invalid("Invalid APRS history") }
            let data = try JSONEncoder().encode(saved)
            guard data.count <= 4_000_000 else { throw APRSOperationError.invalid("APRS history exceeds its storage bound") }
            preferences.set(data, forKey: prefix + "history"); storageError = nil
        } catch {
            storageError = "Could not save APRS history. Export current observations before closing the app."
        }
    }
    func setMessageNotifications(_ enabled: Bool) async {
        messageNotifications = enabled ? await requestNotifications() : false
        preferences.set(messageNotifications, forKey: prefix + "messageNotifications")
        notificationNotice = enabled && !messageNotifications ? "Allow Skywave notifications in system notification settings." : nil
    }
}
