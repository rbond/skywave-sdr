import Combine
import Foundation

/// One decoder session shared by the Mac window and paired phones. Window/tab
/// visibility only changes observers; it never owns capture or decoder work.
@MainActor
final class DigitalReceptionService: ObservableObject {
    @Published private(set) var runID: UUID?
    @Published private(set) var messages: [FTDecode] = []
    @Published private(set) var status = "Choose a free receiver and start decoding."
    @Published private(set) var decoding = false
    private(set) var settings = FTDecodeSettings(mode: .ft8, period: 15, submode: "A", audioCenter: 1_500, tolerance: 500)
    private(set) var frequency: UInt32 = 14_074_000
    private(set) var receiver: RadioDevice?
    private(set) var spectrum: FTAudioSpectrum?
    private weak var session: RadioSession?
    private var owner: UUID?
    private var capture: WSPRCapture?
    private var continuity: FTStreamContinuity?
    private let audio = DigitalMonitorRelay()
    let training = DecoderTraining()
    private let decode: @Sendable (WSPRRecording, FTDecodeSettings, UInt32, URL) async -> Result<[FTDecode], Error>
    var running: Bool { runID != nil }
    var locallyStarted: Bool { running && owner == nil }

    init(session: RadioSession,
         decode: (@Sendable (WSPRRecording, FTDecodeSettings, UInt32, URL) async -> Result<[FTDecode], Error>)? = nil) {
        self.session = session
        self.decode = decode ?? { recording, settings, frequency, executable in
            await Self.decodeSlot(recording, settings, frequency, executable)
        }
    }

    nonisolated static func decodeSlot(_ recording: WSPRRecording, _ settings: FTDecodeSettings,
                                       _ frequency: UInt32, _ executable: URL) async -> Result<[FTDecode], Error> {
        if settings.mode == .wspr {
            do {
                let decoder = try WSPRDecoder(executable: executable)
                return await withCheckedContinuation { continuation in
                    decoder.submit(recording, frequency: frequency, source: .live) { result in
                        continuation.resume(returning: result.map { $0.map { FTDecode.fromWSPR($0, dial: frequency) } })
                    }
                }
            } catch { return .failure(error) }
        }
        return await Task.detached(priority: .utility) {
            Result {
                return try FTDecoder(executable: executable).decode(recording, settings: settings, frequency: frequency)
            }
        }.value
    }

    func setAudioMonitor(_ callback: (@Sendable ([Float]) -> Void)?, reset: (@Sendable () -> Void)? = nil) { audio.set(callback, reset: reset) }

