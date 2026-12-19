import Combine
import SwiftUI

struct LocalListeningGuideView: View {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    @ObservedObject var refresh: FCCIndexRefreshController
    @Environment(\.openWindow) private var openWindow
    @StateObject private var location: NearbyLocation
    @State private var page = Source.receiver
    @State private var query = ""
    @State private var presetGroup = PresetGroup.weather
    @State private var hasReceiver = false
    @State private var lastRequestedScan: ScanBand?
    @State private var place = ""
    @State private var radius = 25.0
    @State private var analogOnly = false
    @State private var nearby: NearbySearch?
    @State private var lookup: Task<Void, Never>?
    @State private var lookupError: String?

    enum Source: String, CaseIterable {
        case receiver = "Receiver Results"
        case licensed = "Licensed Nearby"
        case presets = "Channel Presets"
    }

    init(session: RadioSession, refresh: FCCIndexRefreshController,
         source: Source = .receiver, location: NearbyLocation? = nil, initialSearch: NearbySearch? = nil) {
        self.session = session
        self.refresh = refresh
        _location = StateObject(wrappedValue: location ?? NearbyLocation())
        _page = State(initialValue: source)
        _nearby = State(initialValue: initialSearch)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: studio ? 10 : 16) {
            header.studioToolPanel(studio)
            HStack {
                if studio {
                    StudioToolTabs("Source", selection: $page, items: Source.allCases,
                                   title: { $0.rawValue }, symbol: {
                        switch $0 {
                        case .receiver: "waveform"
                        case .licensed: "location"
                        case .presets: "list.bullet.rectangle"
                        }
                    })
                } else {
                    Picker("Source", selection: $page) {
                        ForEach(Source.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 460)
                }

                Spacer()
                TextField("Filter by name or frequency", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 250)
            }

            Group {
                switch page {
                case .receiver: receiverResults
                case .licensed: licensedResults
                case .presets: presetResults
                }
            }
            .studioToolPanel(studio)
        }
        .padding(studio ? 14 : 22)
        .frame(minWidth: 830, minHeight: 520)
        .onAppear {
            updateReceiverAvailability()
            if !hasReceiver { session.radio.discover() }
            if page == .licensed && nearby == nil { searchLicenses() }
        }
        .onReceive(Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()) { _ in
            updateReceiverAvailability()
        }
        .onChange(of: page) { _, _ in query = "" }
        .onChange(of: location.busy) { _, busy in
            if !busy { searchLicenses() }
        }
        .onChange(of: radius) { _, _ in searchLicenses() }
        .onChange(of: analogOnly) { _, _ in searchLicenses() }
        .onChange(of: refresh.revision) { _, _ in
            if page == .licensed { searchLicenses() }
        }
        .onDisappear {
            lookup?.cancel()
            lookup = nil
        }
        .studioToolWindow()
    }

