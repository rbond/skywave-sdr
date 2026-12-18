import SwiftUI
import Combine

struct ShortwaveIntelligenceView: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    enum Section: String, CaseIterable {
        case bets = "Best bets", carriers = "Carriers", upcoming = "Next hour", map = "World map", history = "History", log = "DX logbook"
    }
    @ObservedObject var session: RadioSession
    @ObservedObject var hunt: SignalHunt
    @Binding var section: Section
    @StateObject private var journal: SignalJournal
    @State private var history: ShortwaveHistory?
    @State private var starts = [ShortwaveStart]()
    @State private var picks = [ShortwavePick]()
    @State private var selection: Int?
    @State private var search = ""
    @State private var liveOnly = false
    @State private var showAlerts = false
    @State private var draft: SignalJournalDraft?
    @State private var pendingOnly = false
    @State private var logSearch = ""
    @State private var refreshed = Date.distantPast
    @State private var version = 0
    @Environment(\.openWindow) private var openWindow

    init(session: RadioSession, hunt: SignalHunt, section: Binding<Section>) {
        self.session = session
        self.hunt = hunt
        _section = section
        _journal = StateObject(wrappedValue: SignalJournal(store: hunt.journalStore))
    }

    private struct Request: Equatable {
        let minute: Int
        let guide: UUID
        let source: DiscoverySource
        let location: SpectrumLocation?
        let version: Int
    }

    var body: some View {
        TimelineView(.everyMinute) { tick in
            let request = Request(minute: Int(tick.date.timeIntervalSince1970 / 60), guide: hunt.index.scheduleID,
                                  source: hunt.discoverySource, location: hunt.directory.location, version: version)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    SignalHuntTabs(selection: $section, accessibilityName: "Shortwave", itemWidth: 86)
                    Spacer(minLength: 4)
                    Text(String(SignalDiscovery.utc(tick.date).dropFirst(11).prefix(5)) + " UTC").monospacedDigit().font(.caption)
                    Text(hunt.index.season.map { "HFCC " + $0 } ?? "No schedule").font(.callout).lineLimit(1)
                    Button(hunt.updating ? "Updating…" : "Update HFCC") {
                        Task { await hunt.refreshGuide() }
                    }.disabled(hunt.updating).controlSize(.small)
                        .help("Download the current shortwave schedule. Requires internet access.")
                    Button("Refresh", systemImage: "arrow.clockwise") { version += 1 }
                        .controlSize(.small).labelStyle(.iconOnly).help("Recalculate rankings using the loaded schedule and local history")
                    SkywaveHelpButton(helpTopic, status: helpStatus, compact: true)
                }.frame(height: 26)
                switch section {
                case .bets, .map: shortlist
                case .upcoming: ShortwaveOutlook(hunt: hunt, session: session, upcoming: starts)
                case .carriers: ShortwaveCarriers(hunt: hunt, session: session, picks: picks, draft: $draft)
                case .history:
                    ShortwaveHistoryPanel(source: hunt.discoverySource, history: history,
                                          journal: journal, issue: hunt.notebook.issue)
                case .log:
                    DXLogbookPanel(journal: journal, broadcasts: hunt.index.broadcasts,
                                   pendingOnly: $pendingOnly, logSearch: $logSearch)
                }
            }
            .padding(14)
            .task(id: request) {
                let broadcasts = hunt.index.broadcasts
                let now = Date()
                await hunt.notebook.load()
                let windows = hunt.notebook.windows
                let result = await Task.detached(priority: .utility) {
                    let summary = ShortwaveHistory(windows, source: request.source, at: now)
                    let ranked = ShortwavePick.rank(broadcasts, at: now, listener: request.location, history: summary)
                    return (summary, ranked, ShortwaveStart.nextHour(broadcasts, at: now))
                }.value
                guard !Task.isCancelled else { return }
                history = result.0
                picks = result.1
                starts = result.2
                refreshed = now
            }
        }
        .task(id: section) {
            if section == .history || section == .log { await journal.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .huntSaved)) { _ in
            if section == .log { Task { await journal.refresh() } }
        }
        .onChange(of: hunt.index.scheduleID) { selection = nil; picks = [] }
        .sheet(item: $draft) { SignalDiscoveryEditor(journal: journal, draft: $0) }
    }

    private var helpTopic: SkywaveHelpTopic {
        switch section {
        case .bets: .bestBets
        case .carriers: .carriers
        case .upcoming: .nextHour
        case .map: .worldMap
        case .history: .history
        case .log: .logbook
        }
    }

    private var helpStatus: String? {
        switch section {
        case .bets, .map:
            if refreshed == .distantPast { return "Skywave is checking the loaded schedule." }
            if hunt.index.broadcasts.isEmpty { return "Choose Update HFCC while online to download the schedule for offline browsing." }
            let listings = shortlistRows.rows
            if listings.isEmpty {
                if !search.isEmpty { return "Clear the search first. Best bets and World map share the search field and Live only setting." }
                if liveOnly {
                    let count = hunt.signals.count
                    let why = section == .map ? "World map requires a current carrier match with a known transmitter location."
                        : "Best bets requires a current or recently lost carrier matching an active HFCC listing."
                    let next = liveIssue ?? "Check Carriers or turn off Live only to browse scheduled broadcasts."
                    let receiver = count == 1 ? "This SDR has one live detection." : "This SDR has \(count) live detections."
                    return "\(receiver) \(why) \(next)"
                }
                return section == .map ? "No active listings have transmitter locations. Check Best bets for broadcasts without map coordinates."
                    : "Check Next hour for later starts or update the HFCC schedule while online."
            }
            if section == .map && hunt.directory.location == nil {
                return "Apply a listening location in Explorer to draw a path from your receiver to the selected transmitter."
            }
            return guidance
        case .carriers:
            return liveIssue ?? "Only carriers without a current schedule match appear here. Choose All to see both near and unmatched carriers."
        case .upcoming:
            if hunt.index.broadcasts.isEmpty { return "Choose Update HFCC while online to load future starts." }
            if starts.isEmpty { return "There are no starts in the next 60 minutes in the loaded schedule. Check Best bets for broadcasts already on air." }
        case .history:
            if history?.bands.isEmpty == true {
                return "No qualifying Shortwave AM tracks for \(hunt.options.setup.label) yet. Check Profiles and collect detections in Shortwave AM."
            }
        case .log:
            if !journal.warning.isEmpty { return journal.warning }
            if !logSearch.isEmpty { return "The search applies to both lists. Clear it when switching between Confirmed DX and From journal to see every entry." }
            if pendingOnly { return "From journal shows eligible entries awaiting DX confirmation. Choose Log DX… when you can verify the station." }
            if !journal.entries.contains(where: { $0.confirmedDX != nil }) {
                return "No confirmed DX reports yet. Choose From journal to review saved shortwave observations."
            }
        }
        return nil
    }

    private var liveIssue: String? {
        if hunt.index.season != ShortwaveSchedule.season(at: .now) { return "Update HFCC to load this season’s broadcasts." }
        if !hunt.index.broadcasts.contains(where: { $0.country != nil && $0.transmitter != nil }) {
            return "Update HFCC to add transmitter locations and countries to the cached schedule."
        }
        if !hunt.enabled || !hunt.shortwaveEnabled(.shortwaveAM) {
            return "Enable Detect Signals and Shortwave Hunting Mode for carrier matches and alerts."
        }
        if let patrol = hunt.overnight.patrol {
            if patrol.clock.waiting { return "Band patrol will resume at the next scheduled window." }
            if patrol.tuningSince != nil { return "Band patrol is tuning this receiver…" }
        }
        if hunt.detector.floor == nil || hunt.snapshot(session).mode != .shortwaveAM {
            return "Start live Shortwave AM in Receiver Desk for carrier matches and alerts."
        }
        return nil
    }

    private var guidance: String {
        if let liveIssue { return liveIssue }
        if hunt.directory.location == nil { return "Apply a listening location in Explorer for distances and paths. Save it in Insights → Profiles." }
        return "Live matches are within 1 kHz in this capture. A carrier alone cannot confirm the station."
    }

    private var shortlistRows: (live: [Int: LiveSignalRow], rows: [ShortwavePick]) {
        let evidence = ShortwavePick.evidence(hunt.liveHistory.rows, guide: hunt.index.scheduleID)
        let live = section == .map ? evidence.filter { $0.value.isLive } : evidence
        let matches = picks.filter { pick in
            let s = pick.station
            return search.isEmpty || ([s.broadcaster, s.country ?? "", s.site, pick.khz] + s.languages)
                .contains { $0.localizedStandardContains(search) }
        }
        let rows = ShortwavePick.ordered(matches, live: live, liveOnly: liveOnly)
        return (live, section == .map ? rows.filter { $0.station.transmitter != nil } : rows)
    }

    private var shortlist: some View {
        let (live, mapped) = shortlistRows
        let chosen = mapped.first { $0.id == selection } ?? mapped.first
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                TextField("Station, country, site, language or kHz", text: $search).textFieldStyle(.roundedBorder)
                Toggle("Live only", isOn: $liveOnly)
                    .help("Best bets includes recently lost matches for the persistence interval set in Live. World map shows current matches only.")
                Text("\(mapped.count) listings").monospacedDigit().frame(width: 92)
                Button("Arrivals", systemImage: hunt.scheduleAlerts ? "bell.fill" : "bell.slash") { showAlerts = true }
                    .popover(isPresented: $showAlerts) { arrivals }
                Button("Guide") { openWindow(id: "shortwave-guide") }
            }.studioToolPanel(studio, padding: 8)
            Text(guidance).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            if let chosen {
                HStack(alignment: .top, spacing: 12) {
                    if section == .map {
                        ShortwaveWorldMap(picks: mapped, selected: chosen, live: Set(live.keys),
                                          listener: hunt.directory.location, now: refreshed, selection: $selection).equatable()
                            .studioToolPanel(studio, padding: 4)
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                LazyVStack(spacing: 2) {
                                    ForEach(mapped) { pick in
                                        Button {
                                            selection = pick.id
                                        } label: {
                                            ShortwaveListing(pick: pick, row: live[pick.id])
                                                .padding(.horizontal, 10).padding(.vertical, 3)
                                                .background(chosen.id == pick.id ? Color.accentColor.opacity(0.2) : .clear,
                                                            in: RoundedRectangle(cornerRadius: 6))
                                                .contentShape(Rectangle())
                                        }.buttonStyle(.plain).id(pick.id)
                                            .accessibilityAddTraits(chosen.id == pick.id ? .isSelected : [])
                                    }
                                }
                            }.onAppear { if let selection { proxy.scrollTo(selection, anchor: .center) } }
                        }
                    }
                    if !studio { Divider() }
                    ScrollView {
                        details(chosen, row: live[chosen.id])
                    }.frame(width: 285).studioToolPanel(studio, padding: 12)
                }
            } else {
                ContentUnavailableView(refreshed == .distantPast ? "Checking schedule…" :
                    liveOnly ? "No matching live carriers" : section == .map ? "No matching transmitter locations" : "No matching broadcasts",
                    systemImage: "radio", description: Text(liveOnly ? "See Carriers for nearby and unmatched signals, or turn off Live only." : "Check the schedule or clear the search."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var arrivals: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if studio {
                    StudioToolHeading(title: "Station arrivals", symbol: "bell",
                                      subtitle: hunt.scheduleAlerts ? "Alerts enabled" : "Alerts off")
                } else {
                    Text("Station arrivals").font(.headline)
                }
                Spacer()
                SkywaveHelpButton(.arrivals, status: arrivalStatus)
            }
            Toggle("Alert when a scheduled carrier appears", isOn: $hunt.scheduleAlerts)
            Toggle("Selected broadcasters only", isOn: Binding(get: { hunt.options.onlySelectedArrivals == true },
                set: { hunt.options.onlySelectedArrivals = $0 }))
            Toggle("Play a sound for alerts", isOn: $hunt.sound)
            Text("Alerts & saves shows matches in the current capture after one second. A minute of absence resets the alert. Watches work independently.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            let stations = (hunt.options.arrivalStations ?? []).sorted()
            if stations.isEmpty {
                Text("Add a broadcaster from Best bets. An empty list silences station alerts when Selected broadcasters only is enabled.")
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    ForEach(stations, id: \.self) { name in
                        HStack {
                            Text(name)
                            Spacer()
                            Button("Remove") { hunt.options.arrivalStations?.remove(name) }
                        }
                    }
                }.frame(maxHeight: 135)
            }
        }.padding().frame(width: studio ? 350 : 325).studioDetailCanvas(studio)
    }

    private var arrivalStatus: String? {
        if !hunt.scheduleAlerts { return "Station alerts are off. Enable Alert when a scheduled carrier appears to receive them." }
        if hunt.options.onlySelectedArrivals == true && hunt.options.arrivalStations?.isEmpty != false {
            return "The selected list is empty. Add a broadcaster in Best bets or turn off Selected broadcasters only."
        }
        return liveIssue
    }

    private func tuneIssue(_ dial: SignalDial) -> String? {
        if let issue = hunt.tuneIssue(dial, session) { return issue }
        if hunt.recording != nil { return "Finish recording before tuning." }
        let desk = SignalIDDesk.shared
        if desk.analyzing || desk.finishing || desk.loading { return "Wait for Signal ID to finish before tuning." }
        return nil
    }

    private func details(_ pick: ShortwavePick, row: LiveSignalRow?) -> some View {
        let s = pick.station
        let selected = hunt.options.arrivalStations?.contains(s.broadcaster) == true
        let dial = SignalDial(frequency: s.frequency, mode: s.mode ?? .shortwaveAM)
        let issue = tuneIssue(dial)
        return VStack(alignment: .leading, spacing: 9) {
            Text(pick.khz).font(.title2.bold()).monospacedDigit()
                .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
            Text(s.broadcaster).font(.headline)
            Text(s.timeLabel + " · " + s.languages.joined(separator: ", "))
            if let country = s.country { Label(country, systemImage: "mappin.and.ellipse") }
            Text(pick.path).foregroundStyle(.secondary)
            if pick.twilight { Label("Both ends near the gray line", systemImage: "sun.horizon").foregroundStyle(.orange) }
            if pick.days > 0 { Text("Activity here on \(pick.days) prior days this UTC hour.") }
            if pick.alternatives > 0 { Text("\(pick.alternatives) other listings share this frequency.").foregroundStyle(.orange) }
            Divider()
            if let row {
                if row.isLive {
                    Label(String(format: "Carrier  %+.1f dB above floor", row.signal.margin), systemImage: "waveform").foregroundStyle(.mint)
                    Text("Reception confidence · " + pick.reception(row)).font(.callout.bold())
                        .help("Based on strength, continuity, duration, path and prior activity. Station identity remains unconfirmed.")
                } else {
                    Label(pick.reception(row), systemImage: "clock").foregroundStyle(.orange)
                }
                HStack {
                    Button("Log DX…") {
                        var item = hunt.bookmark(row, session: session)
                        item.entry.title = s.broadcaster
                        item.entry.status = .possible
                        item.entry.dx = DXReport(country: s.country ?? "", site: s.site)
                        draft = item
                    }
                    Button("Record 10 s") {
                        if !hunt.record(row.signal, session: session) { hunt.issue = "Tune to this carrier to record live audio." }
                    }.disabled(!hunt.canRecord(row.signal, session: session))
                        .help(row.isLive ? "Record this carrier while tuned to it, then review it in DX logbook."
                              : "Wait for the carrier to return before recording.")
                }
            } else {
                Text("Scheduled · No live match").foregroundStyle(.secondary)
            }
            HStack {
                Button("Tune") { hunt.tune(dial, session) }
                    .disabled(issue != nil)
                    .help(issue ?? "Tune this receiver")
                Button(section == .map ? "Best bets" : "Show on map") {
                    selection = pick.id
                    section = section == .map ? .bets : .map
                }.disabled(section != .map && s.transmitter == nil)
                    .help(section != .map && s.transmitter == nil ? "HFCC has no coordinates for this transmitter." : "Switch views without retuning")
            }
            if let issue { Text(issue).font(.caption).foregroundStyle(.secondary) }
            if s.mode == nil { Text("AM listening only. This transmission may require a different decoder.").font(.caption) }
            Button(selected ? "Remove from arrival list" : "Add broadcaster to arrival list") {
                var names = hunt.options.arrivalStations ?? []
                if selected { names.remove(s.broadcaster) } else { names.insert(s.broadcaster) }
                hunt.options.arrivalStations = names
            }
            Text("Live carriers rank first, then estimated path, power and earlier activity on this setup. Station IDs are suggestions.")
                .font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
    }
}

