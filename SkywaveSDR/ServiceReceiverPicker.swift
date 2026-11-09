import SwiftUI

struct ServiceReceiverChoice {
    struct Interruption: Identifiable {
        let id = UUID()
        let receiverName: String
        let start: () -> Void
    }

    var requestedID: UInt32?
    var interruption: Interruption?

    @MainActor mutating func external(session: RadioSession, action: @escaping (UInt32?) -> Void) {
        let device = session.receiverForExternal(requestedID)
        run(on: device, session: session, action: action)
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
    @ObservedObject var session: RadioSession
    @Binding var choice: ServiceReceiverChoice
    let assigned: RadioDevice?
    var rtlOnly = false

    private var devices: [RadioDevice] {
        rtlOnly ? session.availableReceivers.filter { $0.family == .rtlSDR } : session.availableReceivers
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
            } else if rtlOnly && devices.isEmpty {
                Text("Connect an RTL-SDR").foregroundStyle(.secondary)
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
        .alert(item: $choice.interruption) { request in
            Alert(title: Text("Interrupt live listening?"),
                  message: Text("This service will use \(request.receiverName), which is currently playing in Receiver Desk."),
                  primaryButton: .default(Text("Continue"), action: request.start),
                  secondaryButton: .cancel())
        }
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
    }
}
