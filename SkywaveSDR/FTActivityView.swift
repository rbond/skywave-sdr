import AppKit
import Combine
import MapKit
import SwiftUI

@MainActor
struct FTActivityView: View {
    @ObservedObject var session: RadioSession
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
    @State private var preset = FTDigitalMode.ft8.defaultFrequency
    @State private var customFrequency = ""
    @State private var period = FTDigitalMode.ft8.defaultPeriod
    @State private var submode = "A"
    @State private var audioCenter = 1_500
    @State private var tolerance = 500
    @State private var executable: URL?
    @State private var wsprExecutable: URL?
    @State private var liveRun: UUID?
    @State private var decoding = false
    @State private var status: String?
    @State private var messages: [FTDecode] = []
    @State private var camera = MapCameraPosition.automatic
    @State private var selection: String?
    @State private var wideGraphExpanded = true
    @State private var spectrumInput: FTAudioSpectrum?
    @State private var spectrumHistory: [FTAudioSpectrumFrame] = []
    @State private var spectrumTrace = ReceiverSpectrumTrace()
    @State private var cpuMeter = ProcessCPUMeter()
    @State private var audioMonitor: FTAudioMonitor?
    @State private var audioError: String?
    private let spectrumTimer = Timer.publish(every: 0.2, on: .main, in: .common).autoconnect()
    private static let utcClock = WSPRSpot.utcFormatter("HH:mm:ss 'UTC'")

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
    private var listening: Bool { usesKenwood ? kenwoodInput.active : session.receiverActivities.contains(.ftDigital) }
    private var assignedReceiver: RadioDevice? { session.assignedReceiver(for: .ftDigital) }
    private var liveSnapshot: RadioSnapshot? { !usesKenwood && listening ? session.snapshot(for: .ftDigital) : nil }
    private var device: RadioDevice? {
        guard !usesKenwood, let frequency else { return nil }
        return session.receiverForDigitalReception(.ftDigital, frequency: frequency, mode: .amateurUSB,
                                                  requestedID: receiverChoice.requestedID, antenna: antenna)
    }

    private var showsAntennaPicker: Bool {
        guard !usesKenwood else { return false }
        if listening { return assignedReceiver?.family == .sdrplay }
        if let id = receiverChoice.requestedID {
            return session.availableReceivers.first { $0.id == id }?.family == .sdrplay
        }
        if let device { return device.family == .sdrplay }
        return session.availableReceivers.contains { $0.family == .sdrplay }
    }

