import SwiftUI

extension EnvironmentValues {
    /// A caller with its own offline library can provide already indexed references.
    /// By default the workspace reads the local signal library and HFCC cache.
    @Entry var discoveryIndex: HuntIndex? = nil
}

struct SignalHuntView: View {
    @Environment(\.discoveryIndex) private var discoveryIndex
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    @ObservedObject var hunt: SignalHunt
    @ObservedObject private var desk = SignalIDDesk.shared
    @Environment(\.openWindow) private var openWindow
    enum Page: String, CaseIterable { case live = "Live", explorer = "Explorer", watch = "Watchlist", report = "24 hours", events = "Alerts & saves", overnight = "Overnight", insights = "Insights", shortwave = "Shortwave" }
    @Binding var page: Page
    @State private var selection: UUID?
    @State private var name = ""
    @State private var frequency = ""
    @State private var scheduledOnly = false
    @State private var search = ""
    @State private var opening = false
    @State private var shortwaveSection = ShortwaveIntelligenceView.Section.bets
    @State private var section = DiscoveryInsightsView.Section.profiles
    @State private var draft: SignalJournalDraft?
    @State private var ignore: DiscoveryExclusion?

    private var shortwave: Bool { hunt.hunting && hunt.profile == .automatic || hunt.profile == .shortwave }
    private var busy: Bool { desk.loading || desk.analyzing || desk.finishing || opening }
    private var live: [LiveSignalRow] {
        hunt.liveHistory.rows.filter { row in
            let signal = row.signal
            if shortwave && signal.shortwave && scheduledOnly && row.hint.stations.isEmpty { return false }
            return search.isEmpty || [SignalReference.hz(signal.observedHz), signal.kind, row.hint.title ?? ""]
                .contains { $0.localizedStandardContains(search) }
        }
    }

    private var detectionHelp: String? {
        if !hunt.enabled { return "Detection is off. Start listening in Receiver Desk and turn on Detect Signals for this SDR." }
        if let device = hunt.device, session.phoneOwns(device) { return "Skywave Remote is using this SDR. Choose a Mac-controlled receiver for discovery." }
        if hunt.overnight.patrol?.clock.waiting == true { return "Patrol is waiting for the next scheduled window. Check Overnight for the plan." }
        let snapshot = hunt.snapshot(session)
        if !snapshot.receiving || snapshot.replaying { return "Start live listening on this SDR in Receiver Desk. Replay cannot supply live detections." }
        if hunt.overnight.patrol == nil, let issue = hunt.range?.issue(snapshot) { return issue + " Check the range in Explorer." }
        if hunt.detector.floor == nil { return "Waiting for a live spectrum. Check the listening mode and range in Explorer." }
        return nil
    }

    private func emptyLiveHelp(filtered: Bool) -> String {
        if let issue = detectionHelp { return issue }
        if filtered && !hunt.liveHistory.rows.isEmpty {
            return "No rows match your filters. Clear the frequency search or turn off Scheduled only to see other detections."
        }
        if selection != nil { return "This trace left the list. Choose Follow live signals or increase Persistence to keep future traces longer." }
        return "The detector is listening. Try High sensitivity or a shorter minimum in Explorer, then check Insights → Filters."
    }

    private var liveHelp: String {
        let rows = live
        let current = selection == nil ? (rows.first(where: \.isLive) ?? rows.first) : rows.first { $0.id == selection }
        guard let current else { return emptyLiveHelp(filtered: rows.isEmpty) }
        let signal = current.signal
        if !current.isLive { return "This signal faded. Identify uses its saved trace. Recording needs a live signal on the dial." }
        if busy { return "Signal ID is busy. Finish the current analysis or import before identifying another signal." }
        if hunt.recording != nil { return "Recording is in progress. Stop & Save finishes the current clip." }
        if hunt.overnight.running { return "A timed session is running. Tune and Ignore unlock when it ends. Identify leaves the dial in place." }
        if !hunt.isSelected(session) { return "Select in Desk makes this receiver available for tuning. Identify can still inspect the trace here." }
        if !signal.onDial { return "This signal is off the dial. Identify inspects it in place. Tune moves the receiver so you can listen and record." }
        if !hunt.canRecord(signal, session: session) { return "Recording needs a current on-dial detection with supported live audio. Recheck the mode and selected SDR." }
        return "This signal is on the dial. Record 10 s saves a clip and waterfall in the Signal ID journal."
    }

