import Foundation

@MainActor
final class IPhoneReceiverRouter {
    private let session: RadioSession
    private var ports: [SerialPacketPort] = []
    private var audioInputs: [KenwoodAudioDevice] = []
    private var discoveredAt = Date.distantPast
    private var lastSDR: [String: (snapshot: RadioSnapshot, frequency: UInt32, mode: String)] = [:]
    private let findPorts: @Sendable () -> [SerialPacketPort]
    private let findAudio: @Sendable () -> [KenwoodAudioDevice]
    private let makeKenwood: @MainActor () -> KenwoodDeskModel
    @MainActor private final class KenwoodRoute {
        let model: KenwoodDeskModel
        let relay = RemoteAudioRelay(deliver: { _ in })
        var owners: Set<UUID> = []
        var frequency: UInt32 = 144_390_000
        var mode = "FM"
        var band = KenwoodBand.b
        var closing = false
        init(model: KenwoodDeskModel) { self.model = model }
    }
    private var kenwoods: [String: KenwoodRoute] = [:]
    init(session: RadioSession,
         findPorts: @escaping @Sendable () -> [SerialPacketPort] = { SerialPacketPort.discover() },
         findAudio: @escaping @Sendable () -> [KenwoodAudioDevice] = { KenwoodAudioDevice.discover() },
         makeKenwood: (@MainActor () -> KenwoodDeskModel)? = nil) {
        self.session = session; self.findPorts = findPorts; self.findAudio = findAudio
        self.makeKenwood = makeKenwood ?? { KenwoodDeskModel(monitorAudio: false) }
    }
    static func key(_ device: RadioDevice) -> String { "sdr:\(device.physicalIdentity)" }
    var defaultKey: String? { session.listeningReceiver.map(Self.key) ?? choices().first?.id }

    private func discover() {
        guard Date().timeIntervalSince(discoveredAt) > 5 else { return }
        ports = findPorts().filter(\.supportsKenwoodSetup)
        audioInputs = findAudio().filter { $0.sampleRate == 48_000 }
        discoveredAt = .now
    }
    func device(_ key: String?) -> RadioDevice? { session.receiverDevices.first { Self.key($0) == key } }
    func packetConnection(_ key: String?) -> RemoteAPRSPacketConnection? {
        guard let port = port(key), let activity = session.usbAPRSActivity, activity.kenwoodPortID == port.id else { return nil }
        return activity.packetConnection?.remoteStatus
    }

    func kenwoodBands(_ key: String?) -> [RemoteKenwoodBandStatus]? {
        guard let port = port(key) ?? ports.first(where: { "dstar:\($0.id)" == key }) else { return nil }
        return KenwoodBandMonitor.shared.remoteStatus(for: port.id)
    }

    func isDStar(_ key: String?) -> Bool { key?.hasPrefix("dstar:") == true }
    private func dstarModel(_ key: String?) -> DStarListeningModel? {
        guard let model = session.dstarListening, "dstar:\(model.listeningPortID)" == key else { return nil }
        return model
    }
    func dstarStatus(_ key: String?) -> RemoteDStarAudioStatus? {
        guard isDStar(key) else { return nil }
        return dstarModel(key)?.remoteStatus ?? .init(sessionID: nil, phase: .stopped)
    }
    func receiving(_ key: String?) -> Bool {
        dstarStatus(key).map { $0.phase == .listening } ?? snapshot(key).receiving
    }

