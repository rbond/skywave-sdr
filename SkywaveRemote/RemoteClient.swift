import AVFoundation
import Combine
import Foundation
import Network
import UIKit

struct RemoteMac: Identifiable {
    let endpoint: NWEndpoint
    let name: String
    let account: String
    var id: String { account }
    init?(endpoint: NWEndpoint) {
        guard case .service(let name, let type, let domain, _) = endpoint else { return nil }
        self.endpoint = endpoint
        self.name = name
        account = "iphone:\(name):\(type):\(domain)"
    }
}

@MainActor
final class RemoteClient: ObservableObject {
    @Published private(set) var macs: [RemoteMac] = []
    @Published private(set) var connectionStatus = "Looking for Skywave on your network…"
    @Published private(set) var radio: RemoteRadioStatus?
    @Published private(set) var connected = false
    @Published private(set) var connecting = false
    @Published private(set) var listening = false
    @Published private(set) var spectrumSupported = false
    @Published private(set) var audioDiagnostics = ""
    private let satelliteStore: SatellitePlannerStore
    let spectrum = RemoteSpectrumModel()
    let aprs = RemoteAPRSModel()
    let digital = RemoteDigitalModel()
    @Published private(set) var digitalSupported = false
    @Published private(set) var satelliteSupported = false
    @Published private(set) var satelliteDownloading = false
    private var satelliteTransfer: SatelliteTransfer?
    private var satelliteTimeout: Task<Void, Never>?
    private var digitalVisible = false
    private var wsprMapVisible = false
    private var watchingDigital: Bool { digitalVisible || wsprMapVisible }
    private var digitalTimeout: Task<Void, Never>?
    private var lastDigitalFrame = Date.distantPast
    @Published private(set) var aprsSupported = false
    @Published private(set) var aprsControlSupported = false
    @Published private(set) var radtelAPRSSupported = false
    @Published private(set) var kenwoodMessagesSupported = false
    @Published private(set) var radtelAPRSControlSupported = false
    @Published private(set) var aprsSourceChoiceSupported = false
    @Published private(set) var aprsISViewSupported = false
    @Published private(set) var aprsRelaySource = RemoteAPRSRelaySource.kenwood
    private var preferredAPRSRelaySource = RemoteAPRSRelaySource.kenwood
    private let aprsPreferences: UserDefaults
    private var messageTimeout: Task<Void, Never>?
    @Published private(set) var kenwoodListeningSupported = false
    @Published private(set) var dstarListeningSupported = false
    @Published private(set) var signalControlsSupported = false
    private struct PendingSignalControls {
        var controls: RemoteSignalControls
        var filters = false
        var gain = false
        var squelch = false
    }
    private var pendingSignalControls: PendingSignalControls?
    private var signalControlsTask: Task<Void, Never>?
    private var signalControlsDeadline = Date.distantPast
    @Published private(set) var receiverSelectionSupported = false
    @Published private(set) var songIdentificationSupported = false
    @Published private(set) var songIdentification: RemoteSongIdentificationState?
    private var songIdentificationVisible = false
    private var songIdentificationRequest: RemoteSongIdentificationRequest?
    private var songIdentificationTimeout: Task<Void, Never>?
    private var songDetailsTimedOutRequestID: UUID?
    private let songRecognitionTimeout: Duration
    private let songDetailsTimeout: Duration
    private var aprsServiceTimeout: Task<Void, Never>?
    private var aprsVisible = false
    private var beaconTimeout: Task<Void, Never>?
    @Published var problem: String?
    private var browser: NWBrowser?
    private var connection: RemoteConnection?
    private var timer: Task<Void, Never>?
    private let playback = RemoteAudioPlayback()
    #if os(iOS)
    let sstv = SSTVReceiver()

