import Combine
import Foundation

enum DigitalReceiverSource: String, CaseIterable, Identifiable {
    case sdr = "SDR receiver", kenwood = "Kenwood USB audio"
    var id: Self { self }
}

enum KenwoodDigitalOwner: String {
    case digitalModes, wspr
    var title: String { self == .digitalModes ? "Digital Modes" : "WSPR reception" }
    var windowID: String { self == .digitalModes ? "ft-activity" : "wspr" }
    var openLabel: String { self == .digitalModes ? "Open Digital Modes" : "Open WSPR Map" }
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
    var phase: String { stopping ? "Stopping" : receiving ? "Receiving" : "Starting" }
    var title: String { "\(owner.title) · TH-D74 · \(mode)" }
}

/// Reuses the owning session's FFT. Observers never open USB or alter decoder audio.
@MainActor final class KenwoodDigitalSignal: ObservableObject {
    @Published private(set) var activityID: UUID?
    @Published private(set) var audio = KenwoodDeskAudioState()
    private(set) var audioID = ""
    func update(id: UUID, audioID: String, audio: KenwoodDeskAudioState) {
        guard activityID != id || self.audio.frames != audio.frames else { return }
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
    init(receive: @escaping @Sendable ([Float], Date) -> Void) { self.receive = receive }
    func append(_ mono: [Float], endingAt time: Date) {
        lock.lock(); defer { lock.unlock() }
        guard enabled, !mono.isEmpty else { return }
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
    private let model: KenwoodDeskModel
    private var job: Task<Void, Never>?
    private var bridge: KenwoodDigitalAudioBridge?
    private var stopping = false
    private var failure: String?
    init(model: KenwoodDeskModel? = nil) { self.model = model ?? KenwoodDeskModel(monitorAudio: false) }
    static func supports(_ frequency: UInt32) -> Bool { (100_000...524_000_000).contains(frequency) }

    func start(session: RadioSession, owner: KenwoodDigitalOwner, mode: String, frequency requested: UInt32,
               portID: String, audioID: String, receive: @escaping @Sendable ([Float], Date) -> Void) {
        guard !active else { return }
        guard Self.supports(requested) else { status = "The TH-D74 can receive between 0.100 and 524 MHz. Choose a supported dial frequency."; return }
        let id = UUID()
        self.portID = portID; self.audioID = audioID
        active = true; receiving = false; stopping = false; failure = nil; frequency = nil
        status = "Starting Kenwood Band B USB for \(mode)…"
        let bridge = KenwoodDigitalAudioBridge(receive: receive); self.bridge = bridge
        session.updateKenwoodDigitalActivity(.init(id: id, owner: owner, mode: mode, portID: portID,
                                                  receiving: false, stopping: false, frequency: nil, status: status))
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
                                  useOwner: owner == .wspr ? .wspr : .digitalModes) { samples, time in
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
                if let state = model.receiverState {
                    if state.frequency != requested || state.mode != KenwoodReceiveMode.usb.rawValue || state.memoryMode != 0 {
                        failure = "The Kenwood tuning changed. Reception stopped to avoid labeling decodes with the wrong frequency."
                        stop()
                    } else { frequency = state.frequency }
                }
                if model.listening {
                    if openedAt == nil { openedAt = .now }
                    if model.audioState.frames > lastFrames {
                        lastFrames = model.audioState.frames; lastAudio = .now
                    }
                    let reference = lastAudio ?? openedAt!
                    if !stopping, reference.duration(to: .now) > .seconds(lastAudio == nil ? 5 : 3) {
                        failure = "Kenwood USB audio stopped delivering samples. Check the USB connection and start again."
                        stop()
                    }
                }
                receiving = !stopping && frequency != nil && lastAudio != nil
                status = failure ?? (stopping ? "Stopping Kenwood audio and restoring the radio…"
                    : receiving ? "Receiving \(mode) · Band B USB · 48 kHz Kenwood audio" : model.status)
                session.updateKenwoodDigitalActivity(.init(id: id, owner: owner, mode: mode, portID: portID,
                                                          receiving: receiving, stopping: stopping, frequency: frequency, status: status))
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
