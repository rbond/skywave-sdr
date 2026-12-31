import SwiftUI

struct ServiceReceiverChoice {
    struct Interruption: Identifiable {
        let id = UUID()
        let receiverName: String
        let start: () -> Void
    }

    var requestedID: UInt32?
    var interruption: Interruption?

    /// Input selection is a setup control. A named receiver can still be in the
    /// picker while another service owns it, or before a channel is selected.
    /// Keep start, gain and power decisions tied to the actual service route.
    @MainActor func showsSDRplayInput(in session: RadioSession, assigned: RadioDevice?,
                                     candidate: @autoclosure () -> RadioDevice?,
                                     allowUnresolvedAuto: Bool = false) -> Bool {
        if let assigned { return assigned.family == .sdrplay }
        if let requestedID {
            return session.availableReceivers.first { $0.id == requestedID }?.family == .sdrplay
        }
        if let device = candidate() { return device.family == .sdrplay }
        return allowUnresolvedAuto && session.availableReceivers.contains { $0.family == .sdrplay }
    }

    @MainActor mutating func tune(_ frequency: UInt32, mode: ReceiverMode, session: RadioSession,
                                  action: @escaping (UInt32?) -> Void) {
        let device = session.receiverForTuning(frequency, mode: mode, requestedID: requestedID)
        run(on: device, session: session, action: action)
    }

    @MainActor mutating func run(on device: RadioDevice?, session: RadioSession, continuing: Bool = false,
                      action: @escaping (UInt32?) -> Void) {
        let id = device?.id ?? requestedID
        if let device, device.id == session.listeningReceiver?.id,
           session.radio.snapshot().running, !continuing {
            interruption = Interruption(receiverName: device.name, start: { action(id) })
        } else {
            action(id)
        }
    }
}

struct ServiceReceiverPicker: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var session: RadioSession
    @Binding var choice: ServiceReceiverChoice
    let assigned: RadioDevice?
    var compatible: (RadioDevice) -> Bool = { _ in true }
    @State private var confirmedStart: (() -> Void)?

    private var devices: [RadioDevice] {
        session.availableReceivers.filter(compatible)
    }

    var body: some View {
        HStack(spacing: 12) {
            Picker("Receiver", selection: $choice.requestedID) {
                Text("Auto").tag(nil as UInt32?)
                ForEach(devices) { device in
                    Text(device.name).tag(Optional(device.id))
                }
            }
            .fixedSize()
            .disabled(assigned != nil || devices.isEmpty)
            .help("Auto prefers a compatible spare receiver.")

            if let assigned {
                Label(assigned.name, systemImage: "cable.connector")
                    .foregroundStyle(.secondary)
            } else if session.scanning, let device = session.assignedReceiver {
                Label("\(device.name) is in use", systemImage: "cable.connector")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
        .onAppear {
            session.updateReceiverSelection(session.radio.snapshot().devices)
            session.radio.discover()
        }
        .onChange(of: devices) { _, devices in
            if assigned == nil, let id = choice.requestedID, !devices.contains(where: { $0.id == id }) {
                choice.requestedID = nil
            }
        }
        .sheet(item: $choice.interruption, onDismiss: startConfirmedReception) { request in
            VStack(alignment: .leading, spacing: 12) {
                if studio {
                    Label("Interrupt live listening?", systemImage: "radio").font(.title3.bold())
                    VStack(alignment: .leading, spacing: 6) {
                        Text(request.receiverName).font(.headline).foregroundStyle(StudioDeskColors.highlight)
                        Text("Continuing will stop playback on this receiver in Receiver Desk.")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .studioDetailPanel(studio)
                } else {
                    Label("Interrupt live listening?", systemImage: "radio")
                        .font(.headline)
                    Text("This service will use \(request.receiverName), which is currently playing in Receiver Desk.")
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { choice.interruption = nil }
                        .keyboardShortcut(.cancelAction)
                    Button("Continue") {
                        confirmedStart = request.start
                        choice.interruption = nil
                    }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(20)
            .frame(width: 390)
            .studioDetailCanvas(studio)
        }
    }

    private func startConfirmedReception() {
        let start = confirmedStart
        confirmedStart = nil
        start?()
    }
}

struct SDRplayAntennaPicker: View {
    @Binding var antenna: ReceiverAntenna
    var supportsHighZ = false

    var body: some View {
        Picker("Input", selection: $antenna) {
            Text(ReceiverAntenna.a.label).tag(ReceiverAntenna.a)
            Text(ReceiverAntenna.b.label).tag(ReceiverAntenna.b)
            if supportsHighZ { Text(ReceiverAntenna.highZ.label).tag(ReceiverAntenna.highZ) }
        }
        .font(.callout)
        .fixedSize()
    }
}

struct ChannelAudioControls: View {
    @ObservedObject var session: RadioSession
    let owner: String

    var body: some View {
        let secondary = session.channelReceiver(owner: owner) != nil
        Toggle("Mute", isOn: secondary ? $session.channelMuted : $session.muted).toggleStyle(.button)
        Slider(value: secondary ? $session.channelVolume : $session.volume, in: 0...1) { Text("Volume") }
            .frame(width: 150)
        if let device = session.channelReceiver(owner: owner) ?? session.listeningReceiver {
            PlaybackEqualizerButton(equalizer: session.playbackEqualizer(for: device))
        }
    }
}