    @ViewBuilder private var pageHelp: some View {
        switch page {
        case .live: SkywaveHelpButton(.live, status: liveHelp)
        case .watch:
            SkywaveHelpButton(.watchlist, status: (!frequency.isEmpty && SignalDial.parseMHz(frequency, within: 1_000...2e9) == nil)
                ? "Add needs a valid frequency in MHz. Enter 4.840 for 4840 kHz."
                : detectionHelp ?? (hunt.watches.isEmpty ? "Add a frequency in MHz here or select Watch in Live." :
                    "\(hunt.watches.count) watched. On-dial watch recording is \(hunt.autoRecord ? "on" : "off")."))
        case .report:
            SkywaveHelpButton(.activity, status: hunt.report.activity.isEmpty ?
                detectionHelp ?? "No sampled activity yet. Leave Detect Signals on while listening." :
                "The rightmost column is the current UTC hour. Hover over a cell for its detection count.")
        case .events:
            SkywaveHelpButton(.alerts, status: busy ? "Finish the current Signal ID operation before reopening a saved item." :
                hunt.report.events.isEmpty ? detectionHelp ?? "No alerts or saves yet. Check watches and automatic saves in Watchlist." :
                "Only entries with saved journal data offer Open in Signal ID.")
        case .overnight: SkywaveHelpButton(.overnight, status: OvernightView.helpStatus(hunt: hunt, session: session))
        // These views own their range inputs, subtab selection and help snapshot.
        case .explorer, .insights, .shortwave: Color.clear.frame(height: 1)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                if studio {
                    let active = hunt.enabled && hunt.detector.floor != nil
                    StudioStatus(label: !hunt.enabled ? "Detection off" : active ? "\(hunt.signals.count) live" : "Waiting for live SDR",
                                 color: active ? .green : .secondary)
                } else {
                    Label("Signal Discovery", systemImage: "scope").font(.title2.bold())
                }
                Spacer()
                Button {
                    section = .profiles
                    page = .insights
                } label: {
                    Label(hunt.options.setup.label, systemImage: "antenna.radiowaves.left.and.right")
                        .lineLimit(1).truncationMode(.middle).frame(maxWidth: 255, alignment: .trailing)
                }.buttonStyle(.link).help("Antenna and location profiles · " + hunt.options.setup.label)
                Toggle("Detect Signals", isOn: $hunt.enabled)
                Toggle("Shortwave Hunting Mode", isOn: Binding(get: { shortwave }, set: { enabled in
                    hunt.profile = .automatic
                    hunt.hunting = enabled
                })).disabled(hunt.overnight.running)
                    .help("Track persistent carriers and check the HFCC schedule on Shortwave AM. This does not retune.")
                pageHelp.frame(width: 56, alignment: .trailing)
            }.toggleStyle(.switch).controlSize(.small)
                .padding(.horizontal, 16).padding(.vertical, studio ? 10 : 16)
            HStack {
                SignalHuntTabs(selection: $page)
                Spacer(minLength: 12)
                if let recording = hunt.recording {
                    Label(recording, systemImage: "record.circle.fill").foregroundStyle(.red).lineLimit(1).minimumScaleFactor(0.75)
                    Button("Stop & Save") { hunt.finishRecording() }
                } else {
                    Button("Signal ID", systemImage: "waveform") { openWindow(id: "signal-id") }
                }
            }.frame(height: 26).padding(.horizontal, 16).padding(.bottom, studio ? 10 : 12)
            Divider()
            if shortwave && page != .shortwave {
                HStack {
                    Image(systemName: "radio").foregroundStyle(.cyan)
                    Text(hunt.index.season.map { "HFCC " + $0 } ?? "No HFCC schedule").bold()
                    if hunt.index.season != ShortwaveSchedule.season(at: .now) {
                        Text("Update for this season").foregroundStyle(.orange)
                    } else if let patrol = hunt.overnight.patrol {
                        Text(patrol.clock.waiting ? "Patrol waiting for a scheduled window" :
                            "Patrol dial · " + SignalReference.hz(Double(patrol.expected))).foregroundStyle(.secondary)
                    } else if hunt.detector.floor == nil || (hunt.signals.first?.source.mode ?? hunt.snapshot(session).mode) != .shortwaveAM {
                        Text("Start Shortwave AM in Receiver Desk").foregroundStyle(.secondary)
                    } else { Text("Scheduled broadcasts within 1 kHz · Reception unconfirmed").foregroundStyle(.secondary) }
                    Spacer()
                    Button("Shortwave Guide") { openWindow(id: "shortwave-guide") }
                    Button(hunt.updating ? "Updating…" : "Update HFCC") {
                        Task { await hunt.refreshGuide() }
                    }.disabled(hunt.updating)
                }.font(.callout).padding(12).background(.cyan.opacity(0.07))
            }
            Group {
                switch page {
                case .live: liveView
                case .shortwave: ShortwaveIntelligenceView(session: session, hunt: hunt, section: $shortwaveSection)
                case .insights: DiscoveryInsightsView(session: session, hunt: hunt, section: $section)
                case .explorer: SpectrumExplorerView(session: session, hunt: hunt, monitor: hunt.overnight) { page = .overnight }
                case .watch: watchlist
                case .report: HuntHeatmap(report: hunt.report)
                case .events: events
                case .overnight: OvernightView(session: session, hunt: hunt, monitor: hunt.overnight)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                if studio {
                    Label(page.rawValue, systemImage: "scope").foregroundStyle(StudioDeskColors.highlight)
                } else {
                    Circle().fill(hunt.enabled && hunt.detector.floor != nil ? Color.mint : .secondary).frame(width: 8, height: 8)
                    Text(!hunt.enabled ? "Detection off" : hunt.detector.floor == nil ? "Waiting for live SDR" : "\(hunt.signals.count) live")
                }
                if page == .live, hunt.liveHistory.rows.count > hunt.signals.count {
                    Text("· \(hunt.liveHistory.rows.count - hunt.signals.count) recent").foregroundStyle(.secondary)
                }
                if hunt.enabled, hunt.overnight.patrol == nil, let range = hunt.range, range.issue(hunt.snapshot(session)) != nil {
                    Button("Check Explorer range") { page = .explorer }.buttonStyle(.link)
                }
                if !hunt.issue.isEmpty {
                    Text(hunt.issue).foregroundStyle(.orange).lineLimit(2)
                    Button("Dismiss") { hunt.issue = "" }
                } else if let event = hunt.banner {
                    Button(event.message) { page = .events }.buttonStyle(.link).lineLimit(1)
                }
                Spacer()
                Text("\(hunt.index.references) references · \(hunt.watches.count) watched").foregroundStyle(.secondary)
                Button("Reload local references", systemImage: "arrow.clockwise") { Task { await hunt.prepare(using: discoveryIndex) } }
                    .labelStyle(.iconOnly).help("Reload the local library and HFCC cache")
            }.font(.callout).padding(.horizontal, 12).padding(.vertical, studio ? 8 : 12)
                .background(studio ? StudioDeskColors.surface : Color.clear)
        }
        .frame(minWidth: 850, minHeight: studio ? 544 : 550)
        .sheet(item: $draft) { draft in
            SignalDiscoveryEditor(journal: SignalJournal(store: hunt.journalStore), draft: draft)
        }
        .alert("Ignore this frequency?", isPresented: Binding(get: { ignore != nil }, set: { if !$0 { ignore = nil } }),
               presenting: ignore) { item in
            Button("Ignore", role: .destructive) {
                var rules = hunt.options.rules
                rules.exclusions.append(item)
                hunt.applyRules(rules)
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(item.label + " will be excluded from discovery on this receiver at this location. Undo in Insights → Filters.")
        }
        .task {
            await hunt.prepare(using: discoveryIndex)
            await hunt.loadDirectory(hunt.directory.location)
        }
    }

    private var liveView: some View {
        let signals = live
        let current = selection == nil ? (signals.first(where: \.isLive) ?? signals.first) : signals.first { $0.id == selection }
        return HSplitView {
            VStack(alignment: .leading, spacing: 6) {
                if let range = hunt.range {
                    Button(range.label) { page = .explorer }.buttonStyle(.link).padding(.horizontal, 12)
                }
                TextField("Frequency or signal", text: $search).textFieldStyle(.roundedBorder).padding(10)
                if shortwave && hunt.snapshot(session).mode == .shortwaveAM { Toggle("Scheduled only", isOn: $scheduledOnly).padding(.horizontal, 12) }
                Picker("Persistence", selection: $hunt.persistence) {
                    ForEach(SignalPersistence.allCases, id: \.self) { Text($0.label).tag($0) }
                }.padding(.horizontal, 12)
                    .help("How long to keep missing signals on this receiver’s Live list. Only detections count toward reports and alerts.")
                HStack(spacing: 8) {
                    Text("Frequency").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Peak").frame(width: 54, alignment: .trailing)
                    Text("Last seen").frame(width: 86, alignment: .trailing)
                }.font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 16).padding(.top, 5)
                List(signals, selection: $selection) { row in
                    LiveFrequencyRow(row: row, watched: hunt.watch(for: row.signal) != nil)
                }.listStyle(.inset)
                    .scrollContentBackground(studio ? .hidden : .automatic)
            }
            .background(studio ? StudioDeskColors.surface : Color.clear)
            .frame(minWidth: 305, idealWidth: 340, maxWidth: 415, maxHeight: .infinity, alignment: .topLeading)
            // Keep the same full-height pane when the last signal drops out.
            ScrollView {
                if let current {
                    detail(current).padding(18)
                }
            }
            .frame(minWidth: 500, maxWidth: .infinity, maxHeight: .infinity)
            .overlay {
                if current == nil {
                    VStack(spacing: 12) {
                        ContentUnavailableView(selection == nil ? "No matching signals" : "Trace no longer visible",
                            systemImage: "waveform.path.ecg", description: Text(emptyLiveHelp(filtered: signals.isEmpty)))
                        if selection != nil { Button("Follow live signals") { selection = nil } }
                    }
                }
            }
        }
    }