struct ShortwaveHistoryPanel: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let source: DiscoverySource?
    let history: ShortwaveHistory?
    @ObservedObject var journal: SignalJournal
    let issue: String

    var body: some View {
        let reports = journal.entries.compactMap(\.confirmedDX).filter { !$0.country.isEmpty }
        let countries = Dictionary(grouping: reports) { $0.country.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        return VStack(alignment: .leading, spacing: 10) {
            if let source {
                Text("Shortwave AM · \(source.label) · Up to 35 days").bold()
            } else {
                Text("No saved Shortwave AM observations in the past 35 days").bold()
            }
            Text("Ranked by average margin above the noise floor. Counts are channel samples from tracks seen at least three times in a half-hour window.")
                .font(.callout).foregroundStyle(.secondary)
            if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
            if !journal.warning.isEmpty { Text(journal.warning).foregroundStyle(.orange) }
            HStack(alignment: .top, spacing: 14) {
                bins("Frequency bands", history?.bands ?? [])
                bins("Hours", history?.hours ?? [])
                VStack(alignment: .leading) {
                    Text("Confirmed countries").font(.headline)
                    Text("DX log · All setups and dates").font(.caption).foregroundStyle(.secondary)
                    if countries.isEmpty { Text("Add a transmitter country when confirming a DX entry.").foregroundStyle(.secondary) }
                    List(countries.keys.sorted { (countries[$0]?.count ?? 0) > (countries[$1]?.count ?? 0) }, id: \.self) { key in
                        if let group = countries[key], let first = group.first {
                            VStack(alignment: .leading) {
                                Text(first.country).bold()
                                let quality = Double(group.map(\.quality).reduce(0, +)) / Double(group.count)
                                Text(String(format: "%d logged · %.1f/5 readability", group.count, quality)).font(.caption)
                            }
                        }
                    }.scrollContentBackground(studio ? .hidden : .automatic)
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .studioToolPanel(studio)
            }
        }
    }

    private func bins(_ title: String, _ rows: [ShortwaveHistory.Bin]) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(.headline)
            if rows.isEmpty { Text("Collect live Shortwave AM detections to see results.").foregroundStyle(.secondary) }
            List(rows) { bin in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(bin.id).bold()
                        Spacer()
                        Text(String(format: "%+.1f dB", bin.mean)).monospacedDigit()
                    }
                    ProgressView(value: max(0, bin.mean), total: max(1, rows.first?.mean ?? 1)).tint(.cyan)
                    Text("\(bin.samples) samples · \(bin.days.count) UTC \(bin.days.count == 1 ? "day" : "days")").font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical, 3)
            }.scrollContentBackground(studio ? .hidden : .automatic)
        }.frame(maxWidth: .infinity, alignment: .leading)
            .studioToolPanel(studio)
    }
}

