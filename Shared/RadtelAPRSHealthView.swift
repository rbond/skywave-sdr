import SwiftUI

@MainActor struct RadtelAPRSHealthView: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var receiver: RadtelAPRS
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            Form {
                #if os(macOS)
                if studio {
                    HStack {
                        StudioStatus(label: receiver.phase.rawValue, color: receiver.connected ? .green : .secondary)
                        Spacer()
                        StudioMapMetric(title: "packets", value: receiver.packetCount, symbol: "waveform")
                        StudioMapMetric(title: "waiting", value: receiver.waitingMessageWrites, symbol: "envelope")
                    }
                    .studioDetailPanel(studio)
                }
                #endif
                Section("Connection health") { APRSConnectionHealthView { receiver.connectionHealth } }
                Section("Packet setup summary") { APRSSetupSummaryView { receiver.packetSetupSummary } }
                Section("Radtel \(receiver.transportLabel) KISS") {
                    LabeledContent("Session", value: receiver.phase.rawValue)
                    LabeledContent("Packets this session", value: "\(receiver.packetCount)")
                    LabeledContent("Transport bytes", value: "\(receiver.byteCount)")
                    if let time = receiver.lastDataAt { LabeledContent("Last transport data", value: time.formatted()) }
                    if let time = receiver.lastPacketAt { LabeledContent("Last valid APRS packet", value: time.formatted()) }
                    LabeledContent("Beacon access", value: receiver.accessLabel)
                    LabeledContent("Beacon submissions", value: "\(receiver.beaconHandoffs)")
                    LabeledContent("Messages / automatic ACKs", value: "\(receiver.messageHandoffs) / \(receiver.acknowledgementHandoffs) transport submissions")
                    LabeledContent("Waiting messages", value: "\(receiver.waitingMessageWrites)")
                    if let result = receiver.beaconResult { Text(result) }
                    Text(receiver.status)
                    Text("An open connection or arriving bytes alone do not prove valid APRS reception. A quiet RF channel can be normal. Start again explicitly after a disconnect; there is no automatic reconnect or connection fallback.")
                }
                Section("Connection capabilities") {
                    Text("KISS supplies AX.25 packets, not a hardware ID, frequency, battery, audio or I/Q. Identity comes from earlier Link setup and your endpoint selection. The selected endpoint cannot run Link and KISS together. An independent connection on the other transport can provide live state/tuning. One APRS connection is allowed per physical Radtel.")
                    Text(receiver.requiresForegroundTransmit ? "iPhone reception continues through Bluetooth notifications while backgrounded or locked. Transmit permissions and queued messages/ACKs are disabled when leaving the foreground; enable them explicitly after returning. A started write may require recovery. Process termination, Bluetooth loss or Stop ends reception without automatic reconnect." : "Enable APRS transmit in Radtel APRS Map’s connection controls to allow beacons and messages on the writable connection. Automatic ACKs have their own opt-in. Transport submission does not prove RF delivery; only a matching peer ACK confirms a message. Retries are bounded and cancelled on access/station/connection changes. Closing the map disables transmit while reception continues; Stop, disconnect, sleep or Quit closes the connection and retains ownership until close is confirmed. Movement beaconing requires a separate reviewed arm; radio-setting writes use a separate Link connection.")
                }
            }
            .studioDetailList(studio)
        }
    }
}
