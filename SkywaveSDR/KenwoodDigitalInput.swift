import Combine
import Foundation

extension KenwoodReceiveMode {
    static func matching(_ mode: ReceiverMode, frequency: UInt32) -> Self? {
        if mode == .broadcastFM { return .wfm }
        if mode.isAM { return .am }
        if mode == .amateurUSB || mode == .aviationHF { return .usb }
        if mode == .amateurLSB { return .lsb }
        if mode == .weather { return .nfm }
        if mode.isPersonalFM { return mode.narrowVoice(at: frequency) ? .nfm : .fm }
        return nil
    }
    var pinMode: ReceiverMode? {
        switch self {
        case .fm: .amateurFM
        case .nfm: .publicSafetyFM
        case .am: .amateurAM
        case .usb: .amateurUSB
        case .lsb: .amateurLSB
        case .wfm: .broadcastFM
        case .cw, .reverseCW: nil
        }
    }
}

enum DigitalReceiverSource: String, CaseIterable, Identifiable {
    case sdr = "SDR receiver", kenwood = "Kenwood USB audio"
    var id: Self { self }
}

enum KenwoodDigitalOwner: String {
    case digitalModes, wspr, noaaWeather, aviationWeather, hfAviation, ais, dstar
    var title: String {
        switch self { case .digitalModes: "Digital Modes"; case .wspr: "WSPR reception"; case .noaaWeather: "NOAA Weather Radio"; case .aviationWeather: "Aviation WX"; case .hfAviation: "HF Aviation"; case .ais: "Live Ship Map"; case .dstar: "D-STAR Listening" }
    }
    var windowID: String {
        switch self { case .digitalModes: "ft-activity"; case .wspr: "wspr"; case .noaaWeather: "noaa-wx"; case .aviationWeather: "aviation-wx"; case .hfAviation: "hf-aviation"; case .ais: "ais-map"; case .dstar: "dstar-listening" }
    }
    var openLabel: String {
        switch self { case .digitalModes: "Open Digital Modes"; case .wspr: "Open WSPR Map"; case .noaaWeather: "Open NOAA Weather"; case .aviationWeather: "Open Aviation WX"; case .hfAviation: "Open HF Aviation"; case .ais: "Open Ship Map"; case .dstar: "Open D-STAR" }
    }
    var useOwner: KenwoodUseOwner {
        switch self { case .digitalModes: .digitalModes; case .wspr: .wspr; case .noaaWeather: .noaaWeather; case .aviationWeather: .aviationWeather; case .hfAviation: .hfAviation; case .ais: .ais; case .dstar: .dstar }
    }
}

struct KenwoodDigitalActivity: Identifiable, Equatable {
    let id: UUID
    let owner: KenwoodDigitalOwner
    let mode: String
    let portID: String
    let receiving: Bool
    let stopping: Bool
    let frequency: UInt32?
    let status: String
    var modulation: KenwoodReceiveMode? = .usb
    var output: KenwoodAudioOutput = .af
    var listeningBand: KenwoodBand? = .b
    var phaseOverride: String? = nil
    var radioModeLabel: String? = nil
    var tuningReadAt: Date? = nil
    var phase: String { phaseOverride ?? (stopping ? "Stopping" : receiving ? "Receiving" : "Starting") }
    var title: String { "\(owner.title) · TH-D74 · \(mode)" }
}

/// Read-only presentation of the session owning the handheld; never opens USB or changes its settings.
enum KenwoodDeskActivity: Equatable, Identifiable {
    case audio(KenwoodDigitalActivity), packets(APRSSerialActivity), other(KenwoodPortUse)

