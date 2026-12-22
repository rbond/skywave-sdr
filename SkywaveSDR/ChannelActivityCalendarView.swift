import SwiftUI
import Combine

struct ChannelActivityCalendarView: View {
    private typealias Browser = ActivityCalendarBrowser
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic
    @AppStorage(ActivityHistoryPolicy.preferenceKey) private var policy = ActivityHistoryPolicy.automatic
    private var studio: Bool { layout == .studio }
    let session: RadioSession
    let notebook: DiscoveryNotebook
    @ObservedObject private var activity: ChannelActivityLog
    @ObservedObject private var inbox: TransmissionInbox
    @State private var showSettings = false
    @State private var filter = Browser.Filter()
    @State private var browser = Browser()
    @State private var pins: [PinnedStation] = []
    @State private var measured: [ActivityHistoryEntry] = []
    @State private var discovered: [ActivityHistoryEntry] = []
    @State private var direct: [ActivityHistoryEntry] = []
    @State private var indexRevision = 0
    @State private var tick = 0
    @State private var now = Date.now
    @State private var measuredLoaded = false
    @State private var discoveryLoaded = false
    @State private var loggedError: String?
    @State private var discoveryError: String?
    @State private var lookupError: String?
    @State private var station: PinnedStation.ID?
    @State private var channel: ActivityHistoryChannel?
    @State private var followingLiveDesk = false
    @AppStorage(ActivityHistoryRetention.preferenceKey) private var retention = ActivityHistoryRetention.quarter
    @State private var tab: ActivityCalendarTab
    @State private var period: ActivityCalendarPeriod
    @State private var keepsDates = false
    @State private var requestedHour: Int?
    @State private var appliedFilter: Browser.Filter?
    @State private var browserTick = 0
    @State private var selectedHour: Hour?
    @State private var review: TransmissionInboxFilter?
    @State private var snapshot: Snapshot?
    @State private var readError: String?

    init(session: RadioSession, notebook: DiscoveryNotebook? = nil,
         tab: ActivityCalendarTab = .channel, period: ActivityCalendarPeriod = .init()) {
        _tab = State(initialValue: tab)
        _period = State(initialValue: period)
        self.session = session
        self.notebook = notebook ?? session.discoveryFleet.notebook
        activity = session.channelActivity
        inbox = session.transmissionInbox
    }

    private struct Hour: Hashable {
        let day: Date
        let hour: Int
    }

    private struct Scope: Equatable {
        let channel: ActivityHistoryChannel
        let period: DateInterval
    }

    private struct LoadID: Equatable {
        let scope: Scope?
        let revision: Int
        let tick: Int
    }

    private struct LookupID: Equatable {
        let frequency: UInt32?
        let tick: Int
    }

    private struct IndexID: Equatable {
        let filter: Browser.Filter
        let revision: Int
        let live: Set<ActivityHistoryChannel>
    }

    private struct Snapshot {
        let scope: Scope
        let totals: [Hour: ChannelActivityTotals]
    }

    private var calendar: Calendar { .current }
    private var discovery: Bool { channel?.source.countsChecks == true }
    private var currentRow: Browser.Row? { browser.rows.first { $0.id == station } }

    private var days: [Date] { period.days(at: now, retention: retention) }
    private var interval: DateInterval { period.interval(at: now, retention: retention) }

    private var scope: Scope? {
        guard tab == .channel, let channel else { return nil }
        return Scope(channel: channel, period: interval)
    }