    private func port(_ key: String?) -> SerialPacketPort? { ports.first { "kenwood:\($0.id)" == key } }
    private func audio(for port: SerialPacketPort) -> KenwoodAudioDevice? {
        let savedPort = UserDefaults.standard.string(forKey: "KenwoodDeskPort") ?? ""
        let savedAudio = UserDefaults.standard.string(forKey: "KenwoodDeskAudio") ?? ""
        if savedPort == port.id, let input = audioInputs.first(where: { $0.id == savedAudio }) { return input }
        return ports.count == 1 && audioInputs.count == 1 ? audioInputs[0] : nil
    }
    func choices(includeDStar: Bool = false) -> [RemoteReceiverChoice] {
        discover()
        var result = session.receiverDevices.prefix(includeDStar ? 24 : 32).map { device in
            let issue = session.phoneReceiverIssue(device)
            let detail = issue ?? (session.phoneOwns(device) ? "Shared iPhone listening session"
                : session.deskOwnsPlayback(device) || session.listeningReceiver?.id == device.id && session.radio.snapshot().running ? "Listening on Mac; shared tuning" : "Available")
            var choice = RemoteReceiverChoice(id: Self.key(device), name: String(device.name.prefix(80)),
                kind: device.family == .sdrplay ? "sdrplay" : "rtl", available: issue == nil, detail: String(detail.prefix(200)))
            choice.physicalRadioID = try? device.register(in: session.registry)
            choice.connectionID = device.connectionEndpoint.id
            choice.capabilities = device.connectionEndpoint.capabilities?.map(\.rawValue)
            return choice
        }
        for port in ports.prefix(8) {
            let key = "kenwood:\(port.id)"
            let issue = kenwoods[key]?.closing == true ? "Waiting for the Kenwood to restore its settings…" : kenwoods[key]?.model.busy == true ? nil : KenwoodUseMonitor.shared.startBlocker(for: port.id)
                ?? (audio(for: port) == nil ? "Select this radio's Kenwood USB audio input in Receiver Desk on the Mac." : nil)
            let portName = port.pickerName(in: ports)
            var choice = RemoteReceiverChoice(id: key, name: String(portName.prefix(80)), kind: "kenwood",
                available: issue == nil, detail: String((issue ?? "Kenwood selectable A/B USB audio; temporary settings restored on Stop").prefix(200)))
            let endpoint = RadioConnectionIdentity.kenwoodPort(port.id)
            choice.physicalRadioID = try? session.registry.registerKenwood(endpoint)
            choice.connectionID = endpoint.id
            choice.capabilities = [RadioCapability.control, .receiveAudio].map(\.rawValue)
            result.append(choice)
            if includeDStar {
                let dataKey = "dstar:\(port.id)"
                let model = dstarModel(dataKey)
                let ready = model?.remoteStatus.canListen == true
                let detail = ready ? "Shared Mac D-STAR USB audio; tuning and replay stay on the Mac/handheld."
                    : model?.active == true || model?.phase == .failed ? model?.status ?? "D-STAR is unavailable."
                    : "Start D-STAR → Kenwood Listening on the Mac, then enable Live Audio here."
                result.append(.init(id: dataKey, name: String(portName.prefix(64)) + " · D-STAR", kind: "kenwood-dstar",
                    available: ready, detail: String(detail.prefix(200))))
            }
        }
        return result
    }
    func issue(_ key: String?) -> String? {
        guard let choice = choices(includeDStar: true).first(where: { $0.id == key }) else { return "The selected receiver is unavailable. Choose a connected receiver." }
        return choice.available ? nil : choice.detail
    }
    func sdr(_ key: String?) -> (any ScanRadio)? {
        guard let device = device(key) else { return nil }
        return session.phoneSession(for: device)?.radio ?? session.deskSession(for: device)?.radio
            ?? (session.listeningReceiver?.physicalIdentity == device.physicalIdentity ? session.radio : nil)
    }
    /// Resolves the phone's selected physical stream without acquiring a new
    /// receiver lease, enabling playback, or taking over the Mac's Desk source.
    func songIdentificationTarget(_ key: String) -> SongListeningTarget {
        guard let device = device(key) else {
            return SongListeningTarget(unavailableReason: "Song identification supports live SDR broadcast FM, AM and HD Radio through this Mac.")
        }
        if let reason = session.phoneReceiverIssue(device) {
            return SongListeningTarget(unavailableReason: reason)
        }
        guard let radio = sdr(key), let audio = radio.songAudioState() else {
            return SongListeningTarget(unavailableReason: "Start this receiver in broadcast FM, AM or HD Radio before identifying a song.")
        }
        let source = SongSourceContext(receiverID: device.physicalIdentity, receiverName: String(device.name.prefix(80)),
            frequency: audio.frequency, mode: audio.mode.rawValue, program: audio.program, tuneEpoch: audio.generation)
        let reason: String?
        if audio.replaying { reason = "Choose Go Live on the Mac to identify the live broadcast." }
        else if !audio.mode.supportsSongIdentification { reason = "Select broadcast FM, AM or HD Radio to identify a song." }
        else if !audio.available { reason = "Start live reception on this receiver, then identify the song." }
        else { reason = nil }
        return SongListeningTarget(radio: radio, source: source, unavailableReason: reason)
    }
    func signalControls(_ key: String?) -> RemoteSignalControls? {
        guard let device = device(key) else { return nil }
        let tuning = settings(key)
        guard let mode = ReceiverMode(rawValue: tuning.mode) else { return nil }
        let state = snapshot(key)
        let rsp = device.family == .sdrplay
        let antenna = state.receiverAntenna ?? session.phoneSession(for: device)?.antenna ?? session.deskSession(for: device)?.antenna ?? session.selectedAntenna
        let maximumLNA = ReceiverGainSettings.rspMaximumLNA(at: tuning.frequency + mode.tunerOffset, antenna: antenna)
        var gain = session.gainSettings(for: device)
        if rsp { gain.rspLNA = gain.rspLNA.map { min(maximumLNA, $0) } }
        let tunerGains = state.deskGainDevice == device.id ? state.rtlTunerGains : []
        return RemoteSignalControls(receiverID: Self.key(device), mode: mode.rawValue, frequency: tuning.frequency,
            settings: session.signalSettings(for: device), channelBandwidth: session.deskBandwidth(for: mode),
            channelMinimum: mode.deskFilterRange?.lowerBound, channelMaximum: mode.deskFilterRange?.upperBound,
            channelDefault: mode.defaultDeskBandwidth(at: tuning.frequency), hardwareBandwidths: mode.hardwareBandwidths(sdrplay: rsp),
            hardwareBandwidthSupported: rsp || state.running && state.tunerBandwidthSupported,
            sdrplay: rsp, highZ: antenna == .highZ, voice: mode.supportsVoiceCleanup,
            blankerSupported: mode.supportsListeningFilters, error: state.filterError,
            gain: RemoteReceiverGain(settings: gain, maximumLNA: maximumLNA, rtlTunerGains: tunerGains,
                error: state.gainError, overload: state.running ? state.rfOverload : nil),
            squelch: mode.supportsListeningFilters ? session.squelchSettings(for: device, mode: mode) : nil)
    }