    private func detail(_ row: LiveSignalRow) -> some View {
        let signal = row.signal
        let hint = row.hint
        let watched = hunt.watch(for: signal) != nil
        let hz = hint.stations.first?.frequency ?? hint.channel ?? UInt32(signal.observedHz.rounded())
        let mode = hint.stations.first?.mode ?? signal.source.mode
        let dial = SignalDial(frequency: hz, mode: mode)
        let suggestion = SignalRecommendation(frequency: hz, mode: mode,
            widths: signal.shortwave && signal.margin < 14 ? [5_000] : [])
        let unavailable = hunt.tuneIssue(dial, session)
        let values = row.strengths
        let observed = SignalReference.hz(signal.observedHz.rounded())
        let width = signal.bins.count > 2 ? SignalReference.hz(signal.high - signal.low) + " wide" : "Width unresolved"
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(observed).font(.title.bold()).monospacedDigit()
                    .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
                Text(row.status.rawValue).foregroundStyle(row.status.color).font(.callout.weight(.medium))
                Spacer()
                Button(watched ? "Watching" : "Watch", systemImage: watched ? "star.fill" : "star") {
                    if let watch = hunt.watch(for: signal) { hunt.watches.removeAll { $0.id == watch.id } }
                    else { hunt.watch(hz, name: hint.stations.first?.broadcaster ?? hint.reference ?? observed) }
                }
            }
            Text([hint.reference.map { "Possible " + $0 } ?? signal.kind, hint.persistent ? "Weak persistent carrier" : "",
                  width, String(format: "%.1f s observed", signal.duration)].filter { !$0.isEmpty }.joined(separator: " · "))
                .foregroundStyle(.secondary)
            if let context = hint.context { Label(context, systemImage: "antenna.radiowaves.left.and.right").foregroundStyle(.cyan) }
            if let similarity = hint.similarity {
                Text("Waterfall similarity \(similarity)% · Local reference").font(.callout).foregroundStyle(.mint)
            }
            ForEach(hint.stations) { station in
                Divider()
                Label(station.broadcaster, systemImage: "radio").font(.headline).foregroundStyle(.cyan)
                Text(([SignalReference.hz(Double(station.frequency)), station.timeLabel, station.pathRank(hunt.directory.location, at: signal.last).detail] + station.languages)
                    .filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(.secondary)
                if station.mode == nil { Text("Unsupported modulation · Tune uses the current mode.").font(.caption) }
            }
            if hint.stations.count > 1 {
                Text("Multiple schedule matches · reception unconfirmed").font(.callout)
            }
            HStack(spacing: 12) {
                SignalTrailView(trail: row.trail).frame(width: 108, height: 62)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Reception · \(row.trail.quality)/100").bold()
                    Text("Relative strength, stability and time detected").font(.caption).foregroundStyle(.secondary)
                    if hint.newHere { Text("New at this location").foregroundStyle(.mint).font(.caption) }
                    if hint.possibleNoise { Text("Steady carrier · possible interference").foregroundStyle(.orange).font(.caption) }
                }
                Spacer()
                Button("Bookmark", systemImage: "bookmark") { draft = hunt.bookmark(row, session: session) }
            }.studioToolPanel(studio)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(row.isLive ? "Peak above noise" : "Last peak above noise").bold()
                    Spacer()
                    Text(String(format: "%+.1f dB", signal.margin)).foregroundStyle(studio ? StudioDeskColors.highlight : Color.mint).monospacedDigit()
                }
                HuntStrength(values: values).frame(height: 68)
                Text(String(format: "Last %d samples · %.0f to %.0f dB above noise · %.0f dBFS",
                            values.count, values.min() ?? signal.margin, values.max() ?? signal.margin, signal.level)
                     + (row.isLive ? " now" : " at last detection"))
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(12).discoverySurface(studio, classicOpacity: 0.45, radius: 10)
            HStack {
                Button("Tune") { hunt.tune(dial, session) }.disabled(hunt.overnight.running || busy || unavailable != nil)
                    .help(unavailable ?? (busy ? "Finish the current Signal ID operation first." : "Retune Receiver Desk to this signal."))
                Button("Identify") {
                    desk.inspectDetection(session, signal: signal, measurements: hunt.detector.measurement(for: signal), live: hunt.isSelected(session), receiver: hunt.device)
                    openWindow(id: "signal-id")
                }.disabled(busy)
                    .help(busy ? "Finish the current Signal ID operation first." : "Inspect this signal without retuning.")
                Button("Record 10 s", systemImage: "record.circle") {
                    if !hunt.record(signal, session: session) { hunt.issue = "Check the live dial and receiver." }
                }.disabled(!hunt.canRecord(signal, session: session))
                    .help("Save tuned audio and a trace. Requires a live signal on the dial and an idle recorder.")
                Button("Ignore…") {
                    ignore = DiscoveryExclusion(String(signal.observedHz / 1e6), "")
                }.disabled(hunt.overnight.running)
            }
            if !row.isLive {
                Text("Last seen \(signal.last.formatted(date: .omitted, time: .standard)) · Identify uses the saved trace. Recording requires a live signal.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if let unavailable {
                Text(unavailable).font(.callout).foregroundStyle(.secondary)
            } else {
                Text(signal.onDial ? "Record saves the tuned audio and trace in the Signal ID journal." :
                    "Tune to this signal before recording. Identify leaves the dial alone.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if hunt.isSelected(session), !hunt.overnight.running, let suggestion, hint.stations.isEmpty || hint.stations.first?.mode != nil {
                SignalApplyView(session: session, suggestion: suggestion, busy: busy)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var watchlist: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 12) {
                if studio {
                    StudioToolHeading(title: "Watched frequencies", symbol: "star",
                        subtitle: "\(hunt.watches.count) saved for this receiver")
                } else {
                    Text("Watched frequencies").font(.headline)
                }
                HStack {
                    TextField("MHz", text: $frequency).frame(width: 105)
                    TextField("Name (optional)", text: $name)
                    Button("Add") {
                        if let hz = SignalDial.parseMHz(frequency, within: 1_000...2e9) {
                            hunt.watch(hz, name: name)
                            frequency = ""
                            name = ""
                        }
                    }.disabled(SignalDial.parseMHz(frequency, within: 1_000...2e9) == nil)
                }.textFieldStyle(.roundedBorder)
                List(hunt.watches) { watch in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(watch.name).bold()
                            Text(SignalReference.hz(Double(watch.frequency))).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Remove", systemImage: "minus.circle") { hunt.watches.removeAll { $0.id == watch.id } }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
                .scrollContentBackground(studio ? .hidden : .automatic)
                .overlay {
                    if studio && hunt.watches.isEmpty {
                        ContentUnavailableView("No watched frequencies", systemImage: "star",
                            description: Text("Enter a frequency above or choose Watch from a live signal."))
                    }
                }
            }.studioToolPanel(studio, padding: 14)
            if !studio { Divider() }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if studio {
                        StudioSectionHeader(title: "Monitoring", symbol: "bell")
                    } else {
                        Text("Monitoring").font(.headline)
                    }
                    Text("Keep Receiver Desk open and listening. Watches cover the current RF capture only. Alerts appear after a second of activity and repeat after a minute of absence.")
                    Toggle("Alert for scheduled shortwave broadcasts", isOn: $hunt.scheduleAlerts)
                    Toggle("Play a sound for alerts", isOn: $hunt.sound)
                    Divider()
                    Text("Automatic saves").font(.headline)
                    Toggle("Record watched signals on the dial", isOn: $hunt.autoRecord)
                    Toggle("Sample strong signals on the dial", isOn: $hunt.sampleInteresting)
                    Toggle("Journal unknown signals lasting 5 s", isOn: $hunt.journalUnknown)
                    Text("The journal saves up to 10 seconds of tuned audio for watches or strong signals (+12 dB for 5 s). Unknown journaling saves a waterfall. A frequency can be saved automatically every 30 minutes, up to 30 clips and 100 traces per launch outside a timed session. Overnight has separate limits.")
                        .font(.callout).foregroundStyle(.secondary)
                    Text("Monitoring never retunes. Auto saves start off each time Skywave opens.").font(.callout).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.studioToolPanel(studio, padding: 14).frame(width: studio ? 393 : 365)
        }.padding(studio ? 14 : 18)
    }

    private var events: some View {
        List(hunt.report.events) { event in
            HStack {
                Text(SignalDiscovery.utc(event.date)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Text(event.message)
                Spacer()
                if let id = event.discovery {
                    Button("Open in Signal ID") {
                        opening = true
                        Task {
                            defer { opening = false }
                            do {
                                let records = try await hunt.journalStore.list()
                                guard let record = records.records.first(where: { $0.id == id }) else {
                                    hunt.issue = "This journal entry is no longer available."
                                    return
                                }
                                let media = try await hunt.journalStore.media(id)
                                guard !desk.analyzing && !desk.finishing && !desk.loading else { return }
                                desk.reopen(record, media: media)
                                openWindow(id: "signal-id")
                            } catch { hunt.issue = error.localizedDescription }
                        }
                    }.disabled(busy)
                }
            }.padding(.vertical, 5)
        }.studioDetailList(studio)
        .overlay {
            if hunt.report.events.isEmpty { ContentUnavailableView("No alerts or saves yet", systemImage: "bell") }
        }
    }
}

/// Keep the same hit targets while the live receiver updates the rest of the window.
struct SignalHuntTabs<Page: CaseIterable & Hashable & RawRepresentable>: View
where Page.RawValue == String, Page.AllCases == [Page] {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    @Binding var selection: Page
    var accessibilityName = "View"
    var itemWidth: CGFloat? = nil
    @FocusState private var focused: Page?

    private func tabWidth(_ page: Page) -> CGFloat {
        let width = itemWidth ?? (Page.allCases.count > 7 && page.rawValue.count < 10 ? 83 : 96)
        // Reserve room for “Shortwave history” without widening every tab.
        return studio && page.rawValue.count > 14 ? max(width, 126) : width
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Page.allCases, id: \.self) { page in
                Button {
                    selection = page
                } label: {
                    Text(page.rawValue)
                        .fontWeight(studio && selection == page ? .semibold : nil)
                        .foregroundStyle(studio && selection == page ? StudioDeskColors.highlight : Color.primary)
                        .lineLimit(1)
                        .frame(width: tabWidth(page), height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background {
                    if selection == page {
                        RoundedRectangle(cornerRadius: 5)
                            .fill(studio ? StudioDeskColors.accent.opacity(0.16) : Color.primary.opacity(0.15))
                            .padding(1)
                    }
                }
                .focused($focused, equals: page)
                .accessibilityAddTraits(selection == page ? .isSelected : [])
            }
        }
        .fixedSize()
        .background(studio ? StudioDeskColors.rail : Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityName)
        .onMoveCommand { direction in
            guard direction == .left || direction == .right,
                  let index = Page.allCases.firstIndex(of: focused ?? selection) else { return }
            let next = index + (direction == .left ? -1 : 1)
            guard Page.allCases.indices.contains(next) else { return }
            selection = Page.allCases[next]
            focused = selection
        }
        .transaction { $0.animation = nil }
    }
}

private extension LiveSignalRow.Status {
    var color: Color {
        switch self {
        case .live: .mint
        case .fading: .yellow
        case .intermittent: .orange
        case .lost: .secondary
        }
    }
}

private struct LiveFrequencyRow: View {
    let row: LiveSignalRow
    let watched: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if watched { Image(systemName: "star.fill").foregroundStyle(.yellow).font(.caption) }
                Text(SignalReference.hz(row.signal.observedHz.rounded())).bold()
                    .minimumScaleFactor(0.8).frame(maxWidth: .infinity, alignment: .leading)
                Text(String(format: "%+.0f dB", row.signal.margin))
                    .foregroundStyle(row.isLive ? Color.mint : .secondary).frame(width: 54, alignment: .trailing)
                Text(row.lastSeen).font(.callout).frame(width: 86, alignment: .trailing)
                    .help(row.signal.last.formatted(date: .abbreviated, time: .standard))
            }.monospacedDigit()
            HStack(spacing: 8) {
                SignalTrailView(trail: row.trail).frame(width: 42, height: 17)
                if row.hint.newHere { Text("NEW").font(.caption2.bold()).foregroundStyle(.mint) }
                Text(row.hint.title ?? row.signal.kind)
                    .foregroundStyle(row.isLive && !row.hint.stations.isEmpty ? Color.cyan : .secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(row.status.rawValue).font(.caption.weight(.medium))
                    .foregroundStyle(row.status.color).frame(width: 86, alignment: .trailing)
            }
        }.lineLimit(1).padding(.vertical, 4)
    }
}

