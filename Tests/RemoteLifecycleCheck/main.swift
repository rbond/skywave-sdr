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
                    [SkywaveRemote.spectrumCapability, SkywaveRemote.aprsCapability, SkywaveRemote.receiverCapability, SkywaveRemote.digitalCapability]))
                peer.send(.status(status))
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
    static func main() async throws {
        let key = try RemotePairing.newKey(), server = try TestMac(key: key), client = RemoteClient()
        let oldPreference = UserDefaults.standard.object(forKey: "showRadioLiveActivity")
        client.showLiveActivity = true
        var mac: RemoteMac?
        defer {
            client.disconnect(); if let mac { client.forget(mac) }; server.stop()
            if let oldPreference { UserDefaults.standard.set(oldPreference, forKey: "showRadioLiveActivity") }
            else { UserDefaults.standard.removeObject(forKey: "showRadioLiveActivity") }
        }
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
        client.disconnect(); client.activate()
        try await Task.sleep(for: .milliseconds(400))
        precondition(!client.connected && !client.listening)
        print("PASS: explicit Disconnect cancels automatic reconnection")
    }
}
