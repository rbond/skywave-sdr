import AppKit
import Combine
import Foundation

@MainActor final class RadtelCableAudio: ObservableObject {
    let radioID: UUID
    let hub: FerriteRadioHub
    @Published private(set) var active = false
    @Published private(set) var stopping = false
    @Published private(set) var starting = false
    @Published private(set) var problem = false
    @Published private(set) var status = "Open this radio's USB Link in Receiver Setup, then Start Audio."
    @Published private(set) var source: RadtelAudioSource?
    @Published private(set) var spectrum: [Float] = []
    @Published private(set) var rows: [[Float]] = []
    private(set) var blocks = 0
    private(set) var missingSequences = 0
    private(set) var rejectedSequences = 0
    @Published private(set) var level: Float = -120
    @Published private(set) var recording = false
    @Published private(set) var saving = false
    @Published private(set) var savedFolder: URL?
    @Published private(set) var recordingStatus: String?
    @Published var volume = 0.25 { didSet { playback?.setPlaybackVolume(muted ? 0 : Float(volume)) } }
    @Published var muted = false { didSet { playback?.setPlaybackVolume(muted ? 0 : Float(volume)) } }
    let playbackEqualizer = PlaybackEqualizer()
    private(set) var lastFrameAt: Date?
    private(set) var sampleFrames = 0
    private var lastAudioAt: Date?
    private(set) var link: FerriteRadioSession?
    private var token = UUID()
    private var startTask: Task<Void,Never>?
    private var stopTask: Task<Void,Never>?
    private var saveTask: Task<Void,Never>?
    private var timer: Task<Void,Never>?
    private var phaseObserver: AnyCancellable?
    private var stateObserver: AnyCancellable?
    private var playback: RadioAudio?
    private var capture: RadtelAudioRecording?
    private var latestState: FerriteLiveState?
    private var previousSequence: UInt16?
    private var previousTime: ContinuousClock.Instant?
    private var previousSourceKey: String?
    private var sampleWindow: [Float] = []
    private var nextFFT = ContinuousClock.now
    private var nextPublish = ContinuousClock.now
    private var beganAt = ContinuousClock.now
    private let monitor: Bool
    private let recordingRoot: URL
    var recordingsFolder: URL { recordingRoot }

