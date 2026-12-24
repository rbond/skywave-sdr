import AppKit
import Combine
import SwiftUI

@MainActor
struct RTTYView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @State private var updateTimer = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()
    @ObservedObject var session: RadioSession
    @State private var receiverChoice = ServiceReceiverChoice()
    @State private var antenna = ReceiverAntenna.a
    @State private var band = "20 m"
    @State private var markText = "14.085000"
    @State private var baud = RTTYBaud.baud45
    @State private var shift = 170
    @State private var reversed = false
    @StateObject private var training = DecoderTraining()
    @State private var decoder: RTTYDecoder?
    @State private var transcript = ""

    // Receive starting points. Some bands have little or no routine RTTY traffic.
    private static let bands: [(name: String, mark: UInt32)] = [
        ("2200 m", 136_700), ("630 m", 474_500), ("160 m", 1_805_000),
        ("80 m", 3_590_000), ("60 m", 5_358_500), ("40 m", 7_080_000),
        ("30 m", 10_135_000), ("20 m", 14_085_000), ("17 m", 18_102_000),
        ("15 m", 21_085_000), ("12 m", 24_922_000), ("10 m", 28_085_000),
        ("6 m", 50_320_000), ("2 m", 144_110_000), ("1.25 m", 222_150_000),
        ("70 cm", 432_110_000), ("33 cm", 902_100_000), ("23 cm", 1_296_100_000)
    ]

    private var listening: Bool { session.receiverActivities.contains(.rtty) }
    private var dial: UInt32? {
        guard let mhz = Double(markText.trimmingCharacters(in: .whitespacesAndNewlines)),
              mhz.isFinite, (0.004...2_000).contains(mhz),
              let mark = UInt32(exactly: (mhz * 1_000_000).rounded()) else { return nil }
        return mark - RTTYDecoder.markTone
    }
    private var device: RadioDevice? {
        dial.flatMap { session.receiverForDigitalReception(.rtty, frequency: $0, mode: .amateurUSB, requestedID: receiverChoice.requestedID, antenna: antenna) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 10 : 13) {
            HStack {
                if studio {
                    StudioMapTitle(title: "Amateur RTTY", symbol: "text.alignleft",
                                   subtitle: "\(baud.rawValue) baud · \(shift) Hz shift · \(reversed ? "Reverse" : "Normal") polarity",
                                   status: listening ? "Listening" : "Idle", active: listening)
                } else {
                    Label("Amateur RTTY", systemImage: "text.alignleft").font(.title2.bold())
                }
                Spacer()
                Button(listening ? "Stop Listening" : "Start Listening",
                       systemImage: listening ? "stop.fill" : "dot.radiowaves.left.and.right",
                       action: toggleListening)
                    .buttonStyle(.borderedProminent)
                    .tint(studio ? (listening ? Color.red : StudioDeskColors.accent) : nil)
                    .disabled(!listening && device == nil)
            }
            controls.studioToolPanel(studio)
            DecoderTrainingControl(training: training, running: listening)
            decodedText.studioToolPanel(studio)
            HStack {
                Text("Presets are starting points. Adjust the upper RF tone to match the signal.")
                    .foregroundStyle(.secondary)
                Spacer()
                if let link = URL(string: "https://www.arrl.org/band-plan") {
                    Link("ARRL Band Plan", destination: link)
                }
            }
            .font(.caption)
        }
        .padding(studio ? 14 : 18)
        .frame(minWidth: 745, minHeight: 420)
        .onAppear { antenna = session.selectedAntenna }
        .onReceive(updateTimer) { _ in
            session.updateReceiverSelection(session.radio.snapshot().devices)
            collectText()
        }
        .onChange(of: listening) { _, listening in
            if !listening {
                collectText()
                decoder = nil
            }
        }
        .onDisappear { session.stopRTTY() }
        .studioToolWindow()
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: studio ? 8 : 13) {
            HStack {
                ServiceReceiverPicker(session: session, choice: $receiverChoice, assigned: session.assignedReceiver(for: .rtty))
                if receiverChoice.showsSDRplayInput(in: session, assigned: session.assignedReceiver(for: .rtty),
                                                   candidate: device, allowUnresolvedAuto: true) {
                    Picker("Input", selection: $antenna) {
                        ForEach(ReceiverAntenna.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .fixedSize()
                }
                Spacer()
            }
            .disabled(listening)
            HStack(spacing: 14) {
                Picker("Band", selection: $band) {
                    ForEach(Self.bands, id: \.name) { Text($0.name).tag($0.name) }
                }
                .fixedSize()
                .onChange(of: band) { _, name in
                    if let preset = Self.bands.first(where: { $0.name == name }) {
                        markText = Self.megahertz(preset.mark)
                    }
                }
                HStack(spacing: 6) {
                    Text("Upper RF tone (MHz)")
                    TextField("Upper RF tone (MHz)", text: $markText)
                        .labelsHidden()
                        .frame(width: 116)
                        .monospacedDigit()
                }
                .help("Enter the frequency of the higher of the two RTTY tones. Skywave computes the USB dial frequency.")
                if let dial {
                    Text("USB dial \(Self.megahertz(dial)) MHz")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .disabled(listening)
            HStack(spacing: 14) {
                Picker("Baud", selection: $baud) {
                    ForEach(RTTYBaud.allCases) { Text($0.rawValue).tag($0) }
                }
                .fixedSize()
                Picker("Shift", selection: $shift) {
                    ForEach([85, 170, 200, 425, 850], id: \.self) { Text("\($0) Hz").tag($0) }
                }
                .fixedSize()
                Toggle("Reverse polarity", isOn: $reversed)
                    .help("Swap the mark and space tone meanings for an inverted signal.")
                Spacer()
            }
            .disabled(listening)
            Text(status).font(.callout).foregroundStyle(.secondary)
        }
    }

    private var decodedText: some View {
        VStack(alignment: .leading, spacing: studio ? 8 : 13) {
            HStack {
                if studio {
                    StudioSectionHeader(title: "Decoded Text", symbol: "text.bubble")
                } else {
                    Text("Decoded Text").font(.headline)
                }
                Spacer()
                Button("Copy Text") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(transcript, forType: .string)
                }
                .disabled(transcript.isEmpty)
                Button("Clear") { transcript = "" }.disabled(transcript.isEmpty)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(transcript.isEmpty ? "Decoded RTTY appears here." : transcript)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                            .foregroundStyle(transcript.isEmpty ? .secondary : .primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Color.clear.frame(height: 1).id("transcript-end")
                    }
                    .padding(12)
                }
                .onChange(of: transcript) { _, _ in proxy.scrollTo("transcript-end", anchor: .bottom) }
                .background {
                    let shape = RoundedRectangle(cornerRadius: 8)
                    if studio { shape.fill(StudioDeskColors.workArea) }
                    else { shape.fill(.quaternary.opacity(0.3)) }
                }
            }
        }
    }

    private var status: String {
        if listening { return session.rttyStatus }
        if dial == nil { return "Enter a valid upper tone frequency in MHz." }
        if device == nil { return "Choose an available receiver and antenna input that can tune this frequency." }
        return session.rttyStatus
    }

    private func toggleListening() {
        if listening { session.stopRTTY(); return }
        guard let dial, let device else { return }
        receiverChoice.run(on: device, session: session) { id in
            let decoder = RTTYDecoder(baud: baud, shift: shift, reversed: reversed)
            let capture = training.rttyCapture(dial: dial, baud: baud, shift: shift, reversed: reversed,
                source: .live(device, in: session), store: session.discoveryFleet.journal.training)
            if session.startRTTY(frequency: dial, receiverID: id, antenna: antenna,
                                 onAudio: { samples, time in
                                     decoder.ingest(samples)
                                     capture?.append(samples, endingAt: time)
                                 }) {
                self.decoder = decoder
            }
        }
    }

    private func collectText() {
        guard let decoder else { return }
        let newText = decoder.drain()
        guard !newText.isEmpty else { return }
        transcript += newText
        if transcript.count > 20_000 { transcript = String(transcript.suffix(20_000)) }
    }

    private static func megahertz(_ hz: UInt32) -> String {
        String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), Double(hz) / 1_000_000)
    }
}
