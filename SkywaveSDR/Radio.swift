import Foundation

enum ReceiverFamily: Equatable, Sendable {
    case rtlSDR, sdrplay

    var frequencyRange: ClosedRange<UInt32> {
        switch self {
        case .rtlSDR: 500_000...1_766_000_000
        case .sdrplay: 1_000...2_000_000_000
        }
    }

    var supportsBroadcastTV: Bool { self == .sdrplay }
}

enum ReceiverAntenna: Int32, CaseIterable, Sendable {
    case a, b, highZ

    var label: String {
        switch self {
        case .a: "Antenna A"
        case .b: "Antenna B"
        case .highZ: "High-Z (up to 30 MHz)"
        }
    }
}

struct RadioDevice: Identifiable, Equatable, Sendable {
    let id: UInt32
    let name: String
    let family: ReceiverFamily
    let identity: String
    let physicalIdentity: String
    let provisionalIdentity: Bool

    init(id: UInt32, name: String, family: ReceiverFamily = .rtlSDR, identity: String? = nil,
         physicalIdentity: String? = nil, provisionalIdentity: Bool = false) {
        self.id = id
        self.name = name
        self.family = family
        self.identity = identity ?? "rtl:\(id):\(name)"
        self.physicalIdentity = physicalIdentity ?? self.identity
        self.provisionalIdentity = provisionalIdentity || identity == nil
    }
}
struct RadioSnapshot: Sendable {
    static let rspWideCaptureRate: UInt32 = 10_000_000
    static let rtlWideCaptureRate: UInt32 = 2_560_000
    var devices: [RadioDevice] = []
    var status = "Ready to discover receivers"
    var running = false
    var streamFailure: SDRplayFailure?
    var spectrum: [Float] = []
    // Display-only. Discovery, scans, Signal ID and Remote use spectrum/inputRate.
    var wideSpectrum: [Float] = []
    var wideCaptureRate: UInt32 = 0
    var wideCaptureError: String?
    mutating func clearWideCapture() {
        wideSpectrum = []
        wideCaptureRate = 0
        wideCaptureError = nil
    }
    var receiving: Bool { running && tunedFrequency > 0 && !spectrum.isEmpty }
    var activitySpectrum: [Float] = []
    var exploreSpectrum: [Float] = []
    var frame = 0
    var audioDiagnostics = ""
    var monitorPlaybackIssue: String?
    var replaySeconds = 0
    var replaying = false
    var rfReading: RFReading?
    var rds = RDSInfo()
    var stereoLocked = false
    var hd = HDInfo()
    var aircraft: [AircraftTrack] = []
    var aircraftMessages = 0
    var aisVessels: [AISVessel] = []
    var aisMessages = 0
    var aisChannelCounts = [0, 0]
    var inputRate: UInt32 = 2_048_000
    var tunedFrequency: UInt32 = 0
    var tuneEpoch = 0
    var carrierMargin: Float = 0
    var mode: ReceiverMode = .broadcastFM
    var squelchOpen = false
    var tunerOffset: UInt32 = 0
    var deskGainDevice: UInt32?
    var rtlTunerGains: [Int] = []
    var receiverGain: ReceiverGainSettings?
    var receiverAntenna: ReceiverAntenna?
    var filterError: String?
    var tunerBandwidthSupported = false
    var gainError: String?
    var rfOverload = false
}
// Additional hardware adapters implement this contract; displays only consume snapshots.
protocol RadioSource: Sendable {
    func discover()
    func start(device: UInt32, frequency: UInt32)
    func tune(_ frequency: UInt32)
    func stop()
    func snapshot() -> RadioSnapshot
}
protocol ScanRadio: RadioSource {
    func setWideCaptureEnabled(_ enabled: Bool)
    var wideCaptureEnabled: Bool { get }
    func waitUntilDiscoveryFinished() async
    func songAudioState() -> SongAudioState?
    func setSongAudioTap(_ receive: (@Sendable (SongAudioFrame) -> Void)?)
    func setAntenna(_ antenna: ReceiverAntenna)
    func setMonitoringAudio(_ enabled: Bool)
    func setListeningSquelch(_ settings: [String: ReceiverSquelchSettings])
    func setPlaybackEqualizer(_ controls: PlaybackEqualizerControls?)
    func startReplay()
    func goLive()
    func setRFMeasurement(_ enabled: Bool)
    func setAudioTap(epoch: Int, receive: @escaping @Sendable ([Float], Date) -> Void)
    func clearAudioTap()
    func waitUntilStopped() async
    func setTransmissionCapture(_ enabled: Bool)
    func transmissionCapture(epoch: Int) -> TransmissionCapture?
    func setDeskControls(gain: ReceiverGainSettings, bandwidths: [String: Int])
    func setSignalControls(_ settings: ReceiverSignalSettings)
    func suspendDeskControls(_ suspended: Bool)
    func setServiceGain(_ gain: ReceiverGainSettings?)
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool)
    func setScanMuted(_ value: Bool)
    func selectHDProgram(_ value: UInt32)
    func setMode(_ mode: ReceiverMode)
    func setForceMono(_ value: Bool)
    func setAudio(volume: Float, muted: Bool)
    func tune(_ frequency: UInt32, mode: ReceiverMode?)
}
extension ScanRadio {
    func setWideCaptureEnabled(_ enabled: Bool) {}
    var wideCaptureEnabled: Bool { false }
    func waitUntilDiscoveryFinished() async {}
    func setListeningSquelch(_ settings: [String: ReceiverSquelchSettings]) {}
    func setPlaybackEqualizer(_ controls: PlaybackEqualizerControls?) {}
    func songAudioState() -> SongAudioState? { nil }
    func setSongAudioTap(_ receive: (@Sendable (SongAudioFrame) -> Void)?) {}
    func setAntenna(_ antenna: ReceiverAntenna) {}
    func setMonitoringAudio(_ enabled: Bool) {}
    func startReplay() {}
    func goLive() {}
    func setRFMeasurement(_ enabled: Bool) {}
    func setAudioTap(epoch: Int, receive: @escaping @Sendable ([Float], Date) -> Void) {}
    func clearAudioTap() {}
    func waitUntilStopped() async {}
    func setTransmissionCapture(_ enabled: Bool) {}
    func transmissionCapture(epoch: Int) -> TransmissionCapture? { nil }
    func setDeskControls(gain: ReceiverGainSettings, bandwidths: [String: Int]) {}
    func setSignalControls(_ settings: ReceiverSignalSettings) {}
    func suspendDeskControls(_ suspended: Bool) {}
    func setServiceGain(_ gain: ReceiverGainSettings?) {}
}
// Recognition observes already-decoded stereo PCM; it never owns the receiver,
// changes decoder/filter settings, or replaces the remote/UTC audio consumers.
struct SongAudioFrame: Sendable {
    let samples: [Float]
    let sampleRate: Int
    let frequency: UInt32
    let mode: ReceiverMode
    let program: UInt32
    let generation: Int
}

