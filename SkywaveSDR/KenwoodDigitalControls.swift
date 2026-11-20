import SwiftUI

struct KenwoodDigitalControls: View {
    @ObservedObject var input: KenwoodDigitalInput
    @Binding var portID: String
    @Binding var audioID: String
    var receiveMode: KenwoodReceiveMode = .usb
    @State private var ports: [SerialPacketPort] = []
    @State private var devices: [KenwoodAudioDevice] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("USB radio", selection: Binding(get: { input.active ? input.portID : portID }, set: { portID = $0 })) {
                    Text("Select TH-D74").tag("")
                    ForEach(ports) { Text($0.name).tag($0.id) }
                }
                Picker("USB audio", selection: Binding(get: { input.active ? input.audioID : audioID }, set: { audioID = $0 })) {
                    Text("Select Kenwood audio").tag("")
                    ForEach(devices) { Text($0.name).tag($0.id) }
                }
                Button("Refresh", action: refresh)
                KenwoodBatteryIndicator(portID: input.active ? input.portID : portID, current: input.receiving)
            }
            .disabled(input.active)
            Text("Uses Band B \(receiveMode.label) with USB audio. Stop other Kenwood sessions first. Menu 980 must be COM + AF/IF Output. Stop restores the temporary tuning, VFO, mode, squelch and TNC settings. Both SDRs remain available.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear(perform: refresh)
    }

    private func refresh() {
        ports = SerialPacketPort.discover().filter(\.supportsKenwoodSetup)
        devices = KenwoodAudioDevice.discover()
        if !ports.contains(where: { $0.id == portID }), ports.count == 1 { portID = ports[0].id }
        if !devices.contains(where: { $0.id == audioID }), devices.count == 1 { audioID = devices[0].id }
    }
}