    init(radioID: UUID, hub: FerriteRadioHub, monitor: Bool = true, recordingRoot: URL? = nil) {
        self.radioID = radioID; self.hub = hub; self.monitor = monitor
        self.recordingRoot = recordingRoot ?? URL.applicationSupportDirectory.appendingPathComponent("Skywave SDR/Radtel Recordings/\(radioID.uuidString)", isDirectory: true)
    }
    var usbLink: FerriteRadioSession? {
        hub.sessions.values.first { $0.endpoint.kind == .usbSerial && $0.phase == .live && hub.radio(for: $0.endpoint.id)?.id == radioID }
    }
    var blocker: String? {
        guard let usbLink else { return "Cable audio needs this radio's USB Link. Keep KISS off Cable and select Cable Port → Link, then connect in Receiver Setup." }
        guard usbLink.hello?.supportsCableAudio == true else { return "This USB Link does not advertise Ferrite cable audio." }
        guard usbLink.cableAudioOwner == nil else { return "This USB Link already has a cable-audio owner." }
        guard usbLink.state?.isFresh() == true, !usbLink.operationBusy else { return "Wait for the USB Link's current operation and live state." }
        return nil
    }
    func start() {
        guard !active, !saving else { return }
        if let blocker { status = blocker; problem = true; return }
        guard let link = usbLink else { return }
        self.link = link; token = UUID(); active = true; starting = true; stopping = false; problem = false
        blocks = 0; missingSequences = 0; rejectedSequences = 0; sampleFrames = 0; lastFrameAt = nil; lastAudioAt = nil
        previousSequence = nil; previousTime = nil; previousSourceKey = nil; latestState = link.state
        clearSignal(); status = "Negotiating USB cable audio…"; beganAt = .now
        publishActivity()
        let owner = token
        phaseObserver = link.$phase.sink { [weak self] phase in
            guard phase != .live else { return }
            self?.stop(reason: "USB Link ended. Reconnect it in Receiver Setup before starting audio again.", failure: true)
        }
        stateObserver = link.$state.sink { [weak self] value in self?.observed(value) }
        startTask = Task { [weak self, weak link] in
            guard let self, let link else { return }
            guard !self.stopping else { self.starting = false; return }
            do {
                try await link.startCableAudio(owner: owner) { [weak self] block in self?.receive(block) }
                guard !self.stopping else { self.starting = false; return }
                if self.monitor {
                    let audio = RadioAudio(sampleRate: 12_000, prebufferSeconds: 0.2, capacitySeconds: 1,
                                           equalizer: self.playbackEqualizer.controls)
                    audio.setPlaybackVolume(self.muted ? 0 : Float(self.volume)); try audio.start(); self.playback = audio
                }
                self.starting = false; self.status = "USB audio enabled · waiting for receive audio."
                SkywaveLog.event(.receiver, "Radtel USB cable receive audio started (12 kHz mono).")
                self.timer = Task { [weak self] in
                    while !Task.isCancelled {
                        do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                        self?.tick()
                    }
                }
            } catch {
                self.starting = false
                self.stop(reason: "Cable audio could not start or its negotiated USB Link failed. Check Receiver Setup and start again.", failure: true)
            }
        }
    }
    func stop(reason: String = "Cable audio stopped. USB Link returned to its normal rate; radio tuning was left as applied.", failure: Bool = false) {
        guard active, !stopping else { return }
        stopping = true; problem = problem || failure
        timer?.cancel(); timer = nil; playback?.stop(); playback = nil
        clearSignal(); capture?.boundary("Audio stopped")
        publishActivity()
        let link = self.link, owner = token
        stopTask = Task { [weak self] in
            guard let self else { return }
            await self.startTask?.value
            var restored = true
            if let link, link.phase == .live, link.cableAudioOwner == owner {
                do { try await link.stopCableAudio(owner: owner) }
                catch { restored = false }
            }
            await self.finishRecording()
            self.phaseObserver = nil; self.stateObserver = nil
            if let link { self.hub.setAudioActivity(nil, endpointID: link.endpoint.id, ownerID: owner) }
            self.startTask = nil; self.link = nil; self.active = false; self.stopping = false; self.starting = false
            self.problem = self.problem || !restored
            self.status = restored ? reason : "Audio stopped, but USB rate restoration was not verified. Reconnect USB Link before another session."
            self.clearSignal(); self.stopTask = nil
            SkywaveLog.event(.receiver, "Radtel USB cable audio stopped; recording finalized.")
        }
    }
    func stopAndWait() async { stop(); await stopTask?.value; await saveTask?.value }

