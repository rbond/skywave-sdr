import Foundation
import Network

/// Replies over the Mac's real TLS/framing layer with controlled receiver state.
/// The listener is restricted to 127.0.0.1 and never advertises on Bonjour.
@MainActor private final class TestMac {
    let listener: NWListener
    let name = "SkywaveTV-Test-\(UUID())"
    var peer: RemoteConnection?
    var messages: [RemoteMessage] = []
    var supportsAPRSISReceive = true
    var supportsAircraft = true
    var aprsStarts: [UUID] = []
    var digitalStarts: [RemoteDigitalRequest] = []
    var aircraftSubscriptions: [Bool] = []
    var aircraftStarts: [(id: UUID, receiver: String)] = []
    var aircraftStops: [UUID] = []
    var library = SatelliteLibrary(locations: [.init(observer: .init(name: "Example", latitude: 34, longitude: -115))])
    var status = RemoteRadioStatus(receiver: "Test SDR", detail: "Receiving", running: true, receiving: true,
        canControl: true, frequency: 94_900_000, mode: "Broadcast FM", minimumFrequency: 100_000,
        maximumFrequency: 2_000_000_000, step: 100_000, modes: ["Broadcast FM"], profile: "Test",
        pinCount: 245, pins: (0..<200).map { RemotePin(frequency: UInt32(90_000_000 + $0 * 100_000), mode: "Broadcast FM", name: "Pin \($0)") },
        receivers: [.init(id: "sdr:test", name: "Test SDR", kind: "rtl", available: true, detail: "Ready"),
                    .init(id: "sdr:second", name: "Second SDR", kind: "sdrplay", available: true, detail: "Ready")],
        selectedReceiverID: "sdr:test", pinFilter: .init(total: 300, compatible: 245, context: "SDR"))

    init(key: String) throws {
        let parameters = try RemotePairing.parameters(key: key)
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.accept(connection) }
        }
        listener.start(queue: .main)
    }

    private func accept(_ connection: NWConnection) {
        let peer = RemoteConnection(connection)
        self.peer = peer
        peer.onMessage = { [weak self, weak peer] message in
            guard let self, let peer else { return }
            messages.append(message)
            switch message {
            case .hello(let version, let name, let capabilities):
                precondition(version == SkywaveRemote.version && name == "Skywave TV")
                precondition(capabilities?.contains(SkywaveRemote.aprsControlCapability) == false)
                precondition(capabilities?.contains(SkywaveRemote.radtelAPRSControlCapability) == false)
                precondition(capabilities?.contains(SkywaveRemote.aprsISReceiveCapability) == true)
                precondition(capabilities?.contains(SkywaveRemote.aircraftCapability) == true)
                let supported = capabilities?.filter {
                    (self.supportsAPRSISReceive || $0 != SkywaveRemote.aprsISReceiveCapability) &&
                    (self.supportsAircraft || $0 != SkywaveRemote.aircraftCapability)
                }
                peer.send(.hello(version: SkywaveRemote.version, name: "Mac", capabilities: supported))
                peer.send(.status(status))
            case .listen(true):
                for _ in 0..<4 {
                    peer.sendAudio(.init(sampleRate: 48_000, pcm: Data(repeating: 0, count: 1920)))
                }
            case .satelliteCatalogRequest(let id, let index):
                let chunks = SatelliteTransfer.chunks(id: id, library: library, includeLocations: true)
                peer.send(.satelliteCatalogChunk(chunks[index]))
            case .ping:
                peer.send(.status(status))
            case .startAPRSISReceive(let id):
                precondition(supportsAPRSISReceive)
                aprsStarts.append(id)
            case .startDigital(let request):
                digitalStarts.append(request)
            case .watchAircraft(let enabled):
                precondition(supportsAircraft)
                aircraftSubscriptions.append(enabled)
            case .startAircraft(let id, let receiverID):
                precondition(supportsAircraft && aircraftSubscriptions.last == true)
                aircraftStarts.append((id, receiverID))
            case .stopAircraft(let id):
                precondition(supportsAircraft && aircraftSubscriptions.last == true)
                aircraftStops.append(id)
            case .watchSpectrum, .watchDigital, .watchAPRS, .selectAPRSRelaySource, .listen(false),
                 .selectReceiver, .tune, .stopDigital: break
            default: preconditionFailure("Unexpected control or transmission command")
            }
        }
        peer.start()
    }

    func watched(_ enabled: Bool) -> Bool {
        var spectrum = false, aprs = false, digital = false
        for message in messages {
            switch message {
            case .watchSpectrum(enabled): spectrum = true
            case .watchAPRS(enabled): aprs = true
            case .watchDigital(enabled): digital = true
            default: break
            }
        }
        return spectrum && aprs && digital
    }
}

