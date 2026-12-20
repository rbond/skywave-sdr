import AVFoundation
import Combine
import Foundation
import Network

struct TVMac: Identifiable {
    let endpoint: NWEndpoint
    let name: String
    let id: String

    init?(endpoint: NWEndpoint) {
        guard case .service(let name, let type, let domain, _) = endpoint else { return nil }
        self.endpoint = endpoint
        self.name = name
        id = "tv:\(name):\(type):\(domain)"
    }
}

enum TVFeed { case none, globe, spectrum, aprs, aircraft, satellites }

/// One foreground, paired Mac per TV. The server owns the receivers and gives
/// this peer its own subscriptions. APRS-IS can only be started in receive-only mode.
@MainActor
final class TVClient: ObservableObject {
    @Published private(set) var macs: [TVMac] = []
    @Published private(set) var selectedMac: TVMac?
    @Published private(set) var connectionStatus = "Looking for Skywave on your network…"
    @Published private(set) var connected = false
    @Published private(set) var connecting = false
    @Published var problem: String?

    @Published private(set) var radio: RemoteRadioStatus?
    @Published private(set) var spectrum = RemoteWaterfallHistory()
    @Published private(set) var listening = false
    @Published private(set) var digital: RemoteDigitalState?
    @Published private(set) var digitalMessage = ""
    @Published private var commandID: UUID?
    var digitalPending: Bool { commandID != nil }
    var canStopDigital: Bool {
        connected && feed == .globe && !digitalPending && digital?.running == true && digital?.canControl == true
    }
    @Published private(set) var aircraft: RemoteAircraftState?
    @Published private(set) var aircraftMessage = ""
    @Published private var aircraftCommandID: UUID?
    private var aircraftCommandTime = Date.distantPast
    var aircraftPending: Bool { aircraftCommandID != nil }
    var supportsAircraft: Bool { capabilities.contains(SkywaveRemote.aircraftCapability) }
    @Published private(set) var aprs: RemoteAPRSState?
    @Published private(set) var aprsSource: RemoteAPRSRelaySource = .kenwood
    @Published private(set) var aprsSources: [RemoteAPRSRelaySource] = []
    @Published private var aprsStartID: UUID?
    @Published private(set) var aprsStartMessage = ""
    private var aprsStartTime = Date.distantPast
    var aprsStarting: Bool { aprsStartID != nil }
    var supportsAPRSISReceive: Bool { capabilities.contains(SkywaveRemote.aprsISReceiveCapability) }
    var canStartAPRSISReceive: Bool {
        guard connected, feed == .aprs, aprsSource == .aprsIS, supportsAPRSISReceive,
              !aprsStarting, let aprs, aprs.isInternet, !aprs.connected, let internet = aprs.internet
        else { return false }
        return internet.running == false && internet.receiveBlocker == nil
    }

    @Published private(set) var library = SatelliteLibrary()
    @Published private(set) var satelliteDownloading = false
    @Published private(set) var satelliteMessage = ""
    private var transfer: SatelliteTransfer?
    private var downloaded = false
    private var lastChunk = Date.distantPast