    static func current(portID: String, digital: [KenwoodDigitalActivity], aprs: APRSSerialActivity?,
                        uses: [KenwoodPortUse]) -> Self? {
        if let data = uses.first(where: { $0.owner == .dstarData || $0.owner == .bluetoothAPRS || $0.owner == .bluetoothGNSS }) { return .other(data) }
        let use = uses.first { $0.owner != .receiverDesk && (portID.isEmpty || $0.portID == portID) }
        if let use, use.phase == .stopping { return .other(use) }
        if let activity = digital.first(where: { portID.isEmpty || $0.portID == portID }) { return .audio(activity) }
        if let aprs, let id = aprs.kenwoodPortID, portID.isEmpty || id == portID { return .packets(aprs) }
        return use.map(Self.other)
    }
    var id: String {
        switch self {
        case .audio(let value): "audio:\(value.id)"
        case .packets(let value): "packets:\(portID):\(value.source.rawValue)"
        case .other(let value): "owner:\(value.id)"
        }
    }
    var portID: String {
        switch self { case .audio(let value): value.portID; case .packets(let value): value.kenwoodPortID ?? ""; case .other(let value): value.portID }
    }
    var audioActivity: KenwoodDigitalActivity? { if case .audio(let value) = self { value } else { nil } }
    var packetActivity: APRSSerialActivity? { if case .packets(let value) = self { value } else { nil } }
    var isGPS: Bool {
        if case .other(let use) = self { return use.owner == .gnss || use.owner == .bluetoothGNSS }
        return false
    }
    var usesBluetooth: Bool { RadioConnectionIdentity.kenwoodPort(portID).kind == .bluetoothClassic }
    var listeningBand: KenwoodBand? {
        switch self { case .audio(let value): value.listeningBand; case .packets: nil; case .other(let use): use.listeningBand }
    }
    var title: String {
        switch self { case .audio(let value): value.owner.title; case .packets(let value): (value.packetConnection.map { "\($0.band.label) · " } ?? "") + (value.source == .kiss ? "KISS APRS" : "APRS reception"); case .other(let value): (value.listeningBand.map { "\($0.label) · " } ?? "") + value.owner.rawValue }
    }
    var phase: String {
        switch self { case .audio(let value): value.phase; case .packets(let value): value.isConnected ? "Connected" : "Connecting"; case .other(let value): value.phase.rawValue }
    }
    var connected: Bool {
        switch self { case .audio(let value): value.receiving && !value.stopping; case .packets(let value): value.isConnected; case .other(let value): value.phase == .connected || value.phase == .receiving }
    }
    var status: String {
        switch self { case .audio(let value): value.status; case .packets(let value): value.status; case .other(let value): value.detail ?? "\(title) · \(phase)" }
    }
    var windowID: String {
        switch self { case .audio(let value): value.owner.windowID; case .packets: "kenwood-aprs"; case .other(let value): value.owner.windowID }
    }
    var openLabel: String {
        switch self { case .audio(let value): value.owner.openLabel; case .packets: "Open APRS Map"; case .other(let value): "Open \(value.owner == .aprs || value.owner == .kiss || value.owner == .bluetoothAPRS ? "APRS Map" : value.owner.rawValue)" }
    }
}

/// Reuses the owning session's FFT. Observers never open USB or alter decoder audio.
@MainActor final class KenwoodDigitalSignal: ObservableObject {
    @Published private(set) var activityID: UUID?
    @Published private(set) var audio = KenwoodDeskAudioState()
    private(set) var audioID = ""
    func update(id: UUID, audioID: String, audio: KenwoodDeskAudioState) {
        guard activityID != id || self.audio.frames != audio.frames || self.audio.replaying != audio.replaying || self.audio.replaySeconds != audio.replaySeconds else { return }
        self.audioID = audioID; activityID = id; self.audio = audio
    }
    func clear(_ id: UUID) {
        guard activityID == id else { return }
        activityID = nil; audioID = ""; audio = KenwoodDeskAudioState()
    }
}

