import SwiftUI

struct KenwoodDigitalControls: View {
    @Environment(\.studioMapDetail) private var studio
    @Environment(\.kenwoodDeskInventory) private var inventory
    @ObservedObject var input: KenwoodDigitalInput
    @Binding var portID: String
    @Binding var audioID: String
    var receiveMode: KenwoodReceiveMode = .usb
    var output: KenwoodAudioOutput = .af
    @ObservedObject private var usage = KenwoodUseMonitor.shared
    @State private var ports: [SerialPacketPort] = []
    @State private var devices: [KenwoodAudioDevice] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if studio {
                HStack {
                    StudioSectionHeader(title: "Kenwood USB", symbol: "cable.connector")
                    Spacer()
                    Text("Band B · \(receiveMode.label) · \(output.label)")
                        .font(.callout.monospacedDigit()).foregroundStyle(StudioDeskColors.highlight)
                }
            }
            HStack {
                Picker("USB radio", selection: Binding(get: { input.active ? input.portID : portID }, set: { portID = $0 })) {
                    Text("Select TH-D74").tag("")
                    ForEach(ports) { Text($0.pickerName(in: ports) + (usage.use(for: $0.id).map { " · Busy: \($0.owner.rawValue)" } ?? "")).tag($0.id) }
                }
                Picker("USB audio", selection: Binding(get: { input.active ? input.audioID : audioID }, set: { audioID = $0 })) {
                    Text("Select Kenwood audio").tag("")
                    ForEach(devices) { Text($0.pickerName(in: devices) + (usage.use(for: $0.id).map { " · Busy: \($0.owner.rawValue)" } ?? "")).tag($0.id) }
                }
                Button("Refresh", action: refresh)
                KenwoodBatteryIndicator(portID: input.active ? input.portID : portID, current: input.receiving)
            }
            .disabled(input.active)
            KenwoodBandStatusView(portID: input.active ? input.portID : portID)
            if !input.active, let blocker = usage.startBlocker(for: portID) { Text(blocker).font(.callout).foregroundStyle(.orange) }
            Text("Uses Band B \(receiveMode.label) with USB \(output.label) output. Stop other Kenwood sessions first. Menu 980 must be COM + AF/IF Output. Stop restores the temporary tuning, VFO, mode, squelch and TNC settings. Both SDRs remain available.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .studioToolPanel(studio, padding: 8)
        .onAppear(perform: refresh)
    }

    private func refresh() {
        ports = (inventory?.ports ?? SerialPacketPort.discover()).filter(\.supportsKenwoodSetup)
        devices = inventory?.audioDevices ?? KenwoodAudioDevice.discover()
        guard !input.active, usage.use(for: portID) == nil else { return }
        if !ports.contains(where: { $0.id == portID }), ports.count == 1 { portID = ports[0].id }
        if !devices.contains(where: { $0.id == audioID }), devices.count == 1 { audioID = devices[0].id }
    }
}
