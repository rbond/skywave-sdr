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
    var kenwoodMessagesSupported = false
    var radtelControlSupported = false
    var radtelSupported = false
    var aprsSourceChoiceSupported = false
    var aprsISViewSupported = false
    var songSupported = false
    var songHasOpenAIKey = false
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
                    [SkywaveRemote.signalControlsCapability, SkywaveRemote.spectrumCapability, SkywaveRemote.aprsCapability, SkywaveRemote.receiverCapability, SkywaveRemote.digitalCapability, SkywaveRemote.kenwoodListeningCapability, SkywaveRemote.dstarListeningCapability] + (songSupported ? [SkywaveRemote.songIdentificationCapability] : []) + (radtelSupported ? [SkywaveRemote.radtelAPRSCapability, SkywaveRemote.aprsControlCapability] + (radtelControlSupported ? [SkywaveRemote.radtelAPRSControlCapability] : []) + (aprsSourceChoiceSupported ? [SkywaveRemote.aprsSourceChoiceCapability] : []) : []) + (aprsISViewSupported ? [SkywaveRemote.aprsISViewCapability] : []) + (kenwoodMessagesSupported ? [SkywaveRemote.kenwoodMessagesCapability] : []) + (satelliteLibrary == nil ? [] : [SkywaveRemote.satelliteCapability] + (satelliteLocationsSupported ? [SkywaveRemote.satelliteLocationsCapability] : []))))
                peer.send(.status(status))
            } else if case .watchSongIdentification(let request?) = message, songSupported {
                peer.send(.songIdentification(.init(id: request.id, receiverID: request.receiverID,
                    phase: .ready, hasOpenAIKey: songHasOpenAIKey)))
            } else if case .setRadtelAPRSService(let request) = message, radtelControlSupported {
                peer.send(.aprsServiceResult(.init(id: request.id, message: request.running ? "Simulated Radtel Start accepted" : "Simulated Radtel Stop accepted")))
            } else if case .prepareKenwoodMessage(let draft) = message, kenwoodMessagesSupported {
                peer.send(.kenwoodMessagePreview(.init(id: draft.id, token: UUID(), context: draft.context, station: "N0TEST", path: "", recipient: draft.recipient, text: draft.text, expiresAt: .now.addingTimeInterval(60))))
            } else if case .sendKenwoodMessage(let token) = message, kenwoodMessagesSupported {
                peer.send(.kenwoodMessageResult(.init(id: token, message: "Kenwood message queued on test Mac")))
            } else if case .prepareRadtelMessage(let draft) = message, radtelSupported {
                peer.send(.radtelMessagePreview(.init(id: draft.id, token: UUID(), context: draft.context, station: "N0TEST", path: "", recipient: draft.recipient, text: draft.text, expiresAt: .now.addingTimeInterval(60))))
            } else if case .sendRadtelMessage(let token) = message, radtelSupported {
                peer.send(.radtelMessageResult(.init(id: token, message: "Message queued on test Mac")))
            } else if case .prepareBeacon(let draft) = message, radtelSupported {
                peer.send(.beaconPreview(.init(id: draft.id, token: UUID(), tnc2: "N0TEST>APRS:Test", expiresAt: .now.addingTimeInterval(60), positionDescription: draft.positionDescription, radtelContext: draft.radtelContext)))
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

    static func checkLiveSpectrum(_ client: RemoteClient, _ server: TestMac) async throws {
        server.messages = []
        func watches() -> [Bool] {
            server.messages.compactMap { if case .watchSpectrum(let value) = $0 { value } else { nil } }
        }
        let spectrum = client.spectrum
        spectrum.configure(palette: .ocean, previewOnly: true)
        client.setSpectrumVisible(true)
        let frame = RemoteSpectrumFrame(frequency: server.status.frequency, mode: server.status.mode,
            sequence: 1, lowerHz: 94_400_000, upperHz: 95_400_000, levels: Data([51, 90, 190, 57]))
        for peer in server.peers.values { peer.send(.spectrum(frame)) }
        try await wait("Live receiver preview") { spectrum.frame?.sequence == 1 }
        precondition(spectrum.waterfall == nil)
        spectrum.configure(palette: .ocean, previewOnly: false)
        client.setSpectrumVisible(true)
        precondition(spectrum.waterfall?.width == 4)
        client.setSpectrumVisible(false)
        precondition(spectrum.frame == nil && spectrum.waterfall == nil)
        client.setSpectrumVisible(false)
        client.setSpectrumVisible(true)
        try await wait("Live spectrum handoff") { watches().count >= 2 }
        precondition(watches() == [false, true], "A preview-to-spectrum handoff must not resubscribe")
        precondition(!server.messages.contains { if case .tune = $0 { true } else { false } })
        print("PASS: one foreground subscription across Live Radio and Spectrum, no implicit tuning")
    }

    static func checkWSPRMap(_ client: RemoteClient, _ server: TestMac) async throws {
        server.messages = []
        func watches() -> [Bool] {
            server.messages.compactMap { if case .watchDigital(let value) = $0 { value } else { nil } }
        }
        // Open and dismiss the map over the Digital tab, then open it on its own.
        client.setDigitalVisible(true, wsprMapOnly: true)
        client.setDigitalVisible(false, wsprMapOnly: true)
        client.setDigitalVisible(false)
        client.setDigitalVisible(true, wsprMapOnly: true)
        try await wait("WSPR map subscription") { watches().count >= 2 }
        precondition(watches() == [false, true], "The map must preserve an underlying Digital subscription")
        let state = RemoteDigitalState(sessionID: nil, running: false, receiving: false, decoding: false,
            canControl: true, mode: "WSPR", frequency: 14_095_600, receiverID: nil, receiver: "Test SDR",
            detail: "Stopped", availableModes: [.wspr], receivers: [], decodes: [])
        for peer in server.peers.values { peer.send(.digital(state)) }
        try await wait("WSPR map state") { client.digital.state == state }
        client.startDigital(receiver: nil, mode: .wspr, frequency: state.frequency)
        client.stopDigital()
        precondition(client.digital.pending == nil, "A map alone cannot control the decoder")
        client.setDigitalVisible(false, wsprMapOnly: true)
        client.setDigitalVisible(true)
        try await wait("Digital tab subscription") { watches().count >= 4 }
        precondition(watches() == [false, true, false, true])
        print("PASS: read-only WSPR map subscription alone and over the Digital tab")
    }

    static func checkSquelch(_ client: RemoteClient, _ server: TestMac, _ legacy: RemoteSignalControls) async throws {
        var current = legacy
        current.squelch = ReceiverSquelchSettings()
        server.status.signalControls = current
        try await wait("Mac squelch support") { client.radio?.signalControls == current }
        server.messages = []
        var edited = current
        edited.squelch?.mode = .adaptive
        client.setSignalControls(edited, updateSquelch: true)
        edited.squelch?.margin = 8
        client.setSignalControls(edited, updateSquelch: true)
        var filtered = current
        filtered.settings.audio.lowPass = 4_000
        client.setSignalControls(filtered)
        precondition(client.radio?.signalControls?.squelch == edited.squelch, "Filter edits must preserve queued squelch")
        try await wait("combined filter and squelch command") {
            server.messages.contains {
                guard case .setSignalControls(let command) = $0 else { return false }
                return command.squelch == edited.squelch && command.settings == filtered.settings && command.gain == nil
            }
        }
        server.status.signalControls = filtered
        try await Task.sleep(for: .milliseconds(250))
        precondition(client.radio?.signalControls?.squelch == edited.squelch, "Stale status reverted optimistic squelch")
        filtered.squelch = edited.squelch
        server.status.signalControls = filtered
        try await Task.sleep(for: .milliseconds(250))
        var macEdit = filtered
        macEdit.squelch?.mode = .manual
        server.status.signalControls = macEdit
        try await wait("Mac squelch update") { client.radio?.signalControls == macEdit }
        server.messages = []
        var reset = filtered
        reset.settings = ReceiverSignalSettings()
        client.setSignalControls(reset)
        precondition(client.radio?.signalControls?.squelch == macEdit.squelch, "Reset filters must preserve current Mac squelch")
        try await wait("filter reset without squelch write") {
            server.messages.contains {
                guard case .setSignalControls(let command) = $0 else { return false }
                return command.settings == reset.settings && command.squelch == nil
            }
        }
        reset.squelch = nil
        server.status.signalControls = reset
        try await wait("old Mac without squelch") { client.radio?.signalControls == reset }
        server.messages = []
        client.setSignalControls(edited, updateSquelch: true)
        try await Task.sleep(for: .milliseconds(250))
        precondition(!server.messages.contains { if case .setSignalControls = $0 { true } else { false } },
            "Squelch edits must require Mac support")
        print("PASS: remote squelch, coalesced slider edits, independent acknowledgements, legacy Mac and filter reset")
    }

    static func checkSongIdentification(_ client: RemoteClient, _ server: TestMac, _ mac: RemoteMac) async throws {
        func songMessage(_ value: RemoteMessage) -> Bool {
            switch value {
            case .watchSongIdentification, .identifySong, .cancelSongIdentification, .requestSongDetails: true
            default: false
            }
        }
        func requests(_ identify: Bool) -> [RemoteSongIdentificationRequest] {
            server.messages.compactMap { value in
                if identify, case .identifySong(let request) = value { return request }
                if !identify, case .watchSongIdentification(let request?) = value { return request }
                return nil
            }
        }
        func send(_ state: RemoteSongIdentificationState) {
            for peer in server.peers.values where server.handshaken.contains(peer.id) {
                peer.send(.songIdentification(state))
            }
        }
        func matched(_ request: RemoteSongIdentificationRequest, physicalID: String = "test") -> RemoteSongIdentificationState {
            let source = SongSourceContext(receiverID: physicalID, receiverName: "Test SDR",
                frequency: request.frequency, mode: request.mode, tuneEpoch: 44)
            let result = SongIdentificationResult(requestID: UUID(), source: source,
                match: .init(id: "catalog:test", title: "Test song", artist: "Test artist"))
            return .init(id: request.id, receiverID: request.receiverID, phase: .matched,
                message: "Matched by Shazam", result: result, hasOpenAIKey: server.songHasOpenAIKey)
        }
        server.status = .init(receiver: "Test SDR", detail: "Receiving", running: true, receiving: true,
            canControl: true, frequency: 94_900_000, mode: "Broadcast FM", minimumFrequency: 100_000,
            maximumFrequency: 2_000_000_000, step: 100_000, modes: ["Broadcast FM", "HD Radio / IBOC"],
            profile: "Test", pinCount: 0, pins: [],
            receivers: [.init(id: "sdr:test", name: "Test SDR", kind: "rtl", available: true, detail: "Ready"),
                        .init(id: "sdr:second", name: "Other SDR", kind: "rtl", available: true, detail: "Ready")],
            selectedReceiverID: "sdr:test")
        server.songSupported = false
        client.connect(to: mac, key: "")
        try await wait("legacy Mac song guard") { client.connected && client.radio?.selectedReceiverID == "sdr:test" }
        server.messages = []
        client.openSongIdentification(); client.identifySong(); client.cancelSongIdentification(); client.requestSongDetails(); client.closeSongIdentification()
        try await Task.sleep(for: .milliseconds(180))
        precondition(!server.messages.contains(where: songMessage), "Old Macs must never receive unknown song messages")
        client.disconnect()
        precondition(client.aprs.conversationScope == nil,
                     "Disconnecting removes the previous Mac's persistent read-marker scope")

        server.songSupported = true
        server.messages = []
        client.connect(to: mac, key: "")
        try await wait("song negotiation") { client.connected && client.songIdentificationSupported && client.radio?.selectedReceiverID == "sdr:test" }
        client.openSongIdentification()
        try await wait("phone song watch") { !requests(false).isEmpty && client.songIdentification?.phase == .ready }
        let view = requests(false).last!
        client.identifySong()
        try await wait("phone song identify") { !requests(true).isEmpty }
        let first = requests(true).last!
        precondition(first.id != view.id && first.receiverID == "sdr:test")
        send(matched(view))
        try await Task.sleep(for: .milliseconds(120))
        precondition(client.songIdentification?.phase == .listening && client.songIdentification?.result == nil,
                     "A previous view token cannot display an old match")
        send(matched(first, physicalID: "wrong-physical-radio"))
        try await Task.sleep(for: .milliseconds(120))
        precondition(client.songIdentification?.result == nil, "Physical receiver identity must match")
        send(matched(first))
        try await wait("current song result") { client.songIdentification?.result?.match.id == "catalog:test" }
        precondition(client.songIdentification?.result?.requestID != first.id,
                     "Mac request identity and external phone token intentionally differ")
        server.messages = []
        client.requestSongDetails()
        try await Task.sleep(for: .milliseconds(120))
        precondition(!server.messages.contains { if case .requestSongDetails = $0 { true } else { false } },
                     "A missing Mac key must not emit a billable details command")
        server.songHasOpenAIKey = true
        send(matched(first))
        try await wait("Mac key availability") { client.songIdentification?.hasOpenAIKey == true }
        client.requestSongDetails()
        try await wait("song details command") { server.messages.contains { if case .requestSongDetails(first.id) = $0 { true } else { false } } }
        var details = matched(first); details.details = "Details from the selected Mac receiver."
        send(details)
        try await wait("song details reply") { client.songIdentification?.details == details.details }

        server.messages = []
        client.tune(frequency: 101_100_000, mode: "HD Radio / IBOC")
        precondition(client.songIdentification == nil, "A phone tune clears the match before the next Mac status")
        server.status.frequency = 101_100_000; server.status.mode = "HD Radio / IBOC"
        try await wait("HD song watch") { client.radio?.mode == "HD Radio / IBOC" && client.songIdentification?.phase == .ready && !requests(false).isEmpty }
        client.identifySong()
        try await wait("HD song identify") { requests(true).last?.mode == "HD Radio / IBOC" }
        let hd = requests(true).last!
        send(matched(first))
        try await Task.sleep(for: .milliseconds(120))
        precondition(client.songIdentification?.id == hd.id && client.songIdentification?.result == nil)
        var hdResult = matched(hd); hdResult.result?.source.program = 2
        send(hdResult)
        try await wait("HD song result") { client.songIdentification?.result?.source.program == 2 }

        server.messages = []
        client.selectReceiver("sdr:second")
        precondition(client.songIdentification == nil)
        server.status.selectedReceiverID = "sdr:second"; server.status.receiver = "Other SDR"
        try await wait("new receiver watch") { client.radio?.selectedReceiverID == "sdr:second" && requests(false).last?.receiverID == "sdr:second" }
        send(hdResult)
        try await Task.sleep(for: .milliseconds(120))
        precondition(client.songIdentification?.result == nil, "A previous receiver's result must stay rejected")

        client.setListening(true)
        try await wait("audio stays active for song dismissal") { client.listening }
        server.messages = []
        client.closeSongIdentification()
        try await wait("song unwatch on dismiss") { server.messages.contains { if case .watchSongIdentification(nil) = $0 { true } else { false } } }
        precondition(client.listening && !server.messages.contains { if case .stop = $0 { true } else if case .listen(false) = $0 { true } else { false } })
        client.openSongIdentification()
        try await wait("song reopen") { requests(false).last?.id == client.songIdentification?.id }
        server.messages = []
        client.suspend()
        try await wait("song unwatch on background") { server.messages.contains { if case .watchSongIdentification(nil) = $0 { true } else { false } } }
        precondition(client.connected && client.listening && client.songIdentification == nil)
        precondition(!server.messages.contains { if case .stop = $0 { true } else if case .listen(false) = $0 { true } else { false } })
        client.activate(startDiscovery: false)
        try await wait("song watch after foreground") { client.songIdentification != nil && !requests(false).isEmpty }

        server.messages = []
        client.identifySong()
        try await wait("song timeout request") { requests(true).last?.id == client.songIdentification?.id }
        let timedOut = requests(true).last!
        try await wait("song recognition timeout", seconds: 5) { client.songIdentification?.phase == .failed }
        try await wait("song timeout unwatch") { server.messages.contains { if case .watchSongIdentification(nil) = $0 { true } else { false } } }
        send(matched(timedOut, physicalID: "second"))
        try await Task.sleep(for: .milliseconds(120))
        precondition(client.songIdentification?.phase == .failed && client.songIdentification?.result == nil)
        precondition(client.connected && client.listening, "A song timeout cannot stop audio or disconnect the receiver")
        client.closeSongIdentification()
        client.openSongIdentification()
        try await wait("song after timeout") { client.songIdentification?.phase == .ready }
        client.identifySong()
        try await wait("details timeout recognition") { requests(true).last?.id == client.songIdentification?.id }
        let detailsRequest = requests(true).last!
        let detailsMatch = matched(detailsRequest, physicalID: "second")
        send(detailsMatch)
        try await wait("details timeout match") { client.songIdentification?.phase == .matched }
        client.requestSongDetails()
        try await wait("details timeout loading") { client.songIdentification?.detailsLoading == true }
        var oldLoading = detailsMatch; oldLoading.detailsLoading = true
        send(oldLoading)
        try await wait("details timeout", seconds: 5) { client.songIdentification?.detailsError != nil }
        precondition(client.songIdentification?.result != nil && client.songIdentification?.detailsLoading == false)
        send(oldLoading)
        try await Task.sleep(for: .milliseconds(120))
        precondition(client.songIdentification?.detailsLoading == false && client.songIdentification?.detailsError != nil,
                     "A late loading snapshot cannot restore an indefinite spinner after timeout")
        client.requestSongDetails()
        precondition(client.songIdentification?.detailsLoading == true)
        var retryDetails = detailsMatch; retryDetails.details = "Details after explicit retry."
        send(retryDetails)
        try await wait("details timeout retry") { client.songIdentification?.details == retryDetails.details }

        client.identifySong()
        try await wait("bounds-check request") { requests(true).last?.id == client.songIdentification?.id }
        let latest = requests(true).last!
        var invalid = matched(latest, physicalID: "second")
        invalid.result?.match.title = String(repeating: "x", count: 2049)
        send(invalid)
        try await wait("invalid bounded song state disconnect") { !client.connected }
        precondition(client.songIdentification == nil && !client.songIdentificationSupported)
        print("PASS: song capability guards, view/request/source correlation, HD mode, Mac-key details gating, tune/receiver invalidation, dismiss/background audio preservation, timeout cleanup/retry and bounded state rejection")
    }
    static func checkPacketReview() {
        let connection = RemoteAPRSPacketConnection(id: UUID(), band: 0, frequency: 144_390_000, bitsPerSecond: 1200,
            power: 2, verifiedAt: Date(), kiss: true)
        let model = RemoteAPRSModel()
        precondition(model.conversationScope == nil, "Disconnected relay has no shared read-marker identity")
        model.setConversationScope("through-mac:fixture-one")
        precondition(model.conversationScope == "through-mac:fixture-one")
        var state = RemoteAPRSState(revision: 1, receiver: "TH-D74", status: "Connected", connected: true,
            callsign: "N0TEST", path: "", beaconBlocker: nil, stations: [], packets: [], packetConnection: connection)
        precondition(state.packetSetupSummary.frequencyHz == 144_390_000 && state.packetSetupSummary.power == "Low"
                     && state.packetSetupSummary.modem == "1200 bps" && state.packetSetupSummary.readAt == connection.verifiedAt,
                     "Through Mac summary derives settings from existing verified metadata")
        var noRead = state; noRead.packetConnection = nil
        precondition(noRead.packetSetupSummary.frequencyHz == nil && noRead.packetSetupSummary.readAt == nil,
                     "Older Mac metadata cannot invent a radio-settings read")
        model.accept(state)
        model.clear()
        precondition(model.state == nil && model.conversationScope == "through-mac:fixture-one",
                     "Closing an APRS tab preserves the connected Mac's stable read-marker scope")
        model.accept(state)
        model.setConversationScope("through-mac:fixture-two")
        precondition(model.state == nil && model.conversationScope == "through-mac:fixture-two",
                     "Changing Mac identity clears stale radio snapshots before opening another archive")
        model.setConversationScope(String(repeating: "x", count: 1_025))
        precondition(model.conversationScope == nil, "An oversized remote identity cannot create a persistent read key")
        model.setConversationScope("through-mac:fixture-one")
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
        native.connectionHealth = .init(transport: "Mac → Kenwood Bluetooth", phase: .connected,
            packetCount: 1, lastPacketAt: .now)
        native.service = RemoteAPRSServiceState(running: true, canStart: false, canStop: false,
            portName: "Kenwood Bluetooth", startBlocker: "Read-only relay", transmitEnabled: false)
        model.accept(native)
        precondition(model.state?.origin == "kenwoodBluetooth", "A transport change must update even when revisions coincide")
        let bytes = try! JSONEncoder().encode(native)
        var legacyJSON = try! JSONSerialization.jsonObject(with: bytes) as! [String: Any]
        legacyJSON.removeValue(forKey: "origin"); legacyJSON.removeValue(forKey: "packetsPerMinute")
        legacyJSON.removeValue(forKey: "connectionHealth")
        let legacy = try! JSONDecoder().decode(RemoteAPRSState.self, from: JSONSerialization.data(withJSONObject: legacyJSON))
        precondition(legacy.valid && legacy.origin == nil, "Legacy USB states remain valid without Bluetooth metadata")
        precondition(legacy.connectionHealth == nil, "Older Mac snapshots remain usable without connection health")
        precondition((try! JSONDecoder().decode(RemoteAPRSState.self, from: bytes)).connectionHealth == native.connectionHealth)
        var badHealth = native
        badHealth.connectionHealth?.packetCount = -1
        precondition(!badHealth.valid, "Malformed optional health counters are rejected")
        print("PASS: iPhone preserves same-connection reviews and cancels a review after packet-band/connection changes")
    }

    static func checkAPRSISViewing(_ client: RemoteClient, _ server: TestMac, _ mac: RemoteMac) async throws {
        let previousSource = client.aprsRelaySource
        let previousSourceChoice = server.aprsSourceChoiceSupported
        let previousInternet = server.aprsISViewSupported
        defer {
            client.disconnect(); client.selectAPRSRelaySource(previousSource)
            server.aprsSourceChoiceSupported = previousSourceChoice; server.aprsISViewSupported = previousInternet
        }
        func radioMutation(_ message: RemoteMessage) -> Bool {
            switch message {
            case .setAPRSService, .setRadtelAPRSService, .prepareBeacon, .sendBeacon,
                 .prepareKenwoodMessage, .sendKenwoodMessage, .cancelKenwoodMessage,
                 .prepareRadtelMessage, .sendRadtelMessage, .cancelRadtelMessage: true
            default: false
            }
        }
        client.disconnect(); server.aprsSourceChoiceSupported = true; server.aprsISViewSupported = true
        server.messages = []
        client.connect(to: mac, key: ""); client.setAPRSVisible(true)
        try await wait("APRS-IS viewing capability") { client.connected && client.aprsISViewSupported }
        client.selectAPRSRelaySource(.aprsIS)
        try await wait("explicit Internet source selection") { server.messages.contains { if case .selectAPRSRelaySource(.aprsIS) = $0 { true } else { false } } }
        let now = Date()
        let packet = APRSPacket(tnc2: "N0NET>APRS,TCPIP*,qAC,SERVER:!3950.00N/10500.00W-Network fixture", time: now)!
            .received(on: .init(kind: .aprsIS))
        let internetState = RemoteAPRSState(revision: 3, receiver: "APRS-IS · noam.aprs2.net:14580", status: "Receiving filtered Internet packets", connected: true,
            callsign: "N0TEST", path: "", beaconBlocker: "APRS-IS is receive only.", stations: [],
            packets: [.init(id: packet.id, time: now, source: packet.source, line: packet.body, message: nil, receivedVia: packet.receivedVia)],
            origin: "aprsIS", internet: .init(server: "noam.aprs2.net:14580", filter: "r/39.75/-105/50", loginStatus: "Receive-only login confirmed", lastLineAt: now, lastPacketAt: now))
        precondition(internetState.valid)
        for peer in server.peers.values { peer.send(.aprs(internetState)) }
        try await wait("Mac-owned Internet snapshot") { client.aprs.state?.isInternet == true }
        precondition(client.aprsRelaySource == .aprsIS && client.aprs.state?.internet?.server == "noam.aprs2.net:14580")
        precondition(client.aprs.state?.packets.first?.receivedVia?.kind == .aprsIS)
        server.messages = []
        client.setAPRSService(running: true, allowTransmit: true)
        client.setRadtelAPRSService(.init(id: UUID(), context: UUID(), running: false, endpointID: nil, confirmsKISS: false, allowBeacons: false, allowMessages: false))
        client.prepareBeacon(.init(id: UUID(), latitude: 39.75, longitude: -105, symbol: "[", comment: "", positionDescription: "Fixture"))
        client.sendBeacon(); client.prepareAPRSMessage(recipient: "N0PEER", text: "No transmit")
        client.sendAPRSMessage(); client.cancelAPRSMessage(UUID())
        client.prepareRadtelMessage(recipient: "N0PEER", text: "No transmit")
        client.sendRadtelMessage(); client.cancelRadtelMessage(UUID())
        try await Task.sleep(for: .milliseconds(80))
        precondition(!server.messages.contains(where: radioMutation), "Internet viewing never emits a radio service/beacon/message command")
        client.selectAPRSRelaySource(.kenwood)
        for peer in server.peers.values { peer.send(.aprs(internetState)) }
        try await Task.sleep(for: .milliseconds(80))
        precondition(client.aprs.state == nil, "A queued Internet snapshot cannot restore a previous source")
        client.selectAPRSRelaySource(.aprsIS); client.disconnect()
        server.aprsISViewSupported = false; server.messages = []
        client.connect(to: mac, key: ""); client.setAPRSVisible(true)
        try await wait("older Mac without Internet capability") { client.connected && !client.aprsISViewSupported }
        precondition(client.aprsRelaySource == .aprsIS && !server.messages.contains { if case .selectAPRSRelaySource(.aprsIS) = $0 { true } else { false } },
            "A saved Internet choice remains unavailable without sending an unknown enum to an older Mac")
        let radioState = RemoteAPRSState(revision: 1, receiver: "Kenwood", status: "Stopped", connected: false, callsign: "N0TEST", path: "", beaconBlocker: "Start on Mac", stations: [], packets: [], origin: "usb")
        for peer in server.peers.values { peer.send(.aprs(radioState)) }
        try await Task.sleep(for: .milliseconds(80))
        precondition(client.aprs.state == nil, "An older Mac's radio snapshot is not mislabeled as the saved Internet source")
        client.selectAPRSRelaySource(.kenwood)
        try await wait("explicit return to supported radio") { server.messages.contains { if case .selectAPRSRelaySource(.kenwood) = $0 { true } else { false } } }
        client.selectAPRSRelaySource(.aprsIS)
        precondition(client.aprsRelaySource == .kenwood && client.problem?.contains("Update Skywave on the Mac") == true)
        client.disconnect(); client.selectAPRSRelaySource(.aprsIS)
        server.aprsSourceChoiceSupported = false; server.messages = []
        client.connect(to: mac, key: ""); client.setAPRSVisible(true)
        try await wait("legacy Mac without source choice") { client.connected && !client.aprsSourceChoiceSupported }
        for peer in server.peers.values { peer.send(.aprs(radioState)) }
        try await Task.sleep(for: .milliseconds(80))
        precondition(client.aprsRelaySource == .aprsIS && client.aprs.state == nil)
        client.selectAPRSRelaySource(.kenwood)
        precondition(!server.messages.contains { if case .selectAPRSRelaySource = $0 { true } else { false } }, "Returning to a legacy radio view sends no new source-selection command")
        for peer in server.peers.values { peer.send(.aprs(radioState)) }
        try await wait("legacy radio view restored") { client.aprs.state?.origin == "usb" }
        print("PASS: encrypted APRS-IS view negotiation, explicit source, readonly command suppression, queued-source rejection and safe saved choice on old Macs")
    }

    static func main() async throws {
        checkPacketReview()
        let directory = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("Skywave-remote-satellite-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let satelliteStore = SatellitePlannerStore(directory: directory)
        let choiceSuite = "RemoteAPRSChoiceQA.\(UUID())", choicePreferences = UserDefaults(suiteName: choiceSuite)!
        defer { choicePreferences.removePersistentDomain(forName: choiceSuite) }
        let key = try RemotePairing.newKey(), server = try TestMac(key: key), client = RemoteClient(satelliteStore: satelliteStore, preferences: choicePreferences,
            songRecognitionTimeout: .seconds(2), songDetailsTimeout: .seconds(2))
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
        precondition(server.messages.contains {
            if case .hello(_, _, let capabilities) = $0 {
                return capabilities?.contains(SkywaveRemote.stereoPCMCapability) == true
            }
            return false
        }, "The phone must opt into stereo even when the Mac only supports mono")
        precondition(client.kenwoodListeningSupported)
        try await checkLiveSpectrum(client, server)
        try await checkWSPRMap(client, server)
        precondition(client.aprs.conversationScope == "through-mac:" + mac!.account,
                     "The production client supplies its selected Mac identity for radio conversation read status")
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
        try await checkSquelch(client, server, newMacGain)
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
            origin: "kenwoodBluetooth", packetsPerMinute: 3,
            connectionHealth: .init(transport: "Mac → Kenwood Bluetooth", phase: .connected, packetCount: 1, lastPacketAt: heard.time))
        for peer in server.peers.values { peer.send(.aprs(relay)) }
        try await wait("authenticated Bluetooth APRS relay") { client.aprs.state?.origin == "kenwoodBluetooth" }
        precondition(client.aprs.state?.connected == true && client.aprs.state?.service?.canStop == false && client.aprs.state?.beaconBlocker != nil)
        precondition(client.aprs.state?.stations.first?.reception == heardHeader && client.aprs.state?.packets.first?.reception == heardHeader)
        precondition(client.aprs.state?.connectionHealth == relay.connectionHealth,
                     "Authenticated Through Mac preserves read-only connection evidence")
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
        let sdrEQ = client.playbackEqualizer
        sdrEQ.apply(.music)
        server.status.receivers = nil
        server.status.selectedReceiverID = nil
        try await wait("legacy Mac with no receiver IDs") { client.radio != nil && client.radio?.selectedReceiverID == nil }
        let legacyEQ = client.playbackEqualizer
        precondition(!legacyEQ.settings.enabled && legacyEQ === client.playbackEqualizer)
        server.status = initialStatus
        try await wait("restore SDR selection") { client.radio?.selectedReceiverID == "sdr:test" }
        client.setListening(true)
        try await wait("initial live audio") { RemoteAudioPlayback.received > 2 }
        precondition(RemoteAudioPlayback.activeEqualizer === sdrEQ.controls)
        let activityID = client.liveActivity.sessionID!
        let activityProof = client.liveActivity.state!.confirmedAt!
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
        precondition(client.liveActivity.state!.confirmedAt! > activityProof,
            "Unchanged tuning still receives real fresh Mac status evidence in the background")
        precondition(RadioActivityFreshness.recent(client.liveActivity.state!, at: Date()))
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
        precondition(client.playbackEqualizer === sdrEQ && RemoteAudioPlayback.activeEqualizer === sdrEQ.controls)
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
        precondition(client.playbackEqualizer === sdrEQ && RemoteAudioPlayback.activeEqualizer == nil)
        precondition(sdrEQ.settings.enabled && sdrEQ.settings.preset == .music)
        client.suspend()
        try await wait("silent background disconnect") { !client.connected && server.disconnects == 2 }
        client.activate()
        try await wait("silent foreground reconnect") { client.connected && client.radio != nil }
        precondition(!client.listening && server.connections == 3)
        print("PASS  Silent background releases receiver and foreground reconnects with the saved key without restarting audio")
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
        let dstarEQ = client.playbackEqualizer
        precondition(!dstarEQ.settings.enabled)
        dstarEQ.apply(.speech)
        precondition(sdrEQ.settings.preset == .music)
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
        precondition(RemoteAudioPlayback.activeEqualizer === dstarEQ.controls)
        print("PASS: phone playback EQ follows the selected receiver across retunes, reconnects and D-STAR restarts, including legacy Mac fallback")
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

        precondition(!client.radtelAPRSSupported)
        server.messages = []
        client.prepareRadtelMessage(recipient: "N0PEER", text: "Old Mac")
        precondition(server.messages.isEmpty, "Legacy Mac never receives new Radtel commands")
        server.radtelSupported = true
        server.aprsSourceChoiceSupported = true
        client.connect(to: mac!, key: "")
        client.setAPRSVisible(true)
        try await wait("Radtel capability") { client.connected && client.radtelAPRSSupported }
        precondition(client.aprsSourceChoiceSupported)
        client.selectAPRSRelaySource(.radtel)
        try await wait("phone radio selection") { server.messages.contains { if case .selectAPRSRelaySource(.radtel) = $0 { true } else { false } } }
        let context = UUID()
        let setup = APRSSetupSummary(callsign: "N0TEST", path: "", transport: "Through Mac → Radtel Bluetooth", connected: true, transmitAccess: "Reviewed beacons and messages enabled")
        var radtelState = RemoteAPRSState(revision: 1, receiver: "Radtel · Through Mac", status: "Connected", connected: true,
            callsign: "N0TEST", path: "", beaconBlocker: nil, stations: [], packets: [], origin: "radtel",
            radtel: .init(context: context, radioID: UUID(), connectionID: UUID(), setup: setup, messageBlocker: nil, messages: []))
        for peer in server.peers.values { peer.send(.aprs(radtelState)) }
        try await wait("Radtel snapshot") { client.aprs.state?.radtel?.context == context }
        precondition(client.aprs.state?.packetSetupSummary.transport == setup.transport)
        server.messages = []
        client.setAPRSService(running: false, allowTransmit: false)
        try await Task.sleep(for: .milliseconds(80))
        precondition(!server.messages.contains { if case .setAPRSService = $0 { true } else { false } }, "Phone cannot stop or enable the Mac's Radtel session")
        client.prepareRadtelMessage(recipient: "N0PEER", text: "From phone")
        try await wait("message preview") { client.aprs.messagePreview != nil }
        precondition(client.aprs.messagePreview?.context == context && client.aprs.messagePreview?.text == "From phone")
        client.sendRadtelMessage(); client.sendRadtelMessage()
        try await wait("message result") { client.aprs.messageResult != nil }
        precondition(server.messages.filter { if case .sendRadtelMessage = $0 { true } else { false } }.count == 1, "Phone consumes a reviewed message only once")
        client.prepareRadtelMessage(recipient: "N0PEER", text: "Connection changed")
        try await wait("second review") { client.aprs.messagePreview != nil }
        radtelState.radtel = .init(context: UUID(), radioID: UUID(), connectionID: UUID(), setup: setup, messageBlocker: nil, messages: [])
        // Even a coincident revision must cancel the old radio's review.
        for peer in server.peers.values { peer.send(.aprs(radtelState)) }
        try await wait("changed context cancels review") { client.aprs.messagePreview == nil && client.aprs.state?.radtel?.context == radtelState.radtel?.context }
        client.sendRadtelMessage()
        precondition(server.messages.filter { if case .sendRadtelMessage = $0 { true } else { false } }.count == 1)
        let beacon = RemoteBeaconDraft(id: UUID(), latitude: 33.5, longitude: -84.5, symbol: "[", comment: "GPS", positionDescription: "Phone snapshot", radtelContext: radtelState.radtel!.context)
        client.prepareBeacon(beacon)
        try await wait("Radtel beacon preview") { client.aprs.preview != nil }
        precondition(client.aprs.preview?.radtelContext == radtelState.radtel?.context)
        client.setAPRSVisible(false)
        precondition(client.aprs.preview == nil && client.aprs.messagePreview == nil && client.aprs.state == nil)
        client.sendBeacon(); client.sendRadtelMessage()
        precondition(!server.messages.contains { if case .sendBeacon = $0 { true } else { false } })
        client.setAPRSVisible(true)
        server.messages = []
        client.selectAPRSRelaySource(.kenwood)
        try await wait("choose stopped Kenwood") { server.messages.contains { if case .selectAPRSRelaySource(.kenwood) = $0 { true } else { false } } }
        for peer in server.peers.values { peer.send(.aprs(radtelState)) }
        try await Task.sleep(for: .milliseconds(80))
        precondition(client.aprs.state == nil, "A queued snapshot from the previous model must not restore the wrong radio")
        let stoppedKenwood = RemoteAPRSState(revision: 1, receiver: "Kenwood APRS", status: "Stopped", connected: false,
            callsign: "N0TEST", path: "", beaconBlocker: "Start on Mac", stations: [], packets: [], origin: "usb")
        for peer in server.peers.values { peer.send(.aprs(stoppedKenwood)) }
        try await wait("stopped Kenwood visible") { client.aprs.state?.origin == "usb" }
        precondition(client.aprsRelaySource == .kenwood && client.aprs.state?.connected == false)
        client.selectAPRSRelaySource(.radtel)
        let stoppedSetup = APRSSetupSummary(callsign: "N0TEST", path: "", transport: "Through Mac → Radtel", connected: false, transmitAccess: "Receive only")
        let stoppedRadtel = RemoteAPRSState(revision: 1, receiver: "Radtel APRS", status: "Stopped", connected: false,
            callsign: "N0TEST", path: "", beaconBlocker: "Start on Mac", stations: [], packets: [], origin: "radtel",
            radtel: .init(context: UUID(), radioID: UUID(), connectionID: nil, setup: stoppedSetup, messageBlocker: "Start on Mac", messages: []))
        for peer in server.peers.values { peer.send(.aprs(stoppedRadtel)) }
        try await wait("stopped Radtel visible") { client.aprs.state?.origin == "radtel" }
        precondition(client.aprsRelaySource == .radtel && client.aprs.state?.connected == false)
        precondition(RemoteAPRSRelaySource.allCases == [.kenwood, .radtel, .aprsIS], "Both models stay listed independently of connection state")
        client.prepareRadtelMessage(recipient: "N0PEER", text: "Stopped")
        precondition(!server.messages.contains { switch $0 { case .setAPRSService, .setRadtelAPRSService, .prepareBeacon, .sendBeacon, .prepareRadtelMessage, .sendRadtelMessage, .tune, .stop: true; default: false } }, "Model selection itself cannot start, tune or transmit")
        precondition(choicePreferences.string(forKey: "remoteAPRSRelaySource") == "radtel")
        client.disconnect()
        server.messages = []
        client.connect(to: mac!, key: "")
        try await wait("saved phone radio choice") { client.connected && server.messages.contains { if case .selectAPRSRelaySource(.radtel) = $0 { true } else { false } } }
        client.disconnect()
        server.aprsSourceChoiceSupported = false
        server.messages = []
        client.connect(to: mac!, key: "")
        try await wait("legacy Mac without source choice") { client.connected && !client.aprsSourceChoiceSupported }
        client.selectAPRSRelaySource(.kenwood)
        precondition(client.problem?.contains("Update Skywave on the Mac") == true)
        precondition(!server.messages.contains { if case .selectAPRSRelaySource = $0 { true } else { false } }, "New selection commands require negotiation")
        client.problem = nil; client.disconnect()
        server.aprsSourceChoiceSupported = true; server.radtelControlSupported = true
        server.messages = []
        client.connect(to: mac!, key: "")
        client.setAPRSVisible(true)
        try await wait("Radtel Start/Stop capability") { client.connected && client.radtelAPRSControlSupported }
        var controlled = stoppedRadtel
        let endpoint = RemoteRadtelEndpoint(id: "usb:test-verified", label: "Verified test cable", transport: .usb, blocker: nil)
        let control = RemoteRadtelControlState(running: false, canStop: false, endpoints: [endpoint], preferredEndpointID: endpoint.id, transmitBlocker: nil)
        controlled.radtel = .init(context: UUID(), radioID: UUID(), connectionID: nil, setup: stoppedSetup, messageBlocker: "Start first", messages: [], control: control)
        for peer in server.peers.values { peer.send(.aprs(controlled)) }
        try await wait("remote connection metadata") { client.aprs.state?.radtel?.control?.canStart == true }
        let noConfirmation = RemoteRadtelServiceRequest(id: UUID(), context: controlled.radtel!.context, running: true, endpointID: endpoint.id, confirmsKISS: false, allowBeacons: false, allowMessages: false)
        client.setRadtelAPRSService(noConfirmation)
        precondition(!server.messages.contains { if case .setRadtelAPRSService = $0 { true } else { false } }, "Unconfirmed connection requests never leave the phone")
        let start = RemoteRadtelServiceRequest(id: UUID(), context: controlled.radtel!.context, running: true, endpointID: endpoint.id, confirmsKISS: true, allowBeacons: false, allowMessages: false)
        client.setRadtelAPRSService(start)
        try await wait("Radtel Start result") { client.aprs.serviceResult == "Simulated Radtel Start accepted" }
        precondition(!client.aprs.serviceBusy && server.messages.contains { if case .setRadtelAPRSService(let value) = $0 { value.id == start.id && value.endpointID == endpoint.id && !value.allowBeacons && !value.allowMessages } else { false } })
        let stop = RemoteRadtelServiceRequest(id: UUID(), context: controlled.radtel!.context, running: false, endpointID: nil, confirmsKISS: false, allowBeacons: false, allowMessages: false)
        client.setRadtelAPRSService(stop)
        try await wait("Radtel Stop result") { client.aprs.serviceResult == "Simulated Radtel Stop accepted" }
        client.disconnect(); server.radtelControlSupported = false; server.messages = []
        client.connect(to: mac!, key: "")
        try await wait("old Mac without Radtel service capability") { client.connected && !client.radtelAPRSControlSupported }
        for peer in server.peers.values { peer.send(.aprs(controlled)) }
        try await wait("legacy Radtel snapshot") { client.aprs.state?.radtel != nil }
        client.setRadtelAPRSService(start)
        precondition(!server.messages.contains { if case .setRadtelAPRSService = $0 { true } else { false } }, "Start/Stop commands require their own negotiated capability")
        client.disconnect()
        precondition(!client.radtelAPRSSupported)
        print("PASS: per-phone Kenwood/Radtel choice, both stopped models, old-snapshot rejection, no implicit radio control, saved choice and legacy capability guards")
        print("PASS: encrypted Radtel capability negotiation, relay snapshot, reviewed message/beacon commands, duplicate guards, radio-change invalidation and leaving-view cleanup")
        try await checkAPRSISViewing(client, server, mac!)
        server.kenwoodMessagesSupported = true
        client.connect(to: mac!, key: ""); client.setAPRSVisible(true)
        try await wait("Kenwood message capability") { client.connected && client.kenwoodMessagesSupported }
        client.selectAPRSRelaySource(.kenwood)
        var kenwood = stoppedKenwood
        kenwood.kenwoodMessages = .init(context: UUID(), messageBlocker: nil, messages: [], guidance: "Simulated verified Kenwood USB")
        for peer in server.peers.values { peer.send(.aprs(kenwood)) }
        try await wait("Kenwood message metadata") { client.aprs.state?.kenwoodMessages != nil }
        client.prepareAPRSMessage(recipient: "N0PEER-7", text: "From Kenwood phone")
        try await wait("Kenwood review") { client.aprs.messagePreview != nil }
        precondition(client.aprs.messagePreview?.context == kenwood.kenwoodMessages?.context)
        client.sendAPRSMessage(); client.sendAPRSMessage()
        try await wait("Kenwood send result") { client.aprs.messageResult == "Kenwood message queued on test Mac" }
        precondition(server.messages.filter { if case .sendKenwoodMessage = $0 { true } else { false } }.count == 1)
        client.cancelAPRSMessage(UUID())
        try await wait("Kenwood cancel") { server.messages.contains { if case .cancelKenwoodMessage(let context, _) = $0 { context == kenwood.kenwoodMessages?.context } else { false } } }
        client.prepareAPRSMessage(recipient: "N0PEER-7", text: "Context changes")
        try await wait("Kenwood second review") { client.aprs.messagePreview != nil }
        kenwood.kenwoodMessages = .init(context: UUID(), messageBlocker: nil, messages: [], guidance: "Changed Kenwood connection")
        for peer in server.peers.values { peer.send(.aprs(kenwood)) }
        try await wait("Kenwood stale review removed") { client.aprs.messagePreview == nil && client.aprs.state?.kenwoodMessages?.context == kenwood.kenwoodMessages?.context }
        client.disconnect(); server.kenwoodMessagesSupported = false; server.messages = []
        client.connect(to: mac!, key: ""); client.setAPRSVisible(true)
        try await wait("Old Mac lacks messaging") { client.connected && !client.kenwoodMessagesSupported }
        for peer in server.peers.values { peer.send(.aprs(kenwood)) }
        try await wait("Old Mac Kenwood") { client.aprs.state?.kenwoodMessages != nil }
        client.prepareAPRSMessage(recipient: "N0PEER-7", text: "Must stay local")
        precondition(!server.messages.contains { if case .prepareKenwoodMessage = $0 { true } else { false } }, "Unsupported message commands never leave phone")
        client.disconnect()
        precondition(!client.kenwoodMessagesSupported)
        print("PASS: encrypted Kenwood message negotiation, reviewed send, single-use confirmation, cancellation, changed context and old-server guards")
        try await checkSongIdentification(client, server, mac!)
    }
}