    private var markers: [FTDecode] {
        var seen = Set<String>()
        return messages.filter { spot in
            guard let station = spot.station, let locator = spot.locator else { return false }
            return seen.insert("\(station)|\(locator)").inserted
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
        }
        .onChange(of: wsprDecoderPath) { _, _ in updateWSPRExecutable() }
        .onChange(of: monitorAudio) { _, _ in updateAudioMonitor() }
        .onChange(of: monitorVolume) { _, value in audioMonitor?.setVolume(Float(value)) }
        .onChange(of: mode) { oldMode, mode in
            let oldBand = oldMode.presets.first { $0.frequency == preset }?.band
            preset = mode.presets.first { $0.band == oldBand }?.frequency ?? mode.defaultFrequency
            period = mode.defaultPeriod
            submode = "A"
            audioCenter = 1_500
            tolerance = mode.defaultTolerance
            status = nil
            resetGraph()
        }
        .onChange(of: frequency) { _, _ in resetGraph() }
        .onChange(of: inputSource) { _, _ in resetGraph(); status = nil }
        .onChange(of: spectrumSmoothing) { _, smoothing in
            spectrumTrace = ReceiverSpectrumTrace()
            if let last = spectrumHistory.last { spectrumTrace.update(last.levels, smoothing: smoothing) }
        }
        .onChange(of: listening) { _, listening in
            if !listening {
                liveRun = nil
                spectrumInput = nil
                stopAudioMonitoring()
            }
        }
        .onReceive(spectrumTimer) { _ in updateGraph() }
        .onDisappear { stop() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in stop() }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Digital Modes Activity Map", systemImage: "globe.americas").font(.title2.bold())
                    Text("See amateur digital signals heard by your antenna.").foregroundStyle(.secondary)
                }
                Spacer()
                Button(listening ? "Stop Listening" : "Start Listening",
                       systemImage: listening ? "stop.fill" : "dot.radiowaves.left.and.right", action: toggleListening)
                    .buttonStyle(.borderedProminent)
                    .disabled(!listening && (decoding || currentExecutable == nil || !canStart))
            }
            controls
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                let helper = mode == .wspr ? "wsprd" : "jt9"
                Label(currentExecutable == nil ? "Choose a WSJT-X installation with \(helper)." : "WSJT-X decoder ready",
                      systemImage: currentExecutable == nil ? "exclamationmark.circle" : "checkmark.circle")
                Spacer()
                Button("Choose Decoder…", action: chooseDecoder).disabled(listening)
                if currentExecutable == nil {
                    Link("Get WSJT-X", destination: URL(string: "https://wsjt.sourceforge.io/downloads.html")!)
                }
            }
            .font(.callout)
            Text(receiverStatus).font(.callout).foregroundStyle(.secondary)
            if let error = audioError {
                Label(error, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
            }
            if let status { Text(status).font(.callout).foregroundStyle(.secondary) }
            spectrumToolbar
                .fixedSize(horizontal: false, vertical: true)
            activityPanels
            Text("Markers show the center of the grid the station sent. Use an antenna for the selected band and keep macOS time set automatically.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(18)
    }

    private var spectrumToolbar: some View {
        let receiver = liveSnapshot
        let dial = usesKenwood ? kenwoodInput.frequency : receiver.flatMap { $0.running && $0.tunedFrequency > 0 ? $0.tunedFrequency : nil }
        return SpectrumToolbar(title: "Wide Graph", expanded: $wideGraphExpanded, spectrumRange: $spectrumRange,
                               spectrumSmoothing: $spectrumSmoothing) {
            SpectrumReadouts(frequencyLabel: dial.map { String(format: "%.4f MHz USB", Double($0) / 1_000_000) },
                             noiseFloor: spectrumTrace.noiseFloor,
                             rfOverload: dial == nil ? nil : receiver?.rfOverload, cpuCores: cpuMeter.cores,
                             overloadLabel: assignedReceiver?.family == .rtlSDR ? "I/Q clipping" : "RF overload")
        }
    }

    @ViewBuilder private var activityPanels: some View {
        if wideGraphExpanded {
            VSplitView {
                let selected = messages.first { $0.id == selection && $0.frequency == frequency && $0.mode == mode }
                let levels = spectrumRange.limits(noiseFloor: spectrumTrace.noiseFloor, peak: spectrumTrace.bins.max())
                FTWideGraph(trace: spectrumTrace, levels: levels, history: spectrumHistory, selected: selected,
                            period: period, listening: listening)
                    .frame(minHeight: 210, idealHeight: 220)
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
        HSplitView {
            map.frame(minWidth: 430)
            decodePane.frame(minWidth: 315, idealWidth: 350)
        }
    }

    private func updateGraph() {
        cpuMeter.update()
        guard let frames = spectrumInput?.drain(), !frames.isEmpty else { return }
        for frame in frames {
            if let previous = spectrumHistory.last, frame.end <= previous.end { resetGraph() }
            spectrumTrace.update(frame.levels, smoothing: spectrumSmoothing)
            spectrumHistory.append(frame)
        }
        if spectrumHistory.count > FTAudioSpectrumFrame.historyDepth {
            spectrumHistory.removeFirst(spectrumHistory.count - FTAudioSpectrumFrame.historyDepth)
        }
    }

    private func resetGraph() {
        spectrumTrace = ReceiverSpectrumTrace()
        spectrumHistory.removeAll(keepingCapacity: true)
    }

    private var receiverStatus: String {
        if usesKenwood {
            if let frequency, !KenwoodDigitalInput.supports(frequency) { return "Choose a TH-D74 frequency between 0.100 and 524 MHz." }
            return kenwoodInput.status
        }
        guard !listening else { return session.ftReceiverStatus }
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
                if let frequency {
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

    private var map: some View {
        Map(position: $camera, selection: $selection) {
            ForEach(markers) { spot in
                if let station = spot.station, let locator = spot.locator, let grid = WSPRGrid(locator) {
                    Marker(station, coordinate: CLLocationCoordinate2D(latitude: grid.latitude, longitude: grid.longitude))
                        .tint(spot.mode == .ft8 ? .teal : .indigo)
                        .tag(spot.id)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var decodePane: some View {
        let selected = messages.first { $0.id == selection }
        return ZStack {
            recentDecodes
                .opacity(selected == nil ? 1 : 0)
                .disabled(selected != nil)
                .accessibilityHidden(selected != nil)
            if let selected {
                FTDecodeDetailsView(decode: selected, receiverGrid: receiverGrid) { selection = nil }
            }
        }
    }

    private var recentDecodes: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recent Decodes · \(messages.count)").font(.headline)
            List(messages, selection: $selection) { spot in
                VStack(alignment: .leading, spacing: 3) {
                    Text(spot.message).font(.callout.monospaced()).textSelection(.enabled)
                    Text("\(Self.utcClock.string(from: spot.time)) · \(spot.mode.rawValue) · \(spot.snr) dB · \(spot.audioOffset.formatted(.number.sign(strategy: .always(includingZero: false)))) Hz")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .padding(.vertical, 3)
                .tag(spot.id)
            }
            .overlay {
                if messages.isEmpty {
                    ContentUnavailableView("No Decodes Yet", systemImage: "waveform.path",
                                           description: Text("Start listening and wait for a full UTC slot."))
                }
            }
        }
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

    private func start(receiverID: UInt32?, antenna: ReceiverAntenna) {
        guard let executable = currentExecutable, let frequency else { return }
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
        let capture = WSPRCapture(slotSeconds: period, captureSeconds: captureSeconds, clockTolerance: 0.25) { recording in
            Task { @MainActor in
                guard liveRun == run, !decoding, !usesKenwood || kenwoodInput.receiving else { return }
                decoding = true
                let result = await Task.detached(priority: .utility) {
                    await Self.decode(recording, settings: settings, frequency: frequency,
                                      executable: executable, wsprDecoder: wsprDecoder)
                }.value
                decoding = false
                guard liveRun == run, !usesKenwood || kenwoodInput.receiving else { return }
                switch result {
                case .success(let spots):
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
            guard session.startFTListening(frequency: frequency, receiverID: receiverID, antenna: antenna, onAudio: receiveAudio) else { return }
        }
        resetGraph()
        spectrumInput = spectrum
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
        spectrumInput = nil
        stopAudioMonitoring()
        if usesKenwood { kenwoodInput.stop() } else { session.stopFTListening() }
    }

    private func updateAudioMonitor() {
        guard let audioMonitor else { return }
        guard monitorAudio else { audioMonitor.stop(); return }
        do {
            try audioMonitor.start(volume: Float(monitorVolume))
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

    @MainActor func start(volume: Float) throws {
        guard lock.withLock({ output == nil }) else { return }
        let playback = RadioAudio(sampleRate: ReceiverMode.amateurUSB.audioRate)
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

    func append(_ samples: [Float]) {
        lock.withLock { output?.write(samples, volume: volume) }
    }
}
