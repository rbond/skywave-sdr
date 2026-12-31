import Combine
import Darwin
import Foundation

@MainActor
final class KenwoodDeskModel: ObservableObject {
    @Published private(set) var listeningBand = KenwoodBand.b
    @Published private(set) var busy = false
    @Published private(set) var authorizing = false
    @Published private(set) var listening = false
    @Published private(set) var status = "Select the TH-D74 serial port and USB audio input in Signal Controls, then Start."
    @Published private(set) var problem = false
    @Published private(set) var receiverState: KenwoodDeskState?
    @Published private(set) var audioState = KenwoodDeskAudioState()
    @Published var volume = 0.25 { didSet { audio?.setAudio(volume: Float(volume), muted: muted) } }
    @Published var muted = false { didSet { audio?.setAudio(volume: Float(volume), muted: muted) } }
    let playbackEqualizer = PlaybackEqualizer()
    var receiving: Bool { listening && audioState.frames > 0 }
    var receptionPhase: String {
        if stopping { return "Restoring settings" }
        if receiving { return "Receiving" }
        if busy { return authorizing ? "Waiting for permission" : "Starting" }
        return problem ? "Stopped · Error" : "Stopped"
    }
    private let discover: @Sendable () -> [SerialPacketPort]
    private let audioDevices: @Sendable () -> [KenwoodAudioDevice]
    private let connect: @Sendable (SerialPacketPort, Int) throws -> any SerialPacketTransport
    private let audioInput: @Sendable () -> any KenwoodAudioInput
    private let permission: @Sendable () async -> Bool
    private let monitorAudio: Bool
    private let commands = KenwoodDeskCommands()
    private var worker: Task<Void, Error>?
    private var job: Task<Void, Never>?
    private var token: UUID?
    private var useID: UUID?
    private var stopping = false
    private var input: (any KenwoodAudioInput)?
    private var audio: KenwoodDeskAudio?
    private var audioFailure: String?
    private var pendingFrequency: UInt32?
    private var authorizationID: UUID?

    init(discover: @escaping @Sendable () -> [SerialPacketPort] = { SerialPacketPort.discover() },
         audioDevices: @escaping @Sendable () -> [KenwoodAudioDevice] = { KenwoodAudioDevice.discover() },
         connect: @escaping @Sendable (SerialPacketPort, Int) throws -> any SerialPacketTransport = { try SerialPacketConnection(port: $0, baud: $1, allowWrites: true) },
         audioInput: @escaping @Sendable () -> any KenwoodAudioInput = { KenwoodUSBInput() },
         permission: @escaping @Sendable () async -> Bool = { await KenwoodAudioDevice.requestPermission() },
         monitorAudio: Bool = true) {
        self.discover = discover; self.audioDevices = audioDevices; self.connect = connect
        self.audioInput = audioInput; self.permission = permission; self.monitorAudio = monitorAudio
    }