    private let defaults: UserDefaults
    private var browser: NWBrowser?
    private var peer: RemoteConnection?
    private var pendingKey: String?
    private var reconnectID: String?
    private var capabilities: Set<String> = []
    private var timer: Task<Void, Never>?
    private var feed = TVFeed.none
    private var lastStatus = Date.distantPast
    private var lastFrame = Date.distantPast
    private var commandTime = Date.distantPast
    private var playback: RemoteAudioPlayback?
    private var observers: Set<AnyCancellable> = []
    private static let lastMac = "SkywaveTV.lastMac"
    private static let source = "SkywaveTV.aprsSource"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        reconnectID = defaults.string(forKey: Self.lastMac)
        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                self?.setListening(false)
            }.store(in: &observers)
        NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] notification in
                if notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                    == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                    self?.setListening(false)
                }
            }.store(in: &observers)
    }

    // MARK: - Discovery and pairing

    func activate() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjour(type: SkywaveRemote.serviceType, domain: nil), using: .tcp)
        self.browser = browser
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            Task { @MainActor in
                guard let self, let browser, self.browser === browser, self.peer == nil else { return }
                switch state {
                case .failed(let error), .waiting(let error):
                    self.connectionStatus = "Check Local Network access. \(error.localizedDescription)"
                case .ready: self.connectionStatus = "Choose a Mac to connect"
                default: break
                }
            }
        }
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            Task { @MainActor in
                guard let self, let browser, self.browser === browser else { return }
                // The same Mac can be visible on both Wi-Fi and Ethernet.
                var seen = Set<String>()
                self.macs = results.compactMap { TVMac(endpoint: $0.endpoint) }
                    .filter { seen.insert($0.id).inserted }.sorted { $0.name < $1.name }
                if self.peer == nil, let mac = self.macs.first(where: { $0.id == self.reconnectID }) {
                    self.reconnectID = nil
                    if self.hasKey(for: mac) { self.connect(to: mac, key: "") }
                }
            }
        }
        browser.start(queue: .main)
    }

    func refreshDiscovery() {
        browser?.cancel()
        browser = nil
        macs = []
        activate()
    }

    func suspend() {
        browser?.cancel()
        browser = nil
        macs = []
        reconnectID = defaults.string(forKey: Self.lastMac)
        closeSession()
    }

    func hasKey(for mac: TVMac) -> Bool { (try? RemotePairing.load(account: mac.id)) != nil }

    func forget(_ mac: TVMac) {
        if selectedMac?.id == mac.id || defaults.string(forKey: Self.lastMac) == mac.id { disconnect() }
        do {
            try RemotePairing.forget(account: mac.id)
            objectWillChange.send()
        } catch { problem = error.localizedDescription }
    }

    func connect(to mac: TVMac, key: String) {
        do {
            let normalized: String
            if key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let saved = try RemotePairing.load(account: mac.id) else { throw RemoteError.invalidKey }
                normalized = saved
            } else {
                normalized = try RemotePairing.normalize(key)
            }
            let network = NWConnection(to: mac.endpoint, using: try RemotePairing.parameters(key: normalized))
            disconnect()
            selectedMac = mac
            pendingKey = normalized
            connecting = true
            connectionStatus = "Connecting to \(mac.name)…"
            let peer = RemoteConnection(network)
            self.peer = peer
            peer.onReady = { [weak peer] in
                peer?.send(.hello(version: SkywaveRemote.version, name: "Skywave TV", capabilities: [
                    SkywaveRemote.receiverCapability, SkywaveRemote.spectrumCapability,
                    SkywaveRemote.digitalCapability, SkywaveRemote.aprsCapability,
                    SkywaveRemote.aprsSourceChoiceCapability, SkywaveRemote.radtelAPRSCapability,
                    SkywaveRemote.aprsISViewCapability, SkywaveRemote.aprsISReceiveCapability,
                    SkywaveRemote.aircraftCapability, SkywaveRemote.satelliteCapability,
                    SkywaveRemote.satelliteLocationsCapability
                ]))
            }
            let playback = RemoteAudioPlayback()
            self.playback = playback
            playback.onFailure = { [weak self, weak playback] reason in
                Task { @MainActor in
                    guard let self, let playback, self.playback === playback else { return }
                    self.setListening(false)
                    self.problem = "Audio stopped. \(reason)"
                }
            }
            peer.setAudioReceiver { [playback] in playback.receive($0) }
            peer.onMessage = { [weak self] in self?.receive($0) }
            peer.onClose = { [weak self] reason in
                guard let self else { return }
                if self.connected { self.reconnectID = self.selectedMac?.id }
                self.closeSession()
                self.connectionStatus = reason ?? "Disconnected from the Mac"
            }
            lastStatus = Date()
            peer.start()
            timer = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, let self else { return }
                    self.tick()
                }
            }
        } catch { problem = error.localizedDescription }
    }

    func disconnect() {
        reconnectID = nil
        defaults.removeObject(forKey: Self.lastMac)
        closeSession()
    }

    private func closeSession() {
        timer?.cancel()
        timer = nil
        setListening(false)
        peer?.onClose = nil
        peer?.close(nil)
        peer = nil
        playback = nil
        pendingKey = nil
        selectedMac = nil
        connected = false
        connecting = false
        capabilities = []
        radio = nil
        spectrum.clear()
        resetAPRS()
        resetAircraft()
        aprsSources = []
        digital = nil
        commandID = nil
        digitalMessage = ""
        transfer = nil
        library = SatelliteLibrary()
        downloaded = false
        satelliteDownloading = false
        satelliteMessage = ""
        problem = nil
        connectionStatus = "Choose a Mac to connect"
    }

    private func tick() {
        let now = Date()
        guard now.timeIntervalSince(lastStatus) <= 12 else {
            peer?.close("The Mac stopped responding. Keep Skywave open and the Mac awake.")
            return
        }
        guard connected else { return }
        peer?.send(.ping)
        if spectrum.frame != nil && now.timeIntervalSince(lastFrame) > 3 { spectrum.clear() }
        if digitalPending && now.timeIntervalSince(commandTime) > 15 {
            commandID = nil
            digitalMessage = "No reply. Check Digital Modes on your Mac."
        }
        if aircraftPending && now.timeIntervalSince(aircraftCommandTime) > 15 {
            aircraftCommandID = nil
            aircraftMessage = "No reply. Check Live Aircraft Map on your Mac."
        }
        if aprsStarting && now.timeIntervalSince(aprsStartTime) > 15 {
            aprsStartID = nil
            aprsStartMessage = "No reply. Check APRS-IS on your Mac."
        }
        if satelliteDownloading && now.timeIntervalSince(lastChunk) > 30 {
            finishDownload("Satellite download timed out. Try again.")
        }
    }

    // MARK: - Display subscriptions

    func watch(_ next: TVFeed) {
        guard feed != next else { return }
        if connected { subscribe(feed, enabled: false) }
        feed = next
        spectrum.clear()
        resetAPRS()
        resetAircraft()
        digital = nil
        digitalMessage = ""
        if connected { subscribe(next, enabled: true) }
    }

    private func subscribe(_ feed: TVFeed, enabled: Bool) {
        switch feed {
        case .globe:
            if capabilities.contains(SkywaveRemote.digitalCapability) { peer?.send(.watchDigital(enabled)) }
            else if enabled { digitalMessage = "Update Skywave on the Mac for Digital Modes." }
        case .spectrum:
            if capabilities.contains(SkywaveRemote.spectrumCapability) { peer?.send(.watchSpectrum(enabled)) }
            else if enabled { problem = "Update Skywave on the Mac for live spectrum." }
        case .aprs:
            if capabilities.contains(SkywaveRemote.aprsCapability) { peer?.send(.watchAPRS(enabled)) }
            else if enabled { problem = "Update Skywave on the Mac for APRS." }
        case .aircraft:
            if supportsAircraft { peer?.send(.watchAircraft(enabled)) }
        case .satellites:
            if enabled && !downloaded { downloadSatellites() }
        case .none: break
        }
    }

    func selectAPRSSource(_ source: RemoteAPRSRelaySource) {
        guard connected, aprsSource != source, aprsSources.contains(source),
              peer?.send(.selectAPRSRelaySource(source)) == true else { return }
        resetAPRS()
        aprsSource = source
        defaults.set(source.rawValue, forKey: Self.source)
    }

    private func resetAPRS() {
        aprs = nil
        aprsStartID = nil
        aprsStartMessage = ""
    }

    func startAPRSISReceive() {
        guard canStartAPRSISReceive else { return }
        let id = UUID()
        guard peer?.send(.startAPRSISReceive(id: id)) == true else {
            aprsStartMessage = "Could not reach APRS-IS on the Mac. Reconnect and try again."
            return
        }
        aprsStartMessage = ""
        aprsStartTime = Date()
        aprsStartID = id
    }

    func selectReceiver(_ id: String) {
        guard connected, capabilities.contains(SkywaveRemote.receiverCapability),
              radio?.receivers?.contains(where: { $0.id == id && $0.available }) == true,
              radio?.selectedReceiverID != id else { return }
        setListening(false)
        spectrum.clear()
        peer?.send(.selectReceiver(id))
    }

    func tune(frequency: UInt32, mode: String) {
        guard connected, let radio, radio.canControl,
              frequency >= radio.minimumFrequency, frequency <= radio.maximumFrequency,
              radio.modes.contains(mode) else {
            problem = "Choose an available receiver, supported frequency and mode."
            return
        }
        spectrum.clear()
        playback?.reset()
        peer?.send(.tune(frequency: frequency, mode: mode))
    }

    func setListening(_ value: Bool) {
        guard value != listening else { return }
        let session = AVAudioSession.sharedInstance()
        if value {
            guard connected, radio?.running == true, radio?.canControl == true else {
                problem = "Start reception on your Mac or tune a station first."
                return
            }
            do {
                try session.setCategory(.playback, mode: .default)
                try session.setActive(true)
                guard peer?.send(.listen(true)) == true else {
                    try? session.setActive(false)
                    problem = "Could not request audio. Reconnect to your Mac."
                    return
                }
                playback?.setActive(true)
                listening = true
            } catch { problem = "Could not start TV audio. \(error.localizedDescription)" }
        } else {
            peer?.send(.listen(false))
            playback?.setActive(false)
            listening = false
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    func startDigital(mode: RemoteDigitalMode, frequency: UInt32, receiverID: String? = nil) {
        guard connected, feed == .globe, !digitalPending, let digital, !digital.running,
              digital.canControl, digital.availableModes.contains(mode) else { return }
        if let receiverID, !digital.receivers.contains(where: {
            $0.id == receiverID && $0.available && ($0.minimum...$0.maximum).contains(frequency)
        }) {
            digitalMessage = "Choose an available SDR that covers this band."
            return
        }
        let request = RemoteDigitalRequest(id: UUID(), receiverID: receiverID, mode: mode, frequency: frequency)
        guard request.valid, peer?.send(.startDigital(request)) == true else {
            digitalMessage = "Could not start decoding. Check the selected mode and band."
            return
        }
        commandID = request.id
        commandTime = Date()
        digitalMessage = "Starting \(mode.rawValue)…"
    }

    func stopDigital() {
        // For a running session the Mac grants canControl only to its owner.
        guard canStopDigital else { return }
        let id = UUID()
        guard peer?.send(.stopDigital(id)) == true else { return }
        commandID = id
        commandTime = Date()
        digitalMessage = "Stopping reception…"
    }

    // MARK: - Aircraft

    private func resetAircraft() {
        aircraft = nil
        aircraftCommandID = nil
        aircraftMessage = ""
    }

    func startAircraft(receiverID: String) {
        guard let aircraft, !aircraft.running, aircraft.receivers.contains(where: { $0.id == receiverID }) else { return }
        sendAircraftCommand { .startAircraft(id: $0, receiverID: receiverID) }
    }

    func stopAircraft() {
        guard aircraft?.canStop == true else { return }
        sendAircraftCommand { .stopAircraft($0) }
    }

    private func sendAircraftCommand(_ command: (UUID) -> RemoteMessage) {
        guard connected, supportsAircraft, feed == .aircraft, !aircraftPending else { return }
        let id = UUID()
        guard peer?.send(command(id)) == true else {
            aircraftMessage = "Could not reach the Mac. Reconnect and try again."
            return
        }
        aircraftCommandID = id
        aircraftCommandTime = Date()
        aircraftMessage = ""
    }

    // MARK: - Satellite catalog

    func downloadSatellites() {
        guard connected, !satelliteDownloading else { return }
        guard capabilities.contains(SkywaveRemote.satelliteCapability) else {
            satelliteMessage = "Update Skywave on the Mac for satellite tracking."
            return
        }
        satelliteMessage = "Reading satellite data from the Mac…"
        satelliteDownloading = true
        transfer = SatelliteTransfer(id: UUID())
        requestChunk()
    }

    private func requestChunk() {
        guard let transfer else { return }
        lastChunk = Date()
        if peer?.send(.satelliteCatalogRequest(id: transfer.id, index: transfer.nextIndex)) != true {
            finishDownload("Could not request satellite data. Try again.")
        }
    }

    private func accept(_ chunk: SatelliteCatalogChunk) {
        guard transfer?.id == chunk.requestID else { return }
        do {
            try transfer?.accept(chunk)
            guard let current = transfer else { return }
            if !current.complete {
                if current.nextIndex == 1 || current.nextIndex.isMultiple(of: 25) { satelliteMessage = current.progress }
                requestChunk()
                return
            }
            // The transfer carries locations but no preference. Publish one
            // complete, validated snapshot, retaining the previous one on error.
            let observer = current.locations.first?.observer
                ?? current.saved.max(by: { $0.savedAt < $1.savedAt })?.observer
            library = SatelliteLibrary(catalog: current.records, profiles: current.profiles,
                saved: current.saved, observer: observer, locations: current.locations)
            downloaded = true
            finishDownload("\(current.records.count) satellites · \(current.saved.count) saved passes")
        } catch { finishDownload(error.localizedDescription) }
    }

    private func finishDownload(_ message: String) {
        satelliteMessage = message
        satelliteDownloading = false
        transfer = nil
    }

    // MARK: - Inbound messages

    private func receive(_ message: RemoteMessage) {
        if !connected {
            guard case .hello(let version, _, let capabilities) = message, version == SkywaveRemote.version,
                  let mac = selectedMac, let key = pendingKey else {
                peer?.close("Update Skywave on both devices to compatible versions.")
                return
            }
            pendingKey = nil
            self.capabilities = Set(capabilities ?? [])
            connecting = false
            connected = true
            connectionStatus = "Connected to \(mac.name)"
            lastStatus = Date()
            do {
                try RemotePairing.save(key, account: mac.id)
                defaults.set(mac.id, forKey: Self.lastMac)
            } catch {
                problem = "Connected, but the pairing key could not be saved. \(error.localizedDescription)"
            }
            if self.capabilities.contains(SkywaveRemote.aprsCapability),
               self.capabilities.contains(SkywaveRemote.aprsSourceChoiceCapability) {
                aprsSources = [.kenwood]
                if self.capabilities.contains(SkywaveRemote.radtelAPRSCapability) { aprsSources.append(.radtel) }
                if self.capabilities.contains(SkywaveRemote.aprsISViewCapability) { aprsSources.append(.aprsIS) }
                aprsSource = aprsSources.first { $0.rawValue == defaults.string(forKey: Self.source) } ?? .kenwood
                peer?.send(.selectAPRSRelaySource(aprsSource))
            }
            subscribe(feed, enabled: true)
            return
        }
        switch message {
        case .status(let status):
            accept(status)
        case .spectrum(let frame):
            guard feed == .spectrum else { return }
            guard let frame else { spectrum.clear(); return }
            guard frame.valid else { peer?.close("Invalid spectrum frame."); return }
            guard let radio, radio.canControl, radio.receiving,
                  radio.frequency == frame.frequency, radio.mode == frame.mode else { return }
            if spectrum.append(frame) { lastFrame = Date() }
        case .aprs(let snapshot):
            guard feed == .aprs else { return }
            guard snapshot.valid else { peer?.close("Invalid APRS snapshot."); return }
            let source: RemoteAPRSRelaySource = snapshot.isInternet ? .aprsIS : snapshot.radtel == nil ? .kenwood : .radtel
            if aprsSources.isEmpty { aprsSource = source }
            guard source == aprsSource else { return } // A previous source can still be in flight.
            aprs = snapshot
            if snapshot.connected || snapshot.internet?.running == true {
                aprsStartID = nil
                aprsStartMessage = ""
            }
        case .aprsServiceResult(let result):
            guard result.id == aprsStartID, feed == .aprs, aprsSource == .aprsIS else { return }
            aprsStartID = nil
            aprsStartMessage = String(result.message.prefix(512))
        case .aircraft(let state):
            guard feed == .aircraft, supportsAircraft else { return }
            guard state.valid else { peer?.close("Invalid aircraft data."); return }
            if aircraft?.running != state.running { aircraftMessage = "" }
            aircraft = state
        case .aircraftResult(let result):
            guard feed == .aircraft, result.id == aircraftCommandID else { return }
            aircraftCommandID = nil
            aircraftMessage = result.success ? "" : String(result.message.prefix(512))
        case .digital(let state):
            guard feed == .globe else { return }
            guard state.valid else { peer?.close("Invalid digital reception data."); return }
            digital = state
        case .digitalSpectrum:
            break // The Mac sends these with the digital subscription. The globe uses decodes only.
        case .digitalResult(let result):
            guard result.id == commandID else { return }
            commandID = nil
            if feed == .globe { digitalMessage = result.success ? "" : String(result.message.prefix(512)) }
        case .satelliteCatalogChunk(let chunk):
            accept(chunk)
        case .failure(let reason):
            setListening(false)
            problem = String(reason.prefix(512))
        default:
            peer?.close("Unexpected message from the Mac.")
        }
    }

    private func accept(_ next: RemoteRadioStatus) {
        let choices = next.receivers ?? []
        guard choices.count <= 40, Set(choices.map(\.id)).count == choices.count,
              choices.allSatisfy({ $0.id.utf8.count <= 512 && $0.name.utf8.count <= 320 && $0.detail.utf8.count <= 800 }),
              next.selectedReceiverID.map({ id in choices.contains { $0.id == id } }) ?? true,
              next.minimumFrequency <= next.maximumFrequency, (1...Int(UInt32.max)).contains(next.step),
              next.pins.count <= 200, next.modes.count <= 100,
              next.modes.allSatisfy({ $0.utf8.count <= 160 }), Set(next.modes).count == next.modes.count,
              (next.pinFilter?.valid ?? true), next.pinFilter.map({ $0.compatible == next.pinCount }) ?? true,
              RemoteKenwoodBandStatus.validRows(next.kenwoodBands), next.packetConnection?.valid ?? true else {
            peer?.close("Invalid receiver status.")
            return
        }
        lastStatus = Date()
        let changed = radio?.selectedReceiverID != next.selectedReceiverID
        let retuned = radio?.frequency != next.frequency || radio?.mode != next.mode
        if changed || !next.running || !next.canControl { setListening(false) }
        else if retuned { playback?.reset() }
        if spectrum.frame != nil && (changed || retuned || !next.receiving || !next.canControl) {
            spectrum.clear()
        }
        radio = next
    }
}