    func setSignalControls(_ request: RemoteSignalControls, key: String?) throws {
        guard request.valid, request.receiverID == key, let device = device(key),
              let current = signalControls(key), request.mode == current.mode, request.frequency == current.frequency,
              let mode = ReceiverMode(rawValue: current.mode) else {
            throw RadioError.message("Signal controls changed receiver or tuning. Read the current controls and try again.")
        }
        if let issue = issue(key) { throw RadioError.message(issue) }
        guard request.squelch == nil || current.squelch != nil else {
            throw RadioError.message("Squelch is only available in analog listening modes.")
        }
        guard mode.supportsListeningFilters || (request.settings == current.settings && request.channelBandwidth == current.channelBandwidth) else {
            throw RadioError.message("This decoder mode keeps its required filters. Gain remains adjustable.")
        }
        guard request.channelBandwidth.map({ mode.deskFilterRange?.contains($0) == true }) ?? true else {
            throw RadioError.message("Choose a supported channel filter width.")
        }
        // Metadata supplied by a phone is never used as hardware capability evidence.
        if request.settings.hardware.bandwidth != current.settings.hardware.bandwidth {
            guard request.settings.hardware.bandwidth == 0
                  || current.hardwareBandwidthSupported && current.hardwareBandwidths.contains(request.settings.hardware.bandwidth) else {
                throw RadioError.message("This receiver or mode does not support the requested hardware bandwidth.")
            }
        }
        var changedGain: ReceiverGainSettings?
        if let requested = request.gain?.settings, let supported = current.gain, requested != supported.settings {
            var gain = session.gainSettings(for: device)
            if device.family == .sdrplay {
                guard requested.rspLNA.map({ (0...supported.maximumLNA).contains($0) }) ?? true else {
                    throw RadioError.message("Choose an LNA state supported by this frequency and antenna input.")
                }
                gain.rspLNA = requested.rspLNA
                gain.rspAutomaticIF = requested.rspAutomaticIF
                gain.rspIFReduction = requested.rspIFReduction
            } else {
                guard requested.rtlManualGain.map({ supported.rtlTunerGains.contains($0) }) ?? true else {
                    throw RadioError.message("Start reception and choose a gain step reported by this RTL-SDR tuner.")
                }
                gain.rtlManualGain = requested.rtlManualGain
            }
            changedGain = gain
        }
        if let gain = changedGain { session.setGainSettings(gain, for: device) }
        if let squelch = request.squelch, squelch != current.squelch {
            session.setSquelchSettings(squelch, for: device, mode: mode)
        }
        if request.settings != current.settings { session.setSignalSettings(request.settings, for: device) }
        if request.channelBandwidth != current.channelBandwidth { session.setRemoteChannelBandwidth(request.channelBandwidth, for: mode) }
    }

