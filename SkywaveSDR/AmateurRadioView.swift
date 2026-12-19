import Combine
import SwiftUI

enum AmateurPreset: CaseIterable, Identifiable {
    case vhfCalling, uhfCalling, maritimeMobile
    var id: Self { self }

    var title: String {
        switch self {
        case .vhfCalling: "VHF National Calling"
        case .uhfCalling: "UHF National Calling"
        case .maritimeMobile: "Maritime Mobile Service Net"
        }
    }

    var detail: String {
        switch self {
        case .vhfCalling: "2 meters · FM simplex"
        case .uhfCalling: "70 centimeters · FM simplex"
        case .maritimeMobile: "20 meters · Upper sideband"
        }
    }

    var frequency: UInt32 {
        switch self {
        case .vhfCalling: 146_520_000
        case .uhfCalling: 446_000_000
        case .maritimeMobile: 14_300_000
        }
    }

    var mode: ReceiverMode { self == .maritimeMobile ? .amateurUSB : .amateurFM }
    var station: PinnedStation { PinnedStation(frequency: frequency, mode: mode, name: title) }

    var antenna: AntennaGuideTopic {
        switch self {
        case .vhfCalling: .amateurVHF
        case .uhfCalling: .amateurUHF
        case .maritimeMobile: .amateurHF
        }
    }

    func matches(frequency tuned: UInt32, mode currentMode: ReceiverMode) -> Bool {
        guard mode == currentMode else { return false }
        if self == .maritimeMobile { return abs(Int(tuned) - Int(frequency)) <= 1_000 }
        return tuned == frequency
    }
}