private struct HuntStrength: View {
    let values: [Float]
    var body: some View {
        Canvas { context, size in
            let ceiling = max(20, (values.max() ?? 0) + 3)
            for n in 1...3 {
                let y = size.height * Double(n) / 4
                context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(.secondary.opacity(0.2)))
            }
            var trace = Path()
            for (i, value) in values.enumerated() {
                let point = CGPoint(x: Double(i) * size.width / Double(max(10, values.count - 1)),
                                    y: size.height * (1 - Double(value / ceiling)))
                if i == 0 { trace.move(to: point) } else { trace.addLine(to: point) }
                context.fill(Path(ellipseIn: CGRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4)), with: .color(.mint))
            }
            context.stroke(trace, with: .color(.mint), lineWidth: 2)
        }
    }
}

struct HuntHeatmap: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let report: HuntReport
    var body: some View {
        let start = Date(timeIntervalSince1970: Double(HuntReport.hour(.now) * 3600))
        TimelineView(.periodic(from: start, by: 3600)) { clock in
            grid(at: clock.date)
        }
    }

    private func cell(_ row: HuntActivity, hour: Int, current: Bool) -> some View {
        let hits = row.hours[hour] ?? 0
        let opacity = hits == 0 ? 0.12 : min(1.0, 0.18 + log10(Double(hits)) / 4.0)
        let fill = hits == 0 ? Color.secondary : Color.mint
        let shape = RoundedRectangle(cornerRadius: 3)
        return shape.fill(fill.opacity(opacity)).frame(height: 22)
            .overlay(shape.stroke(Color.mint.opacity(current ? 0.7 : 0)))
            .help("\(row.title) · \(hour % 24) UTC · \(hits) samples")
    }

    private func grid(at time: Date) -> some View {
        let now = HuntReport.hour(time)
        let rows = report.activity.values.filter { HuntReport.hour($0.last) > now - 24 }.sorted { $0.total > $1.total }
        let saves = report.events.filter { $0.discovery != nil }.count
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Activity by UTC hour").font(.headline)
                TimelineView(.periodic(from: .now, by: 1)) { clock in
                    Label(String(SignalDiscovery.utc(clock.date).suffix(12)), systemImage: "clock")
                        .font(.callout.monospacedDigit()).foregroundStyle(.mint)
                        .padding(.horizontal, 8).padding(.vertical, 3).background(Color.mint.opacity(0.09), in: Capsule())
                }
                Spacer()
                Button("Copy report", systemImage: "doc.on.doc") {
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    pasteboard.setString(report.summary(at: .now), forType: .string)
                }.disabled(rows.isEmpty && report.events.isEmpty)
            }
            Text("\(rows.count) frequencies · \(report.events.count - saves) alerts · \(saves) saves · Brightest cells have the most detections")
                .foregroundStyle(.secondary)
            HStack(spacing: 3) {
                Text("Frequency").frame(width: 112, alignment: .leading)
                ForEach((now-23)...now, id: \.self) { hour in
                    Text(String(format: "%02d", hour % 24)).frame(maxWidth: .infinity)
                        .foregroundStyle(hour == now ? Color.mint : .primary)
                        .fontWeight(hour == now ? .bold : .regular)
                        .help(SignalDiscovery.utc(Date(timeIntervalSince1970: Double(hour * 3600))))
                }
                Text("Peak").frame(width: 56)
            }.font(.caption.monospacedDigit())
                .padding(.vertical, studio ? 6 : 0)
                .background(studio ? StudioDeskColors.rail : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(rows) { row in
                        HStack(spacing: 3) {
                            Text(SignalReference.hz(Double(row.frequency))).frame(width: 112, alignment: .leading)
                            ForEach((now-23)...now, id: \.self) { hour in
                                cell(row, hour: hour, current: hour == now)
                            }
                            Text(String(format: "+%.0f dB", row.peak)).frame(width: 56)
                        }.font(.callout.monospacedDigit())
                    }
                }
            }.overlay {
                if rows.isEmpty { ContentUnavailableView("No monitored activity yet", systemImage: "square.grid.3x3") }
            }
            Text("Sampled about once a second, grouped to 1 kHz. Empty cells can also mean the receiver was elsewhere or off.").font(.caption).foregroundStyle(.secondary)
        }.studioToolPanel(studio, padding: 14)
            .padding(studio ? 10 : 18)
    }
}