    func snapshot(_ key: String?) -> RadioSnapshot {
        if isDStar(key) {
            let model = dstarModel(key)
            return RadioSnapshot(status: model?.status ?? "Start D-STAR → Kenwood Listening on the Mac.", running: model?.active == true,
                frame: model?.remoteStatus.canListen == true ? session.kenwoodDigitalSignal.audio.frames : 0,
                inputRate: 48_000)
        }
        if let engine = sdr(key) { return engine.snapshot() }
        if let key, let stopped = lastSDR[key] { return stopped.snapshot }
        if let key, let route = kenwoods[key] {
            route.model.refreshAudio()
            return RadioSnapshot(status: route.model.status, running: route.model.busy,
                spectrum: route.model.listening ? [0] : [], frame: route.model.audioState.frames,
                inputRate: 48_000, tunedFrequency: route.model.receiverState?.frequency ?? route.frequency)
        }
        return RadioSnapshot(status: issue(key) ?? "Ready to start this receiver")
    }
    func listeningBand(_ key: String?) -> KenwoodBand? {
        guard let key, let route = kenwoods[key], route.model.busy else { return nil }
        return route.band
    }
    func isKenwood(_ key: String?) -> Bool { port(key) != nil }
    func settings(_ key: String?, band: KenwoodBand = .b) -> (frequency: UInt32, mode: String) {
        if isDStar(key) { return (0, "D-STAR USB audio") }
        if let connection = packetConnection(key) { return (connection.frequency, "FM") }
        if let engine = sdr(key) { let value = engine.settings(); return (value.frequency, value.mode.rawValue) }
        if let key, let stopped = lastSDR[key] { return (stopped.frequency, stopped.mode) }
        if let key, let route = kenwoods[key], route.model.busy || route.band == band {
            let state = route.model.receiverState
            return (state?.frequency ?? route.frequency, state.flatMap { KenwoodReceiveMode(rawValue: $0.mode)?.label } ?? route.mode)
        }
        if let port = port(key), let value = KenwoodBandMonitor.shared.readings[port.id]?.bands[band],
           let frequency = value.frequency, let raw = value.modulation, let mode = KenwoodReceiveMode(rawValue: raw),
           (try? band.validateListening(frequency, mode: mode)) != nil { return (frequency, mode.label) }
        return port(key) == nil ? (100_000_000, ReceiverMode.broadcastFM.rawValue) : (144_390_000, "FM")
    }
    func modes(_ key: String?, band: KenwoodBand = .b) -> [String] {
        if isDStar(key) { return [] }
        if port(key) != nil { return band.listeningModes.map(\.label) }
        return ReceiverMode.allCases.filter { $0 != .adsb && $0 != .ais }.map(\.rawValue)
    }
    func range(_ key: String?, band: KenwoodBand = .b) -> ClosedRange<UInt32> {
        if isDStar(key) { return 0...0 }
        if let device = device(key) {
            return device.family == .sdrplay && session.phoneSession(for: device)?.antenna == .highZ ? 1_000...30_000_000 : device.family.frequencyRange
        }
        return isKenwood(key) && band == .a ? 136_000_000...470_000_000 : 100_000...524_000_000
    }