    private var header: some View {
        HStack(spacing: 13) {
            if studio {
                StudioToolHeading(title: "Local Listening Guide", symbol: "antenna.radiowaves.left.and.right",
                                  subtitle: "Find a signal, try it on your receiver, and pin it for later.")
            } else {
                Image(systemName: "antenna.radiowaves.left.and.right")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.cyan)
                    .frame(width: 48, height: 48)
                    .background(.cyan.opacity(0.13), in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Local Listening Guide").font(.title2.bold())
                    Text("Find a signal, try it on your receiver, and pin it for later.")
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if hasReceiver {
                if studio {
                    StudioStatus(label: "Receiver available", color: .green)
                } else {
                    Label("Receiver available", systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(.green)
                }
            } else {
                Button("Check Receiver", systemImage: "arrow.clockwise") { session.radio.discover() }
                    .disabled(session.scanning)
                    .help("Look for a connected SDR receiver")
            }
        }
    }

    private var receiverResults: some View {
        let fm = session.results.filter { row in
            let station = row.pinnedStation(mode: .broadcastFM)
            return matches(station.name, station.frequencyLabel, station.frequencyMHz, row.rds.text, "Broadcast FM")
        }
        let am = session.amResults.filter { row in
            let station = row.pinnedStation(mode: .broadcastAM)
            return matches(station.frequencyLabel, station.frequencyMHz, "Broadcast AM")
        }
        let identifiedFM = Set(session.results.map(\.id))
        let quickResults = session.fullFMSpectrum.map(SetupFMCandidate.from) ?? []
        let quickFM = quickResults.filter { candidate in
            let station = PinnedStation(frequency: candidate.id, mode: .broadcastFM, name: "Broadcast FM")
            return !identifiedFM.contains(candidate.id) && matches(station.frequencyLabel, station.frequencyMHz, station.name)
        }
        let fmRunning = session.activeBand == .fm
        let amRunning = session.activeBand == .am

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Detected by your receiver", systemImage: "waveform").font(.headline)
                Spacer()
                if fmRunning || amRunning {
                    Button("Stop Scan", action: session.cancelScan)
                } else {
                    Button("Scan AM") {
                        lastRequestedScan = .am
                        session.startAMScan(threshold: 15)
                    }
                        .disabled(!hasReceiver || session.scanning)
                    Button("Scan FM") {
                        lastRequestedScan = .fm
                        session.startScan(threshold: 12, rdsSeconds: 3)
                    }
                        .buttonStyle(.borderedProminent)
                        .disabled(!hasReceiver || session.scanning)
                }
            }
            if fmRunning || amRunning {
                ProgressView(value: fmRunning ? session.progress : session.amProgress)
                Text(fmRunning ? session.scanStatus : session.amStatus).font(.caption)
            } else if session.scanning {
                Text("Another scan is using the receiver.").font(.caption).foregroundStyle(.secondary)
            } else if let lastRequestedScan {
                Text(lastRequestedScan == .fm ? session.scanStatus : session.amStatus)
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Results come from recent sweeps and scans. An FM station name appears when the receiver decodes it from the broadcast.")
                .font(.caption).foregroundStyle(.secondary)
            if fm.isEmpty && am.isEmpty && quickFM.isEmpty {
                let hasResults = !session.results.isEmpty || !session.amResults.isEmpty || !quickResults.isEmpty
                emptyState(hasResults ? "No matching results" : "No receiver results yet",
                           icon: hasResults ? "magnifyingglass" : "waveform",
                           detail: hasResults ? "Try a different name or frequency." :
                            "Run an AM or FM scan. The receiver will return to its previous tuning afterward.")
            } else {
                List {
                    if !fm.isEmpty {
                        Section("Broadcast FM") {
                            ForEach(fm) { row in detectedRow(row, mode: .broadcastFM) }
                        }
                    }
                    if !quickFM.isEmpty {
                        Section("Quick FM Sweep") {
                            ForEach(quickFM) { candidate in
                                let station = PinnedStation(frequency: candidate.id, mode: .broadcastFM, name: "Broadcast FM")
                                let detail = String(format: "+%.0f dB above nearby noise · candidate", candidate.margin)
                                stationRow(title: station.name, frequency: station.frequencyLabel, detail: detail) {
                                    stationActions(station, verb: "Listen")
                                }
                            }
                        }
                    }
                    if !am.isEmpty {
                        Section("Broadcast AM") {
                            ForEach(am) { row in detectedRow(row, mode: .broadcastAM) }
                        }
                    }
                }
                .listStyle(.inset)
                .studioDetailList(studio)
                Text("A scan hit measures a signal above the surrounding spectrum. Listen to check for clear audio.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private func detectedRow(_ row: FMScanResult, mode: ReceiverMode) -> some View {
        let station = row.pinnedStation(mode: mode)
        let strength = String(format: "+%.0f dB above nearby spectrum", row.margin)
        let detail = row.rds.text.isEmpty ? strength : "\(strength) · \(row.rds.text)"
        return stationRow(title: station.name, frequency: station.frequencyLabel, detail: detail) {
            stationActions(station, verb: "Listen")
        }
    }

    @ViewBuilder private var licensedResults: some View {
        if refresh.info == nil {
            ContentUnavailableView {
                Label("FCC database not installed", systemImage: "externaldrive")
            } description: {
                Text("Download the FCC database in Nearby to look up licensed frequencies offline.")
            } actions: {
                Button("Open FCC Radio Listings") { openWindow(id: "nearby-radio") }
            }
        } else {
            installedLicenseResults
        }
    }

    private var installedLicenseResults: some View {
        let rows = nearby?.rows.filter { candidate in
            matches(candidate.licensee, candidate.callsign, candidate.frequencyLabel, candidate.city, candidate.support)
        } ?? []
        return VStack(alignment: .leading, spacing: 12) {
            Label("Licensed nearby", systemImage: "location").font(.headline)
            HStack {
                Button("Use My Location") { requestPlace { location.useCurrent() } }
                    .disabled(location.busy || lookup != nil)
                TextField("City, state or ZIP", text: $place)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 220)
                    .onSubmit { findPlace() }
                Button("Find Place", action: findPlace)
                    .disabled(location.busy || lookup != nil || place.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer()
                Picker("Within", selection: $radius) {
                    ForEach([10.0, 25, 50, 100], id: \.self) { Text("\(Int($0)) mi").tag($0) }
                }
                .frame(width: 125)
                Toggle("Analog candidates", isOn: $analogOnly)
            }
            Text(licenseStatus)
                .font(.callout)
                .foregroundStyle(lookupError == nil ? Color.secondary : Color.orange)
            if lookup != nil {
                ProgressView("Looking up nearby licenses")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if rows.isEmpty {
                emptyState(nearby == nil ? "Find licensed channels" : "No matching channels",
                           icon: "location.magnifyingglass",
                           detail: nearby == nil ? "Choose a location to search the downloaded FCC public safety index." :
                            "Try a wider radius or a different filter.")
            } else {
                List(rows) { candidate in
                    licensedRow(candidate)
                }
                .listStyle(.inset)
                .studioDetailList(studio)
            }
            Text("FCC records describe licensed sites and frequencies. Reception and current use need to be checked on air.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private var licenseStatus: String {
        if location.busy { return location.status }
        if lookup != nil { return "Searching the FCC index…" }
        if let lookupError { return lookupError }
        if let nearby {
            let count = nearby.total == nearby.rows.count ? "\(nearby.total) candidates" :
                "Showing the nearest \(nearby.rows.count) of \(nearby.total) candidates"
            return "\(location.fix?.label ?? "Nearby") · \(count)"
        }
        return location.status
    }

    private func licensedRow(_ candidate: NearbyFrequency) -> some View {
        let title = [candidate.licensee, candidate.callsign].first(where: { !$0.isEmpty }) ?? "FCC license candidate"
        let detail = [candidate.callsign, candidate.city, String(format: "%.1f mi", candidate.miles), candidate.support]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        let station = PinnedStation(frequency: candidate.frequency, mode: candidate.receiverMode, name: title)
        return stationRow(title: title, frequency: station.frequencyLabel, detail: detail) {
            if let url = candidate.licenseURL {
                Link("FCC License", destination: url).font(.caption)
            }
            if candidate.canTryAnalog {
                stationActions(station, verb: "Try Analog FM")
            }
        }
    }

    private func findPlace() {
        guard !place.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        requestPlace { location.locate(place) }
    }

    private func requestPlace(_ action: () -> Void) {
        guard !location.busy, lookup == nil else { return }
        nearby = nil
        lookupError = nil
        location.fix = nil
        action()
    }

    private func searchLicenses() {
        lookup?.cancel()
        lookup = nil
        nearby = nil
        lookupError = nil
        guard refresh.info != nil, !location.busy, let fix = location.fix else { return }
        let miles = radius
        let onlyAnalog = analogOnly
        lookup = Task {
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    try NearbyDatabase.query(location: fix, radius: miles, analogOnly: onlyAnalog)
                }.value
                guard !Task.isCancelled else { return }
                nearby = result
            } catch {
                guard !Task.isCancelled else { return }
                lookupError = error.localizedDescription
            }
            lookup = nil
        }
    }

    private var presetResults: some View {
        let stations = presetGroup.stations.filter { matches($0.name, $0.frequencyLabel, $0.mode.rawValue) }
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Channel presets", systemImage: "list.bullet.rectangle").font(.headline)
                Spacer()
                Picker("Service", selection: $presetGroup) {
                    ForEach(PresetGroup.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .frame(width: 195)
            }
            Text("These are channel presets. Local activity varies by frequency, antenna, and location.")
                .font(.caption).foregroundStyle(.secondary)
            if presetGroup == .weather {
                Button("Find Airport Weather", systemImage: "airplane") { openWindow(id: "aviation-wx") }
            }
            if stations.isEmpty {
                emptyState("No matching channels", icon: "magnifyingglass", detail: "Try a different name or frequency.")
            } else {
                List(stations) { station in
                    stationRow(title: station.name, frequency: station.frequencyLabel, detail: station.mode.rawValue) {
                        stationActions(station, verb: "Listen")
                    }
                }
                .listStyle(.inset)
                .studioDetailList(studio)
            }
        }
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private func stationRow<Actions: View>(title: String, frequency: String, detail: String,
                                            @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).lineLimit(1)
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Text(frequency)
                .font(studio ? .callout.monospaced().weight(.semibold) : .callout.monospacedDigit())
                .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
                .fixedSize()
            actions()
        }
        .padding(.vertical, 6)
    }

    private func stationActions(_ station: PinnedStation, verb: String) -> some View {
        HStack(spacing: 7) {
            StationPinButton(session: session, station: station)
            Button(verb) { session.listen(station.frequency, mode: station.mode) }
                .buttonStyle(.bordered)
                .disabled(!hasReceiver || session.scanning)
        }
        .controlSize(.small)
        .fixedSize()
    }

    private func emptyState(_ title: String, icon: String, detail: String) -> some View {
        ContentUnavailableView(title, systemImage: icon, description: Text(detail))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func matches(_ fields: String...) -> Bool {
        let filter = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return filter.isEmpty || fields.contains { $0.localizedStandardContains(filter) }
    }

    private func updateReceiverAvailability() {
        let available = !session.radio.snapshot().devices.isEmpty
        if available != hasReceiver { hasReceiver = available }
    }
}

private enum PresetGroup: String, CaseIterable {
    case weather = "Weather", cb = "CB", frs = "FRS", gmrs = "GMRS", murs = "MURS", railroad = "Railroad", amateur = "Amateur Radio"

    var stations: [PinnedStation] {
        switch self {
        case .weather:
            return WeatherChannel.all.map {
                PinnedStation(frequency: $0.frequency, mode: .weather, name: "NOAA \($0.name)")
            }
        case .cb:
            return CBChannel.all.map {
                PinnedStation(frequency: $0.frequency, mode: .cbAM, name: "CB CH \($0.id)")
            }
        case .frs:
            return voiceStations(.frs)
        case .gmrs:
            return voiceStations(.gmrs) + PersonalRadioChannel.inputs.map {
                PinnedStation(frequency: $0.frequency, mode: .gmrsFM, name: "GMRS Repeater Input \($0.id)")
            }
        case .murs:
            return voiceStations(.murs)
        case .railroad:
            return voiceStations(.railroad)
        case .amateur:
            return AmateurPreset.allCases.map(\.station)
        }
    }

    private func voiceStations(_ service: PersonalRadioService) -> [PinnedStation] {
        service.channels.map { channel in
            let name = service == .railroad ? String(format: "AAR %03d", channel.id) :
                "\(service.rawValue) CH \(channel.id)"
            return PinnedStation(frequency: channel.frequency, mode: service.mode, name: name)
        }
    }
}
