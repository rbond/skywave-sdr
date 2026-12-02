import Foundation
import Network

@MainActor final class TestMac {
    let listener: NWListener
    let name = "Skywave-Lifecycle-\(UUID().uuidString)"
    var peers: [UUID: RemoteConnection] = [:]
    var handshaken: Set<UUID> = []
    var messages: [RemoteMessage] = []
    var connections = 0
    var disconnects = 0
    var satelliteLibrary: SatelliteLibrary?
    var satelliteLocationsSupported = false
    var dropSatelliteRequests = false
    var timer: Task<Void, Never>?
    var status = RemoteRadioStatus(receiver: "Test SDR", detail: "Receiving", running: true, receiving: true,
        canControl: true, frequency: 94_900_000, mode: "Broadcast FM", minimumFrequency: 100_000,
        maximumFrequency: 2_000_000_000, step: 100_000, modes: ["Broadcast FM"], profile: "Test", pinCount: 0,
        pins: [], receivers: [.init(id: "sdr:test", name: "Test SDR", kind: "rtl", available: true, detail: "Ready")],
        selectedReceiverID: "sdr:test")
    init(key: String) throws {
        listener = try NWListener(using: RemotePairing.parameters(key: key))
        listener.service = NWListener.Service(name: name, type: SkywaveRemote.serviceType)
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.accept(connection) }
        }
        listener.start(queue: .main)
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self else { return }
                for peer in peers.values where peer.ready && handshaken.contains(peer.id) {
                    peer.send(.status(status))
                    peer.sendAudio(.init(sampleRate: 48_000, pcm: Data(repeating: 0, count: 1_920)))
                }
            }
        }
    }
    func accept(_ connection: NWConnection) {
        let peer = RemoteConnection(connection); peers[peer.id] = peer; connections += 1
        peer.onMessage = { [weak self, weak peer] message in
            guard let self, let peer else { return }
            messages.append(message)
            if case .hello = message {
                handshaken.insert(peer.id)
                peer.send(.hello(version: SkywaveRemote.version, name: name, capabilities:
                    [SkywaveRemote.signalControlsCapability, SkywaveRemote.spectrumCapability, SkywaveRemote.aprsCapability, SkywaveRemote.receiverCapability, SkywaveRemote.digitalCapability, SkywaveRemote.kenwoodListeningCapability, SkywaveRemote.dstarListeningCapability] + (satelliteLibrary == nil ? [] : [SkywaveRemote.satelliteCapability] + (satelliteLocationsSupported ? [SkywaveRemote.satelliteLocationsCapability] : []))))
                peer.send(.status(status))
            } else if case .satelliteCatalogRequest(let id, let index) = message,
                      let satelliteLibrary, !dropSatelliteRequests {
                let chunks = SatelliteTransfer.chunks(id: id, library: satelliteLibrary, includeLocations: satelliteLocationsSupported)
                if chunks.indices.contains(index) { peer.send(.satelliteCatalogChunk(chunks[index])) }
            }
        }
        peer.onClose = { [weak self] _ in self?.disconnects += 1; self?.peers.removeValue(forKey: peer.id) }
        peer.start()
    }
    func stop() { timer?.cancel(); peers.values.forEach { $0.close(nil) }; listener.cancel() }
    func watched(_ enabled: Bool) -> Bool {
        var flags = [false, false, false]
        for message in messages {
            switch message {
            case .watchSpectrum(let value): if value == enabled { flags[0] = true }
            case .watchDigital(let value): if value == enabled { flags[1] = true }
            case .watchAPRS(let value): if value == enabled { flags[2] = true }
            default: break
            }
        }
        return flags.allSatisfy { $0 }
    }
}