    func compatiblePins(_ pins: [PinnedStation], for key: String?, band: KenwoodBand) -> [RemotePin] {
        if isDStar(key) { return [] }
        let modes = modes(key, band: band)
        return pins.compactMap { pin in
            let mode: String
            if isKenwood(key) {
                guard let analog = KenwoodReceiveMode.matching(pin.mode, frequency: pin.frequency),
                      (try? band.validateListening(pin.frequency, mode: analog)) != nil else { return nil }
                mode = analog.label
            } else {
                guard modes.contains(pin.mode.rawValue) else { return nil }
                mode = pin.mode.rawValue
            }
            return RemotePin(frequency: pin.frequency, mode: mode, name: String(pin.name.prefix(160)))
        }
    }

    func tune(_ key: String?, owner: UUID, frequency: UInt32, mode: String, band: KenwoodBand = .b, useCurrentTuning: Bool = false) async throws {
        guard !isDStar(key) else { throw RadioError.message("D-STAR tuning stays on the Mac or handheld. This source shares live audio only.") }
        if let issue = issue(key) { throw RadioError.message(issue) }
        if let device = device(key) {
            guard let mode = ReceiverMode.allCases.first(where: { $0.rawValue == mode }), mode != .adsb, mode != .ais else {
                throw RadioError.message("Choose a supported receiver mode.")
            }
            if let issue = session.receptionIssue(frequency, mode: mode, receiver: device, antenna: session.phoneSession(for: device)?.antenna) { throw RadioError.message(issue) }
            let route = try session.acquirePhoneReceiver(device, owner: owner)
            route.radio.selectHDProgram(0)
            if route.isUsing(session.radio) { session.listen(frequency, mode: mode) }
            else {
                route.radio.tune(frequency, mode: mode)
                if !route.radio.snapshot().running { route.radio.start(device: device.id, frequency: frequency) }
            }
            return
        }
        guard let key, let port = port(key), let input = audio(for: port), range(key).contains(frequency),
              let mode = KenwoodReceiveMode.allCases.first(where: { $0.label == mode }) else {
            throw RadioError.message("Choose a supported Kenwood frequency/mode and configure its USB audio input on the Mac.")
        }
        let route = kenwoods[key] ?? KenwoodRoute(model: makeKenwood())
        if route.model.busy, route.band != band { throw RadioError.message("Stop Kenwood listening before changing bands. Another phone may own this session.") }
        if !useCurrentTuning { try band.validateListening(frequency, mode: mode) }
        route.band = band
        route.owners.insert(owner); kenwoods[key] = route
        if !useCurrentTuning { route.frequency = frequency; route.mode = mode.label }
        if route.model.listening {
            if !useCurrentTuning { route.model.tune(frequency: KenwoodSetupDraft.mhz(frequency), mode: mode) }
        } else if !route.model.busy {
            await route.model.start(portID: port.id, audioID: input.id, initialFrequency: useCurrentTuning ? nil : frequency, initialMode: mode, listeningBand: band,
                useOwner: .iPhoneRemote, receiveAudio: { [relay = route.relay] mono, _ in
                    var stereo: [Float] = []; stereo.reserveCapacity(mono.count * 2)
                    for sample in mono { stereo.append(sample); stereo.append(sample) }
                    relay.receive(stereo, sampleRate: 48_000)
                })
        }
    }
    func listen(_ key: String?, owner: UUID) throws {
        if let issue = issue(key) { throw RadioError.message(issue) }
        if let device = device(key) { _ = try session.acquirePhoneReceiver(device, owner: owner) }
        else if let key { kenwoods[key]?.owners.insert(owner) }
    }
    func stop(_ key: String?) {
        // Pausing/unsubscribing a phone never stops the Mac-owned D-STAR input.
        if isDStar(key) { return }
        if let engine = sdr(key) {
            if let device = device(key) { session.deskSession(for: device)?.requestedPlayback = false }
            engine.stop(); releaseStoppedSDRs()
        }
        else if let key { kenwoods[key]?.model.stop() }
    }
    func releaseStoppedSDRs() {
        for route in Array(session.phoneReceiverSessions.values) where !route.closing && !route.radio.snapshot().running {
            var snapshot = route.radio.snapshot(); snapshot.spectrum = []; snapshot.activitySpectrum = []
            let settings = route.radio.settings()
            lastSDR[Self.key(route.device)] = (snapshot, settings.frequency, settings.mode.rawValue)
            if lastSDR.count > 40, let first = lastSDR.keys.first { lastSDR[first] = nil }
            for owner in Array(route.owners) { session.releasePhoneReceiver(owner: owner) }
        }
    }
    func release(_ owner: UUID) {
        session.releasePhoneReceiver(owner: owner)
        for (key, route) in Array(kenwoods) where route.owners.remove(owner) != nil && route.owners.isEmpty {
            route.closing = true
            route.relay.setDelivery { _ in }
            Task { [weak self] in
                await route.model.stopAndWait(); route.relay.stop()
                if self?.kenwoods[key] === route { self?.kenwoods[key] = nil }
            }
        }
    }
    func updateAudio(_ recipients: [String: [RemoteConnection]], stereoPeers: Set<UUID> = []) {
        if let model = session.dstarListening {
            let connections = recipients["dstar:\(model.listeningPortID)"] ?? []
            if connections.isEmpty { model.setRemoteDelivery(nil) }
            else { model.setRemoteDelivery { chunk in connections.forEach { $0.sendAudio(chunk) } } }
        }
        for route in session.phoneReceiverSessions.values {
            let connections = recipients[Self.key(route.device)] ?? []
            guard !connections.isEmpty else {
                (route.radio as? ReceiverRadio)?.setRemoteAudioTap(nil); route.relay?.stop(); route.relay = nil; continue
            }
            func sink(_ group: [RemoteConnection]) -> RemoteAudioRelay.Sink? {
                guard !group.isEmpty else { return nil }
                return { chunk in group.forEach { $0.sendAudio(chunk) } }
            }
            let relay = route.relay ?? RemoteAudioRelay(deliver: { _ in })
            relay.setListeners(mono: sink(connections.filter { !stereoPeers.contains($0.id) }),
                               stereo: sink(connections.filter { stereoPeers.contains($0.id) }))
            if route.relay == nil {
                route.relay = relay
                (route.radio as? ReceiverRadio)?.setRemoteAudioTap { [weak relay] samples, rate, stereo in
                    relay?.receive(samples, sampleRate: rate, stereo: stereo)
                }
            }
        }
        for (key, route) in kenwoods {
            let connections = recipients[key] ?? []
            route.relay.setDelivery { chunk in connections.forEach { $0.sendAudio(chunk) } }
        }
    }
}
