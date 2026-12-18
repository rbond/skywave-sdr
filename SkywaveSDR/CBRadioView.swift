import SwiftUI
import Combine

struct CBRadioView: View {
    @ObservedObject var session: RadioSession
    @State private var channel=19
    @State private var state=RadioSnapshot()
    @State private var rows:[[Float]]=[]
    @State private var receiverChoice = ServiceReceiverChoice()
    private let owner = ActivityService.cb.rawValue
    private var preset: CBChannel { CBChannel.all[channel-1] }
    private var monitoring: Bool { session.activeBand == .activity(.cb) }
    private var secondary: Bool { session.channelReceiver(owner: owner) != nil }
    private var busy: Bool { session.scanning && !monitoring && !secondary }
    private var active: Bool { !monitoring && !session.listeningBusy && state.running && state.mode == .cbAM }
    var body: some View {
        ScrollView {
        VStack(alignment:.leading,spacing:16) {
            HStack {
                Text("CB Radio").font(.title.bold())
                Spacer()
                Text(monitoring ? "Monitoring CB channels" : busy ? "Receiver in use" : active ? (state.squelchOpen ? "Receiving" : "Squelched") : "Stopped")
                    .foregroundStyle(active && state.squelchOpen ? .green : .secondary)
            }
            ServiceReceiverPicker(session: session, choice: $receiverChoice,
                                  assigned: monitoring || secondary ? session.assignedReceiver : active ? session.listeningReceiver : nil)
            if let issue = session.receiverRequestError { Text(issue).font(.callout).foregroundStyle(.orange) }
            AntennaGuideView(topic: .cb)
            HStack {
                Text("CHANNEL \(channel)").font(.title2.bold())
                Spacer()
                Text(preset.label).font(.system(size:30,design:.monospaced))
            }
            HStack {
                Text("Mode: AM").font(.headline)
                Spacer()
                Button(active || secondary ? "Stop" : "Listen") {
                    if active || secondary { session.stopChannel(owner: owner) } else { listen(preset.frequency) }
                }.buttonStyle(.borderedProminent).disabled(busy || session.availableReceivers.isEmpty)
                StationPinButton(session: session, station: PinnedStation(
                    frequency: preset.frequency, mode: .cbAM, name: "CB CH \(preset.id)"
                ), showLabel: true)
                ChannelAudioControls(session: session, owner: owner)
            }
            ReceiverSquelchView(session: session, device: receiver(for: preset.frequency), mode: .cbAM)
                .frame(maxWidth: 420, alignment: .leading)
            VoiceBandActivityView(session: session, service: .cb, devicesAvailable: !session.availableReceivers.isEmpty,
                                  receiverChoice: $receiverChoice,
                                  selected: preset.frequency) { frequency in
                guard let item = CBChannel.all.first(where: { $0.frequency == frequency }) else { return }
                channel = item.id
                rows.removeAll()
                listen(frequency)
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
        .onDisappear { if secondary { session.stopChannel(owner: owner) } }
        .onReceive(Timer.publish(every:0.05,on:.main,in:.common).autoconnect()) { _ in
            let next=session.channelSnapshot(owner: owner)
            if !monitoring && !session.listeningBusy, next.mode == .cbAM, let item=CBChannel.all.first(where:{$0.frequency == next.tunedFrequency}) { channel=item.id }
            if !monitoring && !session.listeningBusy && next.running && next.mode == .cbAM && next.frame != state.frame {
                if next.tunedFrequency != state.tunedFrequency { rows=[] }
                if !next.spectrum.isEmpty { rows.insert(next.spectrum,at:0); if rows.count>100 { rows.removeLast() } }
            }
            if monitoring || session.listeningBusy || next.mode != .cbAM { rows=[] }
            state=next
        }
    }

    private func receiver(for frequency: UInt32) -> RadioDevice? {
        let id = receiverChoice.requestedID ?? (active && !secondary ? session.listeningReceiver?.id : nil)
        return session.receiverForChannel(frequency, mode: .cbAM, owner: owner, requestedID: id)
    }

    private func listen(_ frequency: UInt32) {
        if monitoring { session.listenFromActivity(frequency, service: .cb); return }
        let device = receiver(for: frequency)
        receiverChoice.run(on: device, session: session, continuing: active) { id in
            session.listenOnChannel(frequency, mode: .cbAM, owner: owner, receiverID: id)
        }
    }
}