/// Converts only this run's mono USB AF into filtered 48 kHz stereo for the
/// existing UTC capture/graph consumers. Playback volume and replay never enter it.
final class KenwoodDigitalAudioBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = true
    // Sixth-order Butterworth keeps audio above the 12 kHz decoder Nyquist limit out of the downsample.
    private var filters = [LowPass(q: 0.5176381), LowPass(q: 0.7071068), LowPass(q: 1.9318517)]
    private let receive: @Sendable ([Float], Date) -> Void
    private let rawMono: Bool
    init(rawMono: Bool = false, receive: @escaping @Sendable ([Float], Date) -> Void) { self.receive = receive; self.rawMono = rawMono }
    func append(_ mono: [Float], endingAt time: Date) {
        lock.lock(); defer { lock.unlock() }
        guard enabled, !mono.isEmpty else { return }
        if rawMono { receive(mono.map { $0.isFinite ? max(-1, min(1, $0)) : 0 }, time); return }
        var stereo: [Float] = []; stereo.reserveCapacity(mono.count * 2)
        for sample in mono {
            var value = sample.isFinite ? max(-1, min(1, Double(sample))) : 0
            for index in filters.indices { value = filters[index].process(value) }
            let output = Float(max(-1, min(1, value)))
            stereo.append(output); stereo.append(output)
        }
        receive(stereo, time)
    }
    func stop() { lock.withLock { enabled = false } }

    private struct LowPass {
        let b0: Double, b1: Double, b2: Double, a1: Double, a2: Double
        var z1 = 0.0, z2 = 0.0
        init(q: Double) {
            let w = 2 * Double.pi * 3_200 / 48_000, alpha = sin(w) / (2 * q), a0 = 1 + alpha
            b0 = (1 - cos(w)) / (2 * a0); b1 = (1 - cos(w)) / a0; b2 = b0
            a1 = -2 * cos(w) / a0; a2 = (1 - alpha) / a0
        }
        mutating func process(_ x: Double) -> Double {
            let y = b0 * x + z1
            z1 = b1 * x - a1 * y + z2; z2 = b2 * x - a2 * y
            return y
        }
    }
}