struct SongAudioState: Sendable {
    let frequency: UInt32
    let mode: ReceiverMode
    let program: UInt32
    let generation: Int
    let available: Bool
    let replaying: Bool
}

extension ReceiverMode {
    var supportsSongIdentification: Bool { self == .broadcastFM || self == .broadcastAM || self == .hdRadio }
}

final class ReceiverRadio: ScanRadio, @unchecked Sendable {
    private let backend: any IQReceiverBackend
    private var monitorAudio: Bool
    private let queue = DispatchQueue(label: "skywave.radio", qos: .userInitiated)
    private let discoveryQueue = DispatchQueue(label: "skywave.radio.discovery", qos: .userInitiated)
    private let lock = NSLock()
    private var state = RadioSnapshot()
    private var stopping = false
    private var activePlayback: RadioAudio?
    private var measuringRF = false
    private var exploring = false
    private var wideCaptureRequested = false
    var wideCaptureEnabled: Bool { lock.withLock { wideCaptureRequested } }
    func setWideCaptureEnabled(_ enabled: Bool) { lock.withLock { wideCaptureRequested = enabled } }

    private enum CaptureProfile { case normal, wide, manualFilter }
    // Read under lock. Services borrowing the Desk engine keep their original
    // capture profiles, even if they use the same broadcast decoder.
    private func captureProfile(sdrplay: Bool) -> CaptureProfile {
        guard wideCaptureRequested, requestedMode.supportsWideCapture,
              !deskControlsSuspended, !scanMuted, !measuringRF, audioTapForEpoch == nil else { return .normal }
        if signalSettings.hardware.bandwidth != 0,
           signalSettings.effective(mode: requestedMode, frequency: requestedFrequency, antenna: antenna,
                                    sdrplay: sdrplay).hardware.bandwidth != 0 { return .manualFilter }
        return .wide
    }
    func setExploring(_ value: Bool) {
        lock.withLock {
            exploring = value
            if !value { state.exploreSpectrum = [] }
        }
    }
    private var audioTapForEpoch: (epoch: Int, receive: @Sendable ([Float], Date) -> Void)?
    private var remoteAudioTap: (@Sendable ([Float], Int, Bool) -> Void)?
    private var songAudioTap: (@Sendable (SongAudioFrame) -> Void)?
    private weak var liveDial: LiveDialBuffer?
    private var spectrumTime = Date.distantPast
    private var trainingTap: (generation: Int, tap: TrainingTap)?
    // A background visit has its own tuning epoch. It must never open the
    // normal Desk/Song/Remote observers, even when Listen Along is audible.
    private var monitorDigitalTap: (epoch: Int, tap: DigitalMonitorTap)?
    func observeDigitalMonitor(_ tap: DigitalMonitorTap, epoch: Int) -> Bool {
        lock.withLock {
            guard measuringRF, !stopping, state.receiving, !state.replaying, state.tuneEpoch == epoch,
                  requestedEpoch == epoch, monitorDigitalTap == nil else { return false }
            monitorDigitalTap = (epoch, tap)
            return true
        }
    }
    func stopDigitalMonitor(_ tap: DigitalMonitorTap) {
        lock.withLock {
            if monitorDigitalTap?.tap === tap { monitorDigitalTap = nil }
        }
        tap.stop()
    }

    private var monitorTrainingTap: (epoch: Int, tap: TrainingTap)?
    func observeMonitorTraining(_ tap: TrainingTap, epoch: Int) -> Bool {
        lock.withLock {
            guard measuringRF, !stopping, state.receiving, !state.replaying,
                  state.tuneEpoch == epoch, requestedEpoch == epoch,
                  monitorTrainingTap == nil else { return false }
            monitorTrainingTap = (epoch, tap)
            return true
        }
    }
    func observeTraining(_ tap: TrainingTap, generation: Int) {
        lock.withLock { trainingTap = (generation, tap) }
    }
    func stopTraining(_ tap: TrainingTap) {
        lock.withLock {
            if trainingTap?.tap === tap { trainingTap = nil }
            if monitorTrainingTap?.tap === tap { monitorTrainingTap = nil }
        }
    }
    private var huntTap: (id: UUID, generation: Int, buffer: TransmissionCapture)?

    func observeHunt(_ id: UUID, generation: Int, buffer: TransmissionCapture) {
        lock.withLock { huntTap = (id, generation, buffer) }
    }
    func stopHunt(_ id: UUID) {
        lock.withLock { if huntTap?.id == id { huntTap = nil } }
    }

    // SSTV observes live demodulated audio independently of Signal ID, the
    // listening relay, and UTC-slot capture. Never feed it a new tuning.
    private var sstvTap: (id: UUID, generation: Int, receive: @Sendable ([Float], Int) -> Void)?

    func sstvSource(device: UInt32, subscription: UUID? = nil) -> (frequency: UInt32, mode: ReceiverMode, generation: Int)? {
        lock.withLock {
            guard subscription == nil || sstvTap?.id == subscription,
                  activeDeviceID == device, state.receiving, !stopping, state.streamFailure == nil,
                  state.tuneEpoch == requestedEpoch, state.tunedFrequency == requestedFrequency,
                  state.mode == requestedMode, state.mode != .adsb, state.mode != .ais, state.mode != .hdRadio,
                  !scanMuted, !measuringRF, !songReplayActive, !state.replaying,
                  !deskControlsSuspended, audioTapForEpoch == nil,
                  (0...1).contains(Date().timeIntervalSince(spectrumTime)) else { return nil }
            return (state.tunedFrequency, state.mode, songGeneration)
        }
    }

    func observeSSTV(_ id: UUID, generation: Int, receive: @escaping @Sendable ([Float], Int) -> Void) -> Bool {
        lock.withLock {
            guard sstvTap == nil, generation == songGeneration else { return false }
            sstvTap = (id, generation, receive)
            return true
        }
    }

