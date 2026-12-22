import SwiftUI

struct DiscoveryInsightsView: View {
    enum Section: String, CaseIterable {
        case profiles = "Profiles", bookmarks = "Bookmarks", patterns = "Patterns", compare = "Compare", filters = "Filters"
    }
    @ObservedObject var session: RadioSession
    @ObservedObject var hunt: SignalHunt
    @Binding var section: Section
    @State private var refresh = 0
    @State private var loading = false
    @State private var predictions = [DiscoveryPrediction]()
    @State private var periods = [DiscoveryPeriod]()
    @State private var snapshotTime = Date()
    @State private var problem = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SignalHuntTabs(selection: $section, accessibilityName: "Insights")
                Spacer(minLength: 12)
                if section == .patterns || section == .compare {
                    if loading { ProgressView().controlSize(.small) }
                    Text(String(SignalDiscovery.utc(snapshotTime).suffix(12))).font(.caption.monospacedDigit())
                    Button("Refresh", systemImage: "arrow.clockwise") { refresh += 1 }
                }
                SkywaveHelpButton(helpTopic, status: helpStatus)
            }.frame(height: 26)
            if !hunt.notebook.issue.isEmpty { Text(hunt.notebook.issue).foregroundStyle(.orange) }
            if !problem.isEmpty { Text(problem).foregroundStyle(.orange) }
            switch section {
            case .profiles: ReceptionProfiles(session: session, hunt: hunt, monitor: hunt.overnight)
            case .bookmarks: DiscoveryBookmarks(session: session, hunt: hunt)
            case .patterns: patterns
            case .compare: ReceptionComparison(periods: periods)
            case .filters: DiscoveryFilters(hunt: hunt, monitor: hunt.overnight)
            }
        }
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: "\(section.rawValue)-\(refresh)") {
            guard section == .patterns || section == .compare else { return }
            loading = true
            problem = ""
            await hunt.notebook.load()
            let windows = hunt.notebook.windows
            let site = hunt.options.setup.locationKey
            let date = Date()
            if section == .patterns {
                let result = await Task.detached(priority: .utility) {
                    DiscoveryPatterns.predictions(windows, site: site, now: date)
                }.value
                guard !Task.isCancelled else { return }
                predictions = result
            } else {
                var reports = [OvernightSession]()
                do { reports = try await hunt.notebook.reports.history() }
                catch { problem = error.localizedDescription }
                let history = reports
                let result = await Task.detached(priority: .utility) {
                    DiscoveryPeriod.choices(windows, now: date) + DiscoveryPeriod.archives(history, excluding: windows)
                }.value
                guard !Task.isCancelled else { return }
                periods = result
            }
            snapshotTime = date
            loading = false
        }
    }

    private var helpTopic: SkywaveHelpTopic {
        switch section {
        case .profiles: .profiles
        case .bookmarks: .bookmarks
        case .patterns: .patterns
        case .compare: .compare
        case .filters: .filters
        }
    }

    private var helpStatus: String? {
        switch section {
        case .profiles:
            if hunt.setupLocked { return "Finish the timed session or recording before changing setups." }
            if hunt.directory.location == nil {
                return "You can save a named setup now. To include coordinates, apply a listening location in Explorer first."
            }
            return "Explorer has a listening position. Select Save Explorer position to remember it for this location on this Mac."
        case .bookmarks:
            if !hunt.isSelected(session) { return "To tune a bookmark on this SDR, choose Select in Desk first." }
            if hunt.overnight.running { return "Review saved observations freely. The timed session locks tuning on this receiver." }
        case .patterns:
            if !loading && predictions.isEmpty {
                return "No repeat windows yet for \(hunt.options.setup.site). Monitor the same half hour on another UTC date, then choose Refresh."
            }
        case .compare:
            if !problem.isEmpty { return problem }
            if !loading && periods.count < 2 {
                return "You need two periods. Monitor an overlapping range in the same mode with another setup or on another day, then choose Refresh."
            }
        case .filters:
            if hunt.overnight.running { return "Filters are locked until this receiver’s timed session ends." }
            let rules = hunt.options.rules
            if !rules.exclusions.isEmpty {
                return "This location has explicit exclusions. Choose Restore beside a frequency to allow new detections there. Always show only affects learned noise."
            }
            if rules.suppressLearned {
                return "Interference filtering is on. If a carrier disappears, try Always show beside its noise fingerprint."
            }
        }
        return nil
    }

    private var patterns: some View {
        ReceptionPredictions(site: hunt.options.setup.site, predictions: predictions,
            watched: Set(hunt.watches.map(\.frequency)), watch: { hunt.watch($0, name: "Recurring signal") }) {
            Toggle("Alert me to new frequencies at this location", isOn: $hunt.options.rules.alertNew)
            Text("New groups show NEW for five minutes. Alerts require three seconds of activity. Watch and schedule alerts take priority.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct ReceptionPredictions<Options: View>: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let site: String
    let predictions: [DiscoveryPrediction]
    var watched = Set<UInt32>()
    var watch: ((UInt32) -> Void)?
    @ViewBuilder let options: () -> Options

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if studio {
                StudioToolHeading(title: "Likely return times", symbol: "clock.arrow.circlepath", subtitle: site)
            } else {
                Label("Likely return times · " + site, systemImage: "clock.arrow.circlepath").font(.title3.bold())
            }
            Text("Based on at least three detections in the same half hour on two or more UTC dates at this location. These are estimates. Stations can share a frequency.")
                .foregroundStyle(.secondary)
            options()
            Divider()
            if predictions.isEmpty {
                ContentUnavailableView("Learning the schedule", systemImage: "waveform",
                    description: Text("Monitor this location on different days. Skywave keeps up to 35 days of local reception history."))
            } else {
                HStack {
                    Text("Frequency").frame(width: 145, alignment: .leading)
                    Text("Next likely 30-minute window").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Days seen").frame(width: 95)
                    if watch != nil { Spacer().frame(width: 88) }
                }.font(.caption).foregroundStyle(.secondary)
                    .padding(.vertical, studio ? 6 : 0)
                    .background(studio ? StudioDeskColors.rail : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(predictions) { item in
                            HStack {
                                Text(SignalReference.hz(Double(item.frequency))).bold().frame(width: 145, alignment: .leading)
                                Text(SignalDiscovery.utc(item.next)).monospacedDigit().frame(maxWidth: .infinity, alignment: .leading)
                                Text("\(item.days)").frame(width: 95)
                                if let watch {
                                    let active = watched.contains(item.frequency)
                                    Button(active ? "Watching" : "Watch") { watch(item.frequency) }
                                        .disabled(active).frame(width: 88)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

struct ReceptionProfiles: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    @ObservedObject var hunt: SignalHunt
    @ObservedObject var monitor: OvernightMonitor
    var showsHeading = true
    @State private var site = ""
    @State private var antenna = ""
    @State private var remember = false
    @State private var removing: DiscoverySetup?
    private var draft: DiscoverySetup {
        DiscoverySetup(site: site.trimmingCharacters(in: .whitespacesAndNewlines),
                       antenna: antenna.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if showsHeading {
                    if studio {
                        StudioToolHeading(title: "Antenna and location", symbol: "antenna.radiowaves.left.and.right",
                                          subtitle: hunt.options.setup.label)
                    } else {
                        Label("Antenna and location", systemImage: "antenna.radiowaves.left.and.right").font(.title3.bold())
                    }
                }
                Text("Receiver Desk and Signal Discovery use this profile for new observations on this SDR. Switching profiles leaves the antenna input and pin location unchanged.")
                    .foregroundStyle(.secondary)
                if hunt.setupLocked { Text("Finish the timed session or recording to switch profiles.").foregroundStyle(.orange) }
                HStack(alignment: .top, spacing: 18) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Saved setups").font(.headline)
                        ForEach(hunt.options.saved, id: \.self) { item in
                            HStack {
                                Button {
                                    hunt.use(item)
                                } label: {
                                    Label(item.label, systemImage: item == hunt.options.setup ? "checkmark.circle.fill" : "circle")
                                        .lineLimit(2).multilineTextAlignment(.leading)
                                }.buttonStyle(.plain).foregroundStyle(item == hunt.options.setup ? (studio ? StudioDeskColors.highlight : Color.mint) : Color.primary)
                                Spacer()
                                if item != DiscoverySetup() {
                                    Button("Remove", systemImage: "trash") { removing = item }
                                        .labelStyle(.iconOnly).buttonStyle(.borderless).help("Remove saved setup")
                                }
                            }
                        }
                        if let fix = hunt.options.location {
                            Text(String(format: "Saved position · %.4f, %.4f", fix.latitude, fix.longitude)).font(.callout)
                            Button("Forget saved position") {
                                hunt.options.coordinates[hunt.options.setup.locationKey] = nil
                                hunt.use(hunt.options.setup)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if studio { Divider() }
                    VStack(alignment: .leading, spacing: 10) {
                        Text("New setup").font(.headline)
                        TextField("Location name", text: $site)
                        if let preset = session.activeProfile {
                            Button("Use Desk name · " + preset.name) { site = preset.name }
                                .buttonStyle(.link).lineLimit(1)
                        }
                        TextField("Antenna name", text: $antenna)
                        if let fix = hunt.directory.location {
                            Toggle(String(format: "Save Explorer position (%.4f, %.4f) on this Mac", fix.latitude, fix.longitude), isOn: $remember)
                        }
                        Text("Use the same location name across receivers for shared history. Optionally apply coordinates in Explorer first. Saved coordinates apply to every antenna at this site on this receiver.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Button("Save & use") {
                            let profile = draft
                            if !hunt.options.saved.contains(profile) { hunt.options.saved.append(profile) }
                            if remember, let fix = hunt.directory.location { hunt.options.coordinates[profile.locationKey] = fix }
                            hunt.use(profile)
                            site = ""; antenna = ""; remember = false
                        }.buttonStyle(.borderedProminent)
                            .disabled(draft.site.isEmpty || draft.antenna.isEmpty || draft.site.count > 60 || draft.antenna.count > 60)
                            .help("Enter both names, up to 60 characters each. Switching setups clears the Live list.")
                        if draft.site.count > 60 || draft.antenna.count > 60 {
                            Text("Keep each name to 60 characters or fewer.").foregroundStyle(.orange)
                        }
                    }.textFieldStyle(.roundedBorder).frame(maxWidth: .infinity, alignment: .leading)
                }.padding(14).discoverySurface(studio, classicOpacity: 0.4, radius: 10)
                    .disabled(hunt.setupLocked)
                Text("Changing setups clears the Live list. Existing bookmarks and reception history keep their original labels.")
                    .font(.callout).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.alert("Remove saved setup?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                 presenting: removing) { item in
            Button("Remove", role: .destructive) {
                guard !hunt.setupLocked else { return }
                if hunt.options.setup == item { hunt.use(DiscoverySetup()) }
                hunt.options.saved.removeAll { $0 == item }
                if !hunt.options.saved.contains(where: { $0.locationKey == item.locationKey }) {
                    hunt.options.coordinates[item.locationKey] = nil
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in Text(item.label + " will be removed from this receiver. Recorded history stays on this Mac.") }
    }
}

private struct DiscoveryFilters: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    @ObservedObject var hunt: SignalHunt
    @ObservedObject var monitor: OvernightMonitor
    @State private var low = ""
    @State private var high = ""

    private func change(_ edit: (inout DiscoveryRules) -> Void) {
        var rules = hunt.options.rules
        edit(&rules)
        hunt.applyRules(rules)
    }

    var body: some View {
        let rules = hunt.options.rules
        let learned = hunt.notebook.learned(for: hunt.discoverySource)
        let range = DiscoveryExclusion(low, high)
        let duplicate = rules.exclusions.contains { $0.lower == range?.lower && $0.upper == range?.upper }
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if studio {
                    StudioToolHeading(title: "Frequency blacklist", symbol: "line.3.horizontal.decrease.circle",
                                      subtitle: hunt.options.setup.site)
                } else {
                    Label("Frequency blacklist · " + hunt.options.setup.site, systemImage: "line.3.horizontal.decrease.circle").font(.title3.bold())
                }
                Text("Ignore individual frequencies or ranges on this receiver here. Exclusions also stop new watch alerts, recordings and report entries for these frequencies.")
                    .foregroundStyle(.secondary)
                HStack {
                    TextField("Start or single MHz", text: $low)
                    TextField("End MHz (optional)", text: $high)
                    Button("Add exclusion") {
                        guard let range else { return }
                        change { $0.exclusions.append(range) }
                        low = ""; high = ""
                    }.disabled(range == nil || duplicate)
                }.textFieldStyle(.roundedBorder).studioToolPanel(studio)
                if !low.isEmpty && range == nil { Text("Enter 0.001–2000 MHz in ascending order.").foregroundStyle(.orange) }
                if duplicate { Text("This exclusion is already active. Choose Restore below to remove it.").foregroundStyle(.secondary) }
                ForEach(rules.exclusions) { item in
                    HStack {
                        Text(item.label).monospacedDigit()
                        Spacer()
                        Button("Restore") { change { $0.exclusions.removeAll { $0.id == item.id } } }
                    }
                }
                Divider()
                if studio {
                    StudioToolHeading(title: "Noise fingerprints", symbol: "waveform", subtitle: hunt.options.setup.antenna)
                } else {
                    Label("Noise fingerprints · " + hunt.options.setup.antenna, systemImage: "waveform").font(.title3.bold())
                }
                Toggle("Hide likely interference", isOn: Binding(get: { rules.suppressLearned },
                    set: { value in change { $0.suppressLearned = value } }))
                Text("Steady narrow peaks can also be real stations. Skywave looks for 90% presence and low variation in two half-hour periods with at least 120 samples each. Only narrow peaks within 6 dB of the learned level are hidden. Watches, known references and schedule matches stay visible unless explicitly excluded.")
                    .font(.callout).foregroundStyle(.secondary)
                if learned.isEmpty { Text("No repeating noise candidates yet.").foregroundStyle(.secondary) }
                ForEach(learned.keys.sorted(), id: \.self) { hz in
                    HStack {
                        Text(SignalReference.hz(Double(hz))).monospacedDigit()
                        Text("\(learned[hz]?.levels.count ?? 0) windows · " + String(format: "%+.1f dB", learned[hz]?.mean ?? 0)).foregroundStyle(.secondary)
                        Spacer()
                        let allowed = rules.allowed.contains(hz)
                        Button(allowed ? "Use filter" : "Always show") {
                            change { if allowed { $0.allowed.remove(hz) } else { $0.allowed.insert(hz) } }
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).disabled(monitor.running)
            if monitor.running { Text("End the timed session to edit filters.").foregroundStyle(.orange) }
        }
    }
}

private struct DiscoveryBookmarks: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    @ObservedObject var session: RadioSession
    @ObservedObject var hunt: SignalHunt
    @StateObject private var journal: SignalJournal
    @State private var selection: SignalDiscovery?
    @State private var search = ""
    @Environment(\.openWindow) private var openWindow
    init(session: RadioSession, hunt: SignalHunt) {
        self.session = session
        self.hunt = hunt
        _journal = StateObject(wrappedValue: SignalJournal(store: hunt.journalStore))
    }
    var body: some View {
        let records = journal.entries.filter { entry in
            entry.bookmark != nil && (search.isEmpty ||
                [entry.title, entry.notes, entry.setup?.label ?? "", entry.observation.frequencyLabel, entry.receiver]
                    .contains { $0.localizedStandardContains(search) })
        }
        VStack(alignment: .leading, spacing: 12) {
            TextField("Find a bookmark, setup, frequency or note", text: $search).textFieldStyle(.roundedBorder)
            if !journal.warning.isEmpty { Text(journal.warning).foregroundStyle(.orange) }
            List(records) { entry in
                HStack(spacing: 12) {
                    if let mark = entry.bookmark { SignalTrailView(trail: mark.trail).frame(width: 86, height: 54) }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.title + " · " + entry.observation.frequencyLabel + " · " + entry.observation.mode).bold().lineLimit(1)
                        Text([entry.setup?.label ?? "", entry.receiver, SignalDiscovery.utc(entry.date)].joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        if !entry.notes.isEmpty { Text(entry.notes).lineLimit(1) }
                    }
                    Spacer()
                    if let mode = entry.mode {
                        let dial = SignalDial(frequency: UInt32(clamping: Int(entry.frequency.rounded())), mode: mode)
                        Button("Tune") { hunt.tune(dial, session) }.disabled(hunt.tuneIssue(dial, session) != nil)
                            .help(hunt.tuneIssue(dial, session) ?? "Tune this receiver")
                    }
                    Button("Review") { selection = entry }
                }.padding(.vertical, 4)
            }
            .scrollContentBackground(studio ? .hidden : .automatic)
            .studioToolPanel(studio, padding: 4)
            .overlay {
                if records.isEmpty {
                    ContentUnavailableView("No matching bookmarks", systemImage: "bookmark",
                        description: Text(search.isEmpty ? "Select a Live or recently lost signal and choose Bookmark to save it with notes."
                                                       : "Clear the search to see all bookmarks."))
                }
            }
            Text("Review opens the journal. Use Open & Compare there to inspect the captured waterfall in Signal ID.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .task { await journal.refresh() }
        .sheet(item: $selection) { entry in
            SignalJournalView(journal: journal, desk: .shared, bookmarksOnly: true, selected: entry.id,
                              onOpen: { openWindow(id: "signal-id") })
        }
    }
}

struct ReceptionComparison: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let periods: [DiscoveryPeriod]
    @State private var first = ""
    @State private var second = ""
    @State private var rows = [DiscoveryPeriod.Row]()
    @State private var working = false
    @State private var search = ""

    private func rowTitle(_ row: DiscoveryPeriod.Row) -> String {
        SignalReference.hz(Double(row.frequency)) + " · " + row.mode.rawValue
    }

    var body: some View {
        if periods.count < 2 {
            ContentUnavailableView("Two observations needed", systemImage: "chart.bar.xaxis",
                description: Text("Monitor on another day or with another setup, or finish two timed sessions. Choose Refresh to include new observations."))
        } else {
            let a = periods.first { $0.id == first } ?? periods[0]
            let b = periods.first { $0.id == second && $0.id != a.id } ?? periods.first { $0.id != a.id } ?? periods[1]
            let visible = search.isEmpty ? rows : rows.filter { rowTitle($0).localizedStandardContains(search) }
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    choice("A", a, selected: $first)
                    choice("B", b, selected: $second, avoiding: a.id)
                }
                Text("Activity is the share of monitored samples containing a detection. The second number is mean dB above noise. Only matching modes and overlapping coverage are compared.")
                    .font(.callout).foregroundStyle(.secondary)
                if a.settings != b.settings || a.source.key != b.source.key {
                    Text("Different receiver or settings. Gain and detection choices may affect the comparison.").font(.callout).foregroundStyle(.orange)
                }
                HStack {
                    TextField("Filter frequency or mode", text: $search).textFieldStyle(.roundedBorder)
                    Text("A · Activity / strength").frame(width: 165)
                    Text("B · Activity / strength").frame(width: 165)
                }.font(.callout)
                ScrollView {
                    LazyVStack(spacing: 9) {
                        ForEach(visible) { row in
                            HStack {
                                Text(rowTitle(row)).lineLimit(1)
                                Spacer()
                                Text(row.left.label).frame(width: 165).help("\(row.left.covered) samples monitored")
                                Text(row.right.label).frame(width: 165).help("\(row.right.covered) samples monitored")
                            }.monospacedDigit()
                        }
                    }
                }.overlay {
                    if working { ProgressView() }
                    else if rows.isEmpty { Text("No detections with overlapping coverage and mode.").foregroundStyle(.secondary) }
                    else if visible.isEmpty { Text("Clear the frequency or mode filter to see all comparisons.").foregroundStyle(.secondary) }
                }
            }
            .task(id: a.id + b.id + String(a.samples) + "-" + String(b.samples)) {
                working = true
                let result = await Task.detached(priority: .utility) { a.compared(to: b) }.value
                guard !Task.isCancelled else { return }
                rows = result
                working = false
            }
        }
    }

    private func choice(_ label: String, _ item: DiscoveryPeriod, selected: Binding<String>, avoiding: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker(label, selection: Binding(get: { item.id }, set: { selected.wrappedValue = $0 })) {
                ForEach(periods) { entry in
                    if entry.id != avoiding { Text(entry.title).tag(entry.id) }
                }
            }
            let count = item.frequencies.count
            Text("\(count) frequency \(count == 1 ? "group" : "groups") · \(item.samples) monitored samples").bold()
            Text(item.summary).lineLimit(1)
            Text(item.ranges).lineLimit(1).help(item.ranges)
            let settings = item.settings.sorted().joined(separator: " / ")
            Text(settings).lineLimit(2).foregroundStyle(.secondary).help(settings)
        }.font(.callout).padding(10).frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
            .discoverySurface(studio, classicOpacity: 0.4, radius: 8)
    }
}