    func startSSTV(from window: UUID) {
        guard listening else { return sstv.start(from: window) }
        sstv.start(from: window) { [playback] input in
            playback.setSSTVInput(input)
            return { playback.setSSTVInput(nil) }
        }
    }
    #endif
    // Local to this phone. Older Macs without receiver selection have one
    // listening stream, represented by a nil receiver ID for that Mac.
    private struct PlaybackSource: Hashable {
        let mac: String?
        let receiver: String?
    }
    private var equalizers: [PlaybackSource: PlaybackEqualizer] = [:]
    var playbackEqualizer: PlaybackEqualizer {
        let source = PlaybackSource(mac: selectedMac?.id, receiver: radio?.selectedReceiverID)
        if let saved = equalizers[source] { return saved }
        let equalizer = PlaybackEqualizer()
        equalizers[source] = equalizer
        return equalizer
    }
    private var spectrumVisible = false
    private var lastSpectrum = Date.distantPast
    private var lastStatus = Date()
    private var selectedMac: RemoteMac?
    var connectedMacName: String? { connected ? selectedMac?.name : nil }
    private var resumeMac: RemoteMac?
    private var pendingKey: String?
    private var observers: Set<AnyCancellable> = []
    private var foreground = true
    private var discoveryRequested = false
    let liveActivity = RemoteLiveActivity()
    @Published var showLiveActivity = UserDefaults.standard.object(forKey: "showRadioLiveActivity") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(showLiveActivity, forKey: "showRadioLiveActivity")
            refreshLiveActivity()
        }
    }

    init(satelliteStore: SatellitePlannerStore? = nil, preferences: UserDefaults = .standard,
         songRecognitionTimeout: Duration = .seconds(30), songDetailsTimeout: Duration = .seconds(45)) {
        self.satelliteStore = satelliteStore ?? .shared
        self.aprsPreferences = preferences
        self.songRecognitionTimeout = songRecognitionTimeout
        self.songDetailsTimeout = songDetailsTimeout
        let source = preferences.string(forKey: "remoteAPRSRelaySource").flatMap(RemoteAPRSRelaySource.init(rawValue:)) ?? .kenwood
        preferredAPRSRelaySource = source; aprsRelaySource = source
        RemoteActivityActions.pause = { [weak self] sessionID in
            guard let self, self.liveActivity.sessionID?.uuidString == sessionID else { return }
            self.setListening(false)
        }
        playback.onFailure = { [weak self] reason in
            Task { @MainActor in
                self?.setListening(false)
                self?.problem = "Audio stopped. \(reason)"
            }
        }
        NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                #if os(iOS)
                self?.sstv.stop("Audio was interrupted.")
                #endif
                self?.setListening(false)
            }.store(in: &observers)
        NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] note in
                let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                if reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
                    #if os(iOS)
                    self?.sstv.stop("Audio device disconnected.")
                    #endif
                    self?.setListening(false)
                }
            }.store(in: &observers)
    }

    func activate(startDiscovery: Bool = true) {
        foreground = true
        refreshLiveActivity()
        updateDisplaySubscriptions()
        if songIdentificationVisible, songIdentificationRequest == nil { watchCurrentSongSource() }
        if startDiscovery { discoveryRequested = true }
        guard discoveryRequested || resumeMac != nil else { return }
        guard browser == nil else { return }
        let parameters = NWParameters.tcp
        parameters.prohibitedInterfaceTypes = [.cellular]
        let browser = NWBrowser(for: .bonjour(type: SkywaveRemote.serviceType, domain: nil), using: parameters)
        self.browser = browser
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            Task { @MainActor in
                guard let self, let browser, self.browser === browser else { return }
                switch state {
                case .failed(let error), .waiting(let error):
                    self.connectionStatus = "Discovery needs Local Network access. \(error.localizedDescription)"
                case .ready:
                    if !self.connected && !self.connecting { self.connectionStatus = "Choose a Mac to connect" }
                default: break
                }
            }
        }
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            Task { @MainActor in
                guard let self, let browser, self.browser === browser else { return }
                self.macs = results.compactMap { RemoteMac(endpoint: $0.endpoint) }.sorted { $0.name < $1.name }
                if let resume = self.resumeMac, let mac = self.macs.first(where: { $0.id == resume.id }) {
                    self.resumeMac = nil
                    self.connect(to: mac, key: "")
                }
            }
        }
        browser.start(queue: .main)
    }

    func suspend() {
        foreground = false
        resetSongIdentification(sendClose: true)
        updateDisplaySubscriptions()
        // A live playback session may keep receiving audio while locked.
        // Disconnecting here releases the Mac's phone-only receiver.
        if connected && listening {
            stopDiscovery()
            return
        }
        let resume = connected ? selectedMac : nil
        disconnect()
        resumeMac = resume
        stopDiscovery()
    }

    private func stopDiscovery() {
        browser?.cancel(); browser = nil
        macs = []
    }

    func connect(to mac: RemoteMac, key enteredKey: String) {
        disconnect()
        do {
            let key: String
            if enteredKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let saved = try RemotePairing.load(account: mac.account) else { throw RemoteError.invalidKey }
                key = saved
            } else { key = try RemotePairing.normalize(enteredKey) }
            selectedMac = mac
            aprs.setConversationScope("through-mac:" + mac.account)
            pendingKey = key
            let peer = RemoteConnection(NWConnection(to: mac.endpoint, using: try RemotePairing.parameters(key: key)))
            connection = peer
            connecting = true
            connectionStatus = "Connecting to \(mac.name)…"
            peer.onReady = { [weak peer] in
                let label = (UserDefaults.standard.string(forKey: "remotePhoneName") ?? UIDevice.current.name).trimmingCharacters(in: .whitespacesAndNewlines)
                peer?.send(.hello(version: SkywaveRemote.version, name: label.isEmpty ? "iPhone" : String(label.prefix(80)),
                    capabilities: [SkywaveRemote.stereoPCMCapability, SkywaveRemote.songIdentificationCapability, SkywaveRemote.signalControlsCapability, SkywaveRemote.spectrumCapability, SkywaveRemote.aprsCapability, SkywaveRemote.aprsControlCapability, SkywaveRemote.kenwoodMessagesCapability, SkywaveRemote.radtelAPRSCapability, SkywaveRemote.radtelAPRSControlCapability, SkywaveRemote.aprsSourceChoiceCapability, SkywaveRemote.aprsISViewCapability, SkywaveRemote.receiverCapability, SkywaveRemote.digitalCapability, SkywaveRemote.kenwoodListeningCapability, SkywaveRemote.dstarListeningCapability, SkywaveRemote.satelliteCapability, SkywaveRemote.satelliteLocationsCapability]))
            }
            peer.setAudioReceiver { [playback] chunk in playback.receive(chunk) }
            peer.onMessage = { [weak self] message in self?.receive(message) }
            peer.onClose = { [weak self] reason in
                guard let self else { return }
                let resume = foreground ? nil : selectedMac
                disconnect()
                resumeMac = resume
                if let reason { problem = reason; connectionStatus = reason }
            }
            lastStatus = Date()
            peer.start()
            timer = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, let self else { break }
                    if Date().timeIntervalSince(lastStatus) > 12 {
                        connection?.close("The Mac stopped responding. Keep Skywave open and the Mac awake.")
                        break
                    }
                    connection?.send(.ping)
                    if Date().timeIntervalSince(lastSpectrum) > 3 { spectrum.clear() }
                    if Date().timeIntervalSince(lastDigitalFrame) > 3 { digital.signal.clear() }
                }
            }
        } catch { problem = error.localizedDescription; connectionStatus = error.localizedDescription }
    }

    func disconnect() {
        closeSongIdentification()
        songIdentificationSupported = false
        if satelliteDownloading { satelliteStore.message = "Download interrupted. Previously saved passes are still available offline." }
        satelliteSupported = false; satelliteDownloading = false; satelliteTransfer = nil
        satelliteTimeout?.cancel(); satelliteTimeout = nil
        timer?.cancel(); timer = nil
        setListening(false)
        connection?.onClose = nil
        connection?.close(nil); connection = nil
        connected = false; connecting = false; radio = nil; pendingKey = nil
        spectrumSupported = false; spectrum.clear()
        beaconTimeout?.cancel(); beaconTimeout = nil
        aprsSupported = false; aprs.clear()
        aprs.setConversationScope(nil)
        aprsSourceChoiceSupported = false; aprsISViewSupported = false; aprsRelaySource = preferredAPRSRelaySource
        kenwoodMessagesSupported = false
        radtelAPRSControlSupported = false
        radtelAPRSSupported = false; messageTimeout?.cancel(); messageTimeout = nil
        aprsControlSupported = false; aprsServiceTimeout?.cancel(); aprsServiceTimeout = nil
        signalControlsSupported = false
        cancelSignalControls()
        receiverSelectionSupported = false
        kenwoodListeningSupported = false
        dstarListeningSupported = false
        digitalSupported = false; digital.clear(); digitalTimeout?.cancel(); digitalTimeout = nil
        resumeMac = nil
        connectionStatus = "Choose a Mac to connect"
    }

    func forget(_ mac: RemoteMac) {
        if selectedMac?.id == mac.id { disconnect() }
        equalizers = equalizers.filter { $0.key.mac != mac.id }
        do { try RemotePairing.forget(account: mac.account) }
        catch { problem = error.localizedDescription }
    }

    func downloadSatellites() {
        guard connected, satelliteSupported, !satelliteDownloading else { return }
        satelliteDownloading = true
        satelliteTransfer = SatelliteTransfer(id: UUID())
        satelliteStore.message = "Downloading satellite catalog, radio profiles and saved passes from the Mac…"
        requestNextSatelliteChunk()
    }

    private func requestNextSatelliteChunk() {
        guard let transfer = satelliteTransfer else { return }
        connection?.send(.satelliteCatalogRequest(id: transfer.id, index: transfer.nextIndex))
        satelliteTimeout?.cancel()
        satelliteTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled, let self else { return }
            satelliteTransfer = nil; satelliteDownloading = false
            satelliteStore.message = "Satellite download timed out. Existing offline passes are unchanged."
        }
    }

    func selectKenwoodListeningBand(_ band: Int) {
        guard connected, kenwoodListeningSupported, radio?.dstarAudio == nil, radio?.running == false, radio?.canControl == true, (0...1).contains(band) else { return }
        resetSongIdentification(sendClose: true)
        setListening(false); resetPlayback()
        connection?.send(.selectKenwoodListeningBand(band))
    }
    func startKenwoodListening() {
        guard connected, kenwoodListeningSupported, radio?.listeningBand != nil,
              radio?.running == false, radio?.canControl == true else { return }
        connection?.send(.startKenwoodListening)
    }
    func tune(frequency: UInt32, mode: String) {
        guard connected, radio?.canControl == true, radio?.dstarAudio == nil else { return }
        resetSongIdentification(sendClose: true)
        resetPlayback()
        connection?.send(.tune(frequency: frequency, mode: mode))
    }

    func selectReceiver(_ id: String) {
        guard connected, receiverSelectionSupported, radio?.receivers?.contains(where: { $0.id == id && $0.available }) == true,
              radio?.selectedReceiverID != id else { return }
        resetSongIdentification(sendClose: true)
        setListening(false); spectrum.clear(); resetPlayback()
        connection?.send(.selectReceiver(id))
    }

    func stopRadio() {
        guard connected, radio?.canControl == true, radio?.dstarAudio == nil else { return }
        resetSongIdentification(sendClose: true)
        setListening(false)
        connection?.send(.stop)
    }

    func setListening(_ value: Bool) {
        if value {
            guard connected, radio?.running == true, radio?.canControl == true else { return }
            #if os(iOS)
            if !listening { sstv.stop("Live Audio started. Restart to decode the Mac stream.") }
            #endif
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .default)
                try session.setActive(true)
                listening = true
                playback.setActive(true, equalizer: playbackEqualizer.controls)
                connection?.send(.listen(true))
            } catch { problem = "Couldn’t start iPhone audio. \(error.localizedDescription)" }
        } else {
            let wasListening = listening
            if wasListening {
                #if os(iOS)
                sstv.stop("Live Audio stopped.")
                #endif
                connection?.send(.listen(false))
            }
            listening = false
            playback.setActive(false)
            audioDiagnostics = ""
            resetPlayback()
            // Idle Mac status updates also call setListening(false). They must
            // not deactivate a separate microphone capture.
            if wasListening {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
            if !foreground && (connected || connecting) {
                // Release silent background sessions after the surrounding
                // status/disconnect callback has finished.
                Task { [weak self] in
                    guard let self, !foreground, !listening, connected || connecting else { return }
                    suspend()
                }
            }
        }
        refreshLiveActivity()
    }

    private func refreshLiveActivity() {
        let state = connected && listening ? radio.map {
            RadioActivityState(receiver: $0.receiver, frequency: $0.frequency, mode: $0.mode,
                mac: selectedMac?.name ?? "Skywave Mac", receiving: $0.receiving, dstarAudio: $0.dstarAudio != nil, confirmedAt: lastStatus)
        } : nil
        liveActivity.refresh(state, canStart: foreground, enabled: showLiveActivity)
    }

    private func resetPlayback() { playback.reset() }

    #if os(iOS)
    func liveAudioDiagnostics() -> RemoteAudioDiagnostics? {
        guard listening, foreground, connected else { return RemoteAudioDiagnostics() }
        let session = AVAudioSession.sharedInstance()
        guard var snapshot = playback.liveDiagnostics(outputLatency: session.outputLatency) else { return nil }
        snapshot.volumeIsZero = session.outputVolume == 0
        snapshot.output = session.currentRoute.outputs.first?.portName ?? ""
        return snapshot
    }
    #endif

    // Song discovery observes the selected Mac receiver; it never changes the
    // Live Audio subscription, receiver assignment, or listening volume.
    func openSongIdentification() {
        songIdentificationVisible = true
        watchCurrentSongSource()
    }

    func closeSongIdentification() {
        songIdentificationVisible = false
        resetSongIdentification(sendClose: true)
    }

    func identifySong() {
        songIdentificationVisible = true
        guard let request = currentSongRequest(), let radio,
              radio.running, radio.canControl,
              ["Broadcast FM", "Broadcast AM", "HD Radio / IBOC"].contains(radio.mode) else {
            watchCurrentSongSource()
            return
        }
        guard songIdentification?.phase != .listening else { return }
        songIdentificationTimeout?.cancel()
        songDetailsTimedOutRequestID = nil
        songIdentificationRequest = request
        songIdentification = RemoteSongIdentificationState(id: request.id, receiverID: request.receiverID,
            phase: .listening, message: "Listening to the selected receiver. Your music keeps playing.",
            hasOpenAIKey: songIdentification?.hasOpenAIKey ?? false)
        connection?.send(.identifySong(request))
        startSongTimeout(id: request.id, delay: songRecognitionTimeout, details: false)
    }

    func cancelSongIdentification() {
        guard connected, songIdentificationSupported, let request = songIdentificationRequest else { return }
        connection?.send(.cancelSongIdentification(request.id))
        // Rotate the view token, too: a result already queued before Cancel
        // cannot restore the cancelled match when it reaches the phone.
        watchCurrentSongSource()
    }

    func requestSongDetails() {
        guard connected, foreground, songIdentificationSupported,
              let request = songIdentificationRequest, let state = songIdentification,
              state.id == request.id, state.phase == .matched, state.hasOpenAIKey,
              state.details == nil, !state.detailsLoading,
              songRequestMatchesRadio(request), state.result != nil else { return }
        var next = state
        songDetailsTimedOutRequestID = nil
        next.detailsLoading = true; next.detailsError = nil
        songIdentification = next
        connection?.send(.requestSongDetails(request.id))
        startSongTimeout(id: request.id, delay: songDetailsTimeout, details: true)
    }

    private func currentSongRequest() -> RemoteSongIdentificationRequest? {
        guard connected, foreground, songIdentificationSupported, receiverSelectionSupported,
              let radio, let receiver = radio.selectedReceiverID, receiver.hasPrefix("sdr:") else { return nil }
        let request = RemoteSongIdentificationRequest(receiverID: receiver, frequency: radio.frequency, mode: radio.mode)
        return request.valid ? request : nil
    }

    private func songRequestMatchesRadio(_ request: RemoteSongIdentificationRequest) -> Bool {
        radio?.selectedReceiverID == request.receiverID && radio?.frequency == request.frequency && radio?.mode == request.mode
    }

    private func watchCurrentSongSource() {
        guard songIdentificationVisible else { return }
        let hadRequest = songIdentificationRequest != nil
        songDetailsTimedOutRequestID = nil
        songIdentificationTimeout?.cancel(); songIdentificationTimeout = nil
        songIdentificationRequest = nil
        guard let request = currentSongRequest() else {
            if hadRequest, connected, songIdentificationSupported { connection?.send(.watchSongIdentification(nil)) }
            let reason = !connected ? "Connect to Skywave on your Mac to identify songs."
                : !songIdentificationSupported || !receiverSelectionSupported ? "Update Skywave on the Mac to use Song Identification."
                : "Select an SDR receiver through the Mac for song identification."
            songIdentification = RemoteSongIdentificationState(id: UUID(), receiverID: radio?.selectedReceiverID ?? "mac",
                phase: .unavailable, message: reason)
            return
        }
        songIdentificationRequest = request
        let available = radio?.running == true && radio?.canControl == true
            && ["Broadcast FM", "Broadcast AM", "HD Radio / IBOC"].contains(request.mode)
        songIdentification = RemoteSongIdentificationState(id: request.id, receiverID: request.receiverID,
            phase: available ? .ready : .unavailable,
            message: available ? "Identify the song on this live receiver." : "Start live broadcast FM, AM or HD Radio on this receiver.")
        connection?.send(.watchSongIdentification(request))
    }

    private func resetSongIdentification(sendClose: Bool) {
        if sendClose, songIdentificationRequest != nil, connected, songIdentificationSupported {
            connection?.send(.watchSongIdentification(nil))
        }
        songIdentificationRequest = nil
        songIdentification = nil
        songDetailsTimedOutRequestID = nil
        songIdentificationTimeout?.cancel(); songIdentificationTimeout = nil
    }

    private func startSongTimeout(id: UUID, delay: Duration, details: Bool) {
        songIdentificationTimeout?.cancel()
        songIdentificationTimeout = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            guard let self, songIdentificationRequest?.id == id, var state = songIdentification else { return }
            if details {
                guard state.detailsLoading else { return }
                state.detailsLoading = false
                state.detailsError = "Song details timed out. Try again when the Mac is responding."
                songDetailsTimedOutRequestID = id
            } else {
                guard state.phase == .listening else { return }
                state.phase = .failed
                state.message = "Song identification timed out. Try again when the Mac is responding."
            }
            connection?.send(.cancelSongIdentification(id))
            if !details {
                connection?.send(.watchSongIdentification(nil))
                songIdentificationRequest = nil
            }
            songIdentification = state
            songIdentificationTimeout = nil
        }
    }

    func setSpectrumVisible(_ value: Bool) {
        guard spectrumVisible != value else { return }
        spectrumVisible = value
        if connected, spectrumSupported { connection?.send(.watchSpectrum(value && foreground)) }
        if !value { spectrum.clear() }
    }

    func setDigitalVisible(_ value: Bool, wsprMapOnly: Bool = false) {
        // The Space Weather sheet can cover the Digital tab. Only the tab
        // needs spectrum frames or permits decoder commands.
        let wasWatching = watchingDigital
        if wsprMapOnly { wsprMapVisible = value }
        else { digitalVisible = value }
        if connected, digitalSupported, wasWatching != watchingDigital {
            connection?.send(.watchDigital(watchingDigital && foreground))
        }
        if !value, !wsprMapOnly { digital.signal.clear() }
    }

    func startDigital(receiver: String?, mode: RemoteDigitalMode, frequency: UInt32) {
        guard connected, digitalSupported, digitalVisible, digital.pending == nil else { return }
        let request = RemoteDigitalRequest(id: UUID(), receiverID: receiver, mode: mode, frequency: frequency)
        guard request.valid else { return }
        digital.begin(request.id)
        connection?.send(.startDigital(request))
        startDigitalTimeout()
    }

    func stopDigital() {
        guard connected, digitalSupported, digitalVisible, digital.pending == nil, digital.state?.canControl == true else { return }
        let id = UUID(); digital.begin(id); connection?.send(.stopDigital(id)); startDigitalTimeout()
    }

    private func startDigitalTimeout() {
        digitalTimeout?.cancel()
        digitalTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled else { return }
            self?.digital.timedOut()
        }
    }

    func selectAPRSRelaySource(_ source: RemoteAPRSRelaySource) {
        guard !connected || source != .aprsIS || aprsISViewSupported else {
            problem = "Update Skywave on the Mac to view its APRS-IS feed."
            return
        }
        // A saved Internet choice must not trap a new phone on an older Mac.
        // Returning to Kenwood locally resumes that Mac's legacy radio selection.
        let followsLegacyRadio = connected && !aprsSourceChoiceSupported && aprsRelaySource == .aprsIS && source == .kenwood
        guard !connected || aprsSourceChoiceSupported || followsLegacyRadio else {
            problem = "Update Skywave on the Mac to choose an APRS source from this phone. This Mac follows its own APRS radio selection."
            return
        }
        preferredAPRSRelaySource = source; aprsRelaySource = source
        aprsPreferences.set(source.rawValue, forKey: "remoteAPRSRelaySource")
        aprs.clear(); beaconTimeout?.cancel(); beaconTimeout = nil
        messageTimeout?.cancel(); messageTimeout = nil
        aprsServiceTimeout?.cancel(); aprsServiceTimeout = nil
        if connected, aprsSourceChoiceSupported { connection?.send(.selectAPRSRelaySource(source)) }
    }

    func setAPRSVisible(_ value: Bool) {
        aprsVisible = value
        if connected, aprsSupported { connection?.send(.watchAPRS(value && foreground)) }
        if !value {
            messageTimeout?.cancel(); messageTimeout = nil
            beaconTimeout?.cancel(); beaconTimeout = nil
            aprsServiceTimeout?.cancel(); aprsServiceTimeout = nil; aprs.clear()
        }
    }

    private func updateDisplaySubscriptions() {
        guard connected else { return }
        if spectrumSupported { connection?.send(.watchSpectrum(spectrumVisible && foreground)) }
        if digitalSupported { connection?.send(.watchDigital(watchingDigital && foreground)) }
        if aprsSupported { connection?.send(.watchAPRS(aprsVisible && foreground)) }
        if !foreground {
            spectrum.clear(); digital.signal.clear(); aprs.cancelReview()
            beaconTimeout?.cancel(); beaconTimeout = nil
            messageTimeout?.cancel(); messageTimeout = nil
        }
    }

    func setAPRSService(running: Bool, allowTransmit: Bool) {
        guard aprsRelaySource != .aprsIS, aprs.state?.isInternet != true else { return }
        guard connected, foreground, aprsControlSupported, aprsVisible, aprs.state?.radtel == nil, aprs.state?.origin != "kenwoodBluetooth", !aprs.serviceBusy, !aprs.busy else { return }
        let id = UUID()
        aprs.beginService(id)
        connection?.send(.setAPRSService(id: id, running: running, allowTransmit: allowTransmit))
        aprsServiceTimeout?.cancel()
        aprsServiceTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled else { return }
            self?.aprs.serviceTimedOut()
        }
    }

    func setRadtelAPRSService(_ request: RemoteRadtelServiceRequest) {
        guard aprsRelaySource != .aprsIS, aprs.state?.isInternet != true else { return }
        guard connected, foreground, aprsVisible, radtelAPRSControlSupported, request.valid,
              aprs.state?.radtel != nil, !aprs.serviceBusy,
              (!request.running || (!aprs.busy && !aprs.messageBusy)) else { return }
        aprs.beginService(request.id)
        connection?.send(.setRadtelAPRSService(request))
        aprsServiceTimeout?.cancel()
        aprsServiceTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled else { return }; self?.aprs.serviceTimedOut()
        }
    }

    func prepareBeacon(_ draft: RemoteBeaconDraft) {
        guard aprsRelaySource != .aprsIS, aprs.state?.isInternet != true else { return }
        guard connected, foreground, aprsSupported, aprsVisible, draft.valid, !aprs.busy, !aprs.messageBusy, !aprs.serviceBusy else { return }
        guard draft.radtelContext == aprs.state?.radtel?.context else { return }
        aprs.begin(draft.id)
        connection?.send(.prepareBeacon(draft))
        startBeaconTimeout()
    }

    func sendBeacon() {
        guard aprsRelaySource != .aprsIS, aprs.state?.isInternet != true else { return }
        guard connected, foreground, aprsVisible, let token = aprs.confirm() else { return }
        connection?.send(.sendBeacon(token: token))
        startBeaconTimeout()
    }

    func prepareAPRSMessage(recipient: String, text: String) {
        guard aprsRelaySource != .aprsIS, aprs.state?.isInternet != true else { return }
        if aprs.state?.radtel != nil { prepareRadtelMessage(recipient: recipient, text: text); return }
        guard connected, foreground, aprsVisible, kenwoodMessagesSupported, !aprs.busy, !aprs.messageBusy, !aprs.serviceBusy,
              let state = aprs.state?.kenwoodMessages, state.messageBlocker == nil else { return }
        let draft = RemoteRadtelMessageDraft(id: UUID(), context: state.context, recipient: recipient, text: text)
        guard draft.valid else { return }
        aprs.beginMessage(draft.id); connection?.send(.prepareKenwoodMessage(draft)); startMessageTimeout()
    }
    func sendAPRSMessage() {
        guard aprsRelaySource != .aprsIS, aprs.state?.isInternet != true else { return }
        if aprs.state?.radtel != nil { sendRadtelMessage(); return }
        guard connected, foreground, aprsVisible, kenwoodMessagesSupported, let token = aprs.confirmMessage() else { return }
        connection?.send(.sendKenwoodMessage(token: token)); startMessageTimeout()
    }
    func cancelAPRSMessage(_ id: UUID) {
        guard aprsRelaySource != .aprsIS, aprs.state?.isInternet != true else { return }
        if aprs.state?.radtel != nil { cancelRadtelMessage(id); return }
        guard connected, foreground, aprsVisible, kenwoodMessagesSupported, let state = aprs.state?.kenwoodMessages else { return }
        connection?.send(.cancelKenwoodMessage(context: state.context, id: id))
    }
    func prepareRadtelMessage(recipient: String, text: String) {
        guard aprsRelaySource != .aprsIS, aprs.state?.isInternet != true else { return }
        guard connected, foreground, aprsVisible, radtelAPRSSupported, !aprs.busy, !aprs.messageBusy, !aprs.serviceBusy,
              let state = aprs.state?.radtel, state.messageBlocker == nil else { return }
        let draft = RemoteRadtelMessageDraft(id: UUID(), context: state.context, recipient: recipient, text: text)
        guard draft.valid else { return }
        aprs.beginMessage(draft.id); connection?.send(.prepareRadtelMessage(draft)); startMessageTimeout()
    }
    func sendRadtelMessage() {
        guard aprsRelaySource != .aprsIS, aprs.state?.isInternet != true else { return }
        guard connected, foreground, aprsVisible, radtelAPRSSupported, let token = aprs.confirmMessage() else { return }
        connection?.send(.sendRadtelMessage(token: token)); startMessageTimeout()
    }
    func cancelRadtelMessage(_ id: UUID) {
        guard aprsRelaySource != .aprsIS, aprs.state?.isInternet != true else { return }
        guard connected, foreground, aprsVisible, radtelAPRSSupported, let state = aprs.state?.radtel else { return }
        connection?.send(.cancelRadtelMessage(context: state.context, id: id))
    }
    private func startMessageTimeout() {
        messageTimeout?.cancel()
        messageTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled else { return }; self?.aprs.messageTimedOut()
        }
    }
    private func startBeaconTimeout() {
        beaconTimeout?.cancel()
        beaconTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled else { return }
            self?.aprs.timedOut()
        }
    }

    private func cancelSignalControls() {
        signalControlsTask?.cancel()
        signalControlsTask = nil
        pendingSignalControls = nil
    }

    func setSignalControls(_ value: RemoteSignalControls, updateGain: Bool = false, updateSquelch: Bool = false) {
        guard connected, signalControlsSupported, radio?.canControl == true, value.valid,
              radio?.selectedReceiverID == value.receiverID,
              radio?.mode == value.mode, radio?.frequency == value.frequency,
              let current = radio?.signalControls, current.receiverID == value.receiverID,
              current.mode == value.mode, current.frequency == value.frequency else { return }
        // Apply only the edited section of the view's snapshot. A concurrent Mac
        // change or another slider in the same debounce window may be newer.
        var pending = pendingSignalControls ?? PendingSignalControls(controls: current)
        if updateGain {
            guard let gain = value.gain, current.gain != nil else { return }
            pending.controls.gain?.settings = gain.settings
            pending.gain = true
        }
        if updateSquelch {
            guard let squelch = value.squelch, current.squelch != nil else { return }
            pending.controls.squelch = squelch
            pending.squelch = true
        }
        if !updateGain && !updateSquelch {
            pending.controls.settings = value.settings
            pending.controls.channelBandwidth = value.channelBandwidth
            pending.filters = true
        }
        pendingSignalControls = pending
        signalControlsDeadline = Date().addingTimeInterval(3)
        radio?.signalControls = pending.controls
        signalControlsTask?.cancel()
        signalControlsTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled, let self, let pending = pendingSignalControls, radio?.canControl == true,
                  pending.controls.receiverID == radio?.selectedReceiverID,
                  pending.controls.mode == radio?.mode, pending.controls.frequency == radio?.frequency else { return }
            var command = pending.controls
            if !pending.gain { command.gain = nil }
            if !pending.squelch { command.squelch = nil }
            connection?.send(.setSignalControls(command))
        }
    }

    private func receive(_ message: RemoteMessage) {
        switch message {
        case .hello(let version, _, let capabilities):
            guard !connected, version == SkywaveRemote.version else {
                connection?.close("Update Skywave on both devices to compatible versions."); return
            }
            connected = true; connecting = false; lastStatus = Date()
            spectrumSupported = capabilities?.contains(SkywaveRemote.spectrumCapability) == true
            aprsSupported = capabilities?.contains(SkywaveRemote.aprsCapability) == true
            aprsSourceChoiceSupported = capabilities?.contains(SkywaveRemote.aprsSourceChoiceCapability) == true
            aprsISViewSupported = aprsSupported && aprsSourceChoiceSupported
                && capabilities?.contains(SkywaveRemote.aprsISViewCapability) == true
            kenwoodMessagesSupported = capabilities?.contains(SkywaveRemote.kenwoodMessagesCapability) == true
            radtelAPRSControlSupported = capabilities?.contains(SkywaveRemote.radtelAPRSControlCapability) == true
            radtelAPRSSupported = capabilities?.contains(SkywaveRemote.radtelAPRSCapability) == true
            aprsControlSupported = capabilities?.contains(SkywaveRemote.aprsControlCapability) == true
            digitalSupported = capabilities?.contains(SkywaveRemote.digitalCapability) == true
            satelliteSupported = capabilities?.contains(SkywaveRemote.satelliteCapability) == true
            kenwoodListeningSupported = capabilities?.contains(SkywaveRemote.kenwoodListeningCapability) == true
            dstarListeningSupported = capabilities?.contains(SkywaveRemote.dstarListeningCapability) == true
            signalControlsSupported = capabilities?.contains(SkywaveRemote.signalControlsCapability) == true
            receiverSelectionSupported = capabilities?.contains(SkywaveRemote.receiverCapability) == true
            songIdentificationSupported = capabilities?.contains(SkywaveRemote.songIdentificationCapability) == true
            if aprsSourceChoiceSupported {
                aprsRelaySource = preferredAPRSRelaySource
                if preferredAPRSRelaySource != .aprsIS || aprsISViewSupported {
                    connection?.send(.selectAPRSRelaySource(preferredAPRSRelaySource))
                }
            }
            updateDisplaySubscriptions()
            connectionStatus = "Connected to \(selectedMac?.name ?? "Skywave")"
            if let key = pendingKey, let mac = selectedMac {
                do { try RemotePairing.save(key, account: mac.account) }
                catch { problem = "Connected, but the pairing key could not be saved. \(error.localizedDescription)" }
            }
            pendingKey = nil
        case .status(var next):
            guard connected else { connection?.close("The Mac did not complete pairing."); return }
            guard next.pinFilter?.valid ?? true,
                  next.pinFilter.map({ $0.compatible == next.pinCount }) ?? true else {
                connection?.close("Invalid pinned station filter."); return
            }
            if let receivers = next.receivers {
                guard receivers.count <= 40, Set(receivers.map(\.id)).count == receivers.count,
                      next.selectedReceiverID.map({ selected in selected.utf8.count <= 512 && receivers.contains { $0.id == selected } }) ?? true,
                      receivers.allSatisfy({ $0.id.utf8.count <= 512 && $0.name.utf8.count <= 320 && $0.detail.utf8.count <= 800 && $0.kind.utf8.count <= 40 }) else {
                    connection?.close("Invalid receiver list."); return
                }
            }
            guard RemoteKenwoodBandStatus.validRows(next.kenwoodBands), next.packetConnection?.valid ?? true, next.listeningBand.map({ (0...1).contains($0) }) ?? true else {
                connection?.close("Invalid Kenwood band status."); return
            }
            guard next.dstarAudio?.valid ?? true,
                  next.dstarAudio == nil || (dstarListeningSupported && next.modes.isEmpty && next.pins.isEmpty && next.listeningBand == nil && next.packetConnection == nil) else {
                connection?.close("Invalid D-STAR audio status."); return
            }
            guard next.signalControls?.valid ?? true else { connection?.close("Invalid signal controls."); return }
            if var pending = pendingSignalControls {
                if var controls = next.signalControls, next.canControl,
                   controls.receiverID == pending.controls.receiverID, controls.mode == pending.controls.mode,
                   controls.frequency == pending.controls.frequency,
                   !pending.gain || controls.gain != nil, !pending.squelch || controls.squelch != nil,
                   Date() < signalControlsDeadline {
                    // Retain only unacknowledged edits over the latest Mac status.
                    pending.filters = pending.filters && (controls.settings != pending.controls.settings
                        || controls.channelBandwidth != pending.controls.channelBandwidth)
                    pending.gain = pending.gain && controls.gain?.settings != pending.controls.gain?.settings
                    pending.squelch = pending.squelch && controls.squelch != pending.controls.squelch
                    if pending.filters {
                        controls.settings = pending.controls.settings
                        controls.channelBandwidth = pending.controls.channelBandwidth
                    }
                    if pending.gain { controls.gain = pending.controls.gain }
                    if pending.squelch { controls.squelch = pending.controls.squelch }
                    pending.controls = controls
                    pendingSignalControls = pending.filters || pending.gain || pending.squelch ? pending : nil
                    next.signalControls = controls
                } else {
                    cancelSignalControls()
                }
            }
            lastStatus = Date()
            if radio?.selectedReceiverID != next.selectedReceiverID || radio?.dstarAudio?.sessionID != next.dstarAudio?.sessionID {
                setListening(false); spectrum.clear(); resetPlayback()
            } else if radio?.frequency != next.frequency || radio?.mode != next.mode || radio?.listeningBand != next.listeningBand { resetPlayback() }
            let previous = radio
            radio = next
            if songIdentificationVisible,
               previous?.selectedReceiverID != next.selectedReceiverID || previous?.frequency != next.frequency
                || previous?.mode != next.mode || previous?.running != next.running || previous?.canControl != next.canControl {
                watchCurrentSongSource()
            }
            if listening { audioDiagnostics = playback.diagnostics() }
            if !next.running || !next.canControl { setListening(false) }
            if !next.receiving || !next.canControl { spectrum.clear() }
            refreshLiveActivity()
        case .songIdentification(let state):
            guard connected, foreground, songIdentificationSupported, songIdentificationVisible,
                  let request = songIdentificationRequest, state.id == request.id else { return }
            guard state.valid else { connection?.close("Invalid song identification state."); return }
            guard state.receiverID == request.receiverID, songRequestMatchesRadio(request) else { return }
            if let result = state.result {
                guard state.receiverID == "sdr:\(result.source.receiverID)",
                      result.source.frequency == request.frequency, result.source.mode == request.mode else { return }
            }
            if songDetailsTimedOutRequestID == state.id, state.phase == .matched,
               state.details == nil, state.detailsError == nil { return }
            songDetailsTimedOutRequestID = nil
            songIdentification = state
            if state.phase != .listening && !state.detailsLoading {
                songIdentificationTimeout?.cancel(); songIdentificationTimeout = nil
            }
        case .audio(let chunk):
            if connected && listening { playback.receive(chunk) }
        case .spectrum(let frame):
            guard connected, foreground, spectrumVisible, spectrumSupported else { return }
            if let frame, !frame.valid { connection?.close("Invalid spectrum frame."); return }
            lastSpectrum = Date()
            spectrum.accept(frame)
        case .digital(let state):
            guard connected, foreground, digitalSupported, watchingDigital else { return }
            guard state.valid else { connection?.close("Invalid Digital Modes state."); return }
            digital.accept(state)
        case .digitalSpectrum(let frame):
            guard connected, foreground, digitalSupported, digitalVisible else { return }
            guard let frame else { digital.signal.clear(); return }
            guard frame.valid else { connection?.close("Invalid Digital Modes spectrum."); return }
            guard frame.sessionID == digital.state?.sessionID, digital.state?.receiving == true else { return }
            lastDigitalFrame = Date(); digital.signal.accept(frame)
        case .digitalResult(let result):
            guard connected, digitalSupported else { return }
            guard result.message.utf8.count <= 2048 else { connection?.close("Invalid Digital Modes command result."); return }
            digital.accept(result)
            if digital.pending == nil { digitalTimeout?.cancel(); digitalTimeout = nil }
        case .satelliteCatalogChunk(let chunk):
            guard connected, satelliteSupported, var transfer = satelliteTransfer else { return }
            do {
                try transfer.accept(chunk)
                satelliteStore.message = transfer.progress
                satelliteTransfer = transfer
                if transfer.complete {
                    satelliteTimeout?.cancel(); satelliteTimeout = nil
                    try satelliteStore.merge(records: transfer.records, profiles: transfer.profiles, saved: transfer.saved, locations: transfer.locations)
                    satelliteTransfer = nil; satelliteDownloading = false
                } else { requestNextSatelliteChunk() }
            } catch {
                satelliteTimeout?.cancel(); satelliteTimeout = nil
                satelliteTransfer = nil; satelliteDownloading = false
                satelliteStore.message = error.localizedDescription
            }
        case .failure(let reason):
            cancelSignalControls()
            problem = reason
        case .aprs(let state):
            guard connected, foreground, aprsVisible, aprsSupported else { return }
            guard state.valid, state.radtel == nil || radtelAPRSSupported, !state.isInternet || aprsISViewSupported else { connection?.close("Invalid APRS snapshot."); return }
            guard aprsRelaySource != .aprsIS || aprsISViewSupported else { return }
            let source: RemoteAPRSRelaySource = state.isInternet ? .aprsIS : state.origin == "radtel" ? .radtel : .kenwood
            if aprsSourceChoiceSupported, source != aprsRelaySource { return } // queued snapshot from the previous choice
            if !aprsSourceChoiceSupported { aprsRelaySource = source }
            aprs.accept(state)
        case .beaconPreview(let preview):
            guard connected, aprsVisible, aprsSupported else { return }
            guard preview.valid else { connection?.close("Invalid beacon preview."); return }
            if aprs.accept(preview) { beaconTimeout?.cancel(); beaconTimeout = nil }
        case .beaconResult(let result):
            guard connected, aprsSupported else { return }
            guard result.message.utf8.count <= 2048 else { connection?.close("Invalid beacon result."); return }
            if aprs.accept(result) { beaconTimeout?.cancel(); beaconTimeout = nil }
        case .kenwoodMessagePreview(let preview):
            guard connected, foreground, aprsVisible, kenwoodMessagesSupported, aprs.state?.radtel == nil else { return }
            guard preview.valid else { connection?.close("Invalid message preview."); return }
            if aprs.acceptMessagePreview(preview) { messageTimeout?.cancel(); messageTimeout = nil }
        case .kenwoodMessageResult(let result):
            guard connected, kenwoodMessagesSupported, aprs.state?.radtel == nil else { return }
            guard result.message.utf8.count <= 2048 else { connection?.close("Invalid message result."); return }
            if aprs.acceptMessageResult(result) { messageTimeout?.cancel(); messageTimeout = nil }
        case .radtelMessagePreview(let preview):
            guard connected, foreground, aprsVisible, radtelAPRSSupported, aprs.state?.radtel != nil else { return }
            guard preview.valid else { connection?.close("Invalid message preview."); return }
            if aprs.acceptMessagePreview(preview) { messageTimeout?.cancel(); messageTimeout = nil }
        case .radtelMessageResult(let result):
            guard connected, radtelAPRSSupported else { return }
            guard result.message.utf8.count <= 2048 else { connection?.close("Invalid message result."); return }
            if aprs.acceptMessageResult(result) { messageTimeout?.cancel(); messageTimeout = nil }
        case .aprsServiceResult(let result):
            guard connected, aprsControlSupported || radtelAPRSControlSupported else { return }
            guard result.message.utf8.count <= 2048 else { connection?.close("Invalid service result."); return }
            if aprs.acceptServiceResult(result) { aprsServiceTimeout?.cancel(); aprsServiceTimeout = nil }
        default: connection?.close("Unexpected message from the Mac.")
        }
    }
}