    func start(settings: FTDecodeSettings, frequency: UInt32, receiverID: UInt32?, antenna: ReceiverAntenna,
               executable: URL, owner: UUID? = nil) throws {
        guard let session else { throw RadioError.message("Receiver service is unavailable.") }
        guard !running, !session.receiverActivities.contains(.ftDigital) else {
            throw RadioError.message("Digital Modes is already running. Stop its current session before changing receiver or band.")
        }
        guard !KenwoodUseMonitor.shared.uses.contains(where: { $0.owner == .digitalModes }) else {
            throw RadioError.message("Digital Modes is using the Kenwood. Stop that session on the Mac first.")
        }
        guard let device = session.receiverForDigitalReception(.ftDigital, frequency: frequency, mode: .amateurUSB,
                  requestedID: receiverID, antenna: antenna) else { throw RadioError.message("Choose a free, compatible receiver.") }
        // A remote start never opts the Mac into training, even if a previous
        // local session used it. Bind the receiver profile before the first slot.
        let source = owner == nil && training.enabled ? DecoderTrainingSource.live(device, in: session) : nil
        let run = UUID(), continuity = FTStreamContinuity(), spectrum = FTAudioSpectrum()
        let capture = WSPRCapture(slotSeconds: settings.period,
            captureSeconds: settings.mode == .wspr ? Double(WSPRRecording.captureSeconds) : settings.period,
            clockTolerance: 0.25) { [weak self, weak session] recording in
                let generation = continuity.current
                Task { @MainActor in
                    guard let self, let session, self.runID == run, continuity.contains(generation), !self.decoding,
                          session.ftReceptionPhase == .receiving else { return }
                    self.decoding = true
                    let result = await self.decode(recording, settings, frequency, executable)
                    guard self.runID == run else { return }
                    self.decoding = false
                    guard continuity.contains(generation) else { return }
                    switch result {
                    case .success(let decoded):
                        if let source {
                            self.training.receive(recording, decoded: decoded, mode: settings.mode, dial: frequency,
                                source: source, store: session.discoveryFleet.journal.training)
                        }
                        var seen = Set<String>()
                        self.messages = Array((decoded + self.messages).filter { seen.insert($0.id).inserted }.prefix(500))
                        self.status = "\(decoded.count) decoded in the last \(settings.period.formatted())-second slot."
                    case .failure(let error):
                        self.status = error.localizedDescription
                        SkywaveLog.failure(.decoder, "Digital Modes decoding failed.", error)
                        self.stop(preservingStatus: true)
                    }
                }
            }
        guard session.startFTListening(frequency: frequency, receiverID: device.id, antenna: antenna,
            onAudioReset: { [audio] in continuity.reset(); capture.reset(); spectrum?.reset(); audio.reset() },
            onAudio: { [audio] samples, time in
                capture.append(samples, endingAt: time); spectrum?.append(samples, endingAt: time); audio.append(samples)
            }) else { throw RadioError.message(session.ftReceiverStatus) }
        self.settings = settings; self.frequency = frequency; self.receiver = device; self.owner = owner
        self.capture = capture; self.continuity = continuity; self.spectrum = spectrum
        messages = []; decoding = false
        status = "Waiting for a complete \(settings.period.formatted())-second UTC slot."
        runID = run
    }

    func stop(preservingStatus: Bool = false) {
        guard running else { return }
        receiverStopped(preservingStatus: preservingStatus)
        session?.stopFTListening()
    }

    func receiverStopped(preservingStatus: Bool = false) {
        guard running else { return }
        runID = nil; continuity?.reset(); continuity = nil; capture = nil; spectrum = nil
        audio.set(nil); decoding = false; owner = nil
        if !preservingStatus { status = "Digital reception stopped." }
    }

    func forget(_ peer: UUID) { if owner == peer { stop() } }
    func canControl(_ peer: UUID) -> Bool { !running || owner == peer }

    func remoteReceivers() -> [RemoteDigitalReceiver] {
        guard let session else { return [] }
        return session.receiverDevices.prefix(40).map { device in
            let active = running && receiver?.identity == device.identity
            let busy: String?
            if active { busy = "Digital Modes is receiving on this SDR." }
            else if session.phoneOwns(device) { busy = "In use by iPhone Radio." }
            else if let reservation = session.externalReceiverReservations.first(where: { $0.device.physicalIdentity == device.physicalIdentity }) {
                busy = reservation.independentMonitor ? "In use by Background Monitoring on the Mac." : "In use by a Mac decoder."
            }
            else if session.receiverActivities.contains(where: { session.assignedReceiver(for: $0)?.identity == device.identity }) { busy = "In use by a decoder or scan." }
            else if session.deskOwnsPlayback(device) || session.listeningReceiver?.identity == device.identity && session.radio.snapshot().running { busy = "Playing audio on the Mac. Stop Mac playback first." }
            else { busy = nil }
            let range = device.family == .sdrplay && session.selectedAntenna == .highZ ? 1_000...30_000_000 : device.family.frequencyRange
            return RemoteDigitalReceiver(id: IPhoneReceiverRouter.key(device), name: String(device.name.prefix(80)),
                available: busy == nil, detail: busy ?? "Available", minimum: range.lowerBound, maximum: range.upperBound)
        }
    }

