import AppKit
import Combine
import Foundation

typealias MacAPRSISSettings = APRSISSettings

/// One app-owned Internet listener. Closing a window or viewing it from a phone
/// never creates another socket and never acquires a radio/transmit owner.
@MainActor final class MacAPRSISService: ObservableObject {
    let client: APRSISSession
    let tools: APRSLocalToolsStore
    let inbox: APRSMessageInbox
    let feedPresets: APRSISFeedPresetStore
    let watchlist: APRSISWatchlist
    let credentials: APRSISCredentialStore
    let transmitter: APRSISTransmitController
    @Published var settings: MacAPRSISSettings {
        didSet {
            if let data = try? JSONEncoder().encode(settings), data.count <= 16_384 {
                preferences.set(data, forKey: Self.settingsKey)
            }
            revision += 1
            if settings.accessMode == .transmit,
               settings.callsign != oldValue.callsign || settings.accessMode != oldValue.accessMode {
                credentials.refresh(callsign: settings.callsign)
            }
        }
    }
    private(set) var activeConfiguration: APRSISConfiguration?
    private var remoteReceive = false
    private let preferences: UserDefaults
    private var observers: Set<AnyCancellable> = []
    private var revision = 0
    static let settingsKey = "aprsIS.receiveOnly.settings"
    nonisolated static let feedPresetsKey = "aprsIS.receiveOnly.feedPresets.v1"
    nonisolated static let watchlistKey = "aprsIS.watchlist.v1"

    var currentCallsign: String? {
        client.running ? activeConfiguration?.callsign : (try? APRSISCallsign.normalized(settings.callsign))
    }
    var submittedBeacon: APRSSubmittedBeacon? { transmitter.submittedBeacon(for: currentCallsign) }

    var connectBlocker: String? {
        guard !client.running else { return "Disconnect the current APRS-IS feed before changing its settings." }
        if let problem = settings.problem { return problem }
        return settings.accessMode == .transmit ? credentials.connectionProblem(callsign: settings.callsign) : nil
    }

    // A remote start may use a more restrictive access mode than the saved
    // Mac draft. Preserve that override across live filter and map updates.
    private var receiveSettings: MacAPRSISSettings {
        var draft = settings
        draft.accessMode = .receiveOnly
        return draft
    }
    private var feedSettings: MacAPRSISSettings { remoteReceive ? receiveSettings : settings }

    var liveFeedProblem: String? {
        guard client.connected, let activeConfiguration else { return "Wait until APRS-IS is connected before applying a feed." }
        do { _ = try feedSettings.liveConfiguration(matching: activeConfiguration); return nil }
        catch { return error.localizedDescription }
    }

    var hasPendingFeedChanges: Bool {
        guard client.running, let activeConfiguration else { return false }
        return (try? feedSettings.liveConfiguration(matching: activeConfiguration)) != activeConfiguration
    }

    var mapAreaProblem: String? {
        guard client.connected, let activeConfiguration else { return "Wait until APRS-IS is connected before receiving this map area." }
        do { _ = try feedSettings.liveConnection(matching: activeConfiguration); return nil }
        catch { return error.localizedDescription }
    }

