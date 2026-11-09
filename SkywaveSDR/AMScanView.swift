import SwiftUI
import Combine

struct AMScanView: View {
    @ObservedObject var session: RadioSession
    @State private var threshold=15.0
    @State private var selection: UInt32?
    @State private var hasReceiver=false
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Broadcast AM Scan").font(.title2.bold())
            Text("US AM band · 540–1700 kHz · 10 kHz steps").foregroundStyle(.secondary)
            Text("Listening pauses during a scan. Your previous station is restored afterward.").font(.callout)
            HStack {
                Text("Carrier threshold")
                Slider(value:$threshold,in:6...35,step:1).frame(width:180)
                Text("\(Int(threshold)) dB").monospacedDigit()
                Spacer()
                Button(session.scanning && session.activeBand == .am ? "Stop Scan" : "Start Scan") {
                    if session.scanning { session.cancelScan() }
                    else { session.startAMScan(threshold:Float(threshold)) }
                }.buttonStyle(.borderedProminent)
                .disabled((session.scanning && session.activeBand != .am) || (!session.scanning && !hasReceiver))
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
                Button("Listen to Selected") { if let selection { session.listen(selection,mode:.broadcastAM) } }
                    .disabled(session.scanning || selection == nil)
            }
        }.padding(20).frame(minWidth:760,minHeight:530)
        .onAppear { hasReceiver = !session.radio.snapshot().devices.isEmpty }
        .onReceive(Timer.publish(every:0.5,on:.main,in:.common).autoconnect()) { _ in hasReceiver = !session.radio.snapshot().devices.isEmpty }
        .onDisappear { if session.activeBand == .am { session.cancelScan() } }
    }
}