    func startRemote(_ request: RemoteDigitalRequest, owner: UUID) throws {
        guard request.valid, let session, let mode = FTDigitalMode(rawValue: request.mode.rawValue) else {
            throw RadioError.message("Choose a supported digital mode and band.")
        }
        guard !running else { throw RadioError.message("Digital Modes is already running. Stop it before changing band.") }
        let choices = remoteReceivers()
        let device = session.receiverDevices.first { device in
            (request.receiverID == nil || request.receiverID == IPhoneReceiverRouter.key(device))
            && choices.contains { $0.id == IPhoneReceiverRouter.key(device) && $0.available }
            && session.receiverForDigitalReception(.ftDigital, frequency: request.frequency, mode: .amateurUSB,
                requestedID: device.id, antenna: session.selectedAntenna) != nil
        }
        guard let device else { throw RadioError.message("No free receiver can receive this band. Stop its Radio, Mac audio, or decoder session first.") }
        guard let executable = Self.executable(mode: mode) else { throw RadioError.message("Configure the WSJT-X \(mode == .wspr ? "wsprd" : "jt9") decoder in Digital Modes on the Mac first.") }
        try start(settings: FTDecodeSettings(mode: mode, period: mode.defaultPeriod, submode: "A", audioCenter: 1_500, tolerance: mode.defaultTolerance),
            frequency: request.frequency, receiverID: device.id, antenna: session.selectedAntenna, executable: executable, owner: owner)
    }

    static func executable(mode: FTDigitalMode) -> URL? {
        let path = UserDefaults.standard.string(forKey: mode == .wspr ? "WSPRDecoderPath" : "FTDecoderPath") ?? ""
        if mode == .wspr { return WSPRDecoder.executable(at: URL(fileURLWithPath: path)) ?? WSPRDecoder.findInstalled() }
        return FTDecoder.executable(at: URL(fileURLWithPath: path)) ?? FTDecoder.findInstalled()
    }

    func remoteState(for peer: UUID) -> RemoteDigitalState {
        let snapshot = session?.snapshot(for: .ftDigital)
        let receiving = running && session?.ftReceptionPhase == .receiving && snapshot?.receiving == true
        let detail = running && !receiving ? session?.ftReceiverStatus ?? status : status
        return RemoteDigitalState(sessionID: runID, running: running, receiving: receiving, decoding: decoding,
            canControl: canControl(peer), mode: settings.mode.rawValue, frequency: frequency,
            receiverID: receiver.map(IPhoneReceiverRouter.key), receiver: receiver?.name ?? "Choose a receiver", detail: String(detail.prefix(512)),
            availableModes: RemoteDigitalMode.allCases.filter { Self.executable(mode: FTDigitalMode(rawValue: $0.rawValue)!) != nil },
            receivers: remoteReceivers(), decodes: messages.prefix(200).map { decode in
                let grid = decode.locator.flatMap(WSPRGrid.init)
                return RemoteDigitalDecode(id: String(decode.id.prefix(256)), time: decode.time, mode: decode.mode.rawValue,
                    frequency: decode.frequency, snr: decode.snr, audioOffset: decode.audioOffset, timingOffset: decode.timingOffset,
                    message: String(decode.message.prefix(160)), station: decode.station, grid: decode.locator,
                    latitude: grid?.latitude, longitude: grid?.longitude)
            })
    }

    func remoteSpectrum() -> RemoteDigitalSpectrum? {
        guard let runID, session?.ftReceptionPhase == .receiving, let frame = spectrum?.latest else { return nil }
        return RemoteDigitalSpectrum(sessionID: runID, end: frame.end,
            levels: Data(frame.levels.map { UInt8(max(0, min(255, (($0.isFinite ? $0 : -128) + 128) * 2))) }),
            waterfall: Data(frame.waterfall))
    }
}

private final class DigitalMonitorRelay: @unchecked Sendable {
    private let lock = NSLock()
    private var callback: (@Sendable ([Float]) -> Void)?
    private var resetCallback: (@Sendable () -> Void)?
    func set(_ value: (@Sendable ([Float]) -> Void)?, reset: (@Sendable () -> Void)? = nil) {
        lock.withLock { callback = value; resetCallback = reset }
    }
    func reset() { lock.withLock { resetCallback }?() }
    func append(_ samples: [Float]) { lock.withLock { callback }?(samples) }
}
