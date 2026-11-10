import AppKit
import MapKit
import SwiftUI

@MainActor
struct FTActivityView: View {
    @ObservedObject var session: RadioSession
    @AppStorage("FTDecoderPath") private var decoderPath = ""
    @State private var receiverChoice = ServiceReceiverChoice()
    @State private var antenna = ReceiverAntenna.a
    @State private var mode = FTDigitalMode.ft8
    @State private var band = FTDigitalBand.m20
    @State private var executable: URL?
    @State private var liveRun: UUID?
    @State private var decoding = false
    @State private var status: String?
    @State private var messages: [FTDecode] = []
    @State private var camera = MapCameraPosition.automatic
    @State private var selection: String?
    private static let utcClock = WSPRSpot.utcFormatter("HH:mm:ss 'UTC'")

    private var frequency: UInt32 { band.frequency(for: mode) }
    private var listening: Bool { session.activeBand == .ftDigital }
    private var device: RadioDevice? {
        session.receiverForTuning(frequency, mode: .amateurUSB, requestedID: receiverChoice.requestedID, antenna: antenna)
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
                    Label("FT8 & FT4 Activity Map", systemImage: "globe.americas").font(.title2.bold())
                    Text("See amateur digital signals heard by your antenna.").foregroundStyle(.secondary)
                }
                Spacer()
                Button(listening ? "Stop Listening" : "Start Listening",
                       systemImage: listening ? "stop.fill" : "dot.radiowaves.left.and.right", action: toggleListening)
                    .buttonStyle(.borderedProminent)
                    .disabled(!listening && (session.scanning || executable == nil || device == nil))
            }
            controls
            HStack {
                Label(executable == nil ? "Choose a WSJT-X installation to decode FT signals." : "WSJT-X decoder ready",
                      systemImage: executable == nil ? "exclamationmark.circle" : "checkmark.circle")
                Spacer()
                Button("Choose Decoder…", action: chooseDecoder).disabled(listening)
                if executable == nil {
                    Link("Get WSJT-X", destination: URL(string: "https://wsjt.sourceforge.io/downloads.html")!)
                }
            }
            .font(.callout)
            Text(session.ftReceiverStatus).font(.callout).foregroundStyle(.secondary)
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
            antenna = session.selectedAntenna == .highZ ? .a : session.selectedAntenna
            if !decoderPath.isEmpty { executable = FTDecoder.executable(at: URL(fileURLWithPath: decoderPath)) }
            if executable == nil { executable = FTDecoder.findInstalled() }
        }
        .onChange(of: session.activeBand) { _, band in
            if band != .ftDigital { liveRun = nil }
        }
        .onDisappear { stop() }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            let assigned = listening ? session.assignedReceiver : nil
            ServiceReceiverPicker(session: session, choice: $receiverChoice, assigned: assigned) { receiver in
                session.receptionIssue(frequency, mode: .amateurUSB, receiver: receiver, antenna: antenna) == nil
            }
            if (assigned ?? device)?.family == .sdrplay {
                SDRplayAntennaPicker(antenna: $antenna).disabled(listening)
            }
            Picker("Mode", selection: $mode) {
                ForEach(FTDigitalMode.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).fixedSize().disabled(listening)
            Picker("Band", selection: $band) {
                ForEach(FTDigitalBand.allCases) { Text($0.rawValue).tag($0) }
            }
            .fixedSize().disabled(listening)
            Text(String(format: "%.4f MHz USB", Double(frequency) / 1_000_000))
                .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            Spacer()
            Button("Fit Map") { camera = .automatic }
                .disabled(markers.isEmpty)
        }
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
                    Text("\(Self.utcClock.string(from: spot.time)) · \(spot.mode.rawValue) · \(spot.snr) dB · +\(spot.audioOffset) Hz")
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
        panel.title = "Choose WSJT-X or its jt9 decoder"
        panel.treatsFilePackagesAsDirectories = false
        guard panel.runModal() == .OK, let selected = panel.url else { return }
        guard let candidate = FTDecoder.executable(at: selected) else {
            status = "Choose a WSJT-X app containing a runnable jt9 decoder."
            return
        }
        executable = candidate
        decoderPath = candidate.path
        status = nil
    }

    private func toggleListening() {
        if listening { stop(); return }
        let input = antenna
        receiverChoice.run(on: device, session: session) { id in start(receiverID: id, antenna: input) }
    }

    private func start(receiverID: UInt32?, antenna: ReceiverAntenna) {
        guard let executable else { return }
        let run = UUID()
        let mode = mode
        let frequency = frequency
        let decoder = FTDecoder(executable: executable)
        let capture = WSPRCapture(slotSeconds: mode.slotSeconds, captureSeconds: mode.slotSeconds,
                                  clockTolerance: 0.25) { recording in
            Task { @MainActor in
                guard liveRun == run, !decoding else { return }
                decoding = true
                let result = await Task.detached(priority: .utility) {
                    Result { try decoder.decode(recording, mode: mode, frequency: frequency) }
                }.value
                decoding = false
                guard liveRun == run else { return }
                switch result {
                case .success(let spots):
                    messages = Array((spots + messages).prefix(500))
                    status = "\(Self.utcClock.string(from: recording.start)) · \(spots.count) decoded in the last slot."
                case .failure(let error):
                    SkywaveLog.failure(.decoder, "FT decoding failed.", error)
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
        status = "Waiting for a complete \(mode == .ft8 ? "15" : "7.5")-second UTC slot."
    }

    private func stop() {
        liveRun = nil
        session.stopFTListening()
    }
}