/// Owns one Kenwood USB AF session without acquiring either RadioSession SDR.
@MainActor
final class KenwoodDigitalInput: ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var receiving = false
    @Published private(set) var status = "Select Kenwood USB serial and audio inputs. Starting uses Band B USB and restores temporary settings on Stop."
    @Published private(set) var frequency: UInt32?
    @Published private(set) var portID = ""
    @Published private(set) var audioID = ""
    @Published var volume = 0.25 { didSet { model.volume = volume } }
    @Published var muted = false { didSet { model.muted = muted } }
    var playbackEqualizer: PlaybackEqualizer { model.playbackEqualizer }
    private let model: KenwoodDeskModel
    private var job: Task<Void, Never>?
    private var bridge: KenwoodDigitalAudioBridge?
    private var stopping = false
    private var failure: String?
    private var ownershipObservation: AnyCancellable?
    func startBlocker(portID: String) -> String? { KenwoodUseMonitor.shared.startBlocker(for: portID) }
    init(model: KenwoodDeskModel? = nil, monitorAudio: Bool = false) {
        self.model = model ?? KenwoodDeskModel(monitorAudio: monitorAudio)
        ownershipObservation = KenwoodUseMonitor.shared.objectWillChange.sink { [weak self] in
            Task { @MainActor [weak self] in self?.objectWillChange.send() }
        }
    }
    static func supports(_ frequency: UInt32) -> Bool { (100_000...524_000_000).contains(frequency) }

    func start(session: RadioSession, owner: KenwoodDigitalOwner, mode: String, frequency requested: UInt32,
               portID: String, audioID: String, receiveMode: KenwoodReceiveMode = .usb, output: KenwoodAudioOutput = .af,
               receive: @escaping @Sendable ([Float], Date) -> Void) {
        guard !active else { return }
        if let blocker = startBlocker(portID: portID) { status = blocker; return }
        guard Self.supports(requested) else { status = "The TH-D74 can receive between 0.100 and 524 MHz. Choose a supported dial frequency."; return }
        let id = UUID()
        self.portID = portID; self.audioID = audioID
        active = true; receiving = false; stopping = false; failure = nil; frequency = nil
        status = "Starting Kenwood Band B \(receiveMode.label) for \(mode)…"
        let bridge = KenwoodDigitalAudioBridge(rawMono: output == .detect, receive: receive); self.bridge = bridge
        session.updateKenwoodDigitalActivity(.init(id: id, owner: owner, mode: mode, portID: portID,
                                                  receiving: false, stopping: false, frequency: nil, status: status, modulation: receiveMode, output: output))
        job = Task { [self] in
            defer {
                bridge.stop(); self.bridge = nil
                session.kenwoodDigitalSignal.clear(id)
                session.removeKenwoodDigitalActivity(id)
                active = false; receiving = false; frequency = nil; stopping = false; job = nil
            }
            let attemptedStart = !stopping
            if attemptedStart {
                await model.start(portID: portID, audioID: audioID, initialFrequency: requested,
                                  initialMode: receiveMode, listeningBand: .b, output: output, useOwner: owner.useOwner) { samples, time in
                    bridge.append(samples, endingAt: time)
                }
            }
            var lastFrames = 0
            var lastAudio: ContinuousClock.Instant?
            var openedAt: ContinuousClock.Instant?
            while model.busy {
                model.refreshAudio()
                if model.listening, !stopping {
                    session.kenwoodDigitalSignal.update(id: id, audioID: audioID, audio: model.audioState)
                }
                if !stopping, let state = model.receiverState {
                    if state.frequency != requested || state.mode != receiveMode.rawValue || state.memoryMode != 0 {
                        failure = "The Kenwood tuning changed. Reception stopped to avoid labeling decodes with the wrong frequency."
                        SkywaveLog.event(.receiver, "Kenwood \(owner.title) stopped: verified tuning, modulation or VFO state changed.", level: .warning)
                        stop()
                    } else if frequency != state.frequency { frequency = state.frequency }
                }
                if model.listening {
                    if openedAt == nil { openedAt = .now }
                    if model.audioState.frames > lastFrames {
                        lastFrames = model.audioState.frames; lastAudio = .now
                    }
                    let reference = lastAudio ?? openedAt!
                    if !stopping, reference.duration(to: .now) > .seconds(lastAudio == nil ? 5 : 3) {
                        failure = "Kenwood USB audio stopped delivering samples. Check the USB connection and start again."
                        SkywaveLog.event(.receiver, "Kenwood \(owner.title) stopped: USB audio sample delivery timed out.", level: .error)
                        stop()
                    }
                }
                let nextReceiving = !stopping && frequency != nil && lastAudio != nil
                if receiving != nextReceiving { receiving = nextReceiving }
                let nextStatus = failure ?? (stopping ? "Stopping Kenwood audio and restoring the radio…"
                    : receiving ? "Receiving \(mode) · Band B \(receiveMode.label) · 48 kHz Kenwood \(output.label)" : model.status)
                // Audio previews have their own publisher. Repeating unchanged connection
                // state here invalidates every owning window at the audio polling rate.
                if status != nextStatus { status = nextStatus }
                session.updateKenwoodDigitalActivity(.init(id: id, owner: owner, mode: mode, portID: portID,
                                                          receiving: receiving, stopping: stopping, frequency: frequency, status: status, modulation: receiveMode, output: output))
                try? await Task.sleep(for: .milliseconds(200))
            }
            if let failure {
                status = failure + (model.problem ? " " + model.status : "")
            } else { status = attemptedStart ? model.status : "Kenwood audio stopped." }
        }
    }
    func stop() {
        guard active else { return }
        stopping = true; receiving = false; bridge?.stop(); model.stop()
    }
    func stopAndWait() async { stop(); await job?.value }
}
