import Combine
import Foundation

/// Speaker audio and optional, explicit receive-control transactions. Audio Start
/// never tunes. The port identity reserves the whole handheld against other owners.
@MainActor
final class DStarListeningModel: ObservableObject {
    typealias Phase = RemoteDStarAudioStatus.Phase
    @Published private(set) var phase = Phase.stopped
    @Published private(set) var status = "Select the TH-D74 and its USB audio input. Set the D-STAR channel and DV/DR mode on the handheld."
    @Published var volume = 0.25 { didSet { audio?.setAudio(volume: Float(volume), muted: muted) } }
    @Published var muted = false { didSet { audio?.setAudio(volume: Float(volume), muted: muted) } }
    let playbackEqualizer = PlaybackEqualizer()
    let controls: DStarReceiveControls
    var active: Bool { ![.stopped, .failed].contains(phase) }
    private let discover: @Sendable () -> [SerialPacketPort]
    private let devices: @Sendable () -> [KenwoodAudioDevice]
    private let makeInput: @Sendable () -> any KenwoodAudioInput
    private let permission: @Sendable () async -> Bool
    private let monitorAudio: Bool
    private let initialTimeout: Duration
    private let sampleTimeout: Duration
    private var id: UUID?
    private var portID = ""
    private var audioID = ""
    private var session: RadioSession?
    private var input: (any KenwoodAudioInput)?
    private var audio: KenwoodDeskAudio?
    private var gate: DStarAudioGate?
    private var remoteRelay: RemoteAudioRelay?
    private var job: Task<Void, Never>?
    var listeningPortID: String { portID }
    var remoteStatus: RemoteDStarAudioStatus { .init(sessionID: id, phase: phase) }

    init(discover: @escaping @Sendable () -> [SerialPacketPort] = { SerialPacketPort.discover() },
         devices: @escaping @Sendable () -> [KenwoodAudioDevice] = { KenwoodAudioDevice.discover() },
         makeInput: @escaping @Sendable () -> any KenwoodAudioInput = { KenwoodUSBInput() },
         permission: @escaping @Sendable () async -> Bool = { await KenwoodAudioDevice.requestPermission() },
         monitorAudio: Bool = true, initialTimeout: Duration = .seconds(5), sampleTimeout: Duration = .seconds(3),
         controls: DStarReceiveControls? = nil) {
        self.discover = discover; self.devices = devices; self.makeInput = makeInput
        self.permission = permission; self.monitorAudio = monitorAudio
        self.initialTimeout = initialTimeout; self.sampleTimeout = sampleTimeout
        self.controls = controls ?? DStarReceiveControls()
    }

    func start(session: RadioSession, portID: String, audioID: String) async {
        guard !active, !controls.busy else { return }
        guard session.dstarListening == nil || session.dstarListening === self || session.dstarListening?.active == false else {
            transition(.failed, "Stop the existing D-STAR listening session before opening another one."); return
        }
        guard discover().contains(where: { $0.id == portID && $0.supportsKenwoodSetup }),
              let device = devices().first(where: { $0.id == audioID && $0.sampleRate == 48_000 }) else {
            transition(.failed, "Select a connected TH-D74 and its 48 kHz USB audio input."); return
        }
        let run = UUID()
        guard KenwoodUseMonitor.shared.begin(id: run, portID: portID, owner: .dstar, stop: { [weak self] in self?.stop() }) else {
            transition(.failed, KenwoodUseMonitor.shared.startBlocker(for: portID) ?? "The Kenwood is unavailable."); return
        }
        id = run; self.portID = portID; self.audioID = audioID; self.session = session
        session.dstarListening = self
        transition(.permission, "Checking macOS audio-input permission…")
        let allowed = await permission()
        // Stop, window close or another run invalidates the pending permission result.
        guard id == run else { return }
        guard allowed else {
            finish(error: "Allow Skywave audio input in System Settings → Privacy & Security → Microphone."); return
        }
        guard discover().contains(where: { $0.id == portID && $0.supportsKenwoodSetup }), devices().contains(device) else {
            finish(error: "The Kenwood disconnected while waiting for audio permission. Reconnect and start again."); return
        }
        transition(.starting, "Opening Kenwood speaker audio. Tuning and DV/DR stay set on the handheld.")
        let audio = KenwoodDeskAudio()
        let input = makeInput()
        let gate = DStarAudioGate(audio: audio)
        self.audio = audio; self.input = input; self.gate = gate
        do {
            try audio.start(monitor: monitorAudio, equalizer: playbackEqualizer.controls)
            audio.setAudio(volume: Float(volume), muted: muted)
            try input.start(device: device) { samples in gate.receive(samples) }
        } catch { finish(error: error.localizedDescription); return }
        KenwoodUseMonitor.shared.update(run, phase: .connected)
        transition(.waiting, "USB audio connected; waiting for samples. Channel, band and DV/DR are set on the radio.")
        SkywaveLog.event(.receiver, "D-STAR speaker-audio input opened; no radio-control commands sent.")
        job = Task { [self] in
            var lastFrames = 0
            var lastAudio = ContinuousClock.now
            var nextDiscovery = ContinuousClock.now.advanced(by: .seconds(1))
            while id == run {
                let state = audio.snapshot()
                if state.frames > lastFrames {
                    lastFrames = state.frames; lastAudio = .now
                    session.kenwoodDigitalSignal.update(id: run, audioID: audioID, audio: state)
                    if phase != .listening {
                        KenwoodUseMonitor.shared.update(run, phase: .receiving)
                        transition(.listening, "Listening to Kenwood USB audio · 48 kHz mono. Check D-STAR reception and tuning on the handheld.")
                    }
                } else if lastAudio.duration(to: .now) > (lastFrames == 0 ? initialTimeout : sampleTimeout) {
                    finish(error: "Kenwood USB audio stopped delivering samples. Check the USB connection and start again."); return
                } else if phase == .listening {
                    // Replay controls can change while sample delivery briefly pauses.
                    session.kenwoodDigitalSignal.update(id: run, audioID: audioID, audio: state)
                }
                if ContinuousClock.now >= nextDiscovery {
                    guard discover().contains(where: { $0.id == portID }), devices().contains(device) else {
                        finish(error: "The Kenwood USB device disconnected. Reconnect and start again."); return
                    }
                    nextDiscovery = .now.advanced(by: .seconds(1))
                }
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            }
        }
    }