    private var totals: [Hour: ChannelActivityTotals] {
        guard let snapshot, snapshot.scope == scope else { return [:] }
        return snapshot.totals
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            HStack(spacing: 10) {
                Picker("Calendar view", selection: $tab) {
                    ForEach(ActivityCalendarTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented).frame(maxWidth: 520)
                Spacer(minLength: 0)
                ActivityPeriodPicker(period: Binding(get: { period }, set: { value in
                    period = value
                    keepsDates = true
                    selectedHour = nil
                    requestedHour = nil
                }), now: now, retention: retention)
            }
            filters.studioToolPanel(studio, padding: 8)
            if let issue = readError ?? loggedError ?? discoveryError ?? lookupError ?? activity.error {
                Label(issue, systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.orange)
            }
            if tab != .channel, !browser.rows.isEmpty, appliedFilter == filter {
                ActivityCalendarOverview(tab: tab, rows: browser.rows, filter: filter, period: interval,
                                         tick: browserTick, activity: activity, notebook: notebook,
                                         studio: studio, inspect: inspect)
            } else if tab != .channel && appliedFilter != filter {
                ProgressView("Updating channels…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let row = currentRow {
                HStack(alignment: .top, spacing: 12) {
                    channelList
                        .frame(width: 240)
                        .studioInsetBackground(studio, opacity: 0.2)
                    chart(row)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            } else if !measuredLoaded || !discoveryLoaded {
                ProgressView("Reading activity…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                emptyState
            }
        }
        .padding(studio ? 14 : 18)
        .frame(minWidth: 950, minHeight: 600)
        .onChange(of: retention) { _, _ in
            period = .init()
            selectedHour = nil
            requestedHour = nil
            refresh()
        }
        .onChange(of: tab) { _, value in
            if value != .channel { keepsDates = true }
        }
        .onReceive(session.$pinnedStations) { pins = $0; indexRevision += 1 }
        .onReceive(Timer.publish(every: 15, on: .main, in: .common).autoconnect()) { _ in refresh() }
        .task(id: LoadID(scope: nil, revision: activity.revision, tick: tick)) { await loadMeasured() }
        .task(id: tick) { await loadDiscovered() }
        .task(id: LookupID(frequency: filter.frequency, tick: tick)) { await lookup() }
        .task(id: IndexID(filter: filter, revision: indexRevision, live: activity.liveDeskChannels)) { await updateBrowser() }
        .task(id: LoadID(scope: scope, revision: discovery ? 0 : activity.revision, tick: tick)) { await load() }
        .task {
            await activity.drain()
            await inbox.reload()
        }
        .sheet(item: $review) { filter in
            VStack(spacing: 0) {
                TransmissionInboxView(inbox: inbox, filter: filter, monitors: session.activityMonitors)
                HStack {
                    Spacer()
                    Button("Done") { review = nil }.keyboardShortcut(.defaultAction)
                }
                .padding([.horizontal, .bottom], 20)
            }
            .studioDetailCanvas(studio)
        }
        .studioToolWindow()
    }

    private var header: some View {
        HStack(spacing: 12) {
            if studio {
                StudioToolHeading(title: "Channel Activity Calendar", symbol: "calendar",
                                  subtitle: "\(retention.rawValue) days of receiver history · Local time")
            } else {
                Image(systemName: "calendar").font(.title2.weight(.semibold)).foregroundStyle(.cyan)
                    .frame(width: 42, height: 42)
                    .background(.cyan.opacity(0.13), in: RoundedRectangle(cornerRadius: 10))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Channel Activity Calendar").font(.title2.bold())
                    Text("\(retention.rawValue) days of receiver history · Local time").foregroundStyle(.secondary)
                }
            }
            Spacer()
            liveShortcut
            ActivityMonitorShortcut(manager: session.activityMonitors)
            Button("History · \(policy.rawValue)", systemImage: "slider.horizontal.3") { showSettings = true }
                .popover(isPresented: $showSettings) { ActivityHistorySettings().padding(18).frame(width: 395) }
            Button("Refresh", systemImage: "arrow.clockwise") {
                Task { await activity.drain(); refresh() }
            }.labelStyle(.iconOnly)
                .help("Refresh activity history")
            SkywaveHelpButton(.activityCalendar, compact: true)
        }
    }

    @ViewBuilder private var liveShortcut: some View {
        if browser.liveDesk.count == 1, let live = browser.liveDesk.first {
            Button("Live · \(liveLabel(live))", systemImage: "waveform") { showLive(live) }
                .help("Show this hour on Receiver Desk · \(live.mode.rawValue) · \(live.receiverName)")
        } else if !browser.liveDesk.isEmpty {
            Menu("Live · \(browser.liveDesk.count) receivers", systemImage: "waveform") {
                ForEach(browser.liveDesk, id: \.self) { live in
                    Button("\(liveLabel(live)) · \(live.mode.rawValue) · \(live.receiverName)") { showLive(live) }
                }
            }.fixedSize()
        }
    }

    private func liveLabel(_ live: ActivityHistoryChannel) -> String {
        PinnedStation(frequency: live.frequency, mode: live.mode, name: "").frequencyLabel
    }

    private func showLive(_ live: ActivityHistoryChannel) {
        let id = PinnedStation.ID(frequency: live.frequency, mode: live.mode)
        if !browser.rows.contains(where: { $0.id == id && $0.entries.contains { $0.channel == live } }) {
            filter = Browser.Filter()
        }
        station = id
        channel = live
        followingLiveDesk = true
        now = .now
        tab = .channel
        if period.preset == .custom { period = .init() }
        period.page = 0
        requestedHour = nil
        selectedHour = Hour(day: calendar.startOfDay(for: now), hour: calendar.component(.hour, from: now))
    }

    private var filters: some View {
        HStack(spacing: 10) {
            TextField("Search name or frequency in MHz", text: $filter.query)
                .textFieldStyle(.roundedBorder).frame(minWidth: 185)
            Picker("Show", selection: $filter.scope) {
                ForEach(Browser.Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .frame(width: 192).help("Recently Active covers the current hour and the previous 23 hours.")
            Picker("Band", selection: $filter.band) {
                ForEach(Browser.Band.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden().frame(width: 132)
            Picker("Receiver and antenna", selection: $filter.receiver) {
                Text("All receivers").tag(nil as String?)
                ForEach(browser.receivers) { receiver in
                    Text(receiver.name).tag(Optional(receiver.id))
                    ForEach(receiver.profiles) { profile in
                        Text("    ↳ \(profile.label)").tag(Optional(profile.id))
                    }
                }
            }
            .labelsHidden().frame(width: 198)
            .help("Choose an SDR for all its history or a saved setup to compare Receiver Desk and Signal Discovery.")
            Button("Reset", systemImage: "xmark.circle") { filter = Browser.Filter() }
                .labelStyle(.iconOnly).help("Clear all filters").disabled(filter == Browser.Filter())
        }
    }

    private var emptyState: some View {
        let filtered = filter != Browser.Filter()
        return ContentUnavailableView {
            Label(filtered ? "No Matching Channels" : "No Activity History Yet", systemImage: "waveform")
        } description: {
            if filtered {
                Text("No matching observations in the past \(retention.rawValue) days. Search by frequency in MHz or try a different filter.")
            } else if policy == .off {
                Text("Activity History is off. Choose Automatic or Monitoring Only to start collecting new observations.")
            } else {
                Text("Run Scan My Pins, Monitor Band or Signal Discovery to build history. Automatic also includes live SDR listening.")
            }
        } actions: {
            if filtered { Button("Clear Filters") { filter = Browser.Filter() } }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var channelList: some View {
        VStack(spacing: 0) {
            HStack {
                Text(browser.rows.count == 1 ? "1 channel" : "\(browser.rows.count) channels").font(.headline)
                Spacer()
                Text(filter.scope == .recent ? "Last 24 hours" : "Last \(retention.rawValue) days").font(.caption).foregroundStyle(.secondary)
            }.padding(10)
            Divider()
            List(selection: Binding(get: { station }, set: { id in
                if let row = browser.rows.first(where: { $0.id == id }) { select(row) }
            })) {
                ForEach(browser.rows) { row in
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.station.frequencyLabel).font(.headline.monospacedDigit())
                            Text(row.station.name).foregroundStyle(.secondary).font(.callout)
                        }.lineLimit(1)
                        Spacer(minLength: 0)
                        if row.entries.count > 1 {
                            Label("\(row.entries.count)", systemImage: "square.stack.3d.up").font(.caption.monospacedDigit())
                                .help("\(row.entries.count) separate sources or receiver setups")
                        }
                        if row.pinned { Image(systemName: "pin.fill").font(.caption).accessibilityLabel("Pinned") }
                    }
                    .padding(.vertical, 4).contentShape(Rectangle()).tag(row.id)
                }
            }.listStyle(.inset).scrollContentBackground(.hidden)
        }
    }

    private func chart(_ row: Browser.Row) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(row.station.frequencyLabel).font(.title2.bold().monospacedDigit())
                Text(row.id.mode.rawValue).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if row.pinned {
                    Text(row.station.name).font(.headline).lineLimit(1).truncationMode(.middle)
                }
            }
            HStack {
                if !row.entries.isEmpty {
                    Picker("Source", selection: Binding(get: { channel }, set: { choice in
                        if let value = row.entries.first(where: { $0.channel == choice }) { select(row, source: value) }
                    })) {
                        ForEach(row.entries, id: \.channel) { entry in
                            Text(sourceLabel(entry.channel)).tag(Optional(entry.channel))
                        }
                    }
                    .help(channel.map(sourceLabel) ?? "Choose one receiver and source")
                } else { Text("This pin has no history yet.").foregroundStyle(.secondary) }
                Spacer()
                StationPinButton(session: session, station: row.station)
            }
            heatmap.studioToolPanel(studio, padding: 0)
            legend
            detail
        }
    }

    private func sourceLabel(_ channel: ActivityHistoryChannel) -> String {
        let receiver = channel.receiverName.isEmpty ? "Unknown receiver" : channel.receiverName
        if channel.source == .desk, channel.setup == nil {
            return "Receiver Desk · \(receiver) · Profile not recorded"
        }
        return "\(channel.source.rawValue) · \(receiver)"
    }

    private var heatmap: some View {
        let values = totals
        let dates = days
        return VStack(spacing: 5) {
            ActivityHourAxis(width: 98)
            GeometryReader { proxy in
                let height = min(31, max(16, floor((proxy.size.height + 4) / CGFloat(min(7, dates.count))) - 4))
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(dates, id: \.self) { day in
                                HStack(spacing: 3) {
                                    Text(day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                                        .font(.caption.monospacedDigit()).lineLimit(1)
                                        .frame(width: 98, alignment: .leading)
                                    ForEach(0..<24, id: \.self) { hour in
                                        let key = Hour(day: day, hour: hour)
                                        cell(key, value: values[key] ?? ChannelActivityTotals())
                                    }
                                }
                                .frame(height: height)
                                .id(day)
                            }
                        }
                    }
                    .onChange(of: selectedHour, initial: true) { _, selection in
                        if let day = selection?.day { scroll.scrollTo(day) }
                    }
                    .onChange(of: dates.first) { _, day in
                        if let day { scroll.scrollTo(day, anchor: .top) }
                    }
                }
            }
            .frame(maxHeight: dates.count < 7 ? CGFloat(dates.count * 35 - 4) : .infinity)
            if dates.count == 1, let day = dates.first {
                dailyChart(day, values: values)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(studio ? 0 : 0.20), in: RoundedRectangle(cornerRadius: 10))
    }

    private func dailyChart(_ day: Date, values: [Hour: ChannelActivityTotals]) -> some View {
        HStack(spacing: 3) {
            VStack(alignment: .trailing) {
                Text("100%")
                Spacer()
                Text("50%")
                Spacer()
                Text("0%")
            }
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            .frame(width: 98, alignment: .trailing)
            ForEach(0..<24, id: \.self) { hour in
                let key = Hour(day: day, hour: hour)
                let value = values[key] ?? ChannelActivityTotals()
                let fraction = value.monitored > 0 ? min(1, value.active / value.monitored) : 0
                Button { selectedHour = key } label: {
                    GeometryReader { space in
                        ZStack(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 4).fill(.secondary.opacity(0.06))
                            if value.monitored > 0 {
                                RoundedRectangle(cornerRadius: 4).fill(ActivityPalette.color(value))
                                    .frame(height: max(3, space.size.height * fraction))
                            }
                        }
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .contentShape(Rectangle())
                    }
                }
                .buttonStyle(.plain).accessibilityHidden(true)
                .help("\(hourLabel(key)) · \(summary(value))")
            }
        }
        .padding(.top, 10)
        .frame(minHeight: 88, maxHeight: 240)
    }

