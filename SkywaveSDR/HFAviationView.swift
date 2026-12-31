import SwiftUI

struct HFAviationView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    @StateObject private var kenwood = KenwoodDigitalInput(monitorAudio: true)
    @ObservedObject private var usage = KenwoodUseMonitor.shared
    @AppStorage("HFAviationRegion") private var regionID = "NAT"
    @AppStorage("HFAviationService") private var serviceFilter = ""
    @AppStorage("HFAviationSource") private var source = DigitalReceiverSource.sdr
    @AppStorage("KenwoodDeskPort") private var portID = ""
    @AppStorage("KenwoodDeskAudio") private var audioID = ""
    @State private var directory: HFAviationDirectory?
    @State private var loadError: String?
    @State private var network = ""
    @State private var query = ""
    @State private var selection: String?
    @State private var receiverChoice = ServiceReceiverChoice()
    @State private var antenna = ReceiverAntenna.a
    @State private var starting = false
    @State private var tuneTask: Task<Void, Never>?
    @State private var activeChannel: HFAviationChannel?
    @State private var snapshot = RadioSnapshot()
    @State private var audio = KenwoodDeskAudioState()
    @State private var audioSessionID: UUID?
    @State private var lastStatus = "Choose a region and channel, then Tune."

    init(session: RadioSession, selectedID: String? = nil) {
        self.session = session
        _selection = State(initialValue: selectedID)
    }

    private var usesKenwood: Bool { source == .kenwood }
    private var assigned: RadioDevice? { session.assignedReceiver(for: .hfAviation) }
    private var active: Bool { starting || assigned != nil || kenwood.active }
    private var rows: [HFAviationChannel] {
        directory?.channels(region: regionID, service: HFAviationService(rawValue: serviceFilter), network: network, query: query) ?? []
    }
    private var selected: HFAviationChannel? { rows.first { $0.id == selection } }
    private var networks: [String] {
        Array(Set(directory?.groups.filter { $0.regions.contains(regionID) && (serviceFilter.isEmpty || $0.service.rawValue == serviceFilter) }.map(\.network) ?? [])).sorted()
    }
    private var displayedChannel: HFAviationChannel? { activeChannel ?? selected ?? rows.first }
    private var status: String {
        if let loadError { return loadError }
        if starting { return "Preparing the receiver…" }
        if usesKenwood {
            if kenwood.active { return kenwood.status }
            if let blocker = usage.startBlocker(for: portID) { return blocker }
        } else if assigned != nil { return session.hfAviationStatus }
        return lastStatus
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: studio ? 10 : 14) {
                header.studioToolPanel(studio)
                filters.studioToolPanel(studio)
                HSplitView {
                    regionMap.environment(\.colorScheme, .dark).frame(minWidth: 320, idealWidth: 400)
                    channelTable.studioDetailList(studio)
                        .studioToolPanel(studio, padding: 5)
                        .padding(.leading, studio ? 6 : 0).frame(minWidth: 610)
                }.frame(height: 330)
                if let selected { channelDetails(selected).studioToolPanel(studio) }
                receiverControls
                signal.studioToolPanel(studio)
                Text("Region markers identify broad air-route areas, not exact boundaries or reception range. HF reception depends on antenna, propagation and time of day. Published hours describe station service, not detected activity.")
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(studio ? 12 : 20)
        }
        .frame(minWidth: 1060, minHeight: 850).preferredColorScheme(studio ? nil : .dark)
        .onAppear {
            do {
                directory = try HFAviationDirectory.load()
                if directory?.regions.contains(where: { $0.id == regionID }) != true { regionID = "NAT" }
                if !serviceFilter.isEmpty, HFAviationService(rawValue: serviceFilter) == nil { serviceFilter = "" }
                loadError = nil
            } catch { loadError = "The bundled HF aviation directory could not be loaded: \(error.localizedDescription)" }
            antenna = session.selectedAntenna
        }
        .onChange(of: regionID) { _, _ in network = ""; selection = nil }
        .onChange(of: serviceFilter) { _, _ in network = ""; selection = nil }
        .onChange(of: network) { _, _ in selection = nil }
        .onReceive(Timer.publish(every: 0.2, on: .main, in: .common).autoconnect()) { _ in refreshSignal() }
        .onDisappear(perform: stop)
        .studioToolWindow()
    }

    private var header: some View {
        HStack {
            if studio {
                StudioToolHeading(title: "HF Aviation", symbol: "airplane.circle",
                                  subtitle: "Air-ground voice & VOLMET · Upper sideband · Receive only")
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Label("HF Aviation", systemImage: "airplane.circle").font(.title2.bold())
                    Text("Worldwide air-ground voice & VOLMET · Upper sideband · Receive only").foregroundStyle(.secondary)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text("\(directory?.regions.count ?? 0) regions · Offline frequency directory")
                if let date = directory?.verifiedDate { Text("Sources checked \(date)") }
            }.font(.caption).foregroundStyle(.secondary)
        }
    }

    private var filters: some View {
        VStack(spacing: 8) {
            HStack {
                Picker("Region", selection: $regionID) {
                    ForEach(directory?.regions ?? []) { Text("\($0.id) · \($0.name)").tag($0.id) }
                }.frame(width: 290)
                Picker("Service", selection: $serviceFilter) {
                    Text("All services").tag("")
                    ForEach(HFAviationService.allCases) { Text($0.rawValue).tag($0.rawValue) }
                }.frame(width: 235)
                Picker("Network", selection: $network) {
                    Text("All networks").tag("")
                    ForEach(networks, id: \.self) { Text($0).tag($0) }
                }.frame(maxWidth: 290)
                Spacer()
                if studio {
                    StudioMapMetric(title: rows.count == 1 ? "listing" : "listings", value: rows.count, symbol: "list.bullet")
                } else {
                    Text("\(rows.count) listings").font(.caption).foregroundStyle(.secondary)
                }
            }
            TextField("Search station, network or frequency in kHz", text: $query).textFieldStyle(.roundedBorder)
        }
    }

    private var regionMap: some View {
        HFAviationRegionMap(regions: directory?.regions ?? [], selection: $regionID)
    }

    private var channelTable: some View {
        Table(rows, selection: $selection) {
            TableColumn("kHz") { Text(String($0.frequency / 1_000)).monospacedDigit() }.width(58)
            TableColumn("Station / network") { channel in
                VStack(alignment: .leading, spacing: 2) {
                    Text(channel.title).lineLimit(1)
                    Text(channel.group.allocation ? "Regional allocation · station not specified" : channel.group.network)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }.help("\(channel.title) · \(channel.group.network)")
            }.width(min: 180, ideal: 235)
            TableColumn("Service / hours") { channel in
                VStack(alignment: .leading, spacing: 2) {
                    Text(channel.group.service.rawValue)
                        .foregroundStyle(channel.group.service == .volmet ? Color.orange : studio ? StudioDeskColors.highlight : .cyan)
                    Text(channel.group.hours).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }.help(channel.group.hours)
            }.width(min: 160, ideal: 190)
            TableColumn("USB") { channel in
                Button(activeChannel?.id == channel.id && active ? "Listening" : "Tune") { requestTune(channel) }
                    .disabled(!canTune(channel) || (active && activeChannel?.id == channel.id))
            }.width(75)
        }
        .overlay {
            if rows.isEmpty {
                ContentUnavailableView("No Matching Listings", systemImage: "airplane", description: Text(loadError ?? "Try another service, network or region. VOLMET coverage is limited to the station listings verified in this snapshot."))
            }
        }
    }

    private func channelDetails(_ channel: HFAviationChannel) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                if studio {
                    StudioSectionHeader(title: channel.title, symbol: "antenna.radiowaves.left.and.right")
                    Text("\(channel.frequencyLabel) USB").font(.headline.monospacedDigit())
                        .foregroundStyle(StudioDeskColors.highlight)
                } else {
                    Text("\(channel.title) · \(channel.frequencyLabel) USB").font(.headline)
                }
                Spacer()
                StationPinButton(session: session, station: PinnedStation(frequency: channel.frequency, mode: .aviationHF, name: "\(channel.title) · \(channel.group.network)"), showLabel: true)
                Button("Tune Selected") { requestTune(channel) }.disabled(!canTune(channel))
            }
            Text([channel.group.hours, channel.group.schedule, channel.group.notes].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let source = directory?.sources.first(where: { $0.id == channel.group.sourceID }) {
                HStack {
                    Link(source.name, destination: source.url)
                    Text(source.edition).foregroundStyle(.secondary)
                }.font(.caption)
            }
        }
    }

    private var receiverControls: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Picker("Source", selection: $source) {
                    ForEach(DigitalReceiverSource.allCases) { Text($0.rawValue).tag($0) }
                }.fixedSize().disabled(active)
                if let activeChannel { Text("\(activeChannel.title) · \(activeChannel.frequencyLabel) USB").font(.headline).lineLimit(1) }
                Spacer()
                Toggle("Mute", isOn: usesKenwood ? $kenwood.muted : session.usesSpareReceiver(for: .hfAviation) ? $session.channelMuted : $session.muted)
                    .toggleStyle(.button).disabled(usesKenwood ? !kenwood.active : assigned == nil)
                Slider(value: usesKenwood ? $kenwood.volume : session.usesSpareReceiver(for: .hfAviation) ? $session.channelVolume : $session.volume, in: 0...1)
                    .frame(width: 110).disabled(usesKenwood ? !kenwood.active : assigned == nil)
                if usesKenwood {
                    PlaybackEqualizerButton(equalizer: kenwood.playbackEqualizer)
                } else if let device = assigned ?? displayedChannel.flatMap(receiver(for:)) {
                    PlaybackEqualizerButton(equalizer: session.playbackEqualizer(for: device))
                }
                if active { Button("Stop", action: stop) }
            }
            if usesKenwood {
                KenwoodDigitalControls(input: kenwood, portID: $portID, audioID: $audioID, receiveMode: .usb)
            } else {
                HStack {
                    ServiceReceiverPicker(session: session, choice: $receiverChoice, assigned: assigned) { device in
                        displayedChannel.map { session.receptionIssue($0.frequency, mode: .aviationHF, receiver: device, antenna: antenna) == nil } ?? true
                    }
                    if receiverChoice.showsSDRplayInput(in: session, assigned: assigned,
                                                         candidate: displayedChannel.flatMap(receiver(for:))) {
                        SDRplayAntennaPicker(antenna: $antenna, supportsHighZ: true).disabled(active)
                    }
                    Spacer()
                    ReceiverSquelchButton(session: session, device: assigned ?? displayedChannel.flatMap(receiver(for:)), mode: .aviationHF)
                }
                if let channel = displayedChannel, let device = assigned ?? receiver(for: channel) {
                    ServiceReceiverGainControls(session: session, band: .hfAviation, receiver: device,
                        tunerFrequency: channel.frequency + ReceiverMode.aviationHF.tunerOffset, antenna: antenna,
                        gain: Binding(get: { session.hfAviationGain(for: device) }, set: { session.setHFAviationGain($0, for: device) }))
                }
            }
            HStack {
                let receiving = usesKenwood ? kenwood.receiving : assigned != nil && snapshot.receiving
                Label(receiving ? "Receiving" : active ? "Starting / stopping" : "Stopped", systemImage: "circle.fill")
                    .foregroundStyle(receiving ? Color.green : active ? .orange : .secondary)
                Text(status).lineLimit(2).foregroundStyle(.secondary)
            }.font(.caption)
            Text("Use an HF antenna. An RTL-SDR needs HF-capable hardware such as the Blog V4. Allocations and schedules do not guarantee a signal here.")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(12).studioInsetBackground(studio, opacity: 0.25, radius: 8)
    }

    private var signal: some View {
        let receiving = usesKenwood ? kenwood.receiving : assigned != nil && snapshot.receiving
        let bins = usesKenwood ? audio.spectrum : snapshot.spectrum
        let rate = usesKenwood ? UInt32(48_000) : snapshot.inputRate
        let frame = usesKenwood ? audio.frames : snapshot.frame
        let preview = active && !bins.isEmpty ? ReceiverSignalPreview(bins: bins, frame: frame, sampleRate: rate) : nil
        return VStack(alignment: .leading, spacing: 4) {
            ReceiverReadOnlySignalView(signal: preview,
                centerFrequency: usesKenwood ? nil : snapshot.running ? snapshot.tunedFrequency + snapshot.tunerOffset : nil,
                live: receiving, audioSpectrum: usesKenwood)
                .frame(height: 250)
                .id("\(source.rawValue):\(audioSessionID?.uuidString ?? String(snapshot.tuneEpoch))")
            Text(usesKenwood ? "USB AF audio spectrum · 0–24 kHz" : "RF I/Q spectrum · USB voice passband approximately 2.7 kHz")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func receiver(for channel: HFAviationChannel) -> RadioDevice? {
        if let assigned {
            return session.receptionIssue(channel.frequency, mode: .aviationHF, receiver: assigned, antenna: antenna) == nil ? assigned : nil
        }
        return session.receiverForDigitalReception(.hfAviation, frequency: channel.frequency, mode: .aviationHF,
            requestedID: receiverChoice.requestedID, antenna: antenna)
    }
    private func canTune(_ channel: HFAviationChannel) -> Bool {
        guard !starting else { return false }
        if usesKenwood {
            return !portID.isEmpty && !audioID.isEmpty && (kenwood.active || usage.startBlocker(for: portID) == nil)
        }
        return receiver(for: channel) != nil
    }
    private func requestTune(_ channel: HFAviationChannel) {
        guard canTune(channel) else { return }
        selection = channel.id
        if usesKenwood { begin(channel, receiverID: nil) }
        else {
            receiverChoice.run(on: receiver(for: channel), session: session, continuing: assigned != nil) { id in begin(channel, receiverID: id) }
        }
    }
    private func begin(_ channel: HFAviationChannel, receiverID: UInt32?) {
        guard !starting else { return }
        starting = true
        let useKenwood = usesKenwood, input = antenna
        let serial = kenwood.active ? kenwood.portID : portID, deviceAudio = kenwood.active ? kenwood.audioID : audioID
        tuneTask = Task {
            defer { starting = false; tuneTask = nil }
            await kenwood.stopAndWait()
            await session.stopHFAviationAndWait()
            guard !Task.isCancelled else { return }
            snapshot = RadioSnapshot(); audio = KenwoodDeskAudioState(); audioSessionID = nil
            activeChannel = channel
            if useKenwood {
                kenwood.start(session: session, owner: .hfAviation, mode: "\(channel.title) \(channel.frequencyLabel)",
                    frequency: channel.frequency, portID: serial, audioID: deviceAudio, receiveMode: .usb) { _, _ in }
                if !kenwood.active { lastStatus = kenwood.status; activeChannel = nil }
            } else if !session.startHFAviation(frequency: channel.frequency, station: channel.title, receiverID: receiverID, antenna: input) {
                lastStatus = session.hfAviationStatus; activeChannel = nil
            }
        }
    }
    private func stop() {
        tuneTask?.cancel()
        kenwood.stop(); session.stopHFAviation()
        activeChannel = nil; snapshot = RadioSnapshot(); audio = KenwoodDeskAudioState(); audioSessionID = nil
        lastStatus = "Reception stopped."
    }
    private func refreshSignal() {
        if assigned != nil { snapshot = session.snapshot(for: .hfAviation) }
        else { snapshot = RadioSnapshot() }
        if kenwood.active, let activity = session.kenwoodDigitalActivities.first(where: { $0.owner == .hfAviation && $0.portID == kenwood.portID }),
           session.kenwoodDigitalSignal.activityID == activity.id {
            audio = session.kenwoodDigitalSignal.audio; audioSessionID = activity.id
        } else { audio = KenwoodDeskAudioState(); audioSessionID = nil }
        if !starting, activeChannel != nil, !kenwood.active, assigned == nil {
            lastStatus = usesKenwood ? kenwood.status : session.hfAviationStatus
            activeChannel = nil
        }
    }
}
