import Combine
import Foundation
import Network

@MainActor
final class IPhoneRemoteServer: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var status = "Remote access is off"
    @Published private(set) var pairingKey = ""
    @Published private(set) var connectedPhones: [ConnectedPhone] = []
    private let session: RadioSession
    private var listener: NWListener?
    private var timer: Task<Void, Never>?
    private var spectrumTimer: Task<Void, Never>?
    private var peers: [UUID: Peer] = [:]
    private let kenwoodMessages: KenwoodRemoteMessages
    private let radtelRelay: RadtelRemoteAPRS
    private let receivers: IPhoneReceiverRouter
    private let songIdentification: RemoteSongIdentificationService
    private let keyAccount = "mac-listener"
    private static let modes = ReceiverMode.allCases.filter { $0 != .adsb && $0 != .ais }

    struct ConnectedPhone: Identifiable, Equatable {
        let id: UUID
        let name: String
        let bytesPerSecond: Double
        var throughputLabel: String { RemoteThroughput.label(bytesPerSecond) }
    }

    private struct Peer {
        let connection: RemoteConnection
        var name: String?
        var listening = false
        var stereoPCMCapable = false
        var digitalCapable = false
        var watchingDigital = false
        var lastDigitalState: RemoteDigitalState?
        var lastDigitalFrame: Date?
        var aircraftCapable = false
        var watchingAircraft = false
        var lastAircraftState: RemoteAircraftState?
        var kenwoodListeningCapable = false
        var dstarListeningCapable = false
        var dstarSessionID: UUID?
        var listeningBand = KenwoodBand.b
        var signalControlsCapable = false
        var receiverCapable = false
        var receiverKey: String?
        var songIdentificationCapable = false
        var lastSongIdentificationState: RemoteSongIdentificationState?
        var throughput = RemoteThroughput()
        var watchingSpectrum = false
        var spectrumCapable = false
        var aprsCapable = false
        var aprsControlCapable = false
        var kenwoodMessagesCapable = false
        var radtelAPRSCapable = false
        var radtelAPRSControlCapable = false
        var aprsSourceChoiceCapable = false
        var aprsISViewCapable = false
        var aprsISReceiveCapable = false
        var aprsRelaySource: RemoteAPRSRelaySource?
        var watchingAPRS = false
        var lastAPRSRevision: Int?
        var lastAPRSOrigin: String?
        var lastAPRSContext: UUID?
        var lastAPRSAt = Date.distantPast
        var lastSpectrumSequence: Int?
        var lastMessage = Date()
        var commandWindow = Date()
        var commandCount = 0
        var satelliteCapable = false
        var satelliteLocationsCapable = false
        var satelliteTransfer: [SatelliteCatalogChunk]?
        var nextSatelliteChunk = 0
    }

    init(session: RadioSession, radtelRelay: RadtelRemoteAPRS? = nil) {
        self.kenwoodMessages = KenwoodRemoteMessages(usb: session.kenwoodRemoteAPRS, bluetooth: session.kenwoodBluetoothAPRS)
        self.session = session
        let receivers = IPhoneReceiverRouter(session: session)
        self.receivers = receivers
        self.songIdentification = RemoteSongIdentificationService(target: { [weak receivers] key in
            receivers?.songIdentificationTarget(key) ?? SongListeningTarget(unavailableReason: "The receiver is unavailable.")
        })
        self.radtelRelay = radtelRelay ?? RadtelRemoteAPRS()
        self.kenwoodMessages.allows = { [weak self] owner in
            guard let self, let peer = self.peers[owner] else { return false }
            return peer.kenwoodMessagesCapable && peer.watchingAPRS && self.aprsSource(peer) == .kenwood
        }
        self.radtelRelay.peerSelection = { [weak self] owner in self?.peers[owner]?.aprsRelaySource }
    }

    func setEnabled(_ value: Bool) {
        if value { start() } else { stop() }
    }

    func resetPairing() {
        let restart = enabled
        stop()
        do {
            let key = try RemotePairing.newKey()
            try RemotePairing.save(key, account: keyAccount)
            pairingKey = key
            if restart { start() }
        } catch { status = error.localizedDescription }
    }

    private func start() {
        guard listener == nil else { return }
        do {
            let key = try RemotePairing.load(account: keyAccount) ?? RemotePairing.newKey()
            try RemotePairing.save(key, account: keyAccount)
            let listener = try NWListener(using: RemotePairing.parameters(key: key))
            pairingKey = key
            self.listener = listener
            enabled = true
            status = "Starting local network service…"
            listener.service = NWListener.Service(name: Host.current().localizedName ?? "Skywave Mac", type: SkywaveRemote.serviceType)
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                Task { @MainActor in
                    guard let self, let listener, self.listener === listener else { return }
                    switch state {
                    case .ready: self.status = "Ready for your iPhone on the local network"
                    case .waiting(let error): self.status = "Waiting for local network access. \(error.localizedDescription)"
                    case .failed(let error): self.stop(); self.status = error.localizedDescription
                    default: break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self, weak listener] connection in
                Task { @MainActor in
                    guard let self, let listener, self.listener === listener else { connection.cancel(); return }
                    self.accept(connection)
                }
            }
            listener.start(queue: .main)
            timer = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(500))
                    guard !Task.isCancelled else { break }
                    self?.tick()
                }
            }
            spectrumTimer = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(200))
                    guard !Task.isCancelled else { break }
                    self?.broadcastSpectrum()
                    self?.broadcastDigitalSpectrum()
                }
            }
        } catch { stop(); status = error.localizedDescription }
    }

    func stop() {
        enabled = false
        timer?.cancel(); timer = nil
        spectrumTimer?.cancel(); spectrumTimer = nil
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel(); listener = nil
        let owners = Array(peers.keys)
        let connections = peers.values.map(\.connection)
        peers.removeAll()
        songIdentification.stop()
        receivers.updateAudio([:])
        connections.forEach { $0.close(nil) }
        connectedPhones = []
        session.phoneReceiverAudiences = [:]
        session.kenwoodRemoteAPRS.cancelApprovals()
        for owner in owners {
            kenwoodMessages.forget(owner)
            radtelRelay.forget(owner)
            receivers.release(owner)
            session.digitalReception.forget(owner)
            _ = session.stopRemoteAircraft(owner: owner)
        }
        status = "Remote access is off"
    }

    private func accept(_ connection: NWConnection) {
        guard peers.count < 4 else { connection.cancel(); return }
        let peer = RemoteConnection(connection)
        peers[peer.id] = Peer(connection: peer)
        peer.onMessage = { [weak self, weak peer] message in
            guard let peer else { return }
            self?.receive(message, from: peer.id)
        }
        peer.onClose = { [weak self] _ in
            self?.kenwoodMessages.forget(peer.id)
            self?.radtelRelay.forget(peer.id)
            self?.session.kenwoodRemoteAPRS.forget(peer.id)
            self?.session.digitalReception.forget(peer.id)
            _ = self?.session.stopRemoteAircraft(owner: peer.id)
            self?.songIdentification.forget(peer.id)
            self?.receivers.release(peer.id)
            self?.peers.removeValue(forKey: peer.id)
            self?.updateAudioTap()
        }
        peer.start()
    }

    private func receive(_ message: RemoteMessage, from id: UUID) {
        guard var peer = peers[id] else { return }
        let now = Date()
        if now.timeIntervalSince(peer.commandWindow) > 1 { peer.commandWindow = now; peer.commandCount = 0 }
        // A download is a pull of bounded ordered chunks, not a burst of radio commands.
        // Exempt only the exact expected continuation of an existing frozen snapshot.
        let continuingSatelliteDownload: Bool
        if case .satelliteCatalogRequest(let request, let index) = message {
            continuingSatelliteDownload = peer.satelliteCapable && index > 0 && index == peer.nextSatelliteChunk
                && peer.satelliteTransfer?.first?.requestID == request
        } else { continuingSatelliteDownload = false }
        if !continuingSatelliteDownload { peer.commandCount += 1 }
        guard peer.commandCount <= 40 else { peer.connection.close("Too many remote commands."); return }
        peer.lastMessage = now
        if peer.name == nil {
            guard case .hello(let version, let name, let capabilities) = message, version == SkywaveRemote.version else {
                peer.connection.close("This companion version is incompatible with the Mac."); return
            }
            let label = name.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            peer.name = label.isEmpty ? "iPhone" : String(label.prefix(80))
            peer.digitalCapable = capabilities?.contains(SkywaveRemote.digitalCapability) == true
            peer.stereoPCMCapable = capabilities?.contains(SkywaveRemote.stereoPCMCapability) == true
            peer.aircraftCapable = capabilities?.contains(SkywaveRemote.aircraftCapability) == true
            peer.satelliteCapable = capabilities?.contains(SkywaveRemote.satelliteCapability) == true
            peer.satelliteLocationsCapable = capabilities?.contains(SkywaveRemote.satelliteLocationsCapability) == true
            peer.kenwoodListeningCapable = capabilities?.contains(SkywaveRemote.kenwoodListeningCapability) == true
            peer.dstarListeningCapable = capabilities?.contains(SkywaveRemote.receiverCapability) == true
                && capabilities?.contains(SkywaveRemote.dstarListeningCapability) == true
            peer.signalControlsCapable = capabilities?.contains(SkywaveRemote.signalControlsCapability) == true
            peer.receiverCapable = capabilities?.contains(SkywaveRemote.receiverCapability) == true
            peer.songIdentificationCapable = peer.receiverCapable
                && capabilities?.contains(SkywaveRemote.songIdentificationCapability) == true
            peer.receiverKey = receivers.defaultKey
            peer.spectrumCapable = capabilities?.contains(SkywaveRemote.spectrumCapability) == true
            peer.aprsCapable = capabilities?.contains(SkywaveRemote.aprsCapability) == true
            peer.aprsSourceChoiceCapable = capabilities?.contains(SkywaveRemote.aprsSourceChoiceCapability) == true
            peer.aprsISViewCapable = peer.aprsCapable && peer.aprsSourceChoiceCapable
                && capabilities?.contains(SkywaveRemote.aprsISViewCapability) == true
            peer.aprsISReceiveCapable = peer.aprsISViewCapable
                && capabilities?.contains(SkywaveRemote.aprsISReceiveCapability) == true
            peer.radtelAPRSControlCapable = capabilities?.contains(SkywaveRemote.radtelAPRSControlCapability) == true
            peer.radtelAPRSCapable = capabilities?.contains(SkywaveRemote.radtelAPRSCapability) == true
            peer.kenwoodMessagesCapable = capabilities?.contains(SkywaveRemote.kenwoodMessagesCapability) == true
            peer.aprsControlCapable = capabilities?.contains(SkywaveRemote.aprsControlCapability) == true
            peers[id] = peer
            peer.connection.send(.hello(version: SkywaveRemote.version, name: Host.current().localizedName ?? "Skywave Mac",
                capabilities: [SkywaveRemote.stereoPCMCapability, SkywaveRemote.songIdentificationCapability, SkywaveRemote.signalControlsCapability, SkywaveRemote.spectrumCapability, SkywaveRemote.aprsCapability, SkywaveRemote.aprsControlCapability, SkywaveRemote.kenwoodMessagesCapability, SkywaveRemote.radtelAPRSCapability, SkywaveRemote.radtelAPRSControlCapability, SkywaveRemote.aprsSourceChoiceCapability, SkywaveRemote.aprsISViewCapability, SkywaveRemote.aprsISReceiveCapability, SkywaveRemote.receiverCapability, SkywaveRemote.digitalCapability, SkywaveRemote.kenwoodListeningCapability, SkywaveRemote.dstarListeningCapability, SkywaveRemote.satelliteCapability, SkywaveRemote.satelliteLocationsCapability, SkywaveRemote.aircraftCapability]))
            peer.connection.send(.status(radioStatus(peer)))
            updateAudioTap()
            return
        }
        peers[id] = peer
        switch message {
        case .watchSongIdentification(let request):
            guard peer.songIdentificationCapable else { return }
            guard request?.valid ?? true else { peer.connection.close("Invalid song identification request."); return }
            songIdentification.watch(request, owner: id, selectedKey: peer.receiverKey)
            peers[id]?.lastSongIdentificationState = nil
            broadcastSongIdentification()
        case .identifySong(let request):
            guard peer.songIdentificationCapable else { return }
            guard request.valid else { peer.connection.close("Invalid song identification request."); return }
            songIdentification.identify(request, owner: id, selectedKey: peer.receiverKey)
            broadcastSongIdentification()
        case .cancelSongIdentification(let requestID):
            guard peer.songIdentificationCapable else { return }
            songIdentification.cancel(requestID, owner: id, selectedKey: peer.receiverKey)
            broadcastSongIdentification()
        case .requestSongDetails(let requestID):
            guard peer.songIdentificationCapable else { return }
            songIdentification.requestDetails(requestID, owner: id, selectedKey: peer.receiverKey)
            broadcastSongIdentification()
        case .satelliteCatalogRequest(let request, let index):
            guard peer.satelliteCapable, (0..<2048).contains(index) else { return }
            if index == 0 {
                peers[id]?.satelliteTransfer = SatelliteTransfer.chunks(id: request, library: SatellitePlannerStore.shared.library, includeLocations: peer.satelliteLocationsCapable)
                peers[id]?.nextSatelliteChunk = 0
            }
            guard let chunks = peers[id]?.satelliteTransfer, chunks.indices.contains(index),
                  index == peers[id]?.nextSatelliteChunk, chunks[index].requestID == request else { return }
            peer.connection.send(.satelliteCatalogChunk(chunks[index]))
            peers[id]?.nextSatelliteChunk = index + 1
            if index + 1 == chunks.count { peers[id]?.satelliteTransfer = nil }
        case .ping: break
        case .watchAircraft(let enabled):
            guard peer.aircraftCapable else { return }
            peers[id]?.watchingAircraft = enabled
            peers[id]?.lastAircraftState = nil
            if enabled { broadcastAircraft() }
        case .startAircraft(let request, let receiverID):
            guard peer.aircraftCapable, peer.watchingAircraft else { return }
            guard (1...512).contains(receiverID.utf8.count) else { peer.connection.close("Invalid aircraft receiver."); return }
            do {
                try session.startRemoteAircraft(receiverID: receiverID, owner: id)
                peer.connection.send(.aircraftResult(.init(id: request, success: true, message: "Starting tracking…")))
            } catch {
                peer.connection.send(.aircraftResult(.init(id: request, success: false, message: error.localizedDescription)))
            }
            broadcastAircraft()
        case .stopAircraft(let request):
            guard peer.aircraftCapable, peer.watchingAircraft else { return }
            let stopped = session.stopRemoteAircraft(owner: id)
            peer.connection.send(.aircraftResult(.init(id: request, success: stopped,
                message: stopped ? "Stopping tracking…" : "Stop tracking on the device that started it.")))
            broadcastAircraft()
        case .watchDigital(let enabled):
            guard peer.digitalCapable else { return }
            peers[id]?.watchingDigital = enabled
            peers[id]?.lastDigitalState = nil; peers[id]?.lastDigitalFrame = nil
            broadcastDigital()
        case .startDigital(let request):
            guard peer.digitalCapable, peer.watchingDigital else { return }
            do {
                try session.digitalReception.startRemote(request, owner: id)
                peer.connection.send(.digitalResult(.init(id: request.id, success: true, message: "Digital reception started.")))
            } catch {
                peer.connection.send(.digitalResult(.init(id: request.id, success: false, message: error.localizedDescription)))
            }
            broadcastDigital()
        case .stopDigital(let request):
            guard peer.digitalCapable, peer.watchingDigital else { return }
            let allowed = session.digitalReception.canControl(id)
            if allowed { session.digitalReception.stop() }
            peer.connection.send(.digitalResult(.init(id: request, success: allowed,
                message: allowed ? "Digital reception stopped." : "This session was started on the Mac or another phone. Stop it there.")))
            broadcastDigital()
        case .listen(let enabled):
            if enabled {
                guard !receivers.isDStar(peer.receiverKey) || peer.dstarListeningCapable else { return }
                do { try receivers.listen(peer.receiverKey, owner: id) }
                catch { peer.connection.send(.failure(error.localizedDescription)); return }
            }
            peers[id]?.listening = enabled
            peers[id]?.dstarSessionID = enabled ? receivers.dstarStatus(peer.receiverKey)?.sessionID : nil
            updateAudioTap()
        case .setSignalControls(let request):
            guard peer.signalControlsCapable else { return }
            do { try receivers.setSignalControls(request, key: peer.receiverKey) }
            catch { peer.connection.send(.failure(error.localizedDescription)) }
            broadcastStatus()
        case .selectReceiver(let key):
            guard peer.receiverCapable, key.utf8.count <= 512 else { return }
            guard !receivers.isDStar(key) || peer.dstarListeningCapable else {
                peer.connection.send(.failure("Update the iPhone app to listen to D-STAR.")); return
            }
            if let issue = receivers.issue(key) { peer.connection.send(.failure(issue)); return }
            if peer.receiverKey != key {
                songIdentification.watch(nil, owner: id, selectedKey: peer.receiverKey)
                peers[id]?.lastSongIdentificationState = nil
                receivers.release(id)
                peers[id]?.receiverKey = key
                peers[id]?.listening = false
                peers[id]?.dstarSessionID = nil
                peers[id]?.lastSpectrumSequence = nil
                peers[id]?.throughput = RemoteThroughput()
                if peer.spectrumCapable { peer.connection.send(.spectrum(nil)) }
                updateAudioTap()
            }
            broadcastStatus()
        case .watchSpectrum(let enabled):
            guard peer.spectrumCapable else { return }
            peers[id]?.watchingSpectrum = enabled
            peers[id]?.lastSpectrumSequence = nil
            broadcastSpectrum()
        case .selectAPRSRelaySource(let source):
            guard peer.aprsSourceChoiceCapable, peer.aprsCapable,
                  source != .radtel || peer.radtelAPRSCapable, source != .aprsIS || peer.aprsISViewCapable else { return }
            // Model selection changes only this phone's view. Stop/review
            // cleanup is peer-owned and does not stop either physical radio.
            session.kenwoodRemoteAPRS.forget(id); kenwoodMessages.forget(id); radtelRelay.forget(id)
            peers[id]?.aprsRelaySource = source
            peers[id]?.lastAPRSRevision = nil
            broadcastAPRS()
        case .watchAPRS(let enabled):
            guard peer.aprsCapable else { return }
            peers[id]?.watchingAPRS = enabled
            peers[id]?.lastAPRSRevision = nil
            if !enabled { session.kenwoodRemoteAPRS.forget(id); kenwoodMessages.forget(id); radtelRelay.forget(id) }
            broadcastAPRS()
        case .prepareBeacon(let draft):
            guard peer.aprsCapable, peer.watchingAPRS else { return }
            do {
                guard aprsSource(peer) != .aprsIS else { throw APRSOperationError.invalid("APRS-IS is receive only. Select a radio to review an RF beacon.") }
                if aprsSource(peer) == .radtel || draft.radtelContext != nil {
                    guard peer.radtelAPRSCapable else { throw APRSOperationError.invalid("Update the phone app for Radtel Through Mac.") }
                    peer.connection.send(.beaconPreview(try radtelRelay.prepareBeacon(draft, owner: id)))
                } else {
                    guard session.remoteAPRSSnapshot().origin != "kenwoodBluetooth" else { throw APRSOperationError.invalid("Transmit from the Mac for Kenwood Bluetooth.") }
                    peer.connection.send(.beaconPreview(try session.kenwoodRemoteAPRS.prepare(draft, owner: id)))
                }
            }
            catch { peer.connection.send(.beaconResult(RemoteBeaconResult(id: draft.id, message: error.localizedDescription))) }
        case .setRadtelAPRSService(let request):
            guard peer.radtelAPRSControlCapable, peer.radtelAPRSCapable, peer.watchingAPRS else { return }
            let result: String
            do {
                guard aprsSource(peer) == .radtel else { throw APRSOperationError.invalid("Select Radtel before changing its APRS connection.") }
                result = try radtelRelay.setRunning(request, owner: id)
            }
            catch { result = error.localizedDescription }
            peer.connection.send(.aprsServiceResult(.init(id: request.id, message: result)))
            broadcastAPRS()
        case .startAPRSISReceive(let request):
            guard peer.aprsISReceiveCapable else { return }
            let result: String
            if peer.watchingAPRS, aprsSource(peer) == .aprsIS {
                result = session.aprsIS.startRemoteReceive()
            } else {
                result = "Select APRS-IS before starting reception."
            }
            peer.connection.send(.aprsServiceResult(.init(id: request, message: result)))
            broadcastAPRS()
        case .setAPRSService(let request, let running, let allowTransmit):
            guard peer.aprsControlCapable, peer.watchingAPRS else { return }
            let result: String
            do {
                guard aprsSource(peer) == .kenwood, session.remoteAPRSSnapshot().origin != "kenwoodBluetooth" else {
                    throw APRSOperationError.invalid("Connect, stop and change transmit permissions on the Mac for this radio.")
                }
                result = try session.kenwoodRemoteAPRS.setRemoteRunning(running, allowTransmit: allowTransmit)
            }
            catch { result = error.localizedDescription }
            peer.connection.send(.aprsServiceResult(RemoteBeaconResult(id: request, message: result)))
            broadcastAPRS()
        case .sendBeacon(let token):
            guard peer.aprsCapable, peer.watchingAPRS else { return }
            Task { [weak self, weak connection = peer.connection] in
                guard let self, let connection, let current = peers[id], current.connection === connection else { return }
                let result: RemoteBeaconResult
                if aprsSource(current) == .aprsIS {
                    result = .init(id: token, message: "APRS-IS is receive only. No radio transmission was submitted.")
                } else if aprsSource(current) == .radtel, current.radtelAPRSCapable {
                    result = await radtelRelay.sendBeacon(token, owner: id)
                } else if session.remoteAPRSSnapshot().origin == "kenwoodBluetooth" || aprsSource(current) == .radtel {
                    session.kenwoodRemoteAPRS.forget(id)
                    result = .init(id: token, message: "Radio changed. Review a new beacon on the current connection.")
                } else { result = await session.kenwoodRemoteAPRS.send(token: token, owner: id) }
                if peers[id]?.connection === connection { connection.send(.beaconResult(result)) }
                broadcastAPRS()
            }
        case .prepareKenwoodMessage(let draft):
            guard peer.kenwoodMessagesCapable, peer.watchingAPRS, aprsSource(peer) == .kenwood else { return }
            do { peer.connection.send(.kenwoodMessagePreview(try kenwoodMessages.prepare(draft, owner: id))) }
            catch { peer.connection.send(.kenwoodMessageResult(.init(id: draft.id, message: error.localizedDescription))) }
        case .sendKenwoodMessage(let token):
            guard peer.kenwoodMessagesCapable, peer.watchingAPRS, aprsSource(peer) == .kenwood else { return }
            peer.connection.send(.kenwoodMessageResult(kenwoodMessages.send(token, owner: id)))
            broadcastAPRS()
        case .cancelKenwoodMessage(let context, let messageID):
            guard peer.kenwoodMessagesCapable, peer.watchingAPRS, aprsSource(peer) == .kenwood else { return }
            kenwoodMessages.cancel(context: context, id: messageID, owner: id)
            broadcastAPRS()
        case .prepareRadtelMessage(let draft):
            guard peer.radtelAPRSCapable, peer.watchingAPRS, aprsSource(peer) == .radtel else { return }
            do { peer.connection.send(.radtelMessagePreview(try radtelRelay.prepareMessage(draft, owner: id))) }
            catch { peer.connection.send(.radtelMessageResult(.init(id: draft.id, message: error.localizedDescription))) }
        case .sendRadtelMessage(let token):
            guard peer.radtelAPRSCapable, peer.watchingAPRS, aprsSource(peer) == .radtel else { return }
            peer.connection.send(.radtelMessageResult(radtelRelay.sendMessage(token, owner: id)))
            broadcastAPRS()
        case .cancelRadtelMessage(let context, let messageID):
            guard peer.radtelAPRSCapable, peer.watchingAPRS, aprsSource(peer) == .radtel else { return }
            radtelRelay.cancelMessage(context: context, id: messageID, owner: id)
            broadcastAPRS()
        case .selectKenwoodListeningBand(let raw):
            guard peer.kenwoodListeningCapable, receivers.isKenwood(peer.receiverKey), let band = KenwoodBand(rawValue: raw) else {
                peer.connection.send(.failure("Choose a supported Kenwood listening band.")); return
            }
            guard !receivers.snapshot(peer.receiverKey).running, receivers.issue(peer.receiverKey) == nil else {
                peer.connection.send(.failure("Stop the Kenwood session before changing its listening band.")); return
            }
            peers[id]?.listeningBand = band
            broadcastStatus()
        case .startKenwoodListening:
            guard peer.kenwoodListeningCapable, receivers.isKenwood(peer.receiverKey) else { return }
            Task { [weak self, weak connection = peer.connection] in
                guard let self, let connection, peers[id]?.connection === connection,
                      peers[id]?.receiverKey == peer.receiverKey, peers[id]?.listeningBand == peer.listeningBand else { return }
                do { try await receivers.tune(peer.receiverKey, owner: id, frequency: 144_390_000, mode: "FM", band: peer.listeningBand, useCurrentTuning: true) }
                catch { connection.send(.failure(error.localizedDescription)) }
                broadcastStatus(); updateAudioTap()
            }
        case .tune(let frequency, let rawMode):
            Task { [weak self, weak connection = peer.connection] in
                guard let self, let connection, peers[id]?.receiverKey == peer.receiverKey,
                      peers[id]?.connection === connection, peers[id]?.listeningBand == peer.listeningBand else { return }
                do { try await receivers.tune(peer.receiverKey, owner: id, frequency: frequency, mode: rawMode, band: peer.listeningBand) }
                catch { connection.send(.failure(error.localizedDescription)) }
                broadcastStatus(); updateAudioTap()
            }
        case .stop:
            guard !receivers.isDStar(peer.receiverKey) else {
                peer.connection.send(.failure("Turn Live Audio off to pause this phone. Stop D-STAR listening on the Mac to end the shared session.")); return
            }
            if let issue = receivers.issue(peer.receiverKey) { peer.connection.send(.failure(issue)); return }
            receivers.stop(peer.receiverKey)
            broadcastStatus()
        default: peer.connection.close("Unexpected remote message.")
        }
    }

    private func radioStatus(_ peer: Peer) -> RemoteRadioStatus {
        let key = peer.receiverKey
        let snapshot = receivers.snapshot(key)
        let band = receivers.listeningBand(key) ?? peer.listeningBand
        let settings = receivers.settings(key, band: band)
        let range = receivers.range(key, band: band)
        let modes = receivers.modes(key, band: band)
        let pins = receivers.compatiblePins(session.pinnedStations, for: key, band: band)
        let issue = receivers.issue(key) ?? (!peer.kenwoodListeningCapable && receivers.listeningBand(key) == .a ? "This Kenwood is listening on Band A. Update the iPhone app to control it." : nil)
        let dstar = peer.dstarListeningCapable ? receivers.dstarStatus(key) : nil
        var choices = receivers.choices(includeDStar: peer.dstarListeningCapable)
        if let key, !choices.contains(where: { $0.id == key }) {
            if choices.count >= 40 { choices.removeLast() }
            choices.append(RemoteReceiverChoice(id: key, name: "Disconnected receiver", kind: "unavailable", available: false,
                detail: "Reconnect this receiver or choose another one."))
        }
        let choice = choices.first { $0.id == key }
        return RemoteRadioStatus(receiver: choice?.name ?? "Receiver unavailable",
            detail: String((issue ?? snapshot.status).prefix(512)), running: snapshot.running,
            receiving: dstar.map { $0.phase == .listening } ?? (snapshot.receiving && snapshot.tunedFrequency == settings.frequency),
            canControl: issue == nil, frequency: settings.frequency, mode: settings.mode,
            minimumFrequency: range.lowerBound, maximumFrequency: range.upperBound,
            step: ReceiverMode(rawValue: settings.mode).map { session.deskStep(for: $0) } ?? 5_000,
            modes: modes, profile: String((session.activeProfile?.name ?? "My Pins").prefix(160)),
            pinCount: pins.count, pins: Array(pins.prefix(200)), receivers: peer.receiverCapable ? choices : nil, selectedReceiverID: peer.receiverCapable ? key : nil,
            kenwoodBands: receivers.kenwoodBands(key), packetConnection: receivers.packetConnection(key),
            listeningBand: receivers.isKenwood(key) && receivers.packetConnection(key) == nil
                && (issue == nil || receivers.listeningBand(key) != nil) ? band.rawValue : nil,
            pinFilter: RemotePinFilter(total: session.pinnedStations.count, compatible: pins.count,
                context: receivers.isKenwood(key) ? "Kenwood \(band.label) (frequency and mode)" : choice?.name ?? "this receiver"),
            signalControls: peer.signalControlsCapable ? receivers.signalControls(key) : nil,
            dstarAudio: dstar)
    }

    private func tick() {
        receivers.releaseStoppedSDRs()
        for id in Array(peers.keys) where peers[id]?.receiverKey == nil { peers[id]?.receiverKey = receivers.defaultKey }
        for peer in Array(peers.values) where Date().timeIntervalSince(peer.lastMessage) > (peer.name == nil ? 10 : 15) {
            peer.connection.close("The iPhone stopped responding.")
        }
        broadcastStatus()
        broadcastAPRS()
        broadcastDigital()
        broadcastAircraft()
        broadcastSongIdentification()
        updateAudioTap()
    }

    private func broadcastStatus() {
        guard peers.values.contains(where: { $0.name != nil }) else { return }
        for peer in Array(peers.values) where peer.name != nil { peer.connection.send(.status(radioStatus(peer))) }
    }

    private func broadcastDigital() {
        for (id, peer) in peers where peer.digitalCapable && peer.watchingDigital && peer.name != nil {
            let state = session.digitalReception.remoteState(for: id)
            guard state != peer.lastDigitalState else { continue }
            if peer.connection.send(.digital(state), droppingIfBusy: true) { peers[id]?.lastDigitalState = state }
        }
    }

    private func broadcastAircraft() {
        for (id, peer) in peers where peer.aircraftCapable && peer.watchingAircraft && peer.name != nil {
            let state = session.remoteAircraftState(for: id)
            guard state != peer.lastAircraftState, state.valid else { continue }
            if peer.connection.send(.aircraft(state), droppingIfBusy: true) { peers[id]?.lastAircraftState = state }
        }
    }

    private func broadcastSongIdentification() {
        for (id, peer) in peers where peer.songIdentificationCapable && peer.name != nil {
            guard let state = songIdentification.snapshot(owner: id, selectedKey: peer.receiverKey),
                  state.valid, state != peer.lastSongIdentificationState else { continue }
            if peer.connection.send(.songIdentification(state), droppingIfBusy: true) {
                peers[id]?.lastSongIdentificationState = state
            }
        }
    }

    private func broadcastDigitalSpectrum() {
        guard peers.values.contains(where: { $0.digitalCapable && $0.watchingDigital }) else { return }
        let frame = session.digitalReception.remoteSpectrum()
        for (id, peer) in peers where peer.digitalCapable && peer.watchingDigital && peer.name != nil {
            guard peer.lastDigitalFrame != frame?.end || (frame == nil && peer.lastDigitalFrame != nil) else { continue }
            if peer.connection.send(.digitalSpectrum(frame), droppingIfBusy: true) { peers[id]?.lastDigitalFrame = frame?.end }
        }
    }

    private func updatePhones() {
        let phones = peers.values.compactMap { peer -> ConnectedPhone? in
            guard let name = peer.name else { return nil }
            return ConnectedPhone(id: peer.connection.id, name: name, bytesPerSecond: peer.throughput.bytesPerSecond)
        }.sorted { $0.name == $1.name ? $0.id.uuidString < $1.id.uuidString : $0.name < $1.name }
        if connectedPhones != phones { connectedPhones = phones }
    }

    private func aprsSource(_ peer: Peer) -> RemoteAPRSRelaySource {
        let source = RemoteAPRSRelaySource.resolve(peer.aprsRelaySource, macRadtelSelected: radtelRelay.selected)
        return source == .aprsIS && !peer.aprsISViewCapable ? .kenwood : source
    }

    /// Also used by the no-network integration checks. It returns stopped
    /// snapshots too: model visibility is independent of connection state.
    func aprsSnapshot(source: RemoteAPRSRelaySource?, supportsRadtel: Bool, supportsAPRSIS: Bool = false) -> RemoteAPRSState {
        if source == .aprsIS, supportsAPRSIS { return session.aprsIS.snapshot() }
        if RemoteAPRSRelaySource.resolve(source, macRadtelSelected: radtelRelay.selected) == .radtel, supportsRadtel {
            return radtelRelay.snapshot()
        }
        return kenwoodMessages.snapshot(session.remoteAPRSSnapshot())
    }

    private func broadcastAPRS() {
        let watchers = peers.filter { $0.value.name != nil && $0.value.watchingAPRS }
        guard !watchers.isEmpty else { return }
        radtelRelay.synchronize()
        for (id, peer) in watchers {
            if aprsSource(peer) != .kenwood { session.kenwoodRemoteAPRS.forget(id); kenwoodMessages.forget(id) }
            let snapshot = aprsSnapshot(source: peer.aprsRelaySource, supportsRadtel: peer.radtelAPRSCapable, supportsAPRSIS: peer.aprsISViewCapable)
            guard peer.lastAPRSRevision != snapshot.revision || peer.lastAPRSOrigin != snapshot.origin || peer.lastAPRSContext != snapshot.radtel?.context || Date().timeIntervalSince(peer.lastAPRSAt) > 3 else { continue }
            if peer.connection.send(.aprs(snapshot), droppingIfBusy: true) {
                peers[id]?.lastAPRSRevision = snapshot.revision
                peers[id]?.lastAPRSOrigin = snapshot.origin
                peers[id]?.lastAPRSContext = snapshot.radtel?.context
                peers[id]?.lastAPRSAt = .now
            }
        }
    }

    private func broadcastSpectrum() {
        let watchers = peers.filter { $0.value.name != nil && $0.value.watchingSpectrum }
        guard !watchers.isEmpty else { return }
        for (id, peer) in watchers {
            let snapshot = receivers.snapshot(peer.receiverKey)
            let settings = receivers.settings(peer.receiverKey)
            let available = receivers.device(peer.receiverKey) != nil && receivers.issue(peer.receiverKey) == nil
            && snapshot.receiving && snapshot.tunedFrequency == settings.frequency
            let sequence = available ? snapshot.frame : -1
            guard peer.lastSpectrumSequence != sequence else { continue }
            let bins = snapshot.activitySpectrum.isEmpty ? snapshot.spectrum : snapshot.activitySpectrum
            let span: Double
            switch snapshot.mode {
            case .broadcastFM, .hdRadio: span = Double(snapshot.inputRate)
            case .broadcastAM: span = 300_000
            case .amateurUSB, .amateurLSB, .aviationHF: span = 48_000
            case .shortwaveAM, .cbAM, .amateurAM: span = 100_000
            default: span = 250_000
            }
            let frame = available ? RemoteSpectrumFrame.make(bins: bins, frequency: snapshot.tunedFrequency,
            mode: snapshot.mode.rawValue, sequence: snapshot.frame, sampleRate: snapshot.inputRate,
            offset: snapshot.tunerOffset, span: span) : nil
            if peer.connection.send(.spectrum(frame), droppingIfBusy: true) {
                peers[id]?.lastSpectrumSequence = sequence
            }
        }
    }
    private func updateAudioTap() {
        var recipients: [String: [RemoteConnection]] = [:]
        var stereoPeers: Set<UUID> = []
        var audience: [String: [PhoneReceiverAudience]] = [:]
        for id in Array(peers.keys) {
            guard var peer = peers[id], let name = peer.name else { continue }
            if receivers.isDStar(peer.receiverKey), peer.listening,
               receivers.dstarStatus(peer.receiverKey)?.canListen != true || peer.dstarSessionID != receivers.dstarStatus(peer.receiverKey)?.sessionID {
                // A Mac Stop/failure/restart requires a fresh explicit phone
                // subscription; it must not silently attach to the next run.
                peer.listening = false; peer.dstarSessionID = nil
            }
            let rate = peer.throughput.sample(totalBytes: peer.connection.transmittedByteCount)
            peers[id] = peer
            if let key = peer.receiverKey {
                if peer.listening {
                    recipients[key, default: []].append(peer.connection)
                    if peer.stereoPCMCapable { stereoPeers.insert(peer.connection.id) }
                }
                let active = receivers.receiving(key) && (peer.listening || (peer.watchingSpectrum && receivers.device(key) != nil))
                audience[key, default: []].append(PhoneReceiverAudience(id: peer.connection.id, name: name, streaming: active, bytesPerSecond: rate))
            }
        }
        audience = audience.mapValues { $0.sorted { $0.id.uuidString < $1.id.uuidString } }
        if session.phoneReceiverAudiences != audience { session.phoneReceiverAudiences = audience }
        updatePhones()
        receivers.updateAudio(recipients, stereoPeers: stereoPeers)
    }
}