@main @MainActor struct LifecycleChecks {
    static func wait(_ label: String, seconds: Double = 10, until predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !predicate() {
            guard Date() < deadline else { throw NSError(domain: "Timeout: " + label, code: 1) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
    static func checkPacketReview() {
        let connection = RemoteAPRSPacketConnection(id: UUID(), band: 0, frequency: 144_390_000, bitsPerSecond: 1200,
            power: 2, verifiedAt: Date(), kiss: true)
        let model = RemoteAPRSModel()
        var state = RemoteAPRSState(revision: 1, receiver: "TH-D74", status: "Connected", connected: true,
            callsign: "N0TEST", path: "", beaconBlocker: nil, stations: [], packets: [], packetConnection: connection)
        model.accept(state)
        let request = UUID(); model.begin(request)
        let preview = RemoteBeaconPreview(id: request, token: UUID(), tnc2: "N0TEST>APRS:Test", expiresAt: Date().addingTimeInterval(60),
            positionDescription: "Test", packetConnection: connection)
        precondition(model.accept(preview))
        state = RemoteAPRSState(revision: 2, receiver: "TH-D74", status: "Connected", connected: true,
            callsign: "N0TEST", path: "", beaconBlocker: nil, stations: [], packets: [], packetConnection: connection)
        model.accept(state)
        precondition(model.preview != nil, "Unchanged packet context cancelled a review")
        let replacement = RemoteAPRSPacketConnection(id: UUID(), band: 1, frequency: 144_390_000, bitsPerSecond: 1200,
            power: 2, verifiedAt: Date(), kiss: true)
        state = RemoteAPRSState(revision: 3, receiver: "TH-D74", status: "Connected", connected: true,
            callsign: "N0TEST", path: "", beaconBlocker: nil, stations: [], packets: [], packetConnection: replacement)
        model.accept(state)
        precondition(model.preview == nil && model.confirm() == nil && model.result?.contains("connection changed") == true)
        var native = state
        native.origin = "kenwoodBluetooth"
        native.packetsPerMinute = 4
        native.service = RemoteAPRSServiceState(running: true, canStart: false, canStop: false,
            portName: "Kenwood Bluetooth", startBlocker: "Read-only relay", transmitEnabled: false)
        model.accept(native)
        precondition(model.state?.origin == "kenwoodBluetooth", "A transport change must update even when revisions coincide")
        let bytes = try! JSONEncoder().encode(native)
        var legacyJSON = try! JSONSerialization.jsonObject(with: bytes) as! [String: Any]
        legacyJSON.removeValue(forKey: "origin"); legacyJSON.removeValue(forKey: "packetsPerMinute")
        let legacy = try! JSONDecoder().decode(RemoteAPRSState.self, from: JSONSerialization.data(withJSONObject: legacyJSON))
        precondition(legacy.valid && legacy.origin == nil, "Legacy USB states remain valid without Bluetooth metadata")
        print("PASS: iPhone preserves same-connection reviews and cancels a review after packet-band/connection changes")
    }

    static func main() async throws {
        checkPacketReview()
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Skywave-remote-satellite-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let satelliteStore = SatellitePlannerStore(directory: directory)
        let key = try RemotePairing.newKey(), server = try TestMac(key: key), client = RemoteClient(satelliteStore: satelliteStore)
        let oldPreference = UserDefaults.standard.object(forKey: "showRadioLiveActivity")
        client.showLiveActivity = true
        var mac: RemoteMac?
        defer {
            client.disconnect(); if let mac { client.forget(mac) }; server.stop()
            if let oldPreference { UserDefaults.standard.set(oldPreference, forKey: "showRadioLiveActivity") }
            else { UserDefaults.standard.removeObject(forKey: "showRadioLiveActivity") }
        }
        client.activate(startDiscovery: false)
        try await Task.sleep(for: .milliseconds(200))
        precondition(client.macs.isEmpty && !client.connected, "Offline app startup should not start discovery")
        client.activate()
        try await wait("Bonjour discovery") { client.macs.contains { $0.name == server.name } }
        mac = client.macs.first { $0.name == server.name }!
        LifecycleEndpoint.port = server.listener.port!
        LifecycleEndpoint.name = server.name
        client.setSpectrumVisible(true); client.setDigitalVisible(true); client.setAPRSVisible(true)
        client.connect(to: mac!, key: key)
        do {
            try await wait("handshake and status") { client.connected && client.radio != nil && server.watched(true) }
        } catch {
            let details = "Handshake diagnostics: \(client.connectionStatus) | \(client.problem ?? "") | connections=\(server.connections) | connected=\(client.connected) | radio=\(String(describing: client.radio)) | messages=\(server.messages)\n"
            FileHandle.standardError.write(Data(details.utf8))
            throw error
        }
        precondition(client.kenwoodListeningSupported)
        precondition(client.signalControlsSupported)
        let signalBaseline = server.status
        let controls = RemoteSignalControls(receiverID: "sdr:test", mode: "Broadcast FM", frequency: 94_900_000,
            settings: ReceiverSignalSettings(), channelBandwidth: nil, channelMinimum: 120_000, channelMaximum: 240_000,
            channelDefault: 200_000, hardwareBandwidths: [300_000, 600_000, 1_000_000, 1_500_000, 2_000_000],
            hardwareBandwidthSupported: true, sdrplay: false, highZ: false, voice: false, blankerSupported: true)
        server.status.signalControls = controls
        try await wait("signal controls status") { client.radio?.signalControls != nil }
        server.messages = []
        var edited = controls; edited.settings.audio.highPass = 300
        client.setSignalControls(edited)
        edited.settings.audio.lowPass = 3_200
        client.setSignalControls(edited)
        precondition(client.radio?.signalControls?.settings == edited.settings, "Signal controls must update optimistically")
        try await wait("debounced signal command") { server.messages.contains { if case .setSignalControls(let value) = $0 { value.settings == edited.settings } else { false } } }
        precondition(server.messages.filter { if case .setSignalControls = $0 { true } else { false } }.count == 1,
            "Slider edits must coalesce into one final command")
        server.status.signalControls = edited
        try await Task.sleep(for: .milliseconds(250))
        precondition(client.radio?.signalControls == edited, "Server acknowledgement must preserve filter edits")
        var stale = edited; stale.frequency += 100
        let count = server.messages.count
        client.setSignalControls(stale)
        try await Task.sleep(for: .milliseconds(200))
        precondition(server.messages.dropFirst(count).allSatisfy { if case .setSignalControls = $0 { false } else { true } },
            "Client must not send settings from another tuning context")
        var withGain = edited
        withGain.gain = RemoteReceiverGain(settings: ReceiverGainSettings(rtlManualGain: 125), maximumLNA: 8,
            rtlTunerGains: [0, 125, 297, 496], error: nil, overload: false)
        server.status.signalControls = withGain
        try await wait("gain metadata") { client.radio?.signalControls?.gain != nil }
        server.messages = []
        var gainEdit = withGain; gainEdit.gain?.settings.rtlManualGain = 297
        client.setSignalControls(gainEdit, updateGain: true)
        try await wait("gain edit command") { server.messages.contains { if case .setSignalControls(let value) = $0 { value.gain?.settings.rtlManualGain == 297 } else { false } } }
        try await Task.sleep(for: .milliseconds(200))
        precondition(client.radio?.signalControls?.gain?.settings.rtlManualGain == 297,
            "A stale filter-only acknowledgement must not revert an optimistic gain edit")
        server.status.signalControls = gainEdit
        try await Task.sleep(for: .milliseconds(250))
        var newMacGain = gainEdit; newMacGain.gain?.settings.rtlManualGain = 496
        server.status.signalControls = newMacGain
        server.messages = []
        var filterOnly = gainEdit; filterOnly.settings.audio.highPass = 500
        client.setSignalControls(filterOnly)
        try await wait("filter edit without gain write") { server.messages.contains { if case .setSignalControls(let value) = $0 { value.settings.audio.highPass == 500 && value.gain == nil } else { false } } }
        newMacGain.settings = filterOnly.settings
        server.status.signalControls = newMacGain
        try await wait("Mac gain preserved after filter edit") { client.radio?.signalControls?.gain?.settings.rtlManualGain == 496 }
        var legacyGainJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(newMacGain)) as! [String: Any]
        legacyGainJSON.removeValue(forKey: "gain")
        let withoutGain = try JSONDecoder().decode(RemoteSignalControls.self, from: JSONSerialization.data(withJSONObject: legacyGainJSON))
        precondition(withoutGain.valid && withoutGain.gain == nil, "Build-34 filter status must remain compatible")
        server.status.signalControls = withoutGain
        try await wait("old Mac without gain") { client.radio?.signalControls?.gain == nil }
        let gainCommandCount = server.messages.count
        client.setSignalControls(gainEdit, updateGain: true)
        try await Task.sleep(for: .milliseconds(200))
        precondition(server.messages.dropFirst(gainCommandCount).allSatisfy { if case .setSignalControls = $0 { false } else { true } },
            "Gain edits must not be sent to a Mac without gain metadata")
        print("PASS: gain metadata, RTL gain commands, optimistic gain acknowledgement, filter-only gain preservation and build-34 compatibility")
        server.status = signalBaseline
        try await wait("legacy status without filters") { client.radio?.signalControls == nil }
        print("PASS: filter capability negotiation, bounded settings, optimistic slider edits, debounce, acknowledgement and stale-tune guard")

        let heard = APRSPacket(tnc2: "N0PEER>APRS,N0DIGI*,WIDE2-1:>Relay inspection QA")!
        let heardHeader = APRSReceptionHeader(packet: heard)
        let relay = RemoteAPRSState(revision: -1, receiver: "TH-D74 · Bluetooth", status: "Connected · read-only relay", connected: true,
            callsign: "N0TEST", path: "", beaconBlocker: "Review transmissions on the Mac",
            stations: [RemoteAPRSStation(id: "N0PEER", source: "N0PEER", heardAt: heard.time, latitude: nil, longitude: nil, positionAt: nil,
                detail: heard.body, weather: "", reception: heardHeader)],
            packets: [RemoteAPRSPacket(id: heard.id, time: heard.time, source: heard.source, line: "N0PEER>APRS,N0DIGI*,WIDE2-1:>Relay inspection QA", message: nil, reception: heardHeader)],
            service: RemoteAPRSServiceState(running: true, canStart: false, canStop: false, portName: "Kenwood Bluetooth", startBlocker: "Read-only", transmitEnabled: false),
            origin: "kenwoodBluetooth", packetsPerMinute: 3)
        for peer in server.peers.values { peer.send(.aprs(relay)) }
        try await wait("authenticated Bluetooth APRS relay") { client.aprs.state?.origin == "kenwoodBluetooth" }
        precondition(client.aprs.state?.connected == true && client.aprs.state?.service?.canStop == false && client.aprs.state?.beaconBlocker != nil)
        precondition(client.aprs.state?.stations.first?.reception == heardHeader && client.aprs.state?.packets.first?.reception == heardHeader)
        print("PASS: production encrypted connection/client receives native Bluetooth APRS status with read-only controls")
        precondition(!client.satelliteSupported, "Old Mac compatibility")
        client.downloadSatellites()
        precondition(!client.satelliteDownloading, "Old Mac must not receive new satellite messages")
        precondition(client.radio?.pinFilter == nil)
        server.status.pinFilter = RemotePinFilter(total: 4, compatible: 0, context: "Kenwood Band A")
        try await wait("compatible pin count") { client.radio?.pinFilter?.hidden == 4 }
        precondition(client.radio?.pinFilter?.summary.contains("0 of 4") == true)
        server.status.pinFilter = nil
        try await wait("legacy pin status") { client.radio?.pinFilter == nil }
        print("PASS: production client accepts optional compatible/hidden pin counts and legacy status without filter metadata")
        server.messages = []
        client.selectKenwoodListeningBand(0)
        precondition(!server.messages.contains { if case .selectKenwoodListeningBand = $0 { true } else { false } }, "Band change sent during running reception")
        let initialStatus = server.status
        server.status.running = false; server.status.receiving = false; server.status.listeningBand = 1
        try await wait("stopped band selector") { client.radio?.running == false && client.radio?.listeningBand == 1 }
        client.selectKenwoodListeningBand(0)
        try await wait("band selection command") { server.messages.contains { if case .selectKenwoodListeningBand(0) = $0 { true } else { false } } }
        server.status.listeningBand = 0
        try await wait("Band A status") { client.radio?.listeningBand == 0 }
        client.startKenwoodListening()
        try await wait("untuned listening command") { server.messages.contains { if case .startKenwoodListening = $0 { true } else { false } } }
        precondition(!server.messages.contains { if case .tune = $0 { true } else { false } })
        server.status = initialStatus
        try await wait("restore lifecycle test status") { client.radio?.running == true && client.radio?.listeningBand == nil }
        print("PASS: iPhone listening-band capability, stopped-only selection, Band A status and Start Current Tuning without a tune command")
        client.setListening(true)
        try await wait("initial live audio") { RemoteAudioPlayback.received > 2 }
        let activityID = client.liveActivity.sessionID!
        precondition(client.liveActivity.state?.frequency == 94_900_000)
        precondition(client.liveActivity.state?.receiver == "Test SDR")
        server.messages = []
        let before = RemoteAudioPlayback.received
        client.suspend()
        try await wait("background display unsubscribe") { server.watched(false) }
        // Longer than the client's 12-second status timeout: the live connection
        // and its main-actor heartbeat must survive the lifecycle transition.
        try await Task.sleep(for: .seconds(14))
        precondition(client.connected && client.listening && server.connections == 1 && server.disconnects == 0)
        precondition(RemoteAudioPlayback.received > before + 100)
        precondition(client.liveActivity.sessionID == activityID)
        precondition(!server.messages.contains { if case .listen(false) = $0 { true } else { false } })
        precondition(!server.messages.contains { if case .stop = $0 { true } else { false } })
        precondition(!server.messages.contains { if case .selectReceiver = $0 { true } else { false } })
        server.messages = []
        client.activate()
        try await wait("foreground subscriptions") { server.watched(true) }
        precondition(client.listening && client.radio?.frequency == 94_900_000 && server.connections == 1)
        print("PASS: live audio/receiver/TLS session and heartbeat survive background/foreground; hidden displays unsubscribe and resume")
        server.status.frequency = 145_525_000
        try await wait("Live Activity follows actual tuning") { client.liveActivity.state?.frequency == 145_525_000 }
        client.showLiveActivity = false
        precondition(client.liveActivity.state == nil && client.listening)
        client.showLiveActivity = true
        let newActivityID = client.liveActivity.sessionID!
        precondition(newActivityID != activityID)
        _ = try await PauseSkywaveAudioIntent(sessionID: activityID).perform()
        precondition(client.listening, "A stale card paused a later listening session")
        client.suspend()
        server.messages = []
        _ = try await PauseSkywaveAudioIntent(sessionID: newActivityID).perform()
        try await wait("background Stop Audio releases connection") { !client.connected && server.disconnects == 1 }
        precondition(client.liveActivity.state == nil)
        precondition(!server.messages.contains { if case .stop = $0 { true } else { false } })
        print("PASS: Live Activity follows tuning, opt-out preserves audio, stale intents cannot pause a new session, Pause sends no receiver Stop")
        client.activate()
        try await wait("silent foreground reconnect with saved key") { client.connected && client.radio != nil }
        precondition(!client.listening && server.connections == 2)
        client.suspend()
        try await wait("silent background disconnect") { !client.connected && server.disconnects == 2 }
        client.activate()
        try await wait("silent foreground reconnect") { client.connected && client.radio != nil }
        precondition(!client.listening && server.connections == 3)
        print("PASS: silent background releases receiver; foreground re-pairs from Keychain without restarting audio")
        client.setListening(true); client.suspend()
        server.peers.values.forEach { $0.close("Simulated network loss") }
        try await wait("background loss cleanup") { !client.connected }
        client.activate()
        try await wait("foreground recovery after background loss") { client.connected && client.radio != nil }
        precondition(!client.listening && server.connections == 4)
        print("PASS: background network loss cleans playback and remembers the Mac for foreground recovery")
        precondition(client.dstarListeningSupported)
        let firstDStar = UUID()
        server.status = RemoteRadioStatus(receiver: "TH-D74 · D-STAR", detail: "USB audio connected; waiting for samples.",
            running: true, receiving: false, canControl: true, frequency: 0, mode: "D-STAR USB audio",
            minimumFrequency: 0, maximumFrequency: 0, step: 0, modes: [], profile: "Test", pinCount: 0, pins: [],
            receivers: [.init(id: "dstar:test", name: "TH-D74 · D-STAR", kind: "kenwood-dstar", available: true, detail: "Shared Mac audio")],
            selectedReceiverID: "dstar:test", dstarAudio: .init(sessionID: firstDStar, phase: .waiting))
        try await wait("D-STAR source status") { client.radio?.dstarAudio?.sessionID == firstDStar }
        precondition(!client.listening)
        let dstarBefore = RemoteAudioPlayback.received
        client.setListening(true)
        try await wait("D-STAR PCM playback") { RemoteAudioPlayback.received > dstarBefore + 2 }
        precondition(client.liveActivity.state?.frequencyLabel == "D-STAR · USB audio")
        precondition(client.liveActivity.state?.compactFrequency == "D-STAR" && client.liveActivity.state?.compactUnit == "audio")
        server.messages = []
        client.tune(frequency: 145_670_000, mode: "DV"); client.stopRadio()
        client.selectKenwoodListeningBand(0); client.startKenwoodListening()
        try await Task.sleep(for: .milliseconds(200))
        precondition(client.listening && !server.messages.contains {
            switch $0 { case .tune, .stop, .selectKenwoodListeningBand, .startKenwoodListening: true; default: false }
        })
        server.status.receiving = true
        server.status.dstarAudio = .init(sessionID: firstDStar, phase: .listening)
        try await wait("D-STAR sample status") { client.radio?.dstarAudio?.phase == .listening }
        precondition(client.listening)
        let nextDStar = UUID()
        server.status.dstarAudio = .init(sessionID: nextDStar, phase: .listening)
        try await wait("D-STAR restart invalidates subscription") { client.radio?.dstarAudio?.sessionID == nextDStar && !client.listening }
        precondition(client.liveActivity.state == nil)
        client.setListening(true)
        precondition(client.listening)
        server.status.running = false; server.status.receiving = false; server.status.canControl = false
        server.status.dstarAudio = .init(sessionID: nil, phase: .failed)
        try await wait("D-STAR failure stops phone audio") { client.radio?.dstarAudio?.phase == .failed && !client.listening }
        precondition(client.liveActivity.state == nil)
        print("PASS: D-STAR source/phase and PCM audio, honest Live Activity without fabricated MHz, no phone tuning/receiver Stop, restart/failure invalidates playback until explicit Listen")
        client.disconnect(); client.activate()
        try await Task.sleep(for: .milliseconds(400))
        precondition(!client.connected && !client.listening)
        print("PASS: explicit Disconnect cancels automatic reconnection")

        let elements = SatelliteElements(line1: "1 00005U 58002B   00179.78495062  .00000023  00000-0  28098-4 0  4753",
                                         line2: "2 00005  34.2682 348.7242 1859667 331.7664  19.3264 10.82419157413667")
        let observer = SatelliteObserver(name: "Offline field site", latitude: 37.5, longitude: -77.5)
        let record = SatelliteRecord(id: 5, name: "Test satellite", category: "Amateur", elements: elements,
            downlinks: [.init(id: "FM", name: "Test FM", frequencyHz: 435000000, mode: "FM", source: "Test", reportedStatus: "Test")], source: "Test", fetchedAt: elements.epoch!)
        let pass = try SatellitePrediction(record: record, observer: observer).passes(satelliteID: 5, from: elements.epoch!, days: 1).first!
        var library = SatelliteLibrary(); library.catalog = [record]; library.observer = observer
        // Exercise >40 ordered chunks over the production transport, not just a tiny fixture.
        func withCatalogID(_ line: String, id: Int) -> String {
            var bytes = Array(line.utf8)
            bytes.replaceSubrange(2..<7, with: Array(String(format: "%05d", id).utf8))
            let sum = bytes.prefix(68).reduce(0) { $0 + ((48...57).contains($1) ? Int($1 - 48) : $1 == 45 ? 1 : 0) }
            bytes[68] = UInt8(48 + sum % 10)
            return String(decoding: bytes, as: UTF8.self)
        }
        library.catalog += (100..<300).map { id in
            var copy = record; copy.id = id; copy.name = "Fixture \(id)"
            copy.elements = .init(line1: withCatalogID(elements.line1, id: id), line2: withCatalogID(elements.line2, id: id))
            return copy
        }
        library.saved = [.init(satellite: record, observer: observer, minimumElevation: 10, pass: pass)]
        let namedSite = SatelliteSavedLocation(observer: .init(name: "Stoney Point", latitude: 30.6, longitude: -90.9, altitudeMeters: 26, timeZoneIdentifier: "America/Chicago"))
        library.locations = [namedSite]
        server.satelliteLibrary = library
        client.connect(to: mac!, key: "")
        try await wait("satellite capability") { client.connected && client.satelliteSupported }
        server.messages = []
        client.downloadSatellites()
        try await wait("offline pass download") { !client.satelliteDownloading && satelliteStore.library.saved.count == 1 }
        precondition(satelliteStore.library.catalog.count == 201)
        precondition(satelliteStore.library.savedLocations.isEmpty, "Older Mac satellite capability still downloads passes without location frames")
        client.disconnect()
        server.satelliteLocationsSupported = true
        client.connect(to: mac!, key: "")
        try await wait("new satellite capability") { client.connected && client.satelliteSupported }
        client.downloadSatellites()
        try await wait("named location download") { !client.satelliteDownloading && satelliteStore.library.savedLocations == [namedSite] }
        precondition(satelliteStore.library.observer == nil, "Download does not choose a planning site on the phone")
        let durable = try Data(contentsOf: satelliteStore.fileURL)
        precondition(SatellitePlannerStore(directory: directory).library.saved[0].pass.track == pass.track)
        precondition(!server.messages.contains { switch $0 { case .tune, .stop, .selectReceiver, .listen(true): true; default: false } })
        server.dropSatelliteRequests = true
        client.downloadSatellites(); precondition(client.satelliteDownloading)
        client.disconnect()
        precondition(!client.satelliteDownloading && !client.satelliteSupported)
        let afterInterruption = try Data(contentsOf: satelliteStore.fileURL)
        precondition(afterInterruption == durable)
        print("PASS: offline startup, legacy capability compatibility, production TLS satellite download, negotiated named locations, cold reopen and interrupted transfer preserve passes without touching receivers")
    }
}
