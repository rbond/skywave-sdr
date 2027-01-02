import SwiftUI
import AVFoundation

/// Only intercept secondary clicks. The Desk keeps its existing left-click tuning gesture.
struct SignalInspectionMenu: NSViewRepresentable {
    var inspect: (Double) -> Void
    final class Surface: NSView {
        var inspect: ((Double) -> Void)?
        private var position = 0.0
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard NSApp.currentEvent?.type == .rightMouseDown else { return nil }
            return super.hitTest(point)
        }
        override func rightMouseDown(with event: NSEvent) {
            guard bounds.width > 0 else { return }
            position = convert(event.locationInWindow, from: nil).x / bounds.width
            let menu = NSMenu()
            menu.addItem(withTitle: "Identify Signal Here", action: #selector(identify), keyEquivalent: "").target = self
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }
        @objc private func identify() { inspect?(position) }
    }
    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ nsView: Surface, context: Context) { nsView.inspect = inspect }
}

struct SignalObservation: Sendable {
    let id = UUID()
    let snapshot: RadioSnapshot
    let rows: [[Float]]
    let frequency: Double
    let frozen: Bool
    let device: UInt32
    let generation: Int?
    var capturedAt = Date()
    var receiverName = ""
    var antenna = ""
    var filter: Int?
    var recording: SignalRecordingInfo?
    var savedID: UUID?
    var live: Bool { recording == nil && !frozen && savedID == nil }
    var scheduleTime: Date? { if let recording { recording.recordedAt } else { capturedAt } }
    var frequencyLabel: String { frequency > 0 ? SignalReference.hz(frequency) : "Unknown RF" }
    var sourceLabel: String {
        if let recording { return recording.name }
        return [receiverName, antenna].filter { !$0.isEmpty }.joined(separator: " · ")
    }
    func matchingFrequency(_ measurement: SignalMeasurements) -> Double {
        // An SSB dial is a suppressed carrier. Its audio peaks are not tuning corrections.
        guard recording == nil, snapshot.mode.sideband == nil,
              let offset = measurement.centerOffset, abs(offset) <= (mode == "WFM" ? 50_000 : 5_000),
              let hz = UInt32(exactly: (frequency + offset).rounded()), snapshot.mode.dialIssue(at: hz) == nil
        else { return frequency }
        return Double(hz)
    }
    var dial: Double { Double(snapshot.tunedFrequency) }
    var offset: Double { frequency - dial }
    var mode: String {
        if let recording { return recording.mode }
        if snapshot.mode.sideband == .upper { return "USB" }
        if snapshot.mode.sideband == .lower { return "LSB" }
        if snapshot.mode.isAM { return "AM" }
        return snapshot.mode == .broadcastFM || snapshot.mode == .hdRadio ? "WFM" : "NFM"
    }
    var span: ClosedRange<Double> {
        switch mode {
        case "USB": return abs(offset) < 1 ? 200...3400 : -500...500
        case "LSB": return abs(offset) < 1 ? -3400 ... -200 : -500...500
        case "WFM": return -110000...110000
        default: return -12500...12500
        }
    }
    var normalized: ClosedRange<Double> {
        let low = 0.5 + (offset - Double(snapshot.tunerOffset)) / Double(snapshot.inputRate)
        let start = max(0, min(1, low + span.lowerBound / Double(snapshot.inputRate)))
        let end = max(start, min(1, low + span.upperBound / Double(snapshot.inputRate)))
        return start...end
    }
}

@MainActor final class SignalIDDesk: ObservableObject {
    static let shared = SignalIDDesk()
    @Published private(set) var observation: SignalObservation?
    @Published private(set) var measurements = SignalMeasurements()
    @Published private(set) var analyzing = false
    @Published private(set) var notice = ""
    @Published private(set) var clip: Data?
    @Published private(set) var loading = false
    @Published private(set) var finishing = false
    private var fileTask: Task<SignalRecording, Error>?
    private var stream: SignalAnalysisStream?
    private weak var radio: ReceiverRadio?
    private var run = UUID()
    private var monitor: Task<Void, Never>?

    func inspect(_ session: RadioSession, snapshot: RadioSnapshot, rows: [[Float]], frequency: Double, frozen: Bool,
                 capturedAt: Date = .now) {
        clear()
        let state = session.radio.songAudioState()
        observation = SignalObservation(snapshot: snapshot, rows: rows, frequency: frequency, frozen: frozen,
            device: session.selectedDevice, generation: state?.generation, capturedAt: capturedAt,
            receiverName: session.listeningReceiver?.name ?? "SDR",
            antenna: snapshot.receiverAntenna?.label ?? (session.listeningReceiver?.family == .sdrplay ? session.selectedAntenna.label : ""),
            filter: session.deskBandwidth(for: snapshot.mode) ?? snapshot.mode.defaultDeskBandwidth(at: snapshot.tunedFrequency))
        if frozen { notice = "Frozen history • Identify uses frequency only. Choose Use Current Dial for live analysis." }
    }

