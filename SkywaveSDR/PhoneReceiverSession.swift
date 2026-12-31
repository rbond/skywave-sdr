import Foundation

struct PhoneReceiverAudience: Equatable {
    let id: UUID
    let name: String
    let streaming: Bool
    var bytesPerSecond: Double = 0
    var throughputLabel: String { RemoteThroughput.label(bytesPerSecond) }
    static func label(_ audience: [Self]) -> String? {
        guard !audience.isEmpty else { return nil }
        let streaming = audience.filter(\.streaming)
        let shown = streaming.isEmpty ? audience : streaming
        return "\(streaming.isEmpty ? "Selected on" : "Streaming to") \(shown.map(\.name).joined(separator: ", "))"
    }
}

struct PhoneReceiverActivity: Identifiable, Equatable {
    let device: RadioDevice
    let audience: String
    let frequency: UInt32
    let mode: String
    let receiving: Bool
    var phones: [PhoneReceiverAudience] = []
    var bytesPerSecond: Double { phones.reduce(0) { $0 + $1.bytesPerSecond } }
    var throughputHelp: String {
        phones.map { "\($0.name): \($0.throughputLabel)" }.joined(separator: "\n")
        + "\nRecent outbound Skywave application data (about 2 seconds), including audio, spectrum and control/APRS. Counts data processed by the network stack; excludes TLS, TCP/IP and Wi-Fi overhead and retransmissions."
    }
    var id: String { device.physicalIdentity }
}

/// A physical SDR has one stream; phones viewing it share that stream and its tuning.
/// The desk can release its engine to these listeners without stopping USB acquisition.
@MainActor
final class PhoneReceiverSession {
    let device: RadioDevice
    let radio: any ScanRadio
    let antenna: ReceiverAntenna
    var owners: Set<UUID> = []
    var closing = false
    var relay: RemoteAudioRelay?
    init(device: RadioDevice, radio: any ScanRadio, antenna: ReceiverAntenna) { self.device = device; self.radio = radio; self.antenna = antenna }
    func isUsing(_ other: any ScanRadio) -> Bool { (radio as AnyObject) === (other as AnyObject) }
}

extension RadioSession {
    /// Global activity rows remain visible when the desk views another receiver.
    var phoneReceiverActivities: [PhoneReceiverActivity] {
        phoneReceiverSessions.values.compactMap { route in
            let phones = (phoneReceiverAudiences["sdr:\(route.device.physicalIdentity)"] ?? []).filter(\.streaming)
            guard !route.closing, let label = PhoneReceiverAudience.label(phones) else { return nil }
            let snapshot = route.radio.snapshot()
            guard snapshot.running else { return nil }
            let settings = route.radio.settings()
            return PhoneReceiverActivity(device: route.device, audience: label,
                frequency: snapshot.tunedFrequency > 0 ? snapshot.tunedFrequency : settings.frequency,
                mode: snapshot.mode.rawValue, receiving: snapshot.receiving, phones: phones)
        }.sorted { $0.device.name == $1.device.name ? $0.id < $1.id : $0.device.name < $1.device.name }
    }

    func phoneSession(for device: RadioDevice) -> PhoneReceiverSession? { phoneReceiverSessions[device.physicalIdentity] }
    func phoneOwns(_ device: RadioDevice) -> Bool { phoneSession(for: device) != nil }
    var phoneSharesDesk: Bool { phoneReceiverSessions.values.contains { $0.isUsing(radio) && !$0.closing } }

    func phoneReceiverIssue(_ device: RadioDevice) -> String? {
        if deskSession(for: device)?.closing == true { return "Waiting for this receiver's Desk playback to stop…" }
        if let route = phoneSession(for: device) { return route.closing ? "Waiting for this receiver to close…" : nil }
        if externalReceiverReservations.contains(where: { $0.device.physicalIdentity == device.physicalIdentity }) {
            return "In use by \(externalReceiverReservations.first { $0.device.physicalIdentity == device.physicalIdentity }!.name)."
        }
        if receiverActivities.contains(where: { assignedReceiver(for: $0)?.physicalIdentity == device.physicalIdentity }) {
            return "In use by a Skywave decoder or scan. Stop it in its owning window first."
        }
        if listeningReceiver?.physicalIdentity == device.physicalIdentity && listeningBusy { return "This receiver is in use by another Skywave feature." }
        if listeningReceiver?.physicalIdentity != device.physicalIdentity && independentRadioFactory == nil { return "Independent receiver routing is unavailable." }
        return nil
    }