    private func cell(_ hour: Hour, value: ChannelActivityTotals) -> some View {
        let selected = selectedHour == hour
        return Button {
            selectedHour = hour
        } label: {
            RoundedRectangle(cornerRadius: 4)
                .fill(ActivityPalette.color(value))
                .overlay {
                    if value.active > 0 {
                        Circle().fill(.primary.opacity(0.75)).frame(width: 4, height: 4)
                    }
                }
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 4).strokeBorder(.primary, lineWidth: 1.5)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(hourLabel(hour))
        .accessibilityValue(summary(value))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("\(hourLabel(hour)) · \(summary(value))")
    }

    private var legend: some View {
        ActivityScale(caption: discovery ? "Share of checks" : "Share of checked time")
    }

    @ViewBuilder
    private var detail: some View {
        if channel != nil, snapshot?.scope != scope {
            if readError == nil { ProgressView().controlSize(.small) }
        } else if let hour = selectedHour, let station {
            let value = totals[hour] ?? ChannelActivityTotals()
            let filter = TransmissionInboxFilter(station: station, intervals: intervals(for: hour),
                                                 title: hourLabel(hour))
            let count = inbox.clips.filter(filter.includes).count
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(hourLabel(hour)).font(.headline)
                    Text(summary(value)).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if let channel, channel.source == .background || channel.source == .backgroundBand {
                    MonitorCapturesButton(session: session, channel: channel, intervals: intervals(for: hour), tick: tick)
                }
                if count > 0 {
                    Button("Review \(count) \(count == 1 ? "Clip" : "Clips")", systemImage: "tray") { review = filter }
                        .buttonStyle(.borderedProminent)
                } else {
                    Text("No saved Inbox clips").font(.caption).foregroundStyle(.secondary)
                }
                Button("Show total", systemImage: "xmark.circle") { selectedHour = nil }
                    .labelStyle(.iconOnly).buttonStyle(.borderless).help("Show period summary")
            }
            .padding(12)
            .background(.quaternary.opacity(studio ? 0 : 0.2), in: RoundedRectangle(cornerRadius: 8))
            .studioToolPanel(studio, padding: 0)
        } else if channel != nil {
            let combined = totals.values.reduce(into: ChannelActivityTotals()) { $0.add($1) }
            if combined.monitored > 0 {
                HStack(spacing: 24) {
                    metric(discovery ? "Checks" : "Time checked",
                           discovery ? Int(combined.monitored).formatted() : ActivityPalette.duration(combined.monitored))
                    metric(discovery ? "Checks with signal" : "Time with signal",
                           discovery ? Int(combined.active).formatted() : ActivityPalette.duration(combined.active))
                    metric(discovery ? "Share of checks" : "Share of checked time",
                           min(1, combined.active / combined.monitored).formatted(.percent.precision(.fractionLength(1))))
                }
                .padding(12).studioInsetBackground(studio, opacity: 0.22)
            }
            Text(discovery ? "Select an hour to inspect checks for this frequency group. The mode is the receiver setting."
                 : "Select an hour for details and any Inbox clips matching the frequency, mode and time.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline.monospacedDigit())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func hourLabel(_ hour: Hour) -> String {
        let day = hour.day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        return "\(day) · \(String(format: "%02d:00", hour.hour))"
    }

    private func summary(_ value: ChannelActivityTotals) -> String {
        guard value.monitored > 0 else { return "Not checked" }
        if discovery {
            let hits = Int(value.active), checks = Int(value.monitored)
            return "\(hits) of \(checks) checks with a detection" + (hits == 0 ? " · quiet" : "")
        }
        if value.active == 0 { return "\(ActivityPalette.duration(value.monitored)) checked · quiet" }
        let share = min(1, value.active / value.monitored).formatted(.percent.precision(.fractionLength(0)))
        return "\(ActivityPalette.duration(value.monitored)) checked · \(ActivityPalette.duration(value.active)) active (\(share) of checked time)"
    }

    private func intervals(for hour: Hour) -> [DateInterval] {
        guard let day = calendar.dateInterval(of: .day, for: hour.day) else { return [] }
        var intervals: [DateInterval] = []
        var cursor = day.start
        while cursor < day.end, let interval = calendar.dateInterval(of: .hour, for: cursor), interval.end > cursor {
            if calendar.component(.hour, from: cursor) == hour.hour { intervals.append(interval) }
            cursor = interval.end
        }
        return intervals
    }

    private func refresh() {
        now = .now
        if let hour = selectedHour, !interval.contains(hour.day) || hour.day == interval.end { selectedHour = nil }
        tick += 1
    }

    private func select(_ row: Browser.Row, source: ActivityHistoryEntry? = nil) {
        let entry = source ?? row.entries.first
        station = row.id
        channel = entry?.channel
        followingLiveDesk = entry.map { browser.liveDesk.contains($0.channel) } ?? false
        selectedHour = nil
        requestedHour = nil
        let last = entry?.lastChecked ?? now
        if !keepsDates && tab == .channel && period.preset == .week {
            period.showWeek(containing: last, at: now, retention: retention)
        }
    }

    // Keep the exact receiver, antenna and method that produced the comparison.
    private func inspect(_ source: ActivityHistoryChannel, hour: Int?) {
        let id = PinnedStation.ID(frequency: source.frequency, mode: source.mode)
        guard let row = browser.rows.first(where: { $0.id == id }),
              let entry = row.entries.first(where: { $0.channel == source }) else { return }
        keepsDates = true
        select(row, source: entry)
        requestedHour = hour
        tab = .channel
    }

    private func loadMeasured() async {
        defer { if !Task.isCancelled { measuredLoaded = true; indexRevision += 1 } }
        do {
            let entries = try await activity.entries()
            guard !Task.isCancelled else { return }
            measured = entries
            loggedError = nil
        } catch {
            if !Task.isCancelled { loggedError = "Couldn’t read activity. \(error.localizedDescription)" }
        }
    }

    private func loadDiscovered() async {
        defer { if !Task.isCancelled { discoveryLoaded = true; indexRevision += 1 } }
        do {
            let entries = try await notebook.calendarEntries()
            guard !Task.isCancelled else { return }
            discovered = entries
            discoveryError = nil
        } catch {
            if !Task.isCancelled { discoveryError = "Couldn’t read Discovery. \(error.localizedDescription)" }
        }
    }

    // Discovery has a continuous range, so query quiet frequencies on demand.
    private func lookup() async {
        lookupError = nil
        if !direct.isEmpty && direct.first?.channel.frequency != filter.frequency {
            direct = []
            indexRevision += 1
        }
        guard let frequency = filter.frequency else { return }
        do {
            try await Task.sleep(for: .milliseconds(250))
            let entries = try await notebook.calendarEntries(frequency: frequency)
            guard !Task.isCancelled else { return }
            direct = entries
            indexRevision += 1
        } catch {
            if !Task.isCancelled { lookupError = "Couldn’t check this frequency. \(error.localizedDescription)" }
        }
    }

    private func updateBrowser() async {
        // Establish the first selection from both sources, independent of
        // which store finished loading first.
        guard measuredLoaded && discoveryLoaded else { return }
        var items = measured + discovered
        for extra in direct where extra.channel.frequency == filter.frequency {
            if !discovered.contains(where: { $0.channel == extra.channel }) { items.append(extra) }
        }
        let live = activity.liveDeskChannels
        let result = await Task.detached(priority: .userInitiated) { [pins, filter, now] in
            Browser(entries: items, pins: pins, filter: filter, now: now, live: live)
        }.value
        guard !Task.isCancelled else { return }
        browser = result
        appliedFilter = filter
        browserTick = tick
        if let receiver = filter.receiver, !result.hasReceiverFilter(receiver) {
            filter.receiver = nil
        }
        if let row = currentRow {
            // Only follow a live profile change on the same dial and SDR.
            // Leave an explicitly chosen historical setup or past week alone.
            if followingLiveDesk, period.page == 0, period.preset != .custom, let current = channel,
               let next = row.entries.first(where: { $0.channel.deviceKey == current.deviceKey && result.liveDesk.contains($0.channel) }) {
                channel = next.channel
            }
            if !row.entries.contains(where: { $0.channel == channel }) { select(row) }
        } else if let first = result.rows.first {
            select(first)
        } else {
            followingLiveDesk = false
            station = nil
            channel = nil
            selectedHour = nil
        }
    }

    private func load() async {
        readError = nil
        guard let scope else { snapshot = nil; return }
        do {
            // Each snapshot is for exactly one source. The two measures
            // can share a chart scale, but must never share a denominator.
            var totals: [Hour: ChannelActivityTotals] = [:]
            func add(_ value: ChannelActivityTotals, at start: Date) {
                let key = Hour(day: calendar.startOfDay(for: start), hour: calendar.component(.hour, from: start))
                totals[key, default: ChannelActivityTotals()].add(value)
            }
            if scope.channel.source.countsChecks {
                for bucket in try await notebook.calendarRead(scope.channel, during: scope.period) {
                    add(.init(monitored: Double(bucket.checked), active: Double(bucket.detected)), at: bucket.start)
                }
            } else {
                for bucket in try await activity.read(scope.channel, during: scope.period) {
                    add(bucket.totals, at: bucket.start)
                }
            }
            guard !Task.isCancelled else { return }
            snapshot = Snapshot(scope: scope, totals: totals)
            if let hour = requestedHour {
                let matches = days.map { Hour(day: $0, hour: hour) }
                selectedHour = matches.first { (totals[$0]?.active ?? 0) > 0 }
                    ?? matches.first { (totals[$0]?.monitored ?? 0) > 0 }
                requestedHour = nil
            }
        } catch {
            guard !Task.isCancelled else { return }
            snapshot = nil
            readError = "Couldn’t read channel activity. \(error.localizedDescription)"
        }
    }
}
