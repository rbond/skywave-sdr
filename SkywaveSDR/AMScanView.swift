import SwiftUI
import Combine

struct AMScanView: View {
    @ObservedObject var session: RadioSession
    @State private var threshold=15.0
    @State private var selection: UInt32?
    @State private var receiverChoice = ServiceReceiverChoice()
    private let owner = "Broadcast AM"
    private var scanning: Bool { session.activeBand == .am }
    private var listening: Bool { session.channelReceiver(owner: owner) != nil }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Broadcast AM Scan").font(.title2.bold())
            Text("US AM band · 540–1700 kHz · 10 kHz steps").foregroundStyle(.secondary)
            ServiceReceiverPicker(session: session, choice: $receiverChoice,
                                  assigned: scanning || listening ? session.assignedReceiver : nil)
            HStack {
                Text("Carrier threshold")
                Slider(value:$threshold,in:6...35,step:1).frame(width:180)
                Text("\(Int(threshold)) dB").monospacedDigit()
                Spacer()
                Button(scanning ? "Stop Scan" : "Start Scan") {
                    if scanning { session.cancelScan() }
                    else {
                        let device = session.receiverForBroadcastScan(.am, requestedID: receiverChoice.requestedID)
                        receiverChoice.run(on: device, session: session) { id in
                            session.startAMScan(threshold: Float(threshold), receiverID: id)
                        }
                    }
                }.buttonStyle(.borderedProminent)
                .disabled(!scanning && (session.scanning || session.availableReceivers.isEmpty))
            }
            ProgressView(value:session.amProgress)
            Text(session.amStatus).font(.callout)
            Table(session.amResults,selection:$selection) {
                TableColumn("Frequency (kHz)") { Text("\($0.id/1000)").monospacedDigit() }.width(150)
                TableColumn("Carrier prominence") { Text(String(format:"+%.0f dB",$0.margin)) }.width(160)
                TableColumn("Mode") { _ in Text("AM · Mono") }
                TableColumn("Pin") { row in
                    StationPinButton(session: session, station: row.pinnedStation(mode: .broadcastAM))
                }.width(40)
            }.frame(minHeight:300)
            HStack {
                Text("Carrier estimates can include interference. Station names/RDS are unavailable in analog AM.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if listening {
                    ChannelAudioControls(session: session, owner: owner)
                    Button("Stop Listening") { session.stopChannel(owner: owner) }
                }
                Button("Listen to Selected") {
                    guard let selection else { return }
                    let device = session.receiverForChannel(selection, mode: .broadcastAM, owner: owner,
                                                            requestedID: receiverChoice.requestedID)
                    receiverChoice.run(on: device, session: session, continuing: listening) { id in
                        session.listenOnChannel(selection, mode: .broadcastAM, owner: owner, receiverID: id)
                    }
                }
                .disabled((session.scanning && !listening) || selection == nil)
            }
        }.padding(20).frame(minWidth:760,minHeight:530)
        .onDisappear { if scanning || listening { session.cancelScan() } }
    }
}