    func inspectDetection(_ session: RadioSession, signal: WaterfallSignal, measurements: SignalMeasurements, live: Bool, receiver: RadioDevice? = nil) {
        guard !analyzing, !loading, !finishing else { return }
        let current = session.radio.snapshot()
        let canAnalyze = live && !signal.ended && current.receiving && !current.replaying && !session.listeningBusy
            && current.tunedFrequency == signal.source.tunedFrequency && current.tuneEpoch == signal.source.tuneEpoch
            && current.inputRate == signal.source.inputRate && current.mode == signal.source.mode
        if let receiver, !canAnalyze {
            clear()
            observation = SignalObservation(snapshot: signal.source, rows: [], frequency: signal.observedHz, frozen: true,
                device: receiver.id, generation: nil, capturedAt: signal.last, receiverName: receiver.discoveryLabel,
                antenna: signal.source.receiverAntenna?.label ?? "")
        } else {
            inspect(session, snapshot: signal.source, rows: [], frequency: signal.observedHz, frozen: !canAnalyze,
                    capturedAt: signal.last)
        }
        if !canAnalyze { observation?.filter = nil }
        self.measurements = signal.centered(measurements)
        notice = "\(signal.kind) · Waterfall estimate · \(SignalReference.hz(signal.step)) per bin · " +
            (canAnalyze ? "Analyze for finer measurements." : "History only. No audio was captured.")
    }

    func useDial(_ session: RadioSession) {
        let snapshot = session.radio.snapshot()
        guard snapshot.receiving, !session.listeningBusy else {
            notice = "Start ordinary SDR listening in Receiver Desk first."
            return
        }
        let bins = snapshot.activitySpectrum.isEmpty ? snapshot.spectrum : snapshot.activitySpectrum
        inspect(session, snapshot: snapshot, rows: [bins], frequency: Double(snapshot.tunedFrequency), frozen: false)
    }

    private func valid(_ session: RadioSession, _ target: SignalObservation, _ source: ReceiverRadio) -> Bool {
        let state = source.snapshot()
        guard session.selectedDevice == target.device, (session.radio as? ReceiverRadio) === source,
              !session.listeningBusy, state.receiving, !state.replaying, target.live,
              state.tunedFrequency == target.snapshot.tunedFrequency, state.mode == target.snapshot.mode,
              let info = source.songAudioState(), !info.replaying, info.generation == target.generation,
              info.frequency == state.tunedFrequency, info.mode == state.mode else { return false }
        return true
    }

    func start(_ session: RadioSession) {
        guard let target = observation, let source = session.radio as? ReceiverRadio,
              let generation = target.generation, valid(session, target, source),
              target.snapshot.mode != .adsb, target.snapshot.mode != .ais,
              let analyzer = SignalAnalyzer(rate: Double(target.snapshot.inputRate),
                  targetOffset: target.offset - Double(target.snapshot.tunerOffset), span: target.span) else {
            notice = "Choose Use Current Dial on a live Receiver Desk audio channel. Replay and dedicated decoder streams are unavailable."
            return
        }
        detach()
        let token = run
        measurements = SignalMeasurements()
        observation?.capturedAt = .now
        observation?.filter = session.deskBandwidth(for: target.snapshot.mode)
            ?? target.snapshot.mode.defaultDeskBandwidth(at: target.snapshot.tunedFrequency)
        clip = nil
        notice = ""
        analyzing = true
        radio = source
        let feed = SignalAnalysisStream(analyzer: analyzer) { [weak self] report in
            Task { @MainActor in
                guard let self, self.run == token, self.analyzing else { return }
                self.measurements = report
            }
        }
        stream = feed
        source.observeSignalID(generation) { [weak feed] iq, pcm in feed?.receive(iq, pcm) }
        monitor = Task { [weak self, weak session] in
            var previous = 0.0, stalled = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled, let self, let session, run == token else { return }
                if !valid(session, target, source) {
                    clear()
                    notice = "The receiver changed. Choose Use Current Dial to inspect it."
                    return
                }
                stalled = measurements.seconds == previous ? stalled + 1 : 0
                previous = measurements.seconds
                if stalled >= 8 {
                    clear()
                    notice = "No live samples. Check the receiver and try again."
                    return
                }
                if previous >= 45 { finish(); return }
            }
        }
    }

    private func detach() {
        run = UUID()
        fileTask?.cancel()
        fileTask = nil
        loading = false
        finishing = false
        monitor?.cancel()
        monitor = nil
        if let generation = observation?.generation { radio?.observeSignalID(generation, receive: nil) }
        radio = nil
        stream = nil
        analyzing = false
    }

    func finish() {
        guard let feed = stream else { return }
        detach()
        let token = run
        finishing = true
        Task {
            defer { if run == token { finishing = false } }
            let (result, samples) = await feed.finish()
            guard run == token else { return }
            measurements = result
            if !samples.isEmpty, let target = observation, abs(target.offset) < 1 {
                let data = await Task.detached(priority: .utility) {
                    let pcm = samples.map { Int16(max(-1, min(1, $0.isFinite ? $0 : 0)) * 32767) }
                    return TransmissionArchive.wav(TransmissionAudio(samples: pcm, sampleRate: 48_000))
                }.value
                if run == token { clip = data }
            }
        }
    }

    func load(_ url: URL, info: SignalRecordingInfo, frequency: Double) async {
        guard !analyzing, !finishing else { return }
        detach()
        let token = run
        loading = true
        notice = ""
        let task = Task.detached(priority: .userInitiated) { try SignalRecording.read(url) }
        fileTask = task
        defer { if run == token { loading = false; fileTask = nil } }
        do {
            let result = try await task.value
            guard run == token else { return }
            observation = SignalObservation(snapshot: RadioSnapshot(), rows: [], frequency: frequency,
                frozen: false, device: 0, generation: nil, recording: info)
            measurements = result.measurements
            clip = result.clip
            notice = (result.limited ? "First 45 seconds • " : "") +
                (result.measurements.peakOffset == nil ? "No distinct audio peak detected." :
                    "Audio spectrum only • RF bandwidth and carrier cannot be recovered from decoded audio.")
        } catch {
            if run == token { notice = "Couldn’t open this recording. Try WAV, MP3, M4A, AIFF or FLAC. " + error.localizedDescription }
        }
    }

    func reopen(_ discovery: SignalDiscovery, media: SignalDiscoveryMedia) {
        clear()
        observation = discovery.observation
        measurements = discovery.measurements
        measurements.rows = media.rows
        clip = media.clip
        notice = "Saved discovery • Possible matches use the current library."
    }

    func clear() {
        detach()
        observation = nil
        measurements = SignalMeasurements()
        clip = nil
        notice = ""
    }
}