    func start(portID: String, audioID: String, initialFrequency: UInt32? = nil,
               initialMode: KenwoodReceiveMode = .usb, listeningBand: KenwoodBand = .b, output: KenwoodAudioOutput = .af, useOwner: KenwoodUseOwner = .receiverDesk,
               receiveAudio: (@Sendable ([Float], Date) -> Void)? = nil) async {
        guard !busy else { return }
        if let initialFrequency {
            do { try listeningBand.validateListening(initialFrequency, mode: initialMode) }
            catch { fail(error.localizedDescription); return }
        }
        guard listeningBand == .b || output == .af else {
            fail("Band A supports USB AF listening; this decoder output requires Band B."); return
        }
        guard let device = audioDevices().first(where: { $0.id == audioID }), device.sampleRate == 48_000 else {
            fail("Select the connected Kenwood 48 kHz USB audio input."); return
        }
        let useID = UUID(); self.useID = useID
        guard KenwoodUseMonitor.shared.begin(id: useID, portID: portID, owner: useOwner,
                                              stop: { [weak self] in self?.stop() }) else {
            self.useID = nil
            fail(KenwoodUseMonitor.shared.startBlocker(for: portID) ?? "The Kenwood is unavailable.")
            return
        }
        self.listeningBand = listeningBand
        KenwoodUseMonitor.shared.setListeningBand(useID, listeningBand)
        busy = true; stopping = false; problem = false; audioFailure = nil
        receiverState = nil; audioState = KenwoodDeskAudioState(); pendingFrequency = nil; commands.clear()
        let authorization = UUID(); authorizationID = authorization
        authorizing = true
        status = "Checking macOS audio-input permission for Kenwood USB audio…"
        let allowed = await permission()
        guard authorizationID == authorization else { return }
        authorizationID = nil
        authorizing = false
        guard allowed, !stopping else {
            busy = false
            KenwoodUseMonitor.shared.end(useID); self.useID = nil
            if !allowed { fail("Allow audio input for Skywave in System Settings → Privacy & Security → Microphone to hear the Kenwood USB receiver.") }
            return
        }
        status = "Opening Kenwood \(listeningBand.label); temporary receiver settings will be restored on Stop…"
        SkywaveLog.event(.receiver, "Kenwood \(useOwner.rawValue) opening native USB control and \(output.label) audio.")
        let run = UUID(); token = run
        let discover = discover, connect = connect, commands = commands
        let task = Task.detached(priority: .utility) { [weak self] in
            guard let port = discover().first(where: { $0.id == portID }), port.supportsKenwoodSetup else {
                throw KenwoodControlError.message("The selected TH-D74 USB serial port is not connected.")
            }
            try await KenwoodControlSession(transport: connect(port, 9_600)).receiverDesk(commands: commands, initialFrequency: initialFrequency, initialMode: initialMode, listeningBand: listeningBand, output: output) { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self, self.token == run, !self.stopping else { return }
                    if self.receiverState != state { self.receiverState = state }
                    KenwoodUseMonitor.shared.setListeningState(self.useID, state)
                    KenwoodBatteryMonitor.shared.record(state.battery, for: portID)
                    if let bands = state.bandSettings, let readAt = state.bandSettingsReadAt {
                        KenwoodBandMonitor.shared.record(bands, readAt: readAt, dataBand: nil, for: portID)
                    }
                    if self.pendingFrequency == state.frequency {
                        self.pendingFrequency = nil
                        self.status = "Receiving \(listeningBand.label) · Kenwood USB \(output.label) · 48 kHz mono"
                    }
                    if self.input == nil && self.audioFailure == nil {
                        do {
                            let audio = KenwoodDeskAudio()
                            try audio.start(monitor: self.monitorAudio, equalizer: self.playbackEqualizer.controls)
                            audio.setAudio(volume: Float(self.volume), muted: self.muted)
                            self.audio = audio
                            let input = self.audioInput()
                            try input.start(device: device) { samples in
                                audio.receive(samples)
                                receiveAudio?(samples, .now)
                            }
                            self.input = input; self.listening = true
                            KenwoodUseMonitor.shared.update(self.useID, phase: .connected)
                            self.status = "Receiving \(listeningBand.label) · Kenwood USB \(output.label) · 48 kHz mono"
                            SkywaveLog.event(.receiver, "Kenwood \(useOwner.rawValue) USB \(output.label) audio started (48 kHz mono).")
                        } catch {
                            self.audioFailure = error.localizedDescription
                            self.worker?.cancel()
                        }
                    }
                }
            }
        }
        worker = task
        job = Task { [self] in
            defer {
                input?.stop(); input = nil; audio?.stop(); audio = nil
                commands.clear(); worker = nil; job = nil; token = nil
                busy = false; stopping = false; listening = false
                receiverState = nil
                KenwoodBandMonitor.shared.invalidate(portID)
                KenwoodUseMonitor.shared.end(useID); self.useID = nil
            }
            do { try await task.value }
            catch is CancellationError {
                if let audioFailure { fail(audioFailure) }
                else {
                    status = "Stopped; original radio settings restored."
                    SkywaveLog.event(.receiver, "Kenwood \(useOwner.rawValue) stopped; original radio settings restored.")
                }
            } catch {
                SkywaveLog.failure(.receiver, "Kenwood \(useOwner.rawValue) failed.", error)
                var message = error.localizedDescription
                if let serial = error as? SerialPacketError, case .system(_, let code) = serial, code == EBUSY {
                    message += " Stop the other Kenwood session (Receiver Desk, APRS, GNSS or digital reception) before connecting."
                }
                fail(message)
            }
        }
    }

    func start(portID: String, audioID: String, frequency: String, mode: KenwoodReceiveMode, listeningBand: KenwoodBand = .b) async {
        guard !busy else { return }
        var draft = KenwoodSetupDraft(); draft.frequencyMHz = frequency
        do {
            let value = try draft.frequency()
            await start(portID: portID, audioID: audioID, initialFrequency: value, initialMode: mode, listeningBand: listeningBand)
        } catch { fail(error.localizedDescription) }
    }

    func stop() {
        guard busy else { return }
        if authorizing {
            authorizationID = nil; authorizing = false; busy = false; stopping = false
            KenwoodUseMonitor.shared.end(useID); useID = nil
            status = "Stopped before opening the radio."
            return
        }
        KenwoodUseMonitor.shared.update(useID, phase: .stopping)
        stopping = true; token = nil; commands.clear()
        input?.stop(); input = nil; audio?.stop(); audio = nil; listening = false
        status = "Stopping audio and restoring the Kenwood’s original settings…"
        worker?.cancel()
    }
    func stopAndWait() async { stop(); await job?.value }
    func refreshAudio() {
        if let audio {
            let next = audio.snapshot()
            if !stopping, next.frames > 0 { KenwoodUseMonitor.shared.update(useID, phase: .receiving) }
            if next.frames != audioState.frames || next.replaying != audioState.replaying || next.replaySeconds != audioState.replaySeconds {
                audioState = next
            }
            if !problem && pendingFrequency == nil {
                let nextStatus = audioState.frames == 0 ? "USB audio connected · waiting for audio frames…" : "Receiving \(listeningBand.label) · Kenwood USB AF audio · 48 kHz mono"
                if status != nextStatus { status = nextStatus }
            }
        }
    }
    func replay(_ enabled: Bool) { audio?.replay(enabled) }
    func useVFO() { if listening { commands.send(.vfo) } }
    func tune(frequency: String, mode: KenwoodReceiveMode) {
        guard listening else { return }
        var draft = KenwoodSetupDraft(); draft.frequencyMHz = frequency
        do { let value = try draft.frequency(); try listeningBand.validateListening(value, mode: mode); problem = false; pendingFrequency = value; status = "Tuning and verifying the radio…"; commands.send(.tune(value, mode)) }
        catch { fail(error.localizedDescription) }
    }
    func changeMode(_ mode: KenwoodReceiveMode) {
        guard listening, let state = receiverState else { return }
        do { try listeningBand.validateListening(state.frequency, mode: mode) } catch { fail(error.localizedDescription); return }
        problem = false; pendingFrequency = state.frequency
        status = "Changing and verifying the radio mode…"
        commands.send(.mode(mode))
    }
    func squelch(_ value: Int) { if listening && (0...5).contains(value) { commands.send(.squelch(value)) } }
    private func fail(_ message: String) { problem = true; status = message }
}
