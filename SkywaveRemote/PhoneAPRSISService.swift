import Combine
import Foundation

/// One phone-owned Internet listener, independent of Through Mac and all radio
/// sessions. App lifecycle calls end it in the background; foreground return
/// permits another explicit Connect and never resumes an earlier connection.
@MainActor final class PhoneAPRSISService: ObservableObject {
    static let shared = PhoneAPRSISService()
    nonisolated static let settingsKey = "phoneAPRSIS.receiveOnly.settings"
    nonisolated static let messagesKey = "phoneAPRSIS.receiveOnly.messages"
    nonisolated static let feedPresetsKey = "phoneAPRSIS.receiveOnly.feedPresets.v1"
    nonisolated static let watchlistKey = "phoneAPRSIS.watchlist.v1"

    let client: APRSISSession
    let tools: APRSLocalToolsStore
    let inbox: APRSMessageInbox
    let feedPresets: APRSISFeedPresetStore
    let watchlist: APRSISWatchlist
    let credentials: APRSISCredentialStore
    let transmitter: APRSISTransmitController
    @Published var settings: APRSISSettings {
        didSet {
            if let data = try? JSONEncoder().encode(settings), data.count <= 16_384 {
                preferences.set(data, forKey: Self.settingsKey)
            }
            if settings.accessMode == .transmit,
               settings.callsign != oldValue.callsign || settings.accessMode != oldValue.accessMode {
                credentials.refresh(callsign: settings.callsign)
            }
        }
    }
    @Published private(set) var foreground: Bool
    private(set) var activeConfiguration: APRSISConfiguration?
    private let preferences: UserDefaults
    private let transmitAccess: PhoneAPRSISTransmitAccess
    private var observers: Set<AnyCancellable> = []

    var currentCallsign: String? {
        client.running ? activeConfiguration?.callsign : (try? APRSISCallsign.normalized(settings.callsign))
    }
    var submittedBeacon: APRSSubmittedBeacon? { transmitter.submittedBeacon(for: currentCallsign) }

    var connectBlocker: String? {
        guard foreground else { return "Open Skywave in the foreground before connecting directly to APRS-IS." }
        guard !client.running else { return "Disconnect the current direct APRS-IS feed before changing its settings." }
        if let problem = settings.problem { return problem }
        return settings.accessMode == .transmit ? credentials.connectionProblem(callsign: settings.callsign) : nil
    }

    var liveFeedProblem: String? {
        guard foreground else { return "Open Skywave in the foreground before applying an APRS-IS feed." }
        guard client.connected, let activeConfiguration else { return "Wait until APRS-IS is connected before applying a feed." }
        do { _ = try settings.liveConfiguration(matching: activeConfiguration); return nil }
        catch { return error.localizedDescription }
    }

    var hasPendingFeedChanges: Bool {
        guard client.running, let activeConfiguration else { return false }
        return (try? settings.liveConfiguration(matching: activeConfiguration)) != activeConfiguration
    }

    var mapAreaProblem: String? {
        guard foreground else { return "Open Skywave in the foreground before receiving an APRS-IS map area." }
        guard client.connected, let activeConfiguration else { return "Wait until APRS-IS is connected before receiving this map area." }
        do { _ = try settings.liveConnection(matching: activeConfiguration); return nil }
        catch { return error.localizedDescription }
    }