@MainActor final class SignalDecoderRoute: ObservableObject {
    static let shared = SignalDecoderRoute()
    struct Request: Identifiable {
        let id = UUID()
        let mode: FTDigitalMode
        let frequency: UInt32
    }
    @Published var request: Request?
}

extension SignalReference {
    // The generic AM article lists the limits of its coverage, not two stations.
    func shortwaveTarget(_ observation: SignalObservation?) -> Double? {
        guard name == "Amplitude Modulation (AM)", let observation,
              observation.snapshot.mode == .shortwaveAM,
              let hz = UInt32(exactly: observation.frequency.rounded()),
              ReceiverMode.shortwaveRange.contains(hz) else { return nil }
        return Double(hz)
    }

    var decoder: (title: String, window: String)? {
        if FTDigitalMode(rawValue: name) != nil { return ("Digital Modes", "ft-activity") }
        switch name {
        case "Automatic Packet Reporting System (APRS)": return ("Local APRS Map", "aprs-map")
        case "Automatic Identification System (AIS)": return ("Live Ship Map", "ais-map")
        case "Automatic Dependent Surveillance-Broadcast (ADS-B)": return ("Live Aircraft Map", "aircraft-map")
        case "Aircraft Communications Addressing and Reporting System (ACARS)": return ("ACARS Inbox", "acars-inbox")
        case "Radio Teletype (RTTY)": return ("Amateur RTTY", "rtty")
        case "Slow-Scan Television (SSTV)", "SSTV": return ("SSTV Decode", "sstv-decode")
        case "WEFAX": return ("Weather Fax", "weather-fax")
        case "SITOR-B": return ("NAVTEX Inbox", "navtex-inbox")
        case "D-STAR": return ("D-STAR Listening", "dstar-listening")
        default: return nil
        }
    }

    func receiverMode(_ hz: UInt32) -> ReceiverMode? {
        if name == "FM Broadcast Radio", (88_000_000...108_000_000).contains(hz) { return .broadcastFM }
        if modes.contains("AM"), (535_000...1_705_000).contains(hz) { return .broadcastAM }
        if modes.contains("AM"), ReceiverMode.shortwaveRange.contains(hz), !categories.contains("Amateur Radio") {
            return .shortwaveAM
        }
        if modes.contains("AM"), (118_000_000...137_000_000).contains(hz) { return .aviationAM }
        if modes.contains("NFM"), (162_400_000...162_550_000).contains(hz) { return .weather }
        guard categories.contains("Amateur Radio") || name == "Radio Teletype (RTTY)" else { return nil }
        if modes.contains("NFM"), (144_000_000...148_000_000).contains(hz) || (420_000_000...450_000_000).contains(hz) {
            return .amateurFM
        }
        guard let mode = [ReceiverMode.amateurUSB, .amateurLSB, .amateurAM].first(where: {
            modes.contains($0 == .amateurUSB ? "USB" : $0 == .amateurLSB ? "LSB" : "AM")
        }), WaterfallViewport(frequency: hz, offset: mode.tunerOffset, rate: mode.radioRate,
                             mode: mode, bins: 256, zoom: 1) != nil else { return nil }
        return mode
    }
}
