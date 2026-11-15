import AppKit
import MapKit
import SwiftUI

@MainActor
struct FTActivityView: View {
    @ObservedObject var session: RadioSession
    @AppStorage("FTDecoderPath") private var decoderPath = ""
    @AppStorage("WSPRDecoderPath") private var wsprDecoderPath = ""
    @State private var receiverChoice = ServiceReceiverChoice()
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
    private var listening: Bool { session.activeBand == .ftDigital }
    private var device: RadioDevice? {
        guard let frequency else { return nil }
        return session.receiverForTuning(frequency, mode: .amateurUSB, requestedID: receiverChoice.requestedID,
                                         antenna: antenna)
    }

    private var showsAntennaPicker: Bool {
        if listening { return session.assignedReceiver?.family == .sdrplay }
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
                    .disabled(!listening && (session.scanning || decoding || currentExecutable == nil || device == nil))
            }
            controls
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
            if let status { Text(status).font(.callout).foregroundStyle(.secondary) }
            HSplitView {
                map.frame(minWidth: 430)
                messageList.frame(minWidth: 315, idealWidth: 350)
            }
            Text("Markers show the center of the grid the station sent. Use an antenna for the selected band and keep macOS time set automatically.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(18)
        .frame(minWidth: 830, minHeight: 540)
        .onAppear {
            antenna = session.selectedAntenna
            if !decoderPath.isEmpty { executable = FTDecoder.executable(at: URL(fileURLWithPath: decoderPath)) }
            if executable == nil { executable = FTDecoder.findInstalled() }
            updateWSPRExecutable()
        }
        .onChange(of: wsprDecoderPath) { _, _ in updateWSPRExecutable() }
        .onChange(of: mode) { oldMode, mode in
            let oldBand = oldMode.presets.first { $0.frequency == preset }?.band
            preset = mode.presets.first { $0.band == oldBand }?.frequency ?? mode.defaultFrequency
            period = mode.defaultPeriod
            submode = "A"
            audioCenter = 1_500
            tolerance = mode.defaultTolerance
            status = nil
        }
        .onChange(of: session.activeBand) { _, band in
            if band != .ftDigital { liveRun = nil }
        }
        .onDisappear { stop() }
    }

    private var receiverStatus: String {
        guard !listening else { return session.ftReceiverStatus }
        guard let frequency else { return "Enter the USB dial frequency or downconverter IF in MHz." }
        if device == nil, !session.availableReceivers.isEmpty {
            if let receiver = session.availableReceivers.first(where: { $0.id == receiverChoice.requestedID }),
               let issue = session.receptionIssue(frequency, mode: .amateurUSB, receiver: receiver, antenna: antenna) {
                return issue
            }
            return "No available receiver can tune this frequency with the selected input."
        }
        return session.ftReceiverStatus
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                let assigned = listening ? session.assignedReceiver : nil
                ServiceReceiverPicker(session: session, choice: $receiverChoice, assigned: assigned) { receiver in
                    guard let frequency else { return true }
                    return session.receptionIssue(frequency, mode: .amateurUSB, receiver: receiver,
                                                  antenna: receiver.family == .sdrplay ? .a : nil) == nil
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

    private var messageList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recent Decodes · \(messages.count)").font(.headline)
            List(messages) { spot in
                VStack(alignment: .leading, spacing: 3) {
                    Text(spot.message).font(.callout.monospaced()).textSelection(.enabled)
                    Text("\(Self.utcClock.string(from: spot.time)) · \(spot.mode.rawValue) · \(spot.snr) dB · \(spot.audioOffset.formatted(.number.sign(strategy: .always(includingZero: false)))) Hz")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .padding(.vertical, 3)
                .listRowBackground(selection == spot.id ? Color.accentColor.opacity(0.15) : Color.clear)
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
        let capture = WSPRCapture(slotSeconds: period, captureSeconds: captureSeconds, clockTolerance: 0.25) { recording in
            Task { @MainActor in
                guard liveRun == run, !decoding else { return }
                decoding = true
                let result = await Task.detached(priority: .utility) {
                    await Self.decode(recording, settings: settings, frequency: frequency,
                                      executable: executable, wsprDecoder: wsprDecoder)
                }.value
                decoding = false
                guard liveRun == run else { return }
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
        guard session.startFTListening(frequency: frequency, receiverID: receiverID, antenna: antenna,
                                       onAudio: { capture.append($0, endingAt: $1) }) else { return }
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
        session.stopFTListening()
    }
}
