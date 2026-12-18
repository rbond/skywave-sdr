import SwiftUI

/// All three entry points (including disconnected morning reports) use the
/// same live Desk. A saved sample cannot select a receiver or interrupt a run.
struct GuidedTuning {
    let session: RadioSession
    let fleet: DiscoveryFleet

    static func dial(_ entry: SignalDiscovery, mode: ReceiverMode) -> SignalDial? {
        guard entry.recording == nil, entry.frequency.isFinite,
              let hz = UInt32(exactly: entry.frequency.rounded()), hz > 0,
              hz <= UInt32.max - mode.tunerOffset,
              listeningModes.contains(mode) else { return nil }
        return SignalDial(frequency: hz, mode: mode)
    }

    static let listeningModes = ReceiverMode.allCases.filter { ![.adsb, .ais, .hdRadio].contains($0) }

    @MainActor
    func issue(_ entry: SignalDiscovery, mode: ReceiverMode) -> String? {
        guard let dial = Self.dial(entry, mode: mode) else { return "No tunable frequency in this sample." }
        guard let device = session.listeningReceiver, device.discoveryLabel == entry.receiver,
              session.selectedDevice == device.id else {
            return "Connect and select \(entry.receiver) in Receiver Desk first."
        }
        if let reason = session.phoneReceiverIssue(device) { return reason }
        if session.phoneOwns(device) { return "Skywave Remote is using this SDR." }
        if session.scanning || session.listeningBusy { return "Receiver Desk is busy." }
        if session.radio.snapshot().replaying { return "Finish replay in Receiver Desk before tuning." }
        let desk = SignalIDDesk.shared
        if desk.loading || desk.analyzing || desk.finishing { return "Finish the current Signal ID operation first." }
        if let hunt = fleet.hunts[device.physicalIdentity] {
            if hunt.recording != nil { return "Finish the recording on this receiver first." }
            return hunt.tuneIssue(dial, session)
        }
        return dial.issue(session)
    }

    @MainActor
    func tune(_ entry: SignalDiscovery, mode: ReceiverMode) -> Bool {
        guard issue(entry, mode: mode) == nil, let dial = Self.dial(entry, mode: mode) else { return false }
        dial.tune(session)
        return true
    }
}

extension EnvironmentValues {
    @Entry var guidedTuning: GuidedTuning? = nil
}

struct GuidedTuneButton: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    @Environment(\.guidedTuning) private var tuning
    let entry: SignalDiscovery
    let stopAudio: () -> Void
    @State private var presenting = false
    @State private var mode: ReceiverMode?
    @State private var tuned = false

    var body: some View {
        Button(tuned ? "Tune again…" : "Tune…", systemImage: "antenna.radiowaves.left.and.right") {
            presenting = true
        }
        .disabled(tuning == nil || entry.mode == nil)
        .help("Listen at this frequency now on the original receiver. Choose a listening mode before tuning.")
        .popover(isPresented: $presenting) {
            if let tuning, let original = entry.mode {
                let selected = mode ?? (original == .hdRadio ? .broadcastFM : original)
                VStack(alignment: .leading, spacing: 10) {
                    if studio {
                        StudioToolHeading(title: "Listen now · " + entry.observation.frequencyLabel,
                                          symbol: "radio", subtitle: entry.receiver)
                    } else {
                        Text("Listen now · " + entry.observation.frequencyLabel).font(.headline)
                        Text(entry.receiver)
                    }
                    Picker("Mode", selection: Binding(get: { selected }, set: { mode = $0 })) {
                        ForEach(GuidedTuning.listeningModes) { Text($0.rawValue).tag($0) }
                    }.studioToolPanel(studio)
                    Text("Tuning can start or move this receiver. A different transmission may be on the air now. This leaves your review unchanged.")
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        let reason = tuning.issue(entry, mode: selected)
                        VStack(alignment: .leading, spacing: 8) {
                            if let reason { Text(reason).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
                            HStack {
                                Button("Cancel") { presenting = false }
                                Spacer()
                                Button("Tune to " + entry.observation.frequencyLabel) {
                                    if tuning.tune(entry, mode: selected) {
                                        stopAudio()
                                        tuned = true
                                        presenting = false
                                    }
                                }.disabled(reason != nil).buttonStyle(.borderedProminent)
                            }
                        }
                    }
                }.frame(width: 340).padding().studioDetailCanvas(studio)
            }
        }
    }
}
