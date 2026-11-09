import SwiftUI
import Combine

struct FMScanView: View {
    @ObservedObject var session: RadioSession
    @State private var threshold = 12.0
    @State private var dwell = 6.0
    @State private var hasReceiver = false
    @State private var selection: UInt32?
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Broadcast FM Scan").font(.title2.bold())
            Text("US FM band · One tuner: listening pauses while scanning and resumes afterward.").foregroundStyle(.secondary)
            HStack {
                Text("Signal threshold")
                Slider(value:$threshold,in:6...25,step:1).frame(width:140)
                Text("\(Int(threshold)) dB").monospacedDigit()
                Text("RDS wait")
                Picker("RDS wait",selection:$dwell) {
                    Text("3 seconds").tag(3.0); Text("6 seconds").tag(6.0); Text("12 seconds").tag(12.0)
                }.labelsHidden().frame(width:120)
                Spacer()
                Button(session.scanning && session.activeBand == .fm ? "Stop Scan" : "Start Scan") {
                    if session.scanning { session.cancelScan() }
                    else { session.startScan(threshold:Float(threshold),rdsSeconds:dwell) }
                }.buttonStyle(.borderedProminent)
                .disabled((session.scanning && session.activeBand != .fm) || (!session.scanning && !hasReceiver))
            }
            ProgressView(value:session.progress)
            Text(session.scanStatus).font(.callout)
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
            }.frame(minHeight:300)
            HStack {
                Text("Signal is an estimate. Candidates may include interference; RDS confirms a broadcast identity.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Listen to Selected") { if let selection { session.listen(selection) } }
                    .disabled(session.scanning || selection == nil)
            }
        }.padding(20).frame(minWidth:1000,minHeight:530)
        .onAppear { hasReceiver = !session.radio.snapshot().devices.isEmpty }
        .onReceive(Timer.publish(every:0.5,on:.main,in:.common).autoconnect()) { _ in
            hasReceiver = !session.radio.snapshot().devices.isEmpty
        }
        .onDisappear { if session.activeBand == .fm { session.cancelScan() } }
    }
}
