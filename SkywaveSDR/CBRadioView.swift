import SwiftUI
import Combine

struct CBRadioView: View {
    @ObservedObject var session: RadioSession
    @State private var channel=19
    @State private var state=RadioSnapshot()
    @State private var rows:[[Float]]=[]
    private var preset: CBChannel { CBChannel.all[channel-1] }
    private var active: Bool { !session.scanning && state.running && state.mode == .cbAM }
    var body: some View {
        ScrollView {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Text("CB Radio").font(.title.bold())
                Spacer()
                Text(session.scanning ? "Scanner is using the tuner" : active ? (state.squelchOpen ? "Receiving" : "Squelched") : state.running ? "Receiver on another band" : "Stopped")
                    .foregroundStyle(active && state.squelchOpen ? .green : .secondary)
            }
            AntennaGuideView(topic: .cb)
            HStack {
                Text("CHANNEL \(channel)").font(.title2.bold())
                Spacer()
                Text(preset.label).font(.system(size:30,design:.monospaced))
            }
            HStack {
                Text("Mode: AM").font(.headline)
                Spacer()
                Button(active ? "Stop" : "Listen") {
                    if active { session.radio.stop() } else { session.listen(preset.frequency,mode:.cbAM) }
                }.buttonStyle(.borderedProminent).disabled(session.scanning || state.devices.isEmpty)
                StationPinButton(session: session, station: PinnedStation(
                    frequency: preset.frequency, mode: .cbAM, name: "CB CH \(preset.id)"
                ), showLabel: true)
                Toggle("Mute",isOn:$session.muted).toggleStyle(.button)
                Text("Volume")
                Slider(value:$session.volume,in:0...1).frame(width:150)
                Text("\(Int(session.volume*100))%").monospacedDigit().frame(width:40)
            }
            HStack {
                Text("Squelch")
                Slider(value:$session.cbSquelch,in:0...35,step:1)
                Text(session.cbSquelch==0 ? "Off" : "\(Int(session.cbSquelch)) dB").frame(width:55)
            }
            VoiceBandActivityView(session: session, service: .cb, devicesAvailable: !state.devices.isEmpty,
                                  selected: preset.frequency) { frequency in
                guard let item = CBChannel.all.first(where: { $0.frequency == frequency }) else { return }
                channel = item.id
                rows.removeAll()
                session.listenFromActivity(frequency, service: .cb)
            }
            if active {
                SpectrumView(bins: state.spectrum).frame(height: 160)
                WaterfallView(rows: rows).frame(height: 76)
                Text(String(format: "Carrier prominence +%.0f dB · station 128 kHz left of spectrum center", state.carrierMargin))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.padding(20)
        }.frame(minWidth: 850, minHeight: 720)
        .preferredColorScheme(.dark)
        .onAppear { session.radio.discover() }
        .onReceive(Timer.publish(every:0.05,on:.main,in:.common).autoconnect()) { _ in
            let next=session.radio.snapshot()
            if !session.scanning, next.mode == .cbAM, let item=CBChannel.all.first(where:{$0.frequency == next.tunedFrequency}) { channel=item.id }
            if !session.scanning && next.running && next.mode == .cbAM && next.frame != state.frame {
                if next.tunedFrequency != state.tunedFrequency { rows=[] }
                if !next.spectrum.isEmpty { rows.insert(next.spectrum,at:0); if rows.count>100 { rows.removeLast() } }
            }
            if session.scanning || next.mode != .cbAM { rows=[] }
            state=next
        }
    }
}