    func replay(_ enabled: Bool) { audio?.replay(enabled) }
    func stop() { if active { finish() } else { controls.cancel() } }

    /// Relays live input before Mac volume, mute, EQ and replay. No second audio input,
    /// permission request, serial command or radio lease is opened for a phone.
    func setRemoteDelivery(_ deliver: (@Sendable (RemoteAudioChunk) -> Void)?) {
        guard let deliver, remoteStatus.canListen, let gate else {
            gate?.setRelay(nil); remoteRelay?.stop(); remoteRelay = nil; return
        }
        if let remoteRelay { remoteRelay.setDelivery(deliver) }
        else {
            let relay = RemoteAudioRelay(deliver: deliver)
            remoteRelay = relay; gate.setRelay(relay)
        }
    }

    func receiveControl(_ command: DStarReceiveCommand, portID: String) {
        guard phase != .stopping else { return }
        controls.perform(command, portID: portID, audioOwner: active && self.portID == portID ? id : nil) { [weak self] in
            guard let self else { return }
            self.publishActivity()
        }
    }

    private func transition(_ phase: Phase, _ status: String) {
        if self.phase != phase { self.phase = phase }
        if self.status != status { self.status = status }
        publishActivity()
    }

    private func publishActivity() {
        if let id {
            let snapshot = controls.portID == portID ? controls.snapshot : nil
            let band = snapshot?.controlBand.flatMap(KenwoodBand.init(rawValue:))
            let tuning = band.flatMap { snapshot?.bands[$0] }
            session?.updateKenwoodDigitalActivity(.init(id: id, owner: .dstar, mode: "USB speaker audio", portID: portID,
                receiving: phase == .listening, stopping: phase == .stopping, frequency: tuning?.frequency, status: status,
                modulation: nil, listeningBand: band, phaseOverride: phase.rawValue,
                radioModeLabel: tuning?.modulation.flatMap { DStarMode(rawValue: $0)?.label ?? KenwoodReceiveMode(rawValue: $0)?.label },
                tuningReadAt: snapshot?.readAt))
        }
    }

    private func finish(error: String? = nil) {
        guard let run = id, phase != .stopping else { return }
        KenwoodUseMonitor.shared.update(run, phase: .stopping)
        transition(.stopping, "Stopping Kenwood USB audio…")
        // Reject queued callbacks before stopping playback or releasing ownership.
        gate?.stop(); input?.stop(); audio?.stop()
        remoteRelay?.stop(); remoteRelay = nil
        gate = nil; input = nil; audio = nil
        job?.cancel(); job = nil
        if controls.busy {
            Task { [self] in
                await controls.cancelAndWait()
                completeStop(run: run, error: error)
            }
        } else { completeStop(run: run, error: error) }
    }

    private func completeStop(run: UUID, error: String?) {
        guard id == run else { return }
        id = nil
        session?.kenwoodDigitalSignal.clear(run)
        session?.removeKenwoodDigitalActivity(run)
        KenwoodUseMonitor.shared.end(run)
        session = nil
        transition(error == nil ? .stopped : .failed, error ?? "Stopped. Explicit receive-control changes remain on the radio.")
        SkywaveLog.event(.receiver, error == nil ? "D-STAR speaker audio stopped." : "D-STAR speaker audio stopped after an input failure.", level: error == nil ? .notice : .error)
    }
}

private final class DStarAudioGate: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = true
    private let audio: KenwoodDeskAudio
    private var relay: RemoteAudioRelay?
    init(audio: KenwoodDeskAudio) { self.audio = audio }
    func receive(_ samples: [Float]) {
        lock.withLock {
            guard enabled else { return }
            audio.receive(samples)
            if let relay {
                var stereo: [Float] = []; stereo.reserveCapacity(samples.count * 2)
                for sample in samples { stereo.append(sample); stereo.append(sample) }
                relay.receive(stereo, sampleRate: 48_000)
            }
        }
    }
    func setRelay(_ relay: RemoteAudioRelay?) { lock.withLock { self.relay = enabled ? relay : nil } }
    func stop() { lock.withLock { enabled = false; relay?.stop(); relay = nil } }
}