    func stopSSTV(_ id: UUID) {
        lock.withLock { if sstvTap?.id == id { sstvTap = nil } }
    }

    private var signalIDTap: (generation: Int, receive: @Sendable ([UInt8], [Float]) -> Void)?

    // Observe the existing Desk stream only. Every retune, replay or restart
    // invalidates the same generation used for song identification.
    func observeSignalID(_ generation: Int, receive: (@Sendable ([UInt8], [Float]) -> Void)?) {
        lock.withLock {
            if let receive { signalIDTap = (generation, receive) }
            else if signalIDTap?.generation == generation { signalIDTap = nil }
        }
    }
    private var songGeneration = 0
    private var songReplayActive = false
    private var captureTransmissions = false
    private var activeTransmissionCapture: (epoch: Int, buffer: TransmissionCapture)?
    private var deskGain = ReceiverGainSettings()
    private var deskBandwidths: [String: Int] = [:]
    private var signalSettings = ReceiverSignalSettings()
    private var deskControlsSuspended = false
    private var serviceGain: ReceiverGainSettings?
    private var externalLeases: [UInt32: UUID] = [:]
    func setExternalLease(_ lease: UUID?, for device: UInt32) { lock.withLock { externalLeases[device] = lease } }
    // Read while holding lock.
    private var requestedGain: ReceiverGainSettings {
        serviceGain ?? (deskControlsSuspended ? ReceiverGainSettings() : deskGain)
    }

    init(backend: any IQReceiverBackend = USBReceivers(), monitorAudio: Bool = true) {
        self.backend = backend
        self.monitorAudio = monitorAudio
    }
    func independentReceiver(monitorAudio: Bool = false) -> ReceiverRadio {
        let receiver = ReceiverRadio(backend: backend, monitorAudio: monitorAudio)
        // Engines share one physical inventory. A phone engine may be adopted by
        // the desk before it ever discovers devices itself; don't replace the
        // known inventory with that engine's initially empty snapshot.
        receiver.state.devices = snapshot().devices
        return receiver
    }
    func openIQ(device: UInt32, antenna: ReceiverAntenna) throws -> any IQReceiverConnection {
        try backend.open(device: device, antenna: antenna, parentLease: lock.withLock { externalLeases[device] })
    }
    func rtlDeviceIndex(for id: UInt32) throws -> UInt32 {
        try backend.rtlDeviceIndex(for: id)
    }
    func setMonitoringAudio(_ enabled: Bool) { lock.withLock { monitorAudio = enabled } }

    func setDeskControls(gain: ReceiverGainSettings, bandwidths: [String: Int]) {
        lock.withLock {
            deskGain = gain
            deskBandwidths = bandwidths
        }
    }

    func setSignalControls(_ settings: ReceiverSignalSettings) {
        guard settings.valid else { return }
        lock.withLock { signalSettings = settings }
    }

    func suspendDeskControls(_ suspended: Bool) {
        lock.withLock { deskControlsSuspended = suspended }
    }

    func setServiceGain(_ gain: ReceiverGainSettings?) {
        lock.withLock { serviceGain = gain }
    }

    func setTransmissionCapture(_ enabled: Bool) {
        lock.lock(); defer { lock.unlock() }
        captureTransmissions = enabled
    }

    func transmissionCapture(epoch: Int) -> TransmissionCapture? {
        lock.lock(); defer { lock.unlock() }
        guard captureTransmissions, activeTransmissionCapture?.epoch == epoch else { return nil }
        return activeTransmissionCapture?.buffer
    }
    func setRFMeasurement(_ enabled: Bool) { lock.lock(); measuringRF = enabled; lock.unlock() }
    func setAudioTap(epoch: Int, receive: @escaping @Sendable ([Float], Date) -> Void) {
        lock.lock(); audioTapForEpoch = (epoch, receive); lock.unlock()
    }
    func clearAudioTap() {
        lock.lock(); audioTapForEpoch = nil; lock.unlock()
    }
    // Separate from decoder taps: remote listening never replaces UTC-slot capture.
    func setRemoteAudioTap(_ receive: @escaping @Sendable ([Float], Int) -> Void) {
        setRemoteAudioTap { samples, rate, _ in receive(samples, rate) }
    }
    // Capture the decoder's stereo state alongside its samples. A status
    // snapshot can lag behind a retune or a change in FM pilot lock.
    func setRemoteAudioTap(_ receive: (@Sendable ([Float], Int, Bool) -> Void)?) {
        lock.withLock { remoteAudioTap = receive }
    }

    // Snapshot and subscribe atomically. Each tune, replay and restart changes
    // the generation before another block can be delivered to the old tap.
    func liveSnapshot(device: UInt32, audio: Bool) -> (snapshot: RadioSnapshot, date: Date, generation: Int,
                                                     dial: LiveDialBuffer?, hdProgram: UInt32?)? {
        lock.withLock {
            guard activeDeviceID == device, !stopping, state.receiving, state.streamFailure == nil,
                  !songReplayActive, !state.replaying, state.tuneEpoch == requestedEpoch,
                  state.tunedFrequency == requestedFrequency, state.mode == requestedMode,
                  state.mode != .adsb, state.mode != .ais,
                  (0...1).contains(Date().timeIntervalSince(spectrumTime)) else { return nil }
            let tap: LiveDialBuffer?
            if audio, !scanMuted, audioTapForEpoch == nil {
                tap = activeLiveDial ?? LiveDialBuffer(generation: songGeneration, rate: Int(state.mode.audioRate))
            } else {
                tap = nil
            }
            liveDial = tap
            return (state, spectrumTime, songGeneration, tap, state.mode == .hdRadio ? requestedHDProgram : nil)
        }
    }

    func stopLiveAudio(_ tap: LiveDialBuffer) {
        lock.withLock { if liveDial === tap { liveDial = nil } }
    }

    // Called while holding the acquisition lock. No decoding or network work.
    private var activeLiveDial: LiveDialBuffer? {
        guard let liveDial, liveDial.generation == songGeneration, !stopping, !scanMuted,
              audioTapForEpoch == nil, !songReplayActive, !state.replaying else { return nil }
        return liveDial
    }