    func acquirePhoneReceiver(_ device: RadioDevice, owner: UUID) throws -> PhoneReceiverSession {
        if let issue = phoneReceiverIssue(device) { throw RadioError.message(issue) }
        if let route = phoneSession(for: device) { route.owners.insert(owner); return route }
        let engine: any ScanRadio
        if listeningReceiver?.physicalIdentity == device.physicalIdentity { engine = radio }
        else if let desk = deskSession(for: device) {
            engine = desk.radio
            if !desk.requestedPlayback { engine.setMonitoringAudio(false) }
        }
        else if let factory = independentRadioFactory { engine = factory(false) }
        else { throw RadioError.message("Independent receiver routing is unavailable.") }
        let antenna = deskSession(for: device)?.antenna ?? selectedAntenna
        if !engine.snapshot().running { engine.setAntenna(antenna) }
        engine.setDeskControls(gain: deskSettings.gainByReceiver[device.identity] ?? ReceiverGainSettings(),
            bandwidths: Dictionary(uniqueKeysWithValues: ReceiverMode.allCases.compactMap { mode in deskBandwidth(for: mode).map { (mode.rawValue, $0) } }))
        engine.setSignalControls(signalSettings(for: device))
        engine.setPlaybackEqualizer(playbackEqualizer(for: device).controls)
        engine.setListeningSquelch(listeningSquelch(for: device))
        let route = PhoneReceiverSession(device: device, radio: engine, antenna: antenna)
        route.owners.insert(owner)
        phoneReceiverSessions[device.physicalIdentity] = route
        return route
    }

    func releasePhoneReceiver(owner: UUID) {
        for route in Array(phoneReceiverSessions.values) where route.owners.remove(owner) != nil && route.owners.isEmpty {
            route.relay?.stop(); route.relay = nil
            (route.radio as? ReceiverRadio)?.setRemoteAudioTap(nil)
            if keepsDeskPlayback && route.radio.snapshot().running && (route.isUsing(radio) || deskSession(for: route.device)?.isUsing(route.radio) == true) {
                phoneReceiverSessions[route.device.physicalIdentity] = nil; continue
            }
            route.closing = true
            route.radio.stop()
            Task { [weak self, weak route] in
                guard let route else { return }
                await route.radio.waitUntilStopped()
                guard let self, phoneReceiverSessions[route.device.physicalIdentity] === route else { return }
                phoneReceiverSessions[route.device.physicalIdentity] = nil
            }
        }
    }

    /// Idle desk engines can adopt a phone stream. A running desk stream can move
    /// to phone ownership while a fresh desk engine opens the newly chosen SDR.
    func prepareDeskSelection(_ device: RadioDevice) -> Bool {
        guard !scanning else { return false }
        if device.id == selectedDevice { return true }
        if radio.snapshot().running && !phoneSharesDesk { return false }
        if let target = phoneSession(for: device), target.closing { return false }
        if let target = phoneSession(for: device) {
            if radio.snapshot().running { radio.setAudio(volume: 0, muted: true); radio.setMonitoringAudio(false) }
            radio = target.radio
            radio.setMonitoringAudio(true)
            radio.discover()
            SkywaveLog.event(.receiver, "Receiver Desk adopted the iPhone stream for \(device.name); refreshing shared receiver inventory.")
        } else if phoneSharesDesk {
            guard let factory = independentRadioFactory else { return false }
            radio.setAudio(volume: 0, muted: true)
            radio.setMonitoringAudio(false)
            radio = factory(true)
            radio.discover()
            SkywaveLog.event(.receiver, "Receiver Desk handed its stream to the iPhone and prepared a separate engine for \(device.name).")
        }
        radio.setMonitoringAudio(true)
        radio.setAudio(volume: Float(volume), muted: muted)
        radio.setAntenna(selectedAntenna)
        return true
    }
}