    private func observed(_ value: FerriteLiveState?) {
        latestState = value
        guard active, let source, let slot = source.slot, let value else { return }
        let next = context(slot: slot, label: source.label, state: value)
        if next.key != source.key {
            capture?.boundary("Last-read radio tuning changed"); clearSignal(); self.source = nil; previousSourceKey = nil
        }
    }
    private func context(slot: Int?, label: String, state: FerriteLiveState?) -> RadtelAudioSource {
        let live = state.flatMap { $0.isFresh() ? $0 : nil }
        let value = slot.flatMap { live?.slots[$0] }
        return .init(slot: slot, label: label, frequencyHz: value?.frequencyHz,
                     mode: value?.modeLabel, stateReadAt: value == nil ? nil : live?.readAt)
    }
    func receive(_ block: FerriteAudioBlock) {
        guard active, !stopping, link?.cableAudioActive == true else { return }
        let now = ContinuousClock.now
        var discontinuity = false
        if let sequence = previousSequence {
            let delta = block.sequence &- sequence
            guard delta != 0, delta < 32768 else { rejectedSequences += 1; return }
            if delta > 1 { missingSequences += Int(delta - 1); discontinuity = true }
        }
        if let previousTime, previousTime.duration(to: now) > .milliseconds(500) { discontinuity = true }
        previousSequence = block.sequence; previousTime = now; lastFrameAt = .now
        let next = block.quiet ? nil : context(slot: block.slot, label: block.sourceLabel, state: latestState)
        if discontinuity || next?.key != previousSourceKey {
            capture?.boundary(discontinuity ? "Missing sequence or host timing gap" : block.quiet ? "Squelch closed" : "Audio source changed")
            clearSignal(); previousSourceKey = next?.key
        }
        if source != next { source = next }
        guard !block.quiet, let next else {
            status = "USB audio connected · squelch closed."
            return
        }
        let samples = block.samples
        sampleFrames += samples.count; blocks += 1
        lastAudioAt = .now
        var stereo: [Float] = []; stereo.reserveCapacity(samples.count*2)
        for sample in samples { stereo.append(sample); stereo.append(sample) }
        playback?.write(stereo, volume: 1)
        if let capture, !capture.append(samples, source: next, at: .now) { stopRecording() }
        sampleWindow.append(contentsOf: samples)
        if sampleWindow.count > 4096 { sampleWindow.removeFirst(sampleWindow.count-4096) }
        if sampleWindow.count >= 2048, now >= nextFFT {
            let bins = KenwoodDeskAudio.spectrum(Array(sampleWindow.suffix(2048)))
            spectrum = bins; rows.insert(bins, at: 0)
            if rows.count > 100 { rows.removeLast(rows.count-100) }
            nextFFT = now.advanced(by: .milliseconds(100))
        }
        if now >= nextPublish {
            level = 20 * log10f(max(0.000001,sqrt(samples.reduce(Float(0)) { $0+$1*$1 }/Float(samples.count))))
            status = "Receiving \(next.label) · USB cable audio · 12 kHz mono"
            nextPublish = now.advanced(by: .milliseconds(200))
            publishActivity()
        }
    }
    func tick() {
        guard active, !starting, !stopping else { return }
        let elapsed = previousTime?.duration(to: .now) ?? beganAt.duration(to: .now)
        if elapsed > .seconds(2) {
            if source != nil { capture?.boundary("Audio stream interrupted"); clearSignal(); source = nil; previousSourceKey = nil }
            status = "USB Link open · waiting for audio or squelch keep-alives."
        }
        if elapsed > .seconds(8) { stop(reason: "No audio or keep-alive arrived for eight seconds. Check the USB connection and start again.", failure: true) }
        if capture?.failed == true { stopRecording() }
        publishActivity()
    }
    private func publishActivity() {
        guard let link, active else { return }
        hub.setAudioActivity(.init(ownerID: token, sampleFrames: sampleFrames, missingSequences: missingSequences,
            lastAudioAt: lastAudioAt, recording: recording, stopping: stopping), endpointID: link.endpoint.id, ownerID: token)
    }
    private func clearSignal() {
        source = nil; sampleWindow.removeAll(keepingCapacity: true); spectrum = []; rows = []; level = -120; playback?.flush()
    }
    func startRecording() {
        guard active, !starting, !stopping, !recording, !saving else { return }
        do {
            let name = ISO8601DateFormatter().string(from: .now).replacingOccurrences(of: ":", with: "-") + "-" + UUID().uuidString.prefix(8)
            capture = try RadtelAudioRecording(folder: recordingRoot.appendingPathComponent(name, isDirectory: true))
            recording = true; savedFolder = nil; recordingStatus = "Recording received audio · new WAV part at each source change, detected gap or quiet period."
        } catch { recordingStatus = "Could not create the recording folder. Audio listening continues." }
    }
    func stopRecording() {
        guard let capture, !saving else { return }
        self.capture = nil; recording = false; saving = true
        saveTask = Task { [weak self] in
            do {
                let (folder, warning) = try await capture.finish()
                self?.savedFolder = folder; self?.recordingStatus = warning ?? "Saved WAV parts and the recording manifest."
            } catch { self?.recordingStatus = "Could not finish the recording manifest. Existing WAV parts remain in the recording folder." }
            self?.saving = false
        }
    }
    private func finishRecording() async { stopRecording(); await saveTask?.value; saveTask = nil }
}

@MainActor final class RadtelAudioManager: ObservableObject {
    static let shared = RadtelAudioManager()
    let hub: FerriteRadioHub
    @Published private(set) var receivers: [UUID:RadtelCableAudio] = [:]
    private var observers: [UUID:AnyCancellable] = [:]
    init(hub: FerriteRadioHub? = nil) { self.hub = hub ?? .shared }
    var activeReceivers: [RadtelCableAudio] { receivers.values.filter { $0.active || $0.saving }.sorted { $0.radioID.uuidString < $1.radioID.uuidString } }
    func receiver(for id: UUID) -> RadtelCableAudio {
        if let existing = receivers[id] { return existing }
        let model = RadtelCableAudio(radioID: id, hub: hub)
        receivers[id] = model
        observers[id] = model.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        return model
    }
    func stopAll() { for model in receivers.values { model.stop() } }
    func closeForTermination() async -> Bool {
        stopAll()
        let until = ContinuousClock.now.advanced(by: .seconds(12))
        while !activeReceivers.isEmpty, ContinuousClock.now < until { try? await Task.sleep(for: .milliseconds(25)) }
        return activeReceivers.isEmpty
    }
}