    init(client: APRSISSession? = nil, preferences: UserDefaults = .standard,
         watchlist: APRSWatchlist? = nil, initialForeground: Bool = true,
         internetWatchlist: APRSISWatchlist? = nil, credentials: APRSISCredentialStore? = nil) {
        self.preferences = preferences
        let session = client ?? APRSISSession()
        self.client = session
        let access = PhoneAPRSISTransmitAccess(foreground: initialForeground)
        transmitAccess = access
        transmitter = APRSISTransmitController(session: session, preferences: preferences,
            namespace: "phoneAPRSIS", automaticPositionProvider: { APRSDevicePosition() }, allowed: { access.foreground })
        self.credentials = credentials ?? APRSISCredentialStore(scope: .phone)
        feedPresets = APRSISFeedPresetStore(preferences: preferences, key: Self.feedPresetsKey)
        self.watchlist = internetWatchlist ?? APRSISWatchlist(preferences: preferences, preferenceKey: Self.watchlistKey)
        foreground = initialForeground
        if let data = preferences.data(forKey: Self.settingsKey), data.count <= 16_384,
           let stored = try? JSONDecoder().decode(APRSISSettings.self, from: data) {
            settings = stored
        } else {
            var initial = APRSISSettings()
            // Read the phone's real B.B. Link preference without constructing a
            // radio session or changing its RF callsign. -IP is a distinct login
            // suggestion from the Mac's -IS and the handheld's numeric SSID.
            for key in ["bbLinkCallsign", "aprsStationCallsign"] {
                guard let saved = preferences.string(forKey: key),
                      let call = try? APRSISCallsign.normalized(saved),
                      let base = call.split(separator: "-").first,
                      let suggested = try? APRSISCallsign.normalized("\(base)-IP") else { continue }
                initial.callsign = suggested; break
            }
            settings = initial
        }
        inbox = APRSMessageInbox(historyURL: nil, preferences: preferences, preferenceKey: Self.messagesKey)
        let isolatedWatchlist = watchlist ?? APRSWatchlist(preferences: preferences,
            notify: { _ in }, requestPermission: { false }, preferenceKey: "phoneAPRSIS.watchlist")
        tools = APRSLocalToolsStore(origin: .aprsIS, inbox: inbox, preferences: preferences,
            observesLifecycle: false, notify: { _, _ in }, requestNotifications: { false },
            watchlist: isolatedWatchlist, storageNamespace: "phoneAPRSIS")
        tools.savedHistory.scopeDescription = "Direct iPhone APRS-IS has its own Internet reception archive. Saved packets and positions can span servers, areas and earlier connections. Clearing it does not affect Through Mac, B.B. Link or Radtel history."
        tools.localCallsign = { [weak self] in self?.activeConfiguration?.callsign ?? self?.settings.callsign ?? "" }
        // Direct Internet reception has no message notification policy, even if
        // an older preference was enabled. No radio notification hook is shared.
        inbox.onNewMessage = nil
        self.client.onPacket = { [weak self] packet in self?.receive(packet) }
        self.client.$phase.sink { [weak self] phase in
            guard let self else { return }
            if phase == .connected, self.foreground {
                if !self.tools.isReceiving { self.tools.beginSession(); self.inbox.beginConnection() }
            } else if self.tools.isReceiving { self.tools.endSession() }
        }.store(in: &observers)
        self.client.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &observers)
        tools.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &observers)
        inbox.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &observers)
        self.watchlist.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &observers)
        self.credentials.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &observers)
        transmitter.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &observers)
        if settings.accessMode == .transmit { self.credentials.refresh(callsign: settings.callsign) }
    }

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
        let configuration = try settings.liveConfiguration(matching: activeConfiguration)
        try client.updateSubscription(configuration.subscription)
        self.activeConfiguration = configuration
        objectWillChange.send()
    }

    func applyMapArea(range: APRSISSubscription.Range) throws {
        if let mapAreaProblem { throw APRSISConfigurationError.invalid(mapAreaProblem) }
        guard let activeConfiguration else { return }
        let configuration = try settings.mapAreaConfiguration(range: range, matching: activeConfiguration)
        let updatedSettings = try settings.applying(range: range)
        try client.updateSubscription(configuration.subscription)
        self.activeConfiguration = configuration
        settings = updatedSettings
        objectWillChange.send()
    }

    func connect() throws {
        if let connectBlocker { throw APRSOperationError.invalid(connectBlocker) }
        let configuration = try settings.configuration
        let passcode = configuration.accessMode == .transmit ? try credentials.requiredPasscode(callsign: configuration.callsign) : nil
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1"
        activeConfiguration = configuration
        try client.start(configuration: configuration, version: version, passcode: passcode)
    }

    func stop(reason: String = "Direct iPhone APRS-IS disconnected. Saved history is retained.") {
        transmitter.cancelAll(reason: reason)
        client.stop(reason: reason)
        inbox.cancelPending(reason: "The direct APRS-IS session ended.")
        tools.endSession(); tools.flushHistory()
        objectWillChange.send()
    }

    func setForeground(_ value: Bool) {
        transmitAccess.foreground = value
        foreground = value
        if !value {
            stop(reason: "Direct iPhone APRS-IS stopped when Skywave left the foreground. Connect again when ready.")
        }
    }

    private func receive(_ packet: APRSPacket) {
        guard foreground, client.connected, tools.isReceiving else { return }
        let internet = packet.received(on: .init(kind: .aprsIS))
        watchlist.receive(internet)
        tools.receive(internet)
        inbox.receive(internet, localCallsign: activeConfiguration?.callsign ?? "", path: "", acknowledge: false, send: nil)
        transmitter.receive(internet)
    }
}

@MainActor private final class PhoneAPRSISTransmitAccess {
    var foreground: Bool
    init(foreground: Bool) { self.foreground = foreground }
}
