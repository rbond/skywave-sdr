import SwiftUI
import Combine
import AppKit

struct HDWeatherView: View {
    @State private var receiverChoice = ServiceReceiverChoice()
    @ObservedObject var session:RadioSession
    @State private var state=RadioSnapshot()
    @State private var frequency="94.900"
    @State private var selected=0
    @State private var playing=false
    @State private var error:String?
    @State private var tick=0
    @State private var now=Date()
    private let owner = "HD Radio Weather"
    private var searching: Bool { session.activeBand == .weather }
    private var secondary: Bool { session.channelReceiver(owner: owner) != nil }
    private var frames:[HDWeatherFrame] { state.hd.weather.frames }
    private var frame:HDWeatherFrame? { frames.isEmpty ? nil:frames[min(selected,frames.count-1)] }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            HStack {
                Text("HD Radio Weather").font(.title2.bold()); Spacer()
                Text(state.mode == .hdRadio && state.running ? state.hd.synchronized ? "Digital lock":"Acquiring digital signal…":"HD reception stopped").foregroundStyle(.secondary)
            }
            ServiceReceiverPicker(session: session, choice: $receiverChoice,
                                  assigned: searching || secondary ? session.assignedReceiver : nil)
            HStack {
                TextField("HD station MHz",text:$frequency).frame(width:120).onSubmit{tune()}
                Text("MHz")
                Button("Tune HD Station") { tune() }.disabled((session.scanning && !secondary) || session.availableReceivers.isEmpty)
                if secondary { Button("Stop Listening") { session.stopChannel(owner: owner) } }
                Spacer()
                Text(state.hd.station).font(.headline)
                Toggle("Mute audio",isOn: secondary ? $session.channelMuted : $session.muted).toggleStyle(.button)
            }
            Text(error ?? "Tune a local HD station carrying HERE weather data. Images may take several minutes; not every HD station carries them.")
                .font(.callout).foregroundStyle(error == nil ? Color.secondary:Color.orange)
            HStack {
                Button(searching ? "Stop Weather Reception":"Find Weather Station") {
                    if searching { session.cancelScan() }
                    else {
                        receiverChoice.tune(98_000_000, mode: .hdRadio, session: session) { id in
                            playing = false
                            session.findWeatherStation(receiverID: id)
                        }
                    }
                }.disabled((session.scanning && !searching) || session.availableReceivers.isEmpty)
                if let preset=session.weatherPreset {
                    Button(String(format:"Saved Weather · %.1f MHz",Double(preset)/1_000_000)) {
                        frequency=String(format:"%.3f",Double(preset)/1_000_000)
                        tune()
                    }.disabled(session.scanning && !secondary)
                }
                Spacer()
                if session.activeBand == .weather { ProgressView(value:session.weatherSearchProgress).frame(width:180) }
            }
            Text(session.weatherSearchStatus).font(.callout).foregroundStyle(.secondary)
            Text("Search checks 100 FM channels, allowing 8 seconds for HD lock and 2 minutes for weather on each locked station. It can take 15 minutes or longer. Search audio is muted; finding an image leaves that station tuned.")
                .font(.caption).foregroundStyle(.secondary)
            if let frame,let image=NSImage(data:frame.data) {
                HStack {
                    Text("Broadcast: \(frame.broadcast.formatted(date:.abbreviated,time:.standard))")
                    Spacer()
                    Text(frame.stale(at:now) ? "STALE — over 20 minutes old or invalid time":"Received weather image")
                        .foregroundStyle(frame.stale(at:now) ? Color.orange:Color.green)
                }.font(.caption)
                Image(nsImage:image).resizable().interpolation(.high).scaledToFit()
                    .frame(maxWidth:.infinity,minHeight:300,maxHeight:.infinity)
                    .background(Color(white:0.12)).clipShape(RoundedRectangle(cornerRadius:8))
                HStack {
                    Button("Previous") { playing=false; selected=max(0,selected-1) }.disabled(selected==0)
                    Button(playing ? "Pause":"Animate") { playing.toggle() }.disabled(frames.count<2)
                    Button("Next") { playing=false; selected=min(frames.count-1,selected+1) }.disabled(selected>=frames.count-1)
                    Button("Latest") { playing=false; selected=frames.count-1 }
                    Spacer(); Text("\(selected+1) / \(frames.count) frames")
                }
                Text(String(format:"Bounds: N %.3f · W %.3f · S %.3f · E %.3f",frame.north,frame.west,frame.south,frame.east)).font(.caption.monospaced())
                Text("Received \(frame.received.formatted(date:.abbreviated,time:.standard)) · \(frame.name)").font(.caption).foregroundStyle(.secondary)
            } else {
                VStack(spacing:14) {
                    Image(systemName:"cloud.rain").font(.system(size:54)).foregroundStyle(.secondary)
                    Text("No weather images received yet").font(.headline)
                    Text("Stay tuned with digital lock. You can keep listening to HD audio while data arrives.").foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity,minHeight:330,maxHeight:.infinity)
            }
            Text("Weather frames \(frames.count) · traffic images \(state.hd.weather.trafficImages) · rejected images \(state.hd.weather.rejected)").font(.caption.monospaced()).foregroundStyle(.secondary)
            Text("Received over the air; no Internet weather feed or basemap is substituted. Frames are kept in memory for this tuned station. Retuning clears them. Not a live emergency-alert service.").font(.caption).foregroundStyle(.secondary)
        }.padding(20).frame(minWidth:950,minHeight:650)
        .onReceive(Timer.publish(every:0.25,on:.main,in:.common).autoconnect()) { _ in
            let next = searching ? session.snapshot(for: .weather) : session.channelSnapshot(owner: owner)
            let oldCount=frames.count
            let latestID=frames.last?.id
            state=next; now=Date(); tick += 1
            if !playing && frames.last?.id != latestID { selected=max(0,frames.count-1) }
            if selected>=frames.count { selected=max(0,frames.count-1) }
            if playing && tick%3==0,let region=frame {
                let matches=frames.indices.filter { frames[$0].north==region.north && frames[$0].west==region.west && frames[$0].south==region.south && frames[$0].east==region.east }
                if let index=matches.firstIndex(of:selected),!matches.isEmpty { selected=matches[(index+1)%matches.count] }
            }
            if oldCount>0 && frames.isEmpty { playing=false }
        }
        .onDisappear { if searching || secondary { session.cancelScan() } }
        .onAppear {
            state=session.radio.snapshot()
            if state.mode == .hdRadio && state.tunedFrequency>0 { frequency=String(format:"%.3f",Double(state.tunedFrequency)/1_000_000) }
        }
    }
    private func tune() {
        guard let mhz=Double(frequency),mhz.isFinite,mhz>=87.5,mhz<=108 else { error="Enter an FM station frequency from 87.5 to 108 MHz."; return }
        guard !session.scanning || secondary else { return }
        let value = UInt32((mhz * 1_000_000).rounded())
        let device = session.receiverForChannel(value, mode: .hdRadio, owner: owner, requestedID: receiverChoice.requestedID)
        receiverChoice.run(on: device, session: session, continuing: secondary) { id in
            error = nil
            playing = false
            session.listenOnChannel(value, mode: .hdRadio, owner: owner, receiverID: id)
            error = session.receiverRequestError
        }
    }
}