struct DXLogbookPanel: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    @ObservedObject var journal: SignalJournal
    let broadcasts: [ShortwaveBroadcast]
    @Binding var pendingOnly: Bool
    @Binding var logSearch: String
    @State private var draft: SignalJournalDraft?
    @State private var review: SignalDiscovery?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let entries = journal.entries.filter { entry in
            guard pendingOnly ? entry.dxEligible && entry.confirmedDX == nil : entry.confirmedDX != nil else { return false }
            return logSearch.isEmpty || [entry.title, entry.confirmedDX?.label ?? "", entry.notes, entry.observation.frequencyLabel,
                entry.setup?.label ?? "", entry.receiver].contains { $0.localizedStandardContains(logSearch) }
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("Show", selection: $pendingOnly) {
                    Text("Confirmed DX").tag(false)
                    Text("From journal").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 250)
                TextField("Search station, country, frequency or notes", text: $logSearch).textFieldStyle(.roundedBorder)
            }
            Text("All receivers · Choose From journal to confirm a saved shortwave observation. Review opens the original journal entry.")
                .font(.callout).foregroundStyle(.secondary)
            if !journal.warning.isEmpty { Text(journal.warning).foregroundStyle(.orange) }
            List(entries) { entry in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.title + " · " + entry.observation.frequencyLabel).bold()
                        if let dx = entry.confirmedDX { Text(dx.label) }
                        Text([SignalDiscovery.utc(entry.date), entry.setup?.label ?? "", entry.receiver].joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if pendingOnly {
                        Button("Log DX…") {
                            draft = SignalJournalDraft(entry: entry.dxDraft(using: broadcasts), media: nil)
                        }
                    }
                    Button("Review") { review = entry }
                }.padding(.vertical, 4)
            }
            .scrollContentBackground(studio ? .hidden : .automatic)
            .studioToolPanel(studio, padding: 4)
            .overlay {
                if entries.isEmpty {
                    ContentUnavailableView(pendingOnly ? "No matching journal entries" : "No matching DX entries",
                        systemImage: "book.closed", description: Text(!logSearch.isEmpty ? "Clear the search to see all entries in this list."
                            : pendingOnly ? "Save a shortwave bookmark or dial recording to review here."
                            : "Choose From journal to review a shortwave bookmark or dial recording."))
                }
            }
        }
        .sheet(item: $draft) { SignalDiscoveryEditor(journal: journal, draft: $0) }
        .sheet(item: $review) { entry in
            SignalJournalView(journal: journal, desk: .shared, selected: entry.id, onOpen: { openWindow(id: "signal-id") })
        }
    }
}

private struct ShortwaveListing: View {
    let pick: ShortwavePick
    let row: LiveSignalRow?
    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(pick.khz).bold().monospacedDigit()
                if let row, row.isLive {
                    Text(String(format: "Live  %+.1f dB", row.signal.margin)).foregroundStyle(.mint)
                } else if let row {
                    Text(row.lastSeen).foregroundStyle(.orange)
                } else {
                    Text("Scheduled").foregroundStyle(.secondary)
                }
            }.frame(width: 103, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                Text(pick.station.broadcaster).font(.headline)
                Text([pick.station.country ?? pick.station.site, pick.station.timeLabel, pick.station.languages.first ?? ""]
                    .filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(.secondary)
            }
            Spacer()
            if pick.twilight { Image(systemName: "sun.horizon").foregroundStyle(.orange) }
        }.lineLimit(1).font(.callout).padding(.vertical, 4)
    }
}
