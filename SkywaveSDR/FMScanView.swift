import SwiftUI
import Combine

struct FMScanView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    @State private var threshold = 12.0
    @State private var dwell = 6.0
    @State private var receiverChoice = ServiceReceiverChoice()
    private let owner = "Broadcast FM"
    private var scanning: Bool { session.activeBand == .fm }
    private var listening: Bool { session.channelReceiver(owner: owner) != nil }
    @State private var selection: UInt32?
    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 10 : 14) {
            if studio {
                HStack {
                    StudioToolHeading(title: "Broadcast FM Scan", symbol: "dot.radiowaves.left.and.right",
                                      subtitle: "88.1–107.9 MHz · 200 kHz steps · RDS and stereo")
                    Spacer()
                    StudioStatus(label: scanning ? "Scanning" : listening ? "Listening" : "Scan idle",
                                 color: scanning || listening ? .green : .secondary)
                    Divider().frame(height: 24)
                    StudioMapMetric(title: session.results.count == 1 ? "result" : "results",
                                    value: session.results.count, symbol: "list.bullet")
                }
            } else {
                Text("Broadcast FM Scan").font(.title2.bold())
                Text("US FM band · 88.1–107.9 MHz · RDS and stereo detection").foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: studio ? 10 : 14) {
                ServiceReceiverPicker(session: session, choice: $receiverChoice,
                                      assigned: scanning || listening ? session.assignedReceiver : nil)
                HStack {
                    Text("Signal threshold")
                    Slider(value:$threshold,in:6...25,step:1).frame(width:140)
                    Text("\(Int(threshold)) dB").monospacedDigit()
                    Text("RDS wait")
                    Picker("RDS wait",selection:$dwell) {
                        Text("3 seconds").tag(3.0); Text("6 seconds").tag(6.0); Text("12 seconds").tag(12.0)
                    }.labelsHidden().frame(width:120)
                    Spacer()
                    Button(scanning ? "Stop Scan" : "Start Scan") {
                        if scanning { session.cancelScan() }
                        else {
                            let device = session.receiverForBroadcastScan(.fm, requestedID: receiverChoice.requestedID)
                            receiverChoice.run(on: device, session: session) { id in
                                session.startScan(threshold: Float(threshold), rdsSeconds: dwell, receiverID: id)
                            }
                        }
                    }.buttonStyle(.borderedProminent)
                    .disabled(!scanning && (session.scanning || session.availableReceivers.isEmpty))
                }
                if studio {
                    StudioScanProgress(running: scanning, progress: session.progress, status: session.scanStatus)
                } else {
                    ProgressView(value:session.progress)
                    Text(session.scanStatus).font(.callout)
                }
            }
            .studioToolPanel(studio, padding: 12)
            Table(session.results,selection:$selection) {
                TableColumn("MHz",value:\.frequency).width(65)
                TableColumn("Signal") { Text(String(format:"+%.0f dB",$0.margin)) }.width(75)
                TableColumn("Stereo") { Text($0.pilot ? "Yes" : "—") }.width(55)
                TableColumn("Station") { Text($0.rds.station.isEmpty ? "No name received" : $0.rds.station) }.width(min:100,ideal:140)
                TableColumn("PI") { row in Text(row.rds.pi.map { String(format:"%04X",$0) } ?? "—") }.width(55)
                TableColumn("Radio text") { Text($0.rds.text) }
                TableColumn("Pin") { row in
                    StationPinButton(session: session, station: row.pinnedStation(mode: .broadcastFM))
                }.width(40)
            }
            .frame(minHeight: studio ? 200 : 300)
            .studioDetailList(studio)
            .studioToolPanel(studio, padding: 0)
            .overlay {
                if studio && !scanning && session.results.isEmpty {
                    ContentUnavailableView("No scan results", systemImage: "waveform",
                        description: Text("Choose a receiver and start a scan to find stations."))
                        .allowsHitTesting(false)
                }
            }
            HStack {
                Text("Signal is an estimate. Candidates may include interference; RDS confirms a broadcast identity.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if listening {
                    ChannelAudioControls(session: session, owner: owner)
                    Button("Stop Listening") { session.stopChannel(owner: owner) }
                }
                Button("Listen to Selected") {
                    guard let selection else { return }
                    let device = session.receiverForChannel(selection, mode: .broadcastFM, owner: owner,
                                                            requestedID: receiverChoice.requestedID)
                    receiverChoice.run(on: device, session: session, continuing: listening) { id in
                        session.listenOnChannel(selection, mode: .broadcastFM, owner: owner, receiverID: id)
                    }
                }
                .disabled((session.scanning && !listening) || selection == nil)
            }
        }
        .padding(studio ? 14 : 20).frame(minWidth:1000,minHeight:530)
        .onDisappear { if scanning || listening { session.cancelScan() } }
        .studioToolWindow()
    }
}