    init(client: APRSISSession? = nil, preferences: UserDefaults = .standard, watchlist: APRSWatchlist? = nil,
         observesLifecycle: Bool = true, internetWatchlist: APRSISWatchlist? = nil,
         credentials: APRSISCredentialStore? = nil) {
        self.preferences = preferences
        let session = client ?? APRSISSession()
        self.client = session
        transmitter = APRSISTransmitController(session: session, preferences: preferences, namespace: "aprsIS", automaticPositionProvider: { APRSDevicePosition() }, allowed: { true })
        self.credentials = credentials ?? APRSISCredentialStore(scope: .mac)
        feedPresets = APRSISFeedPresetStore(preferences: preferences, key: Self.feedPresetsKey)
        self.watchlist = internetWatchlist ?? APRSISWatchlist(preferences: preferences, preferenceKey: Self.watchlistKey)
        if let data = preferences.data(forKey: Self.settingsKey), data.count <= 16_384,
           let stored = try? JSONDecoder().decode(MacAPRSISSettings.self, from: data) {
            settings = stored
        } else {
            var initial = MacAPRSISSettings()
            if let base = preferences.string(forKey: "aprsStationCallsign")?
                .trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "-").first {
                initial.callsign = (try? APRSISCallsign.normalized("\(base)-IS")) ?? ""
            }
            settings = initial
        }
        inbox = APRSMessageInbox(historyURL: nil, preferences: preferences, preferenceKey: "aprsIS.receiveOnly.messages")
        tools = APRSLocalToolsStore(origin: .aprsIS, inbox: inbox, preferences: preferences,
            observesLifecycle: false, watchlist: watchlist, storageNamespace: "aprsIS")
        tools.savedHistory.scopeDescription = "APRS-IS has a separate Internet reception archive. Saved packets and positions can span servers, areas and earlier connections. Clearing it does not affect radio history."
        tools.localCallsign = { [weak self] in self?.activeConfiguration?.callsign ?? self?.settings.callsign ?? "" }
        self.client.onPacket = { [weak self] packet in self?.receive(packet) }
        self.client.$phase.sink { [weak self] phase in
            guard let self else { return }
            if phase == .connected {
                if !self.tools.isReceiving { self.tools.beginSession(); self.inbox.beginConnection() }
            } else if self.tools.isReceiving { self.tools.endSession() }
        }.store(in: &observers)
        self.client.objectWillChange.sink { [weak self] in self?.changed() }.store(in: &observers)
        tools.objectWillChange.sink { [weak self] in self?.changed() }.store(in: &observers)
        inbox.objectWillChange.sink { [weak self] in self?.changed() }.store(in: &observers)
        self.watchlist.objectWillChange.sink { [weak self] in self?.changed() }.store(in: &observers)
        self.credentials.objectWillChange.sink { [weak self] in self?.changed() }.store(in: &observers)
        transmitter.objectWillChange.sink { [weak self] in self?.changed() }.store(in: &observers)
        if settings.accessMode == .transmit { self.credentials.refresh(callsign: settings.callsign) }
        if observesLifecycle {
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)
                .sink { [weak self] _ in self?.stop(reason: "Mac sleep ended the APRS-IS session. Connect again when ready.") }.store(in: &observers)
            NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
                .sink { [weak self] _ in self?.stop(reason: "Skywave closed the APRS-IS connection.") }.store(in: &observers)
        }
    }

    private func changed() { revision += 1; objectWillChange.send() }
    func loadFeedPreset(id: UUID) throws {
        guard let preset = feedPresets.presets.first(where: { $0.id == id }) else {
            throw APRSISConfigurationError.invalid("This saved feed no longer exists.")
        }
        settings = try settings.applying(subscription: preset.subscription)
    }
    func addWatchedCallsignsToFeed() throws {
        settings = try settings.addingFollowedCallsigns(watchlist.settings.callsigns)
    }
    func applyFeed() throws {
        if let liveFeedProblem { throw APRSISConfigurationError.invalid(liveFeedProblem) }
        guard let activeConfiguration else { return }
        let configuration = try feedSettings.liveConfiguration(matching: activeConfiguration)
        try client.updateSubscription(configuration.subscription)
        self.activeConfiguration = configuration
        changed()
    }
    func applyMapArea(range: APRSISSubscription.Range) throws {
        if let mapAreaProblem { throw APRSISConfigurationError.invalid(mapAreaProblem) }
        guard let activeConfiguration else { return }
        let configuration = try feedSettings.mapAreaConfiguration(range: range, matching: activeConfiguration)
        let updatedSettings = try settings.applying(range: range)
        try client.updateSubscription(configuration.subscription)
        self.activeConfiguration = configuration
        settings = updatedSettings
        changed()
    }
    func connect() throws {
        if let connectBlocker { throw APRSOperationError.invalid(connectBlocker) }
        try start(configuration: settings.configuration)
    }
    /// An explicit request can start a stopped listener. It never replaces
    /// a Mac login, edits preferences or retrieves a transmit passcode.
    func startRemoteReceive() -> String {
        guard !client.running else {
            return client.connected ? "APRS-IS is already connected on the Mac." : "APRS-IS is already connecting on the Mac."
        }
        do {
            try start(configuration: receiveSettings.configuration)
            remoteReceive = true
            return "Starting receive-only APRS-IS on the Mac."
        } catch {
            return "Check APRS-IS settings on the Mac. \(error.localizedDescription)"
        }
    }
    func start(configuration: APRSISConfiguration) throws {
        guard !client.running else { throw APRSOperationError.invalid("Disconnect the current APRS-IS feed before changing its settings.") }
        let validated = try configuration.validated()
        let passcode = validated.accessMode == .transmit ? try credentials.requiredPasscode(callsign: validated.callsign) : nil
        remoteReceive = false
        activeConfiguration = validated
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1"
        try client.start(configuration: validated, version: version, passcode: passcode)
        changed()
    }
    func stop(reason: String = "APRS-IS disconnected. Saved history is retained.") {
        transmitter.cancelAll(reason: reason)
        client.stop(reason: reason)
        tools.endSession(); tools.flushHistory()
        changed()
    }
    private func receive(_ packet: APRSPacket) {
        guard client.connected, tools.isReceiving else { return }
        let internet = packet.received(on: .init(kind: .aprsIS))
        watchlist.receive(internet)
        tools.receive(internet)
        inbox.receive(internet, localCallsign: activeConfiguration?.callsign ?? "", path: "", acknowledge: false, send: nil)
        transmitter.receive(internet)
    }

    func snapshot() -> RemoteAPRSState {
        let history = tools.history
        let stations = history.stations.values.sorted { $0.packet.time > $1.packet.time }.prefix(80).map { station in
            RemoteAPRSStation(id: station.id, source: station.packet.source, heardAt: station.packet.time,
                latitude: station.position?.latitude, longitude: station.position?.longitude, positionAt: station.positionAt,
                detail: Self.bounded(station.packet.body, 256), weather: station.weatherSummary,
                trail: station.trail.suffix(8).map { .init(latitude: $0.position.latitude, longitude: $0.position.longitude,
                    time: $0.time, receivedVia: $0.receivedVia, symbol: $0.symbol) },
                reception: APRSReceptionHeader(packet: station.packet).portable, receivedVia: station.packet.receivedVia,
                lastRFHeardAt: station.lastRFHeardAt, lastInternetHeardAt: station.lastInternetHeardAt,
                positionReceivedVia: station.positionReceivedVia,
                positionObservations: station.latestPositions?.map { .init(latitude: $0.position.latitude, longitude: $0.position.longitude,
                    time: $0.time, receivedVia: $0.receivedVia, symbol: $0.symbol) }, positionSymbol: station.positionSymbol)
        }.filter(\.valid)
        let packets = history.recent.prefix(60).map { packet in
            RemoteAPRSPacket(id: packet.id, time: packet.time, source: Self.bounded(packet.source, 40),
                line: Self.bounded("\(packet.source)>\(packet.destination)\(packet.path.map { "," + $0 }.joined()):\(packet.body)", 512),
                message: APRSMessage.parse(packet).map { Self.bounded("\($0.source) → \($0.addressee): \($0.text)", 256) },
                reception: APRSReceptionHeader(packet: packet).portable, dataBody: APRSDataDecoder.portableBody(packet), receivedVia: packet.receivedVia, reportedSymbol: packet.symbol)
        }.filter(\.valid)
        let configuration = client.running ? activeConfiguration : (try? settings.configuration)
        let server = configuration.map { "\($0.host):\($0.port)" } ?? settings.server
        let relayCall = configuration?.callsign ?? (try? APRSISCallsign.normalized(settings.callsign)) ?? settings.callsign
        return RemoteAPRSState(revision: revision, receiver: "APRS-IS · Internet feed", status: Self.bounded(client.status, 512),
            connected: client.connected, callsign: Self.bounded(relayCall, 40), path: "",
            beaconBlocker: "Through Mac APRS-IS viewing is receive only. Send Internet beacons and messages on the Mac or a direct iPhone APRS-IS connection.", stations: stations, packets: packets,
            origin: "aprsIS", packetsPerMinute: tools.packetsPerMinute(at: .now),
            internet: .init(server: Self.bounded(server, 256), filter: Self.bounded(client.running ? client.filterText : "", 512),
                loginStatus: Self.bounded(client.loginStatus, 512), lastLineAt: client.lastLineAt, lastPacketAt: client.lastPacketAt,
                submittedBeacon: submittedBeacon, running: client.running,
                receiveBlocker: client.running ? nil : receiveSettings.problem.map { Self.bounded($0, 512) }))
            .boundingReceptionMetadata()
    }

    private static func bounded(_ text: String, _ count: Int) -> String {
        var result = ""
        for character in text {
            if result.utf8.count + String(character).utf8.count > count { break }
            result.append(character)
        }
        return result
    }
}