@main @MainActor struct TVClientCheck {
    static func wait(_ label: String, until predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(15)
        while !predicate() {
            guard Date() < deadline else { throw NSError(domain: "Timeout: " + label, code: 1) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func checkAircraft(_ tv: TVClient, server: TestMac) async throws {
        try await wait("aircraft subscription on reconnect") { server.aircraftSubscriptions == [true] }
        precondition(tv.supportsAircraft)
        let peer = server.peer!
        let receiver = RemoteAircraftReceiver(id: "sdr:second", name: "Second SDR")
        let idle = RemoteAircraftState(running: false, receiving: false, canStop: false, receiver: "",
            status: "Ready", receivers: [receiver], messages: 0, tracks: [])
        let now = Date()
        func track(_ id: UInt32, latitude: Double = 37.51234567890123) -> RemoteAircraftTrack {
            .init(id: id, callsign: "TEST1234", lastSeen: now, altitudeFeet: 32_500, altitudeIsGNSS: false,
                  groundSpeedKnots: 409.3421567890123, trueTrackDegrees: 312.1234567890123,
                  verticalRateFeetPerMinute: -1024, verticalRateIsGNSS: false,
                  position: .init(latitude: latitude, longitude: -122.01234567890123, receivedAt: now))
        }
        func active(_ tracks: [RemoteAircraftTrack], owner: Bool = false) -> RemoteAircraftState {
            .init(running: true, receiving: true, canStop: owner, receiver: receiver.name,
                  status: "Receiving", receivers: [], messages: 8000, tracks: tracks)
        }
        let tracks = (0..<512).map { track(0xA00001 + UInt32($0)) }
        let full = active(tracks)
        let frame = try SkywaveRemote.frame(.aircraft(full))
        precondition(full.valid && frame.count - 4 <= SkywaveRemote.maximumFrameSize)
        let duplicate = active([tracks[0], tracks[0]])
        precondition(!duplicate.valid && !active(tracks + [track(1)]).valid)
        precondition(!active([track(1, latitude: 91)]).valid)
        peer.send(.aircraft(full))
        try await wait("full aircraft snapshot") { tv.aircraft?.tracks.count == 512 }
        precondition(tv.aircraft?.tracks.first?.position?.latitude == tracks[0].position?.latitude)
        tv.stopAircraft()
        tv.startAircraft(receiverID: receiver.id)
        precondition(!tv.aircraftPending)
        print("PASS 512 aircraft in one frame, invalid track rejection and observer controls")

        peer.send(.aircraft(idle))
        try await wait("idle aircraft") { tv.aircraft?.running == false }
        tv.stopAircraft()
        tv.startAircraft(receiverID: "sdr:test") // Available for audio only.
        precondition(!tv.aircraftPending)
        tv.startAircraft(receiverID: receiver.id)
        tv.startAircraft(receiverID: receiver.id)
        try await wait("aircraft start") { !server.aircraftStarts.isEmpty }
        let first = server.aircraftStarts[0]
        precondition(first.receiver == receiver.id && tv.aircraftPending)
        peer.send(.aircraftResult(.init(id: first.id, success: false, message: "Busy")))
        try await wait("aircraft start failed") { !tv.aircraftPending && tv.aircraftMessage == "Busy" }
        tv.startAircraft(receiverID: receiver.id)
        try await wait("aircraft retry") { server.aircraftStarts.count >= 2 }
        let retry = server.aircraftStarts[1]
        precondition(retry.id != first.id && retry.receiver == receiver.id)
        peer.send(.aircraftResult(.init(id: first.id, success: false, message: "Late")))
        server.status.detail = "Retrying"
        peer.send(.status(server.status))
        try await wait("old aircraft reply delivered") { tv.radio?.detail == "Retrying" }
        precondition(tv.aircraftPending && tv.aircraftMessage != "Late")
        peer.send(.aircraftResult(.init(id: retry.id, success: true, message: "OK")))
        let owned = active([tracks[0]], owner: true)
        peer.send(.aircraft(owned))
        try await wait("aircraft owner") { tv.aircraft?.canStop == true && !tv.aircraftPending }
        tv.stopAircraft()
        tv.stopAircraft()
        try await wait("aircraft stop") { !server.aircraftStops.isEmpty }
        let stop = server.aircraftStops[0]
        precondition(tv.aircraftPending && stop != retry.id)
        peer.send(.aircraftResult(.init(id: stop, success: true, message: "Stopped")))
        peer.send(.aircraft(idle))
        try await wait("aircraft stopped") { tv.aircraft?.running == false && !tv.aircraftPending }
        print("PASS aircraft receiver checks, duplicate suppression, matched replies and owner stop")

        tv.startAircraft(receiverID: receiver.id)
        try await wait("pending aircraft start") { server.aircraftStarts.count >= 3 }
        tv.watch(.spectrum)
        try await wait("aircraft unsubscribe") { server.aircraftSubscriptions == [true, false] }
        precondition(server.aircraftStarts.count == 3 && server.aircraftStops == [stop])
        peer.send(.aircraftResult(.init(id: server.aircraftStarts[2].id, success: false, message: "Late")))
        peer.send(.aircraft(owned))
        // The next status confirms both late messages have arrived.
        server.status.detail = "Updated"
        peer.send(.status(server.status))
        try await wait("post-aircraft status") { tv.radio?.detail == "Updated" }
        precondition(tv.aircraft == nil && !tv.aircraftPending && tv.aircraftMessage.isEmpty)
        tv.watch(.aircraft)
        try await wait("aircraft resubscribe") { server.aircraftSubscriptions == [true, false, true] }
        peer.send(.aircraft(owned))
        try await wait("aircraft restored") { tv.aircraft?.canStop == true }
        tv.stopAircraft()
        try await wait("pending aircraft stop") { server.aircraftStops.count == 2 }
        peer.send(.aircraft(duplicate))
        try await wait("invalid aircraft snapshot disconnect") { !tv.connected }
        precondition(!tv.supportsAircraft && tv.aircraft == nil && !tv.aircraftPending && tv.aircraftMessage.isEmpty)
        print("PASS offscreen aircraft cleanup, late frame rejection and invalid snapshot disconnect")
    }

    static func main() async throws {
        let key = try RemotePairing.newKey()
        let server = try TestMac(key: key)
        defer { server.peer?.close(nil); server.listener.cancel() }
        try await wait("loopback listener") { (server.listener.port?.rawValue ?? 0) > 0 }
        LifecycleEndpoint.port = server.listener.port
        LifecycleEndpoint.name = server.name
        let mac = TVMac(endpoint: .service(name: server.name, type: SkywaveRemote.serviceType, domain: "local.", interface: nil))!
        let suite = "TVClientCheck." + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let tv = TVClient(defaults: prefs)
        tv.watch(.spectrum)
        tv.connect(to: mac, key: "not-valid")
        precondition(tv.problem != nil && !tv.connecting && !tv.hasKey(for: mac))
        tv.connect(to: mac, key: key)
        try await wait("ready") { tv.connected && tv.radio != nil }
        precondition(tv.aprsSources.count == 3 && tv.hasKey(for: mac))
        let peer = server.peer!
        precondition(tv.radio?.pins.count == 200 && tv.radio?.pinCount == 245 && tv.radio?.pinFilter?.hidden == 55)
        print("PASS encrypted pairing, receiver status and bounded pins")
        let frame = RemoteSpectrumFrame(frequency: 94_900_000, mode: "Broadcast FM", sequence: 1,
                                        lowerHz: 94_000_000, upperHz: 96_000_000, levels: Data([14, 217]))
        peer.send(.spectrum(frame))
        try await wait("spectrum") { tv.spectrum.frame?.sequence == 1 }
        tv.setListening(true)
        try await wait("audio") { RemoteAudioPlayback.received > 1 }
        tv.setListening(false)
        try await wait("unsubscribe") { server.messages.contains { if case .listen(false) = $0 { return true }; return false } }
        tv.tune(frequency: 95_100_000, mode: "Broadcast FM")
        try await wait("tune") { server.messages.contains { if case .tune(95_100_000, "Broadcast FM") = $0 { return true }; return false } }
        precondition(tv.spectrum.frame == nil)
        tv.selectReceiver("sdr:second")
        try await wait("selection") { server.messages.contains { if case .selectReceiver("sdr:second") = $0 { return true }; return false } }
        print("PASS waterfall, subscription, PCM delivery, pause, retune and receiver selection")

        tv.watch(.aprs)
        let station = RemoteAPRSStation(id: "K1TEST", source: "K1TEST", heardAt: .now,
            latitude: 34, longitude: -115, positionAt: .now, detail: "Test station", weather: "Clear",
            trail: [.init(latitude: 33.99, longitude: -115.02, time: .now)])
        func snapshot(_ origin: String, via: APRSReceiveSource.Kind, connected: Bool = true) -> RemoteAPRSState {
            var row = station
            row.receivedVia = .init(kind: via)
            row.positionReceivedVia = row.receivedVia
            var value = RemoteAPRSState(revision: 1, receiver: "Example", status: connected ? "Connected" : "Offline", connected: connected,
                callsign: "TEST", path: "", beaconBlocker: "Read only", stations: [row], packets: [], origin: origin)
            if origin == "radtel" {
                let summary = APRSSetupSummary(callsign: "TEST", path: "", transport: "KISS", connected: true, transmitAccess: "Read only")
                value.radtel = .init(context: UUID(), radioID: UUID(), connectionID: UUID(),
                                     setup: summary, messageBlocker: "Read only", messages: [])
            }
            if origin == "aprsIS" {
                value.internet = .init(server: "sample", filter: "", loginStatus: "ok")
            }
            precondition(value.valid)
            return value
        }
        func rejectStart() {
            precondition(!tv.canStartAPRSISReceive)
            tv.startAPRSISReceive()
            precondition(!tv.aprsStarting)
        }
        let kenwood = snapshot("usb", via: .kenwoodUSB)
        peer.send(.aprs(kenwood))
        try await wait("Kenwood USB") { tv.aprs?.origin == "usb" && tv.aprs?.stations.first?.trail?.count == 1 }
        peer.send(.aprs(snapshot("kenwoodBluetooth", via: .kenwoodBluetooth)))
        try await wait("Kenwood Bluetooth") { tv.aprs?.origin == "kenwoodBluetooth" }
        tv.selectAPRSSource(.radtel)
        peer.send(.aprs(snapshot("radtel", via: .radtelBluetooth)))
        try await wait("Radtel") { tv.aprs?.origin == "radtel" }
        rejectStart()
        tv.selectAPRSSource(.aprsIS)
        peer.send(.aprs(kenwood))
        try await Task.sleep(for: .milliseconds(150))
        precondition(tv.aprs == nil)
        var live = snapshot("aprsIS", via: .aprsIS)
        live.internet?.running = false // A connected feed takes precedence over a stale idle flag.
        peer.send(.aprs(live))
        try await wait("APRS-IS") { tv.aprs?.isInternet == true }
        print("PASS read-only Kenwood USB and Bluetooth, Radtel, APRS-IS viewing and stale snapshot rejection")

        rejectStart()
        var internet = snapshot("aprsIS", via: .aprsIS, connected: false)
        peer.send(.aprs(internet))
        try await wait("APRS-IS unknown running state") { tv.aprs?.connected == false }
        rejectStart()
        internet.internet?.running = true
        peer.send(.aprs(internet))
        try await wait("APRS-IS connecting") { tv.aprs?.internet?.running == true }
        rejectStart()
        internet.internet?.running = false
        internet.internet?.receiveBlocker = "Set a callsign"
        peer.send(.aprs(internet))
        try await wait("APRS-IS blocked") { tv.aprs?.internet?.receiveBlocker != nil }
        rejectStart()
        internet.internet?.receiveBlocker = nil
        peer.send(.aprs(internet))
        try await wait("APRS-IS ready") { tv.canStartAPRSISReceive }
        tv.startAPRSISReceive()
        precondition(tv.aprsStarting && !tv.canStartAPRSISReceive)
        tv.startAPRSISReceive()
        try await wait("APRS-IS start") { !server.aprsStarts.isEmpty }
        let first = server.aprsStarts[0]
        peer.send(.aprsServiceResult(.init(id: first, message: "Check login")))
        try await wait("APRS-IS reply") { !tv.aprsStarting && tv.aprsStartMessage == "Check login" }
        precondition(tv.canStartAPRSISReceive)
        tv.startAPRSISReceive()
        try await wait("APRS-IS retry") { server.aprsStarts.count >= 2 }
        let second = server.aprsStarts[1]
        precondition(second != first)
        // A later snapshot confirms the old reply was delivered before checking state.
        peer.send(.aprsServiceResult(.init(id: first, message: "Stale")))
        internet.internet?.lastLineAt = .now
        peer.send(.aprs(internet))
        try await wait("APRS-IS refresh") { tv.aprs?.internet?.lastLineAt != nil }
        precondition(tv.aprsStarting && tv.aprsStartMessage != "Stale")
        peer.send(.aprs(live))
        try await wait("APRS-IS connected before reply") { tv.aprs?.connected == true }
        precondition(!tv.aprsStarting && tv.aprsStartMessage.isEmpty)
        peer.send(.aprsServiceResult(.init(id: second, message: "Started")))
        peer.send(.aprs(internet))
        try await wait("APRS-IS ready after disconnect") { tv.canStartAPRSISReceive }
        precondition(tv.aprsStartMessage.isEmpty)
        tv.startAPRSISReceive()
        try await wait("APRS-IS pending source change") { server.aprsStarts.count >= 3 }
        let third = server.aprsStarts[2]
        tv.selectAPRSSource(.kenwood)
        precondition(!tv.aprsStarting && tv.aprsStartMessage.isEmpty)
        peer.send(.aprsServiceResult(.init(id: third, message: "Late")))
        peer.send(.aprs(kenwood))
        try await wait("back to Kenwood") { tv.aprs?.origin == "usb" }
        precondition(tv.aprsStartMessage.isEmpty && server.aprsStarts == [first, second, third])
        rejectStart()
        print("PASS APRS-IS receive guards, duplicate suppression, matched replies and source changes")

        tv.watch(.globe)
        let current = UUID()
        func digital(_ running: Bool, _ owner: Bool) -> RemoteMessage {
            .digital(.init(sessionID: running ? current : nil, running: running, receiving: running,
                decoding: false, canControl: owner, mode: "FT8", frequency: 14_074_000, receiverID: nil,
                receiver: "sample", detail: "test", availableModes: [.ft8], receivers: [
                    .init(id: "sdr:busy", name: "Busy", available: false, detail: "In use", minimum: 100_000, maximum: 30_000_000),
                    .init(id: "sdr:vhf", name: "VHF", available: true, detail: "Ready", minimum: 24_000_000, maximum: 300_000_000),
                    .init(id: "sdr:second", name: "Second SDR", available: true, detail: "Ready", minimum: 100_000, maximum: 30_000_000)
                ], decodes: []))
        }
        peer.send(digital(true, false))
        try await wait("observer") { tv.digital?.running == true }
        tv.stopDigital()
        precondition(!tv.canStopDigital && !tv.digitalPending)
        peer.send(digital(false, true))
        try await wait("idle") { tv.digital?.running == false }
        for unavailable in ["sdr:missing", "sdr:busy", "sdr:vhf"] {
            tv.startDigital(mode: .ft8, frequency: 14_074_000, receiverID: unavailable)
            precondition(!tv.digitalPending)
        }
        tv.startDigital(mode: .ft8, frequency: 14_074_000)
        try await wait("automatic start") { !server.digitalStarts.isEmpty }
        let automatic = server.digitalStarts[0]
        precondition(automatic.receiverID == nil)
        peer.send(.digitalResult(.init(id: automatic.id, success: false, message: "Try again")))
        try await wait("retry allowed") { !tv.digitalPending }
        tv.startDigital(mode: .ft8, frequency: 14_074_000, receiverID: "sdr:second")
        try await wait("selected SDR start") { server.digitalStarts.count >= 2 }
        let chosen = server.digitalStarts[1]
        precondition(chosen.receiverID == "sdr:second" && chosen.mode == .ft8 && chosen.frequency == 14_074_000)
        peer.send(.digitalResult(.init(id: chosen.id, success: true, message: "OK")))
        peer.send(digital(true, true))
        try await wait("owner") { tv.canStopDigital }
        tv.stopDigital()
        try await wait("stop") { server.messages.filter { if case .stopDigital = $0 { return true }; return false }.count == 1 }
        precondition(server.digitalStarts.count == 2)
        print("PASS digital session ownership, automatic and explicit SDR selection, unavailable SDR rejection and stop")

        tv.watch(.satellites)
        try await wait("satellites") { tv.library.observer?.name == "Example" && !tv.satelliteDownloading }
        precondition(tv.aprs == nil && tv.digital == nil && tv.spectrum.frame == nil)
        precondition(server.watched(true) && server.watched(false))
        print("PASS satellite sync with site and offscreen feed release")

        tv.suspend()
        precondition(!tv.connected && tv.radio == nil && tv.library.observer == nil && !tv.listening && !tv.digitalPending && tv.hasKey(for: mac))
        tv.watch(.aircraft)
        tv.connect(to: mac, key: "")
        try await checkAircraft(tv, server: server)

        server.supportsAircraft = false
        server.supportsAPRSISReceive = false
        tv.watch(.satellites)
        tv.connect(to: mac, key: "")
        try await wait("reconnect") { tv.connected && tv.library.observer?.name == "Example" }
        tv.watch(.aircraft)
        tv.startAircraft(receiverID: "sdr:second")
        tv.stopAircraft()
        precondition(!tv.supportsAircraft && tv.aircraft == nil && !tv.aircraftPending)
        tv.watch(.aprs)
        tv.selectAPRSSource(.aprsIS)
        server.peer!.send(.aprs(internet))
        try await wait("view-only Mac") { tv.aprs?.isInternet == true }
        rejectStart()
        let beforeChange = server.messages.count
        tv.selectAPRSSource(.radtel)
        try await wait("older Mac remains connected") {
            server.messages.dropFirst(beforeChange).contains {
                if case .selectAPRSRelaySource(.radtel) = $0 { return true }
                return false
            }
        }
        precondition(server.aprsStarts.count == 3)
        print("PASS older Mac receives no aircraft commands and supports APRS-IS viewing without receive control")
        tv.forget(mac)
        precondition(!tv.connected && !tv.hasKey(for: mac))
        print("PASS suspend, paired reconnect and forget")
    }
}