struct AmateurRadioView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    @State private var receiver = RadioSnapshot()
    @State private var rows: [[Float]] = []
    @State private var receiverChoice = ServiceReceiverChoice()
    private let owner = "Amateur Radio"
    private var secondary: Bool { session.channelReceiver(owner: owner) != nil }
    private var busy: Bool { session.scanning && !secondary }
    private let timer = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()

    private var listening: AmateurPreset? {
        guard receiver.running, !session.listeningBusy else { return nil }
        return AmateurPreset.allCases.first { $0.matches(frequency: receiver.tunedFrequency, mode: receiver.mode) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: studio ? 10 : 14) {
                HStack {
                    if studio {
                        StudioToolHeading(title: "Amateur Radio", symbol: "antenna.radiowaves.left.and.right",
                                          subtitle: "VHF and UHF calling · 20-meter maritime net")
                    } else {
                        Label("Amateur Radio", systemImage: "antenna.radiowaves.left.and.right").font(.title.bold())
                    }
                    Spacer()
                    if listening != nil || secondary {
                        Button("Stop") { session.stopChannel(owner: owner) }
                    }
                    ChannelAudioControls(session: session, owner: owner)
                }
                .studioToolPanel(studio)
                ServiceReceiverPicker(session: session, choice: $receiverChoice,
                                      assigned: secondary ? session.assignedReceiver : listening != nil ? session.listeningReceiver : nil)
                if !studio {
                    Text("U.S. FM calling frequencies and the 20-meter maritime net.")
                        .foregroundStyle(.secondary)
                }
                if let issue = session.receiverRequestError {
                    Text(issue).font(.callout).foregroundStyle(.orange)
                } else if session.availableReceivers.isEmpty {
                    HStack {
                        Text(receiver.status).font(.callout).foregroundStyle(.secondary)
                        Button("Check Receiver", action: session.radio.discover)
                    }
                } else if listening == nil && !receiver.running {
                    Text(receiver.status).font(.callout).foregroundStyle(.secondary)
                }
                ForEach(AmateurPreset.allCases) { preset in
                    presetCard(preset)
                }
                if let listening, !receiver.spectrum.isEmpty {
                    if studio {
                        StudioSectionHeader(title: listening.title, symbol: "waveform")
                    } else {
                        Label(listening.title, systemImage: "waveform").font(.headline)
                    }
                    let center = 0.5 - Double(receiver.tunerOffset) / Double(receiver.inputRate)
                    SpectrumView(bins: receiver.spectrum, tuningPosition: center)
                        .frame(height: 105).studioMapCanvas(studio)
                        .accessibilityLabel("Spectrum for \(listening.title)")
                    WaterfallView(rows: rows, historyDepth: 40)
                        .frame(height: 66).studioMapCanvas(studio)
                        .accessibilityLabel("Recent signal history for \(listening.title)")
                }
            }
            .padding(studio ? 14 : 22)
        }
        .frame(minWidth: 690, minHeight: 590)
        .onAppear {
            receiver = session.channelSnapshot(owner: owner)
        }
        .onDisappear { if secondary { session.stopChannel(owner: owner) } }
        .onReceive(timer) { _ in
            let next = session.channelSnapshot(owner: owner)
            if !next.running || session.listeningBusy || next.tuneEpoch != receiver.tuneEpoch ||
                next.mode != receiver.mode || next.tunedFrequency != receiver.tunedFrequency {
                rows.removeAll()
            }
            if !session.listeningBusy, next.running, next.frame != receiver.frame, !next.spectrum.isEmpty,
               AmateurPreset.allCases.contains(where: { $0.matches(frequency: next.tunedFrequency, mode: next.mode) }) {
                rows.insert(next.spectrum, at: 0)
                if rows.count > 40 { rows.removeLast() }
            }
            receiver = next
        }
        .studioToolWindow()
    }

    private func presetCard(_ preset: AmateurPreset) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(preset.title).font(.headline)
                    Text(preset.detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(preset.station.frequencyLabel)
                    .font(studio ? .system(.title3, design: .monospaced).weight(.semibold) : .title3.monospacedDigit())
                    .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
                StationPinButton(session: session, station: preset.station)
                Button(listening == preset ? "Listening" : "Listen") {
                    listen(preset.frequency, mode: preset.mode)
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy || session.availableReceivers.isEmpty || listening == preset)
            }
            if preset == .maritimeMobile && listening == preset {
                let offset = Int(receiver.tunedFrequency) - Int(preset.frequency)
                HStack {
                    Stepper(String(format: "Fine tuning · %+d Hz", offset)) { fineTune(25) } onDecrement: { fineTune(-25) }
                    Button("Reset") { listen(preset.frequency, mode: preset.mode) }
                        .disabled(offset == 0)
                }
                .font(.callout)
                .help("Adjust the USB tuning in 25 Hz steps for clearer speech")
            }
            AntennaGuideView(topic: preset.antenna)
        }
        .padding(12)
        .studioInsetBackground(studio, opacity: 0.18, radius: 10)
        .overlay {
            if studio && listening == preset {
                RoundedRectangle(cornerRadius: StudioMetrics.radius)
                    .strokeBorder(StudioDeskColors.highlight).allowsHitTesting(false)
            }
        }
    }

    private func fineTune(_ step: Int) {
        let current = session.channelSettings(owner: owner)
        let preset = AmateurPreset.maritimeMobile
        guard !busy, current.running,
              preset.matches(frequency: current.frequency, mode: current.mode) else { return }
        let center = Int(preset.frequency)
        let frequency = min(center + 1_000, max(center - 1_000, Int(current.frequency) + step))
        listen(UInt32(frequency), mode: preset.mode)
    }

    private func listen(_ frequency: UInt32, mode: ReceiverMode) {
        let id = receiverChoice.requestedID ?? (listening != nil && !secondary ? session.listeningReceiver?.id : nil)
        let device = session.receiverForChannel(frequency, mode: mode, owner: owner, requestedID: id)
        receiverChoice.run(on: device, session: session, continuing: listening != nil) { id in
            session.listenOnChannel(frequency, mode: mode, owner: owner, receiverID: id)
        }
    }
}
