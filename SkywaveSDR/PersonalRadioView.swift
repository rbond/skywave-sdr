import SwiftUI
import Combine

struct PersonalRadioView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    let service: PersonalRadioService
    @State private var selected: UInt32=0
    @State private var state=RadioSnapshot()
    @State private var rows:[[Float]]=[]
    @State private var receiverChoice = ServiceReceiverChoice()
    @State private var antenna: ReceiverAntenna?
    @State private var antennaChange: Task<Void, Never>?
    private var activityService: ActivityService? { ActivityService(rawValue: service.rawValue) }
    private var owner: String { service.rawValue }
    private var monitoring: Bool { activityService.map { session.activeBand == .activity($0) } ?? false }
    private var channelAssignment: RadioDevice? { session.assignedReceiver(for: .channel(owner)) }
    private var busy: Bool { session.scanning && !monitoring && receiver(for: preset.frequency) == nil }
    private var canReadChannel: Bool { !monitoring && (!session.listeningBusy || channelAssignment != nil) }
    private var active: Bool { canReadChannel && state.running && state.mode == service.mode }
    private var input: ReceiverAntenna { antenna ?? (session.selectedAntenna == .b ? .b : .a) }
    private var channels: [PersonalRadioChannel] { service.channels + (service == .gmrs ? PersonalRadioChannel.inputs : []) }
    private var preset: PersonalRadioChannel { channels.first{$0.frequency==selected} ?? service.channels[0] }
    private func station(for item: PersonalRadioChannel) -> PinnedStation {
        PinnedStation(frequency: item.frequency, mode: service.mode, name: "\(service.rawValue) \(item.title)")
    }
    private var selectedStation: PinnedStation {
        if service == .gmrs, PersonalRadioChannel.inputs.contains(where: { $0.frequency == preset.frequency }) {
            return PinnedStation(frequency: preset.frequency, mode: service.mode, name: "GMRS R\(preset.id) IN")
        }
        return station(for: preset)
    }
    private func choose(_ item: PersonalRadioChannel) {
        if monitoring, let activityService {
            selectChannel(item)
            session.listenFromActivity(item.frequency, service: activityService)
            return
        }
        let input = input
        receiverChoice.run(on: receiver(for: item.frequency), session: session, continuing: active) { id in
            selectChannel(item)
            session.listenOnChannel(item.frequency, mode: service.mode, owner: owner, receiverID: id, antenna: input)
        }
    }

    private func receiver(for frequency: UInt32) -> RadioDevice? {
        let id = receiverChoice.requestedID ?? (active ? session.listeningReceiver?.id : nil)
        return session.receiverForChannel(frequency, mode: service.mode, owner: owner, requestedID: id, antenna: input)
    }

    private func selectChannel(_ item: PersonalRadioChannel) {
        selected = item.frequency
        rows.removeAll()
    }
    private func buttons(_ items:[PersonalRadioChannel], inputs:Bool=false)->some View {
        LazyVGrid(columns:Array(repeating:GridItem(.flexible()),count:service == .murs ? 5:8),spacing:8) {
            ForEach(items) { item in
                Button { choose(item) } label: {
                    VStack(spacing:3) {
                        Text(inputs ? "R\(item.id) IN" : service == .railroad ? String(format:"%03d",item.id) : "\(item.id)").font(.headline)
                        Text(String(format:"%.4f",Double(item.frequency)/1_000_000)).font(.caption2.monospacedDigit())
                    }.frame(maxWidth:.infinity).padding(.vertical,6)
                }
                .buttonStyle(.bordered)
                .tint(preset.frequency == item.frequency ? (studio ? StudioDeskColors.accent : .cyan) : .gray)
                .overlay {
                    if studio && preset.frequency == item.frequency {
                        RoundedRectangle(cornerRadius: 7).strokeBorder(StudioDeskColors.highlight).allowsHitTesting(false)
                    }
                }
                .contextMenu { stationPinMenu(session: session, station: station(for: item)) }
                .disabled(!monitoring && receiver(for: item.frequency) == nil)
            }
        }
    }
    var body: some View {
        ScrollView { content }
            .frame(minWidth: 900, minHeight: 720)
            .studioToolWindow()
    }

    private var symbol: String {
        switch service {
        case .marine: "ferry.fill"
        case .railroad: "tram.fill"
        case .gmrs, .frs, .murs: "radio.fill"
        }
    }

    private var bandSummary: String {
        let frequencies = channels.map(\.frequency)
        guard let low = frequencies.min(), let high = frequencies.max() else { return service.mode.rawValue }
        let range = String(format: "%.4f–%.4f MHz", Double(low) / 1e6, Double(high) / 1e6)
        return "\(channels.count) channels · \(range)"
    }

    private var status: String {
        if antennaChange != nil { return "Switching antenna…" }
        if monitoring { return "Monitoring channels" }
        if busy { return "Receiver in use" }
        if active { return state.squelchOpen ? "Receiving" : "Squelched" }
        return "Stopped"
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: studio ? 10 : 14) {
            let title = service == .marine ? "Marine VHF" : "\(service.rawValue) Radio"
            VStack(alignment: .leading, spacing: studio ? 9 : 14) {
                HStack {
                    if studio {
                        StudioToolHeading(title: title, symbol: symbol, subtitle: bandSummary)
                        Spacer()
                        StudioStatus(label: status, color: monitoring || active ? .green : .secondary)
                    } else {
                        Text(title).font(.title.bold())
                        Spacer()
                        Text(status).foregroundStyle(.secondary)
                    }
                }
                receiverControls
            }
            .studioToolPanel(studio)
            if let issue = session.receiverRequestError { Text(issue).font(.callout).foregroundStyle(.orange) }
            AntennaGuideView(topic: AntennaGuideTopic(service: service))
            VStack(alignment: .leading, spacing: studio ? 8 : 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(channelHeading).font(.title2.bold())
                        if let usage = preset.usage { Text(usage).font(.callout).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    Text(preset.label).font(.system(size: 28, weight: studio ? .semibold : .regular, design: .monospaced))
                        .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
                }
                HStack {
                    Text(service == .marine ? "Analog FM · 25 kHz channel spacing" :
                         service.mode.narrowVoice(at:preset.frequency) ? "FM · 12.5 kHz profile" : "FM · 20 kHz profile")
                    Spacer()
                    Button(active || channelAssignment != nil ? "Stop":"Listen") {
                        if active || channelAssignment != nil { session.stopChannel(owner: owner) }
                        else { choose(preset) }
                    }
                    .buttonStyle(.borderedProminent)
                    StationPinButton(session: session, station: selectedStation, showLabel: true)
                    ChannelAudioControls(session: session, owner: owner)
                }
                ReceiverSquelchView(session: session, device: channelAssignment ?? receiver(for: preset.frequency), mode: service.mode)
                    .frame(maxWidth: 420, alignment: .leading)
            }
            .studioToolPanel(studio, padding: 12)
            if service == .railroad {
                Text("US AAR 007–097 · Analog narrowband FM").font(.headline)
                ScrollView { buttons(service.channels) }.frame(height: 260)
                    .studioToolPanel(studio)
                Text("NXDN/digital railroad voice is not decoded. Channel use varies by railroad and location.").font(.caption).foregroundStyle(.secondary)
            } else if let activityService {
                VoiceBandActivityView(session: session, service: activityService, devicesAvailable: !session.availableReceivers.isEmpty,
                                      receiverChoice: $receiverChoice, antenna: input,
                                      selected: preset.frequency) { frequency in
                    if let item = channels.first(where: { $0.frequency == frequency }) { choose(item) }
                }
            }
            if service == .marine {
                HStack {
                    Text("U.S. voice channels · Receive only · CH 70 DSC and AIS are digital.")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Link("Coast Guard channel plan", destination: URL(string: "https://navcen.uscg.gov/us-vhf-channel-information")!)
                }
                .font(.caption)
            } else {
                Text("Right-click a channel to pin it. No CTCSS/DCS tone filtering.").font(.caption).foregroundStyle(.secondary)
            }
            if active || service == .railroad {
                SpectrumView(bins: active ? state.spectrum : []).frame(height: 160).studioMapCanvas(studio)
                WaterfallView(rows: rows).frame(height: service == .railroad ? 150 : 76).studioMapCanvas(studio)
                Text(active ? String(format: "Signal prominence +%.0f dB · station 128 kHz left of center", state.carrierMargin) : "Select a channel to listen.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(studio ? 14 : 20)
        .frame(minWidth: 900, minHeight: 720)
        .preferredColorScheme(studio ? nil : .dark)
        .disabled(antennaChange != nil)
        .onAppear { if selected==0 { selected=service.channels[0].frequency } }
        .onDisappear {
            antennaChange?.cancel()
            if channelAssignment != nil { session.stopChannel(owner: owner) }
        }
        .onReceive(Timer.publish(every:0.05,on:.main,in:.common).autoconnect()) { _ in
            let next=session.channelSnapshot(owner: owner)
            if canReadChannel && next.mode == service.mode && channels.contains(where:{$0.frequency==next.tunedFrequency}) { selected=next.tunedFrequency }
            if canReadChannel && next.running && next.mode == service.mode && next.frame != state.frame {
                if next.tunedFrequency != state.tunedFrequency { rows=[] }
                if !next.spectrum.isEmpty { rows.insert(next.spectrum,at:0); if rows.count>100 { rows.removeLast() } }
            }
            if !canReadChannel || next.mode != service.mode { rows=[] }; state=next
        }
    }

    private var receiverControls: some View {
        let assigned = monitoring ? session.assignedReceiver : channelAssignment ?? (active ? session.listeningReceiver : nil)
        let device = assigned ?? receiver(for: preset.frequency) ?? session.receiverForTuning(
            preset.frequency, mode: service.mode, requestedID: receiverChoice.requestedID, antenna: input
        )
        return HStack(spacing: 12) {
            ServiceReceiverPicker(session: session, choice: $receiverChoice, assigned: assigned)
            if receiverChoice.showsSDRplayInput(in: session, assigned: assigned, candidate: device) {
                SDRplayAntennaPicker(antenna: Binding(get: { input }, set: { changeAntenna($0, on: busy ? nil : assigned) }))
                    .pickerStyle(.menu)
                    .help(busy ? "Choose the SDRplay input for the next GMRS or personal radio session."
                          : "Switch the SDRplay input. Active reception briefly pauses and resumes.")
            }
        }
    }

    private func changeAntenna(_ input: ReceiverAntenna, on receiver: RadioDevice?) {
        guard input != self.input, antennaChange == nil else { return }
        antenna = input
        guard let receiver else { return }
        let frequency = preset.frequency
        rows.removeAll()
        antennaChange = Task { @MainActor in
            defer { antennaChange = nil }
            await session.changePersonalRadioAntenna(input, service: service, frequency: frequency, receiver: receiver)
        }
    }

    private var channelHeading: String {
        if let name = preset.name { return name }
        if service == .gmrs, PersonalRadioChannel.inputs.contains(where: { $0.frequency == preset.frequency }) {
            return "REPEATER INPUT \(preset.id)"
        }
        return "CHANNEL \(preset.id)"
    }
}

struct VoiceBandActivityView: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var session: RadioSession
    let service: ActivityService
    let devicesAvailable: Bool
    @Binding var receiverChoice: ServiceReceiverChoice
    var antenna: ReceiverAntenna? = nil
    let selected: UInt32
    let listen: (UInt32) -> Void
    @State private var attemptedAutoStart = false

    private var monitoring: Bool { session.activeBand == .activity(service) }
    private var busy: Bool { session.scanning && !monitoring }
    private var status: String {
        if !devicesAvailable { return "Connect a receiver to monitor this band." }
        if busy { return "The tuner is in use by another scan or monitor." }
        if monitoring { return session.activityStatus }
        if let error = session.activityError[service] { return error }
        return "Activity monitoring paused. Choose a channel to listen or resume the monitor."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if studio {
                    StudioSectionHeader(title: "Band activity", symbol: "waveform")
                    if monitoring {
                        let count = service.bands.flatMap(\.channels).filter {
                            (session.activityLevels[$0.frequency] ?? 0) >= ActivityBand.activeThreshold
                        }.count
                        StudioMapMetric(title: "active", value: count, symbol: "waveform.path")
                    }
                } else {
                    Label("Band Activity", systemImage: "waveform").font(.headline)
                }
                Spacer()
                Button(monitoring ? "Stop Monitor" : "Monitor Band") {
                    if monitoring { session.stopActivity(service) }
                    else {
                        let device = session.receiverForActivity(service, requestedID: receiverChoice.requestedID, antenna: antenna)
                        receiverChoice.run(on: device, session: session) { id in
                            session.monitorActivity(service, receiverID: id, antenna: antenna)
                        }
                    }
                }
                .disabled(busy || !devicesAvailable)
            }
            Text(status).font(.caption).foregroundStyle(.secondary)
            ForEach(service.bands) { band in
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text(band.title).font(.subheadline.weight(.semibold))
                            .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
                        Spacer()
                        Text(band.range).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: service == .marine ? 105 : 85), spacing: 6)], spacing: 6) {
                        ForEach(band.channels) { channel in channelTile(channel) }
                    }
                }
            }
            Text(service == .cb
                 ? "Active means a signal was detected recently. Select a channel to hear it in AM."
                 : "Active means a recent signal. The sweep can miss brief calls. Select a channel to pause and listen.")
                .font(.caption).foregroundStyle(.secondary)
            if monitoring { bandWaterfalls }
        }
        .padding(12)
        .studioInsetBackground(studio, opacity: 0.3)
        .onChange(of: devicesAvailable, initial: true) { _, available in
            guard available, !attemptedAutoStart else { return }
            attemptedAutoStart = true
            guard !session.scanning,
                  let device = session.receiverForActivity(service, requestedID: receiverChoice.requestedID, antenna: antenna),
                  device.id != session.listeningReceiver?.id || !session.radio.snapshot().running else { return }
            session.monitorActivity(service, receiverID: device.id, antenna: antenna)
        }
        .onDisappear { session.stopActivity(service) }
    }

    private var bandWaterfalls: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Waterfall").font(.subheadline.weight(.semibold))
                Spacer()
                Text(service == .cb ? "Newest at top" : "Newest at top · each band updates during its sweep")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 10) {
                ForEach(service.bands) { band in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(band.title).font(.caption)
                        WaterfallView(rows: session.activityWaterfalls[band.id] ?? [],
                                      historyDepth: RadioSession.activityHistoryDepth)
                            .frame(height: 64).studioMapCanvas(studio)
                            .accessibilityLabel("\(band.title) signal history")
                        let range = band.waterfallFrequencies
                        HStack {
                            Text(String(format: "%.4f", Double(range.lowerBound) / 1e6))
                            Spacer(minLength: 4)
                            Text(String(format: "%.4f MHz", Double(range.upperBound) / 1e6))
                        }
                        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func channelTile(_ channel: ActivityChannel) -> some View {
        let station = PinnedStation(frequency: channel.frequency, mode: service.mode,
                                    name: "\(service.rawValue) \(channel.title)")
        let level = monitoring ? session.activityLevels[channel.frequency] : nil
        let strong = (level ?? 0) >= ActivityBand.activeThreshold
        let frequency = Double(channel.frequency) / 1_000_000
        let frequencyText = String(format: service == .cb || service == .murs || service == .marine ? "%.3f" : "%.4f", frequency)
        let canListen = !busy || session.assignedReceiver(for: .channel(service.rawValue)) != nil ||
            (antenna != nil && session.receiverForChannel(channel.frequency, mode: service.mode, owner: service.rawValue,
                                                          requestedID: receiverChoice.requestedID, antenna: antenna) != nil)
        return Button { listen(channel.frequency) } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 3) {
                    Text(channel.title).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                    Spacer(minLength: 0)
                    if strong { Text("Active").font(.caption2).foregroundStyle(.green) }
                }
                Text(frequencyText).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                if let level {
                    ProgressView(value: Double(min(level, 36)), total: 36)
                        .tint(strong ? .green : .secondary)
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
        }
        .buttonStyle(.bordered)
        .tint(strong ? .green : !monitoring && selected == channel.frequency ? (studio ? StudioDeskColors.accent : .cyan) : .gray)
        .overlay {
            if studio && !monitoring && selected == channel.frequency {
                RoundedRectangle(cornerRadius: 7).strokeBorder(StudioDeskColors.highlight).allowsHitTesting(false)
            }
        }
        .disabled(!canListen || !devicesAvailable)
        .contextMenu { stationPinMenu(session: session, station: station) }
        .accessibilityLabel("\(channel.title), \(frequencyText) MHz\(channel.usage.map { ", " + $0 } ?? "")\(strong ? ", recent signal" : "")")
        .help("Listen on \(channel.title) · \(frequencyText) MHz\(channel.usage.map { " · " + $0 } ?? "")")
    }
}