    func setSongAudioTap(_ receive: (@Sendable (SongAudioFrame) -> Void)?) {
        lock.withLock { songAudioTap = receive }
    }
    func songAudioState() -> SongAudioState? {
        lock.withLock {
            SongAudioState(frequency: requestedFrequency, mode: requestedMode, program: requestedHDProgram,
                generation: songGeneration,
                available: state.running && !stopping && requestedMode.supportsSongIdentification
                    && state.tunedFrequency == requestedFrequency && state.mode == requestedMode
                    && !scanMuted && !measuringRF && !deskControlsSuspended && audioTapForEpoch == nil,
                replaying: songReplayActive || state.replaying)
        }
    }
    private func emitSongAudio(_ samples: [Float], frequency: UInt32, mode: ReceiverMode, program: UInt32 = 0) {
        let observer = lock.withLock { () -> ((@Sendable (SongAudioFrame) -> Void), Int)? in
            guard let songAudioTap, !samples.isEmpty, mode.supportsSongIdentification,
                  !stopping, !scanMuted, !measuringRF, !songReplayActive, !state.replaying,
                  !deskControlsSuspended, audioTapForEpoch == nil,
                  requestedFrequency == frequency, requestedMode == mode,
                  mode != .hdRadio || requestedHDProgram == program else { return nil }
            return (songAudioTap, songGeneration)
        }
        guard let (receive, generation) = observer else { return }
        receive(SongAudioFrame(samples: samples, sampleRate: Int(mode.audioRate), frequency: frequency,
            mode: mode, program: program, generation: generation))
    }
    func waitUntilStopped() async {
        // The acquisition queue closes the USB handle before this barrier runs.
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume() }
        }
    }
    func startReplay() {
        lock.lock()
        let playback = audioMuted || scanMuted || measuringRF ? nil : activePlayback
        lock.unlock()
        playback?.startReplay()
        if let playback {
            let replaying = playback.stats().replaying
            lock.withLock { songReplayActive = replaying; songGeneration &+= 1 }
        }
    }
    func goLive() {
        lock.lock()
        let playback = activePlayback
        lock.unlock()
        playback?.goLive()
        lock.withLock {
            if songReplayActive { songGeneration &+= 1 }
            songReplayActive = false
        }
    }
    private var activeConnection: (any IQReceiverConnection)?
    private var activeDeviceID: UInt32?
    private var antenna = ReceiverAntenna.a
    func setAntenna(_ antenna: ReceiverAntenna) { lock.lock(); self.antenna = antenna; lock.unlock() }
    private var requestedHDProgram: UInt32 = 0
    func selectHDProgram(_ value: UInt32) {
        lock.withLock { if requestedHDProgram != value { songGeneration &+= 1 }; requestedHDProgram = value }
    }
    private var requestedMode: ReceiverMode = .broadcastFM
    func setMode(_ mode: ReceiverMode) {
        lock.withLock { if requestedMode != mode { songGeneration &+= 1 }; requestedMode = mode }
    }
    private var scanMuted = false
    private var requestedEpoch = 0
    func setScanMuted(_ value: Bool) {
        lock.lock(); scanMuted = value; lock.unlock()
        if value { goLive() }
    }
    func scanTune(_ frequency: UInt32, mode: ReceiverMode = .broadcastFM) -> Int {
        lock.lock(); defer { lock.unlock() }
        songGeneration &+= 1
        requestedFrequency = frequency; requestedMode = mode; requestedEpoch += 1
        return requestedEpoch
    }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) {
        lock.lock(); defer { lock.unlock() }
        return (requestedFrequency,requestedMode,requestedHDProgram,state.running)
    }
    private var requestedFrequency: UInt32 = 100_000_000
    private var audioVolume: Float = 0.25
    private var audioMuted = false
    private var playbackEqualizer: PlaybackEqualizerControls?
    func setPlaybackEqualizer(_ controls: PlaybackEqualizerControls?) {
        lock.withLock { playbackEqualizer = controls }
    }
    private var forceMono = false
    private var listeningSquelch: [String: ReceiverSquelchSettings] = [:]
    func setListeningSquelch(_ settings: [String: ReceiverSquelchSettings]) {
        guard settings.values.allSatisfy(\.valid) else { return }
        lock.withLock { listeningSquelch = settings }
    }
    func setForceMono(_ value: Bool) { lock.lock(); forceMono = value; lock.unlock() }
    func setAudio(volume: Float, muted: Bool) {
        lock.lock()
        audioVolume = volume
        audioMuted = muted
        let flush = muted && measuringRF ? activePlayback : nil
        lock.unlock()
        flush?.flush()
        if muted { goLive() }
    }
    private func update(_ body: (inout RadioSnapshot) -> Void) { lock.lock(); defer { lock.unlock() }; body(&state) }
    func snapshot() -> RadioSnapshot { lock.lock(); defer { lock.unlock() }; return state }
    func waitUntilDiscoveryFinished() async {
        // Discovery runs independently of the acquisition queue, which can be
        // occupied for the entire lifetime of a different receiver's stream.
        await withCheckedContinuation { continuation in
            discoveryQueue.async { continuation.resume() }
        }
    }
    func discover() {
        discoveryQueue.async { [self] in
            do {
                let devices = try backend.discover()
                update { state in
                    let previous = state.devices
                    let active = state.devices.first { $0.id == activeDeviceID }
                    state.devices = devices
                    if let active, !devices.contains(where: { $0.id == active.id }) {
                        // The driver can report a different occurrence of an
                        // identical USB identity when one dongle is unplugged.
                        state.devices.removeAll { $0.family == active.family && $0.identity == active.identity }
                        state.devices.append(active)
                        state.devices.sort { $0.id < $1.id }
                    }
                    if !state.running {
                        state.status = devices.isEmpty ? "No supported receiver found. Check the USB connection." : "Select a receiver and start reception"
                    }
                    if previous != state.devices {
                        let rtl = state.devices.filter { $0.family == .rtlSDR }.count
                        let rsp = state.devices.count - rtl
                        SkywaveLog.event(.receiver, "Receiver inventory changed (RTL-SDR: \(rtl), SDRplay: \(rsp)).")
                    }
                }
            } catch {
                SkywaveLog.failure(.receiver, "Receiver discovery failed.", error)
                update { state in
                    if !state.running { state.devices = []; state.status = error.localizedDescription }
                }
            }
        }
    }
    func tune(_ frequency: UInt32, mode: ReceiverMode? = nil) {
        lock.withLock {
            if requestedFrequency != frequency || mode.map({ $0 != requestedMode }) == true { songGeneration &+= 1 }
            requestedFrequency = frequency
            if let mode { requestedMode = mode }
        }
    }
    func tune(_ frequency: UInt32) { tune(frequency, mode:nil) }
    func stop() {
        lock.lock(); defer { lock.unlock() }
        stopping = true
        songGeneration &+= 1
        activeConnection?.cancel()
    }
    func start(device: UInt32, frequency: UInt32) {
        lock.lock()
        guard !state.running else { lock.unlock(); return }
        state.hd = HDInfo(); state.stereoLocked = false; state.rds = RDSInfo(); state.running = true; stopping = false; requestedFrequency = frequency
        state.status = "Starting reception"
        songGeneration &+= 1
        songReplayActive = false
        state.tunedFrequency = 0
        state.monitorPlaybackIssue = nil
        state.streamFailure = nil
        state.clearWideCapture()
        state.spectrum = []; state.activitySpectrum = []; state.exploreSpectrum = []
        state.gainError = nil
        state.filterError = nil
        state.tunerBandwidthSupported = false
        state.receiverGain = nil
        state.rfOverload = false
        activeDeviceID = device
        let selectedAntenna = antenna
        let family = device >= SDRplayReceiver.firstDeviceID ? "SDRplay" : "RTL-SDR"
        lock.unlock()
        queue.async { [self] in
            var stage = "opening the device"
            do {
                let connection = try backend.open(device: device, antenna: selectedAntenna)
                let tunerGains = connection.rtlTunerGains
                update { $0.deskGainDevice = device; $0.rtlTunerGains = tunerGains; $0.tunerBandwidthSupported = connection.tunerBandwidthSupported; $0.receiverAntenna = device >= SDRplayReceiver.firstDeviceID ? selectedAntenna : nil }
                SkywaveLog.event(.receiver, "\(family) device opened.")
                lock.lock(); activeConnection = connection; lock.unlock()
                defer {
                    lock.lock(); activeConnection = nil; lock.unlock()
                    connection.close()
                }
                let isRSP = device >= SDRplayReceiver.firstDeviceID
                var retryNarrow: String?
                // Listen Along can hop several times a second on a single USB
                // stream. Keep the output device open for same-rate visits.
                var listeningOutput: (rate: Double, player: RadioAudio)?
                defer { listeningOutput?.player.stop() }
                while true {
                    lock.lock()
                    let quit = stopping
                    let tuned = requestedFrequency
                    let currentMode = requestedMode
                    let epoch = requestedEpoch
                    let profile = captureProfile(sdrplay: isRSP)
                    lock.unlock()
                    if quit { break }
                    let inputRate = currentMode.radioRate
                    let isAircraft = currentMode == .adsb
                    let center = tuned + currentMode.tunerOffset
                    stage = "configuring \(currentMode.rawValue)"
                    let aircraftFormat: IQSampleFormat?
                    var channel: WideCaptureChannel?
                    var wideError = profile == .manualFilter ? "Wide Capture needs Automatic tuner bandwidth." : nil
                    if profile == .wide {
                        if let retryNarrow {
                            wideError = retryNarrow
                        } else {
                            do {
                                channel = try WideCaptureChannel(connection: connection, frequency: center, mode: currentMode)
                            } catch {
                                wideError = "Using standard capture. " + error.localizedDescription
                            }
                        }
                    }
                    retryNarrow = nil
                    let wide = channel
                    if isAircraft {
                        aircraftFormat = try connection.configureAircraft(frequency: center, sampleRate: inputRate)
                    } else {
                        if wide == nil { try connection.configure(frequency: center, sampleRate: inputRate) }
                        aircraftFormat = nil
                    }
                    let signedAircraftIQ = aircraftFormat == .signed16
                    let signedInput = signedAircraftIQ || wide?.sampleFormat == .signed16
                    let isAIS = currentMode == .ais
                    let hasAudio = !isAircraft && !isAIS
                    lock.lock()
                    var captureReplay = hasAudio && !scanMuted && !measuringRF
                    let shouldCaptureTransmissions = hasAudio && captureTransmissions
                    let playAudio = hasAudio && monitorAudio
                    let equalizer = playbackEqualizer
                    let listenAlong = playAudio && measuringRF && !scanMuted
                    lock.unlock()
                    let transmission = shouldCaptureTransmissions
                        ? TransmissionCapture(sampleRate: Int(currentMode.audioRate)) : nil
                    if !listenAlong || listeningOutput?.rate != currentMode.audioRate {
                        listeningOutput?.player.stop()
                        listeningOutput = nil
                    }
                    let playback: RadioAudio?
                    if listenAlong {
                        if listeningOutput == nil {
                            let player = RadioAudio(sampleRate: currentMode.audioRate, equalizer: equalizer)
                            do {
                                try player.start()
                                listeningOutput = (currentMode.audioRate, player)
                                update { $0.monitorPlaybackIssue = nil }
                            } catch {
                                // Failed Mac audio must not cancel reception, capture or logging.
                                update { $0.monitorPlaybackIssue = error.localizedDescription }
                            }
                        }
                        playback = listeningOutput?.player
                    } else {
                        playback = playAudio ? RadioAudio(sampleRate: currentMode.audioRate, replaySeconds: captureReplay ? 60 : 0,
                                                          equalizer: equalizer) : nil
                        try playback?.start()
                    }
                    lock.lock()
                    activePlayback = playback
                    activeTransmissionCapture = transmission.map { (epoch: epoch, buffer: $0) }
                    lock.unlock()
                    defer {
                        lock.lock()
                        activePlayback = nil
                        activeTransmissionCapture = nil
                        lock.unlock()
                        if listenAlong { playback?.flush() }
                        else { playback?.stop() }
                    }
                    let audioFilters = ListeningAudioFilters()
                    var appliedAudioFilters: ListeningFilterSettings?
                    var decoder = FMDemodulator(mode:currentMode,frequency:tuned)
                    var aircraft = isAircraft ? AircraftSignalDecoder() : nil
                    var ais = isAIS ? AISSignalDecoder() : nil
                    var squelch = ListeningSquelch()
                    var squelchSpectrum: ListeningSpectrum?
                    func resetSquelch() {
                        squelch = ListeningSquelch()
                        squelchSpectrum = nil
                    }
                    var carrierMargin: Float = 0
                    let hd = currentMode == .hdRadio ? try HDDecoder() : nil
                    var currentVolume: Float = 0
                    hd?.onAudio = { [weak hd] samples in
                        transmission?.append(samples)
                        self.emitSongAudio(samples, frequency: tuned, mode: currentMode, program: hd?.info.selected ?? 0)
                        playback?.write(samples, volume: currentVolume)
                        let (tap, live) = self.lock.withLock {
                            (self.scanMuted || self.measuringRF ? nil : self.remoteAudioTap,
                             self.requestedHDProgram == hd?.info.selected ? self.activeLiveDial : nil)
                        }
                        tap?(samples, Int(currentMode.audioRate), true)
                        live?.append(samples)
                    }
                    hd?.onDiscontinuity = {
                        playback?.flush()
                        self.lock.withLock { self.songGeneration &+= 1 }
                    }
                    var lastFrame = Date.distantPast
                    var streamError: Error?
                    var appliedGain = ReceiverGainSettings()
                    var appliedBandwidth: Int?
                    var gainAfterRead: ReceiverGainSettings?
                    var hardwareAfterRead: ReceiverHardwareFilters?
                    var appliedHardware: ReceiverHardwareFilters?
                    func requestedFilters() -> ReceiverSignalSettings {
                        let enabled = !deskControlsSuspended && !scanMuted && !measuringRF && audioTapForEpoch == nil
                        return enabled ? signalSettings.effective(mode: currentMode, frequency: tuned, antenna: selectedAntenna,
                            sdrplay: device >= SDRplayReceiver.firstDeviceID) : ReceiverSignalSettings()
                    }
                    func applyHardware(_ filters: ReceiverHardwareFilters) {
                        resetSquelch()
                        appliedHardware = filters
                        do {
                            try connection.applyHardwareFilters(filters)
                            update { $0.filterError = nil }
                        } catch {
                            update { $0.filterError = error.localizedDescription }
                        }
                    }
                    func applyGain(_ gain: ReceiverGainSettings) {
                        resetSquelch()
                        appliedGain = gain
                        do {
                            let effective = connection.normalizedGain(gain)
                            try connection.applyDeskGain(effective)
                            update { $0.gainError = nil; $0.receiverGain = effective }
                        } catch {
                            SkywaveLog.failure(.receiver, "\(family) gain adjustment failed.", error)
                            update { $0.gainError = error.localizedDescription; $0.receiverGain = nil }
                        }
                    }
                    update {
                        songGeneration &+= 1
                        songReplayActive = false
                        $0.rds = RDSInfo(); $0.hd = HDInfo(); $0.stereoLocked = false
                        $0.aircraft = []; $0.aircraftMessages = 0; $0.audioDiagnostics = ""
                        $0.aisVessels = []; $0.aisMessages = 0; $0.aisChannelCounts = [0, 0]
                        $0.mode=currentMode; $0.squelchOpen=false
                        $0.carrierMargin = 0; $0.tunerOffset = currentMode.tunerOffset
                        $0.inputRate = inputRate
                        $0.tunedFrequency = tuned; $0.tuneEpoch = epoch
                        $0.clearWideCapture()
                        $0.wideCaptureError = wideError
                        $0.spectrum = []; $0.activitySpectrum = []; $0.exploreSpectrum = []; $0.rfReading = nil
                        $0.replaySeconds = 0; $0.replaying = false
                        $0.receiverGain = nil; $0.gainError = nil; $0.rfOverload = false
                        $0.status = "Starting · waiting for \(currentMode.rawValue) samples"
                    }
                    if !connection.gainUpdatesDuringRead {
                        let gain = lock.withLock { requestedGain }
                        if gain != appliedGain { applyGain(gain) }
                    }
                    applyHardware(lock.withLock { requestedFilters().hardware })
                    let receive: (UnsafeMutablePointer<UInt8>, Int) -> Bool = { [self] pointer, length in
                        lock.lock()
                        // The phone or Reset Filters can change the tuner width
                        // during replay. Defer only that capture restart until
                        // playback returns to live audio.
                        let requestedProfile = captureProfile(sdrplay: isRSP)
                        let holdWidth = (songReplayActive || state.replaying) &&
                            profile != .normal && requestedProfile != .normal && requestedProfile != profile
                        let shouldCancel = stopping || requestedFrequency != tuned || requestedMode != currentMode ||
                            requestedEpoch != epoch || (requestedProfile != profile && !holdWidth)
                        currentVolume = (audioMuted || scanMuted) ? 0 : audioVolume
                        let measure = measuringRF
                        let shouldCaptureReplay = !scanMuted && !measuringRF
                        let mono = forceMono
                        let program = requestedHDProgram
                        let audioTap = audioTapForEpoch.flatMap { $0.epoch == epoch ? $0.receive : nil }
                        // Audible NOAA reception has an alert/recording tap. It
                        // receives ungated audio below, just like decoder taps.
                        let listening = !scanMuted && !measure && currentMode.supportsListeningFilters
                        let gateSettings = listening ? listeningSquelch[currentMode.rawValue] ?? ReceiverSquelchSettings()
                            : ReceiverSquelchSettings()
                        let remoteTap = scanMuted || measuringRF ? nil : remoteAudioTap
                        let live = activeLiveDial
                        let canObserve = !scanMuted && !measure
                            && !songReplayActive && !state.replaying && !deskControlsSuspended && audioTap == nil
                        let exploreWide = canObserve && exploring && currentMode == .broadcastFM
                        let signalObserver = canObserve && signalIDTap?.generation == songGeneration ? signalIDTap?.receive : nil
                        // Even a brief handoff to another decoder leaves a gap
                        // in the scan lines. Do not resume the same picture.
                        if let tap = sstvTap, !canObserve || tap.generation != songGeneration { sstvTap = nil }
                        let sstv = sstvTap?.receive
                        let digital = measure && monitorDigitalTap?.epoch == epoch && !state.replaying && !songReplayActive
                            ? monitorDigitalTap?.tap : nil
                        let training = measure && monitorTrainingTap?.epoch == epoch && !state.replaying && !songReplayActive
                            ? monitorTrainingTap?.tap
                            : (canObserve && trainingTap?.generation == songGeneration ? trainingTap?.tap : nil)
                        let huntBuffer = canObserve && huntTap?.generation == songGeneration ? huntTap?.buffer : nil
                        let gain = requestedGain
                        let bandwidth = deskControlsSuspended ? nil : deskBandwidths[currentMode.rawValue]
                        var filters = requestedFilters()
                        if holdWidth, let appliedHardware { filters.hardware.bandwidth = appliedHardware.bandwidth }
                        lock.unlock()
                        if shouldCancel { return false }
                        guard length >= 2048, length % (signedInput ? 4 : 2) == 0 else { return true }
                        if gain != appliedGain {
                            if !connection.gainUpdatesDuringRead {
                                gainAfterRead = gain
                                return false
                            }
                            applyGain(gain)
                        }
                        if filters.hardware != appliedHardware {
                            if !connection.gainUpdatesDuringRead {
                                hardwareAfterRead = filters.hardware
                                return false
                            }
                            applyHardware(filters.hardware)
                        }
                        if filters.audio != appliedAudioFilters {
                            appliedAudioFilters = filters.audio
                            decoder.setListeningFilters(filters.audio)
                            audioFilters.configure(filters.audio, voice: currentMode.supportsVoiceCleanup)
                            if let error = audioFilters.error { update { $0.filterError = error } }
                        }
                        if bandwidth != appliedBandwidth {
                            resetSquelch()
                            appliedBandwidth = bandwidth
                            decoder.setDeskBandwidth(bandwidth)
                        }
                        let receivedAt = audioTap != nil || digital != nil ? Date() : nil
                        let buffer = UnsafeBufferPointer(start: pointer, count: length)
                        let bytes = signedAircraftIQ ? [] : (wide?.decodeInput(buffer) ?? Array(buffer))
                        if !hasAudio {
                            let now = Date()
                            if signedAircraftIQ {
                                aircraft?.ingestSigned16(UnsafeRawBufferPointer(buffer), now: now)
                            } else {
                                aircraft?.ingest(bytes, now: now)
                            }
                            ais?.ingest(bytes, now: now)
                            if now.timeIntervalSince(lastFrame) >= 0.2 {
                                let tracks = aircraft?.tracks(now: now) ?? []
                                let count = aircraft?.messageCount ?? 0
                                let vessels = ais?.tracks(now: now) ?? []
                                let aisCount = ais?.messageCount ?? 0
                                let channels = ais?.channelCounts ?? [0, 0]
                                let overload = connection.hardwareOverload ?? IQSampleClipping.detected(
                                    in: UnsafeRawBufferPointer(buffer), format: signedAircraftIQ ? .signed16 : .unsigned8)
                                // The display uses 8-bit I/Q. Keep the native sample precision for pulse detection.
                                let spectrum = Self.spectrum(signedAircraftIQ
                                    ? stride(from: 1, to: length, by: 2).map { buffer[$0] ^ 0x80 }
                                    : bytes)
                                update {
                                    $0.status = "Receiving · \(currentMode.rawValue)"
                                    $0.aircraft = tracks
                                    $0.aircraftMessages = count
                                    $0.rfOverload = overload
                                    $0.aisVessels = vessels
                                    $0.aisMessages = aisCount
                                    $0.aisChannelCounts = channels
                                    $0.spectrum = spectrum
                                    $0.frame += 1
                                }
                                lastFrame = now
                            }
                            return true
                        }
                        if let playback, !captureReplay && shouldCaptureReplay {
                            playback.enableReplay()
                            captureReplay = true
                        }
                        let processingStart = ProcessInfo.processInfo.systemUptime
                        var activitySpectrum: [Float] = []
                        var gateBins: [Float] = []
                        if let hd {
                            signalObserver?(bytes, [])
                            hd.select(program)
                            do { try hd.process(bytes) }
                            catch { streamError = error; return false }
                        } else {
                            decoder.forceMono = mono
                            var audio=decoder.process(bytes,count:bytes.count)
                            if let sstv, !audio.isEmpty { sstv(audio, Int(currentMode.audioRate)) }
                            signalObserver?(bytes, audio)
                            huntBuffer?.append(audio)
                            training?.append(bytes, audio)
                            if let digital, let receivedAt { digital.append(bytes, endingAt: receivedAt) }
                            if let audioTap, let receivedAt, !audio.isEmpty { audioTap(audio, receivedAt) }
                            transmission?.append(audio)
                            // Wide RSP reads arrive more often. Reuse the same
                            // FFT plan for narrow channel meters and squelch.
                            let needsMeter = currentMode == .cbAM || currentMode.isPersonalFM
                            if gateSettings.mode != .off || (wide != nil && needsMeter) {
                                if squelchSpectrum == nil { squelchSpectrum = ListeningSpectrum() }
                                gateBins = squelchSpectrum!.spectrum(bytes)
                            } else {
                                squelchSpectrum = nil
                            }
                            if needsMeter {
                                let detailed = gateBins.isEmpty ? Self.spectrum(bytes, fftSize: 8192, binCount: 8192) : gateBins
                                activitySpectrum = detailed
                                carrierMargin=currentMode.isPersonalFM ? VoiceSignalMeter.margin(detailed) : AMScanSignal.margin(detailed)
                            }
                            if currentMode.supportsListeningFilters { audio = audioFilters.process(audio) }
                            emitSongAudio(audio, frequency: tuned, mode: currentMode)
                            // Only gate playback and listening relays. Keep the raw taps,
                            // decoder input and signal measurements running continuously.
                            if let width = bandwidth ?? currentMode.defaultDeskBandwidth(at: tuned) {
                                audio = squelch.process(audio, bins: gateBins, mode: currentMode,
                                                        bandwidth: width, settings: gateSettings)
                            }
                            playback?.write(audio,volume:currentVolume)
                            remoteTap?(audio, Int(currentMode.audioRate), decoder.stereoLocked && !mono)
                            live?.append(audio)
                        }
                        let processingMS = (ProcessInfo.processInfo.systemUptime-processingStart)*1000
                        if Date().timeIntervalSince(lastFrame) > 0.05 {
                            let bins = Self.spectrum(bytes)
                            let deskBins = wide?.spectrum(buffer) ?? []
                            // WFM's normal 8 kHz display bins cannot resolve a voice sideband.
                            // Keep the extra detail local to Explore, separate from Discovery.
                            let detailBins = exploreWide ? (gateBins.isEmpty ? Self.spectrum(bytes, fftSize: 8192, binCount: 8192) : gateBins) : []
                            let overload = connection.hardwareOverload ?? IQSampleClipping.detected(
                                in: UnsafeRawBufferPointer(buffer), format: signedInput ? .signed16 : .unsigned8)
                            if activitySpectrum.isEmpty, currentMode.isAM || currentMode == .weather || currentMode.sideband != nil {
                                activitySpectrum = gateBins.isEmpty ? Self.spectrum(bytes, fftSize: 8192, binCount: 8192) : gateBins
                            }
                            let amMargin = currentMode == .broadcastAM || currentMode == .shortwaveAM || currentMode == .amateurAM
                                ? AMScanSignal.margin(activitySpectrum) : carrierMargin
                            let replayGeneration = lock.withLock { songGeneration }
                            let audioStats = playback?.stats() ?? AudioBufferStats()
                            let reading: RFReading?
                            if measure {
                                let wide = currentMode == .broadcastFM || currentMode == .hdRadio
                                let detail = wide ? bins : activitySpectrum.isEmpty
                                    ? Self.spectrum(bytes, fftSize: 8192, binCount: 8192) : activitySpectrum
                                reading = RFReading.measure(detail, rate: inputRate, offset: currentMode.tunerOffset,
                                                            wide: wide, sideband: currentMode.sideband)
                            } else { reading = nil }
                            update {
                                spectrumTime = Date()
                                $0.rfReading = reading
                                $0.rfOverload = overload
                                $0.replaySeconds = audioStats.historySeconds
                                // A replay command may arrive after the stats
                                // read. Do not overwrite its synchronous guard
                                // with a snapshot from before that transition.
                                if songGeneration == replayGeneration {
                                    songReplayActive = audioStats.replaying
                                    $0.replaying = audioStats.replaying
                                }
                                $0.squelchOpen=squelch.open
                                $0.status = "Receiving · \(currentMode.rawValue)"
                                $0.carrierMargin = amMargin
                                $0.spectrum = bins; $0.activitySpectrum = activitySpectrum; $0.frame += 1
                                $0.wideSpectrum = deskBins
                                $0.wideCaptureRate = deskBins.isEmpty ? 0 : (wide?.rate ?? 0)
                                $0.exploreSpectrum = detailBins
                                $0.rds = decoder.rdsInfo; $0.stereoLocked = decoder.stereoLocked
                                $0.hd = hd?.info ?? HDInfo()
                                $0.audioDiagnostics = String(format:"Audio buffer %d ms · gaps %d · dropped blocks %d · processing %.1f / %.1f ms · queued USB",Int(Double(audioStats.queuedFrames)/currentMode.audioRate*1000),audioStats.underruns,audioStats.overruns,processingMS,Double(bytes.count)/2/Double(inputRate)*1000)
                            }
                            lastFrame = Date()
                        }
                        return true
                    }
                    stage = "streaming \(currentMode.rawValue)"
                    var result: Result<Void, Error>
                    repeat {
                        gainAfterRead = nil
                        hardwareAfterRead = nil
                        result = Result { try connection.read(receive) }
                        if (gainAfterRead != nil || hardwareAfterRead != nil), case .success = result,
                           lock.withLock({ !stopping && requestedEpoch == epoch &&
                               requestedFrequency == tuned && requestedMode == currentMode }) {
                            if let gain = gainAfterRead { applyGain(gain) }
                            if let filters = hardwareAfterRead { applyHardware(filters) }
                        } else {
                            break
                        }
                    } while true
                    if let streamError { throw streamError }
                    lock.lock()
                    let finished = stopping, retune = requestedFrequency != tuned || requestedMode != currentMode ||
                        requestedEpoch != epoch || captureProfile(sdrplay: isRSP) != profile
                    lock.unlock()
                    if finished { break }
                    // On driver rejection or USB overrun try normal capture
                    // once, on the same handle. Do not open a second receiver.
                    if wide != nil, !retune, case .failure(let error) = result,
                       (error as? SDRplayFailure)?.code != Int32(SKY_RSP_REMOVED) {
                        retryNarrow = "Using standard capture. " + error.localizedDescription
                        continue
                    }
                    try result.get()
                    guard retune else { throw RadioError.message("Receiver stream ended. Check the USB connection.") }
                }
                update { $0.status = "Reception stopped" }
                SkywaveLog.event(.receiver, "\(family) reception stopped.")
            } catch {
                SkywaveLog.failure(.receiver, "\(family) failed while \(stage).", error)
                update {
                    $0.status = error.localizedDescription
                    $0.streamFailure = error as? SDRplayFailure
                    $0.clearWideCapture()
                    $0.spectrum = []; $0.activitySpectrum = []; $0.exploreSpectrum = []; $0.frame += 1
                }
            }
            update { state in activeDeviceID = nil; state.running = false; state.clearWideCapture() }
        }
    }

    // Windowed complex FFT. Values are relative dBFS, not calibrated RF power.
    static func spectrum(_ bytes: [UInt8], fftSize: Int = 1024, binCount: Int = 256) -> [Float] {
        guard bytes.count >= fftSize * 2 else { return [] }
        return spectrum(fftSize: fftSize, binCount: binCount) { (Float(bytes[$0]) - 127.5) / 128 }
    }

    static func spectrum(signed16 samples: UnsafeRawBufferPointer, fftSize: Int, binCount: Int) -> [Float] {
        guard samples.count >= fftSize * 4 else { return [] }
        return spectrum(fftSize: fftSize, binCount: binCount) {
            Float(samples.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self)) / 32_768
        }
    }

    private static func spectrum(fftSize n: Int, binCount: Int, sample: (Int) -> Float) -> [Float] {
        var real = [Float](repeating: 0, count: n), imag = real
        for i in 0..<n {
            let w = Float(0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(n - 1)))
            real[i] = sample(2*i) * w
            imag[i] = sample(2*i+1) * w
        }
        var j = 0
        for i in 1..<n {
            var bit = n >> 1
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j ^= bit
            if i < j { real.swapAt(i, j); imag.swapAt(i, j) }
        }
        var length = 2
        while length <= n {
            let angle = -2 * Double.pi / Double(length)
            for base in stride(from: 0, to: n, by: length) {
                for k in 0..<(length/2) {
                    let c = Float(cos(angle * Double(k))), s = Float(sin(angle * Double(k)))
                    let a = base+k, b = a+length/2
                    let tr = c*real[b] - s*imag[b], ti = s*real[b] + c*imag[b]
                    real[b] = real[a]-tr; imag[b] = imag[a]-ti
                    real[a] += tr; imag[a] += ti
                }
            }
            length *= 2
        }
        let bucket = n/binCount
        return (0..<binCount).map { bin in
            (0..<bucket).map { offset -> Float in
                let index = (bin*bucket+offset+n/2)%n
                return 10 * log10(max(1e-12, (real[index]*real[index]+imag[index]*imag[index])/Float(n*n)))
            }.max()!
        }
    }
}
