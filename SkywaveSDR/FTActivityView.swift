import AppKit
import Combine
import MapKit
import SwiftUI

@MainActor
struct FTActivityView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    @ObservedObject private var digital: DigitalReceptionService
    @AppStorage("FTDecoderPath") private var decoderPath = ""
    @AppStorage("WSPRDecoderPath") private var wsprDecoderPath = ""
    @AppStorage("WSPRReceiverGrid") private var receiverGrid = ""
    @AppStorage("FTSpectrumRange") private var spectrumRange = SpectrumLevelRange.automatic
    @AppStorage("FTSpectrumSmoothing") private var spectrumSmoothing = SpectrumSmoothing.raw
    @AppStorage("FTMonitorAudio") private var monitorAudio = false
    @AppStorage("FTMonitorVolume") private var monitorVolume = 0.25
    @State private var receiverChoice = ServiceReceiverChoice()
    @AppStorage("FTReceiverSource") private var inputSource = DigitalReceiverSource.sdr
    @AppStorage("KenwoodDigitalPort") private var kenwoodPortID = ""
    @AppStorage("KenwoodDigitalAudio") private var kenwoodAudioID = ""
    @StateObject private var kenwoodInput = KenwoodDigitalInput()
    @State private var antenna = ReceiverAntenna.a
    @State private var mode = FTDigitalMode.ft8
    @ObservedObject private var signalRoute = SignalDecoderRoute.shared
    @State private var suggestedDial: UInt32?
    @State private var preset = FTDigitalMode.ft8.defaultFrequency
    @State private var customFrequency = ""
    @State private var period = FTDigitalMode.ft8.defaultPeriod
    @State private var submode = "A"
    @State private var audioCenter = 1_500
    @State private var tolerance = 500
    @State private var executable: URL?
    @State private var wsprExecutable: URL?
    @State private var liveRun: UUID?
    @State private var localDecoding = false
    @State private var localStatus: String?
    @State private var localMessages: [FTDecode] = []
    @State private var camera = MapCameraPosition.automatic
    @State private var selection: String?
    @State private var wideGraphExpanded = true
    // Only graph subviews observe its frequent updates, not the controls/map/decode list.
    @State private var graph: FTActivityGraphModel
    @State private var audioMonitor: FTAudioMonitor?
    @State private var audioError: String?
    private static let utcClock = WSPRSpot.utcFormatter("HH:mm:ss 'UTC'")

    init(session: RadioSession, initialDecodes: [FTDecode] = [], graph: FTActivityGraphModel? = nil) {
        self.session = session
        self._digital = ObservedObject(wrappedValue: session.digitalReception)
        self._localMessages = State(initialValue: initialDecodes)
        self._graph = State(initialValue: graph ?? FTActivityGraphModel())
    }

    private var messages: [FTDecode] {
        get { usesKenwood || (!digital.running && digital.messages.isEmpty) ? localMessages : digital.messages }
        nonmutating set { localMessages = newValue }
    }
    private var status: String? {
        get { usesKenwood ? localStatus : localStatus ?? digital.status }
        nonmutating set { localStatus = newValue }
    }
    private var decoding: Bool {
        get { usesKenwood ? localDecoding : digital.decoding }
        nonmutating set { localDecoding = newValue }
    }

    private var frequency: UInt32? {
        if preset != 0 { return preset }
        guard let mhz = Double(customFrequency.trimmingCharacters(in: .whitespaces)),
              (0.001...2_000).contains(mhz) else { return nil }
        return UInt32((mhz * 1_000_000).rounded())
    }

    private var currentExecutable: URL? {
        mode == .wspr ? wsprExecutable : executable
    }
    private var usesKenwood: Bool { inputSource == .kenwood }
    private var canStart: Bool {
        usesKenwood ? frequency.map(KenwoodDigitalInput.supports) == true && !kenwoodPortID.isEmpty && !kenwoodAudioID.isEmpty && kenwoodInput.startBlocker(portID: kenwoodPortID) == nil : device != nil
    }
    private var listening: Bool { usesKenwood ? kenwoodInput.active : digital.running }
    private var assignedReceiver: RadioDevice? { session.assignedReceiver(for: .ftDigital) }
    private var device: RadioDevice? {
        guard !usesKenwood, let frequency else { return nil }
        return session.receiverForDigitalReception(.ftDigital, frequency: frequency, mode: .amateurUSB,
                                                  requestedID: receiverChoice.requestedID, antenna: antenna)
    }

    private var monitorEqualizer: PlaybackEqualizer? {
        if usesKenwood { return kenwoodInput.playbackEqualizer }
        return (assignedReceiver ?? device).map { session.playbackEqualizer(for: $0) }
    }

    private var showsAntennaPicker: Bool {
        guard !usesKenwood else { return false }
        return receiverChoice.showsSDRplayInput(in: session, assigned: assignedReceiver,
                                                candidate: device, allowUnresolvedAuto: true)
    }

    private var markers: [FTActivityMapMarker] {
        var seen = Set<String>()
        return messages.compactMap { spot in
            guard let station = spot.station, let locator = spot.locator,
                  seen.insert("\(station)|\(locator)").inserted, let grid = WSPRGrid(locator) else { return nil }
            return FTActivityMapMarker(id: spot.id, station: station, latitude: grid.latitude,
                                       longitude: grid.longitude, mode: spot.mode)
        }
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView(.vertical) {
                content
                    .frame(minHeight: geometry.size.height, alignment: .top)
            }
        }
        .frame(minWidth: 830, minHeight: wideGraphExpanded ? 690 : 540)
        .onAppear {
            antenna = session.selectedAntenna
            if !decoderPath.isEmpty { executable = FTDecoder.executable(at: URL(fileURLWithPath: decoderPath)) }
            if executable == nil { executable = FTDecoder.findInstalled() }
            updateWSPRExecutable()
            syncDigitalSession()
        }
        .onChange(of: signalRoute.request?.id, initial: true) { _, _ in
            guard let request = signalRoute.request else { return }
            signalRoute.request = nil
            guard !listening, !decoding, !digital.running, !usesKenwood else { return }
            let dial = request.mode.presets.contains { $0.frequency == request.frequency } ? request.frequency : 0
            customFrequency = String(format: "%.6f", Double(request.frequency) / 1_000_000)
            if mode == request.mode { preset = dial }
            else { suggestedDial = dial; mode = request.mode }
        }
        .onChange(of: wsprDecoderPath) { _, _ in updateWSPRExecutable() }
        .onChange(of: monitorAudio) { _, _ in updateAudioMonitor() }
        .onChange(of: monitorVolume) { _, value in audioMonitor?.setVolume(Float(value)) }
        .onChange(of: mode) { oldMode, mode in
            if !usesKenwood && digital.running { return }
            let oldBand = oldMode.presets.first { $0.frequency == preset }?.band
            preset = suggestedDial ?? mode.presets.first { $0.band == oldBand }?.frequency ?? mode.defaultFrequency
            suggestedDial = nil
            period = mode.defaultPeriod
            submode = "A"
            audioCenter = 1_500
            tolerance = mode.defaultTolerance
            status = nil
            resetGraph()
        }
        .onChange(of: frequency) { _, _ in resetGraph() }
        .onChange(of: inputSource) { _, _ in resetGraph(); status = nil }
        .onChange(of: session.ftReceptionPhase) { _, phase in
            guard !usesKenwood else { return }
            graph.paused = phase != .receiving
            if phase != .receiving { status = nil }
        }
        .onChange(of: listening) { _, listening in
            if !listening {
                liveRun = nil
                graph.input = nil
                graph.reset()
                stopAudioMonitoring()
            }
        }
        .onChange(of: digital.runID) { _, _ in syncDigitalSession() }
        .onDisappear {
            if usesKenwood { stop() }
            else { digital.setAudioMonitor(nil); stopAudioMonitoring(); graph.input = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in stop() }
        .studioToolWindow()
    }

    private var slotDescription: String {
        let slot = "\(mode.rawValue) · \(period.formatted()) s UTC slots"
        guard let frequency else { return slot }
        return slot + String(format: " · %.6f MHz USB", Double(frequency) / 1_000_000)
    }

    private var receiving: Bool {
        usesKenwood ? kenwoodInput.receiving : session.ftReceptionPhase == .receiving
    }

    private var receptionLabel: String {
        if decoding { return "Decoding" }
        if usesKenwood { return receiving ? "Receiving" : listening ? "Starting" : "Idle" }
        if session.ftReceptionPhase == .idle {
            if currentExecutable == nil { return "Decoder needed" }
            if !canStart { return "Idle" }
        }
        return session.ftReceptionPhase.label
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: studio ? 8 : 12) {
            HStack {
                if studio {
                    StudioMapTitle(title: "Digital Modes Activity Map", symbol: "globe.americas.fill",
                                   subtitle: slotDescription, status: receptionLabel, active: receiving || decoding)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Digital Modes Activity Map", systemImage: "globe.americas").font(.title2.bold())
                        Text("See amateur digital signals heard by your antenna.").foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button(listening ? "Stop Listening" : "Start Listening",
                       systemImage: listening ? "stop.fill" : "dot.radiowaves.left.and.right", action: toggleListening)
                    .buttonStyle(.borderedProminent)
                    .tint(studio ? (listening ? Color.red : StudioDeskColors.accent) : nil)
                    .disabled(!listening && (decoding || currentExecutable == nil || !canStart))
            }
            VStack(alignment: .leading, spacing: studio ? 6 : 12) {
                controls
                if studio { Divider() }
                decoderStatus
                if DecoderExample.modes.contains(mode), usesKenwood || !digital.running || digital.locallyStarted {
                    DecoderTrainingControl(training: digital.training, running: listening)
                }
            }
            .studioToolPanel(studio)
            .fixedSize(horizontal: false, vertical: true)
            spectrumToolbar
                .frame(maxWidth: .infinity, alignment: .leading)
                .studioToolPanel(studio, padding: 7)
                .fixedSize(horizontal: false, vertical: true)
            activityPanels
            Text("Markers show the center of the grid the station sent. Use an antenna for the selected band and keep macOS time set automatically.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(studio ? 14 : 18)
    }

    @ViewBuilder private var decoderStatus: some View {
        HStack {
            let helper = mode == .wspr ? "wsprd" : "jt9"
            let title = currentExecutable == nil ? "Choose a WSJT-X installation with \(helper)." : "WSJT-X decoder ready"
            if studio {
                StudioStatus(label: title, color: currentExecutable == nil ? .orange : .green)
            } else {
                Label(title, systemImage: currentExecutable == nil ? "exclamationmark.circle" : "checkmark.circle")
            }
            Spacer()
            Button("Choose Decoder…", action: chooseDecoder).disabled(listening)
            if currentExecutable == nil {
                Link("Get WSJT-X", destination: URL(string: "https://wsjt.sourceforge.io/downloads.html")!)
            }
        }
        .font(.callout)
        Label(receiverStatus, systemImage: !usesKenwood && session.ftReceptionPhase == .failed
              ? "exclamationmark.triangle.fill" : "antenna.radiowaves.left.and.right")
            .font(.callout)
            .foregroundStyle(!usesKenwood && [.failed, .reconnecting].contains(session.ftReceptionPhase) ? Color.orange : Color.secondary)
        if let error = audioError {
            Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
        }
        if let status { Text(status).font(.callout).foregroundStyle(.secondary) }
    }

    private var spectrumToolbar: some View {
        FTActivityGraphToolbar(graph: graph, expanded: $wideGraphExpanded, range: $spectrumRange,
                               smoothing: $spectrumSmoothing,
                               overloadLabel: assignedReceiver?.family == .rtlSDR ? "I/Q clipping" : "RF overload") {
            if usesKenwood { return FTGraphReceiverReadout(frequency: kenwoodInput.frequency) }
            guard listening else { return FTGraphReceiverReadout() }
            let snapshot = session.snapshot(for: .ftDigital)
            return FTGraphReceiverReadout(frequency: snapshot.running && snapshot.tunedFrequency > 0 ? snapshot.tunedFrequency : nil,
                                           overload: snapshot.rfOverload)
        }
    }

    @ViewBuilder private var activityPanels: some View {
        if wideGraphExpanded {
            VSplitView {
                let selected = messages.first { $0.id == selection && $0.frequency == frequency && $0.mode == mode }
                FTActivityGraphPlot(graph: graph, range: spectrumRange, selected: selected, period: period, listening: listening)
                    .frame(minHeight: 210, idealHeight: 220)
                    .overlay {
                        if !usesKenwood, session.ftReceptionPhase != .receiving,
                           !studio || listening || [.failed, .reconnecting].contains(session.ftReceptionPhase) {
                            Text(session.ftReceptionPhase == .reconnecting ? "Reconnecting SDRplay · live spectrum paused"
                                 : "\(session.ftReceptionPhase.label) · no live spectrum")
                                .font(.callout).padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                mapAndDecodes.frame(minHeight: 225)
            }
            // NSSplitView can otherwise compress its panes below their SwiftUI content
            // and paint the spectrum above the split view when live readouts wrap.
            .frame(minHeight: 436)
            .clipped()
        } else {
            mapAndDecodes
        }
    }

    private var mapAndDecodes: some View {
        FTActivityResultsView(messages: messages, markers: markers, receiverGrid: receiverGrid,
                              camera: $camera, selection: $selection).equatable()
    }

    private func resetGraph() {
        graph.reset()
    }

    private var receiverStatus: String {
        if usesKenwood {
            if let frequency, !KenwoodDigitalInput.supports(frequency) { return "Choose a TH-D74 frequency between 0.100 and 524 MHz." }
            return kenwoodInput.status
        }
        guard !listening else { return session.ftReceiverStatus }
        if session.ftReceptionPhase == .failed { return session.ftReceiverStatus }
        guard let frequency else { return "Enter the USB dial frequency or downconverter IF in MHz." }
        if device == nil, !session.availableReceivers.isEmpty {
            if let receiver = session.availableReceivers.first(where: { $0.id == receiverChoice.requestedID }),
               let issue = session.receptionIssue(frequency, mode: .amateurUSB, receiver: receiver, antenna: antenna) {
                return issue
            }
            return session.scanning ? "Choose a free receiver for Digital Modes."
                : "No available receiver can tune this frequency with the selected input."
        }
        return session.ftReceiverStatus
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Picker("Source", selection: $inputSource) {
                    ForEach(DigitalReceiverSource.allCases) { Text($0.rawValue).tag($0) }
                }.fixedSize().disabled(listening)
                if !usesKenwood {
                ServiceReceiverPicker(session: session, choice: $receiverChoice, assigned: assignedReceiver) { receiver in
                    guard let frequency else { return true }
                    return session.receptionIssue(frequency, mode: .amateurUSB, receiver: receiver,
                                                  antenna: receiver.family == .sdrplay ? .a : nil) == nil
                }
                }
                if showsAntennaPicker {
                    Picker("Input", selection: $antenna) {
                        ForEach(ReceiverAntenna.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .fixedSize()
                    .disabled(listening)
                }
                Spacer()
                Button("Fit Map") { camera = .automatic }
                    .disabled(markers.isEmpty)
            }
            if usesKenwood { KenwoodDigitalControls(input: kenwoodInput, portID: $kenwoodPortID, audioID: $kenwoodAudioID) }
            HStack(spacing: 12) {
                Picker("Mode", selection: $mode) {
                    ForEach(FTDigitalMode.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Band", selection: $preset) {
                    ForEach(mode.presets) { Text($0.band).tag($0.frequency) }
                    Text("Custom").tag(UInt32(0))
                }
                if preset == 0 {
                    TextField("Dial MHz", text: $customFrequency)
                        .frame(width: 95)
                        .help("Enter the USB dial frequency of the receiver, or the IF when using a downconverter.")
                }
                if mode.periods.count > 1 {
                    Picker("Period", selection: $period) {
                        ForEach(mode.periods, id: \.self) { Text("\($0.formatted()) s").tag($0) }
                    }
                }
                if !mode.submodes.isEmpty {
                    Picker("Submode", selection: $submode) {
                        ForEach(mode.submodes, id: \.self) { Text($0).tag($0) }
                    }
                }
                if !studio, let frequency {
                    Text(String(format: "%.4f MHz USB", Double(frequency) / 1_000_000))
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer()
            }
            .fixedSize(horizontal: true, vertical: false)
            .disabled(listening)
            if mode.usesAudioSearch {
                HStack(spacing: 16) {
                    Stepper("Audio center \(audioCenter.formatted()) Hz", value: $audioCenter, in: 300...3000, step: 50)
                    Stepper("Tolerance ±\(tolerance.formatted()) Hz", value: $tolerance, in: 50...1000, step: 50)
                }
                .fixedSize()
                .disabled(listening)
            }
            if !usesKenwood, let receiver = listening ? assignedReceiver : device {
                ServiceReceiverGainControls(session: session, band: .ftDigital, receiver: receiver,
                                            tunerFrequency: (frequency ?? 0) + ReceiverMode.amateurUSB.tunerOffset,
                                            antenna: antenna, gain: Binding(
                                                get: { session.ftGain(for: receiver) },
                                                set: { session.setFTGain($0, for: receiver) }
                                            ))
            }
            HStack(spacing: 12) {
                Toggle("Listen to Audio", systemImage: "speaker.wave.2", isOn: $monitorAudio)
                    .toggleStyle(.button)
                    .help("Play the received USB audio while Digital Modes is listening")
                if monitorAudio {
                    Slider(value: $monitorVolume, in: 0...1) { Text("Audio volume") }
                        .frame(width: 110)
                    if let monitorEqualizer { PlaybackEqualizerButton(equalizer: monitorEqualizer) }
                }
                Spacer()
                TextField("My grid", text: $receiverGrid, prompt: Text("e.g. FM05"))
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 145)
                    .help("Enter your Maidenhead grid to calculate approximate distance and bearing to a decoded station.")
            }
        }
        .font(.callout)
    }

    private func chooseDecoder() {
        let panel = NSOpenPanel()
        let helper = mode == .wspr ? "wsprd" : "jt9"
        panel.title = "Choose WSJT-X or its \(helper) decoder"
        panel.treatsFilePackagesAsDirectories = false
        guard panel.runModal() == .OK, let selected = panel.url else { return }
        if mode == .wspr, let candidate = WSPRDecoder.executable(at: selected) {
            wsprDecoderPath = candidate.path
        } else if mode != .wspr, let candidate = FTDecoder.executable(at: selected) {
            executable = candidate
            decoderPath = candidate.path
        } else {
            status = "Choose a WSJT-X app containing a runnable \(helper) decoder."
            return
        }
        status = nil
    }

    private func updateWSPRExecutable() {
        wsprExecutable = WSPRDecoder.executable(at: URL(fileURLWithPath: wsprDecoderPath)) ?? WSPRDecoder.findInstalled()
    }

    private func toggleListening() {
        if listening { stop(); return }
        if usesKenwood { start(receiverID: nil, antenna: antenna); return }
        let input = antenna
        receiverChoice.run(on: device, session: session) { id in start(receiverID: id, antenna: input) }
    }

    private func syncDigitalSession() {
        guard digital.running else { return }
        localStatus = nil
        inputSource = .sdr
        mode = digital.settings.mode
        preset = digital.settings.mode.presets.contains { $0.frequency == digital.frequency } ? digital.frequency : 0
        customFrequency = String(format: "%.6f", Double(digital.frequency) / 1_000_000)
        period = digital.settings.period
        graph.input = digital.spectrum
        graph.paused = session.ftReceptionPhase != .receiving
        let monitor = audioMonitor ?? FTAudioMonitor()
        audioMonitor = monitor
        digital.setAudioMonitor({ [monitor] samples in monitor.append(samples) }, reset: { [monitor] in monitor.reset() })
        updateAudioMonitor()
    }

    private func start(receiverID: UInt32?, antenna: ReceiverAntenna) {
        guard let executable = currentExecutable, let frequency else { return }
        if !usesKenwood {
            do {
                try digital.start(settings: FTDecodeSettings(mode: mode, period: period, submode: submode,
                    audioCenter: audioCenter, tolerance: tolerance), frequency: frequency, receiverID: receiverID,
                    antenna: antenna, executable: executable)
                syncDigitalSession()
            } catch { status = error.localizedDescription }
            return
        }
        let run = UUID()
        let settings = FTDecodeSettings(mode: mode, period: period, submode: submode, audioCenter: audioCenter,
                                        tolerance: tolerance)
        let wsprDecoder: WSPRDecoder?
        do {
            wsprDecoder = mode == .wspr ? try WSPRDecoder(executable: executable) : nil
        } catch {
            status = error.localizedDescription
            return
        }
        let captureSeconds = mode == .wspr ? Double(WSPRRecording.captureSeconds) : period
        let spectrum = FTAudioSpectrum()
        let monitor = FTAudioMonitor()
        let continuity = FTStreamContinuity()
        let capture = WSPRCapture(slotSeconds: period, captureSeconds: captureSeconds, clockTolerance: 0.25) { recording in
            let stream = continuity.current
            Task { @MainActor in
                guard liveRun == run, continuity.contains(stream), !decoding,
                      usesKenwood || session.ftReceptionPhase == .receiving,
                      !usesKenwood || kenwoodInput.receiving else { return }
                decoding = true
                let result = await Task.detached(priority: .utility) {
                    await Self.decode(recording, settings: settings, frequency: frequency,
                                      executable: executable, wsprDecoder: wsprDecoder)
                }.value
                decoding = false
                guard liveRun == run, continuity.contains(stream),
                      usesKenwood || session.ftReceptionPhase == .receiving,
                      !usesKenwood || kenwoodInput.receiving else { return }
                switch result {
                case .success(let spots):
                    digital.training.receive(recording, decoded: spots, mode: settings.mode, dial: frequency,
                        source: .live(nil, in: session), store: session.discoveryFleet.journal.training)
                    messages = Array((spots + messages).prefix(500))
                    status = "\(Self.utcClock.string(from: recording.start)) · \(spots.count) decoded in the last slot."
                case .failure(let error):
                    SkywaveLog.failure(.decoder, "\(settings.mode.rawValue) decoding failed.", error)
                    status = error.localizedDescription
                    stop()
                }
            }
        }
        let receiveAudio: @Sendable ([Float], Date) -> Void = { audio, time in
            capture.append(audio, endingAt: time)
            spectrum?.append(audio, endingAt: time)
            monitor.append(audio)
        }
        if usesKenwood {
            kenwoodInput.start(session: session, owner: .digitalModes, mode: mode.rawValue, frequency: frequency,
                               portID: kenwoodPortID, audioID: kenwoodAudioID, receive: receiveAudio)
            guard kenwoodInput.active else { return }
        } else {
            guard session.startFTListening(frequency: frequency, receiverID: receiverID, antenna: antenna,
                onAudioReset: {
                    continuity.reset(); capture.reset(); spectrum?.reset(); monitor.reset()
                }, onAudio: receiveAudio) else { return }
        }
        resetGraph()
        graph.paused = false
        graph.input = spectrum
        audioError = nil
        audioMonitor = monitor
        updateAudioMonitor()
        liveRun = run
        messages = []
        selection = nil
        camera = .automatic
        status = "Waiting for a complete \(period.formatted())-second UTC slot."
    }

    private nonisolated static func decode(_ recording: WSPRRecording, settings: FTDecodeSettings,
                                           frequency: UInt32, executable: URL,
                                           wsprDecoder: WSPRDecoder?) async -> Result<[FTDecode], Error> {
        guard let wsprDecoder else {
            return Result { try FTDecoder(executable: executable).decode(recording, settings: settings, frequency: frequency) }
        }
        return await withCheckedContinuation { continuation in
            wsprDecoder.submit(recording, frequency: frequency, source: .live) { result in
                continuation.resume(returning: result.map { $0.map { FTDecode.fromWSPR($0, dial: frequency) } })
            }
        }
    }

    private func stop() {
        liveRun = nil
        graph.input = nil
        stopAudioMonitoring()
        if usesKenwood { kenwoodInput.stop() } else { digital.stop() }
    }

    private func updateAudioMonitor() {
        guard let audioMonitor else { return }
        guard monitorAudio else { audioMonitor.stop(); return }
        do {
            try audioMonitor.start(volume: Float(monitorVolume), equalizer: monitorEqualizer?.controls)
            audioError = nil
        } catch {
            audioError = "Couldn’t play receiver audio. \(error.localizedDescription)"
            monitorAudio = false
        }
    }

    private func stopAudioMonitoring() {
        audioMonitor?.stop()
        audioMonitor = nil
    }
}

/// The UI owns the audio engine. The receiver callback only submits PCM to it.
private final class FTAudioMonitor: @unchecked Sendable {
    private let lock = NSLock()
    private var output: RadioAudio?
    private var volume: Float = 0.25

    @MainActor func start(volume: Float, equalizer: PlaybackEqualizerControls?) throws {
        guard lock.withLock({ output == nil }) else { return }
        let playback = RadioAudio(sampleRate: ReceiverMode.amateurUSB.audioRate, equalizer: equalizer)
        try playback.start()
        lock.withLock {
            self.volume = volume
            output = playback
        }
    }

    @MainActor func stop() {
        let playback = lock.withLock {
            let playback = output
            output = nil
            return playback
        }
        playback?.stop()
    }

    func setVolume(_ value: Float) {
        lock.withLock { volume = value }
    }

    func reset() { lock.withLock { output?.flush() } }

    func append(_ samples: [Float]) {
        lock.withLock { output?.write(samples, volume: volume) }
    }
}
