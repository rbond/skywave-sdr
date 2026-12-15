import SwiftUI

struct SignalHuntView: View {
    @ObservedObject var session: RadioSession
    @ObservedObject var hunt: SignalHunt
    @ObservedObject private var desk = SignalIDDesk.shared
    @Environment(\.openWindow) private var openWindow
    enum Page: String, CaseIterable { case live = "Live", watch = "Watchlist", report = "24 hours", events = "Alerts & saves", overnight = "Overnight" }
    @State private var page = Page.live
    @State private var selection: UUID?
    @State private var name = ""
    @State private var frequency = ""
    @State private var scheduledOnly = false
    @State private var search = ""
    @State private var opening = false

    private var busy: Bool { desk.loading || desk.analyzing || desk.finishing || opening }
    private var live: [WaterfallSignal] {
        hunt.signals.filter { signal in
            let hint = hunt.hints[signal.id]
            if hunt.hunting && scheduledOnly && hint?.stations.isEmpty != false { return false }
            return search.isEmpty || [SignalReference.hz(signal.observedHz), signal.kind, hint?.title ?? ""]
                .contains { $0.localizedStandardContains(search) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Label("Signal Discovery", systemImage: "scope").font(.title2.bold())
                Spacer()
                Toggle("Detect Signals", isOn: $hunt.enabled)
                Toggle("Shortwave Hunting Mode", isOn: $hunt.hunting)
                    .help("Track persistent carriers and check the HFCC schedule on Shortwave AM. This does not retune.")
            }.toggleStyle(.switch).controlSize(.small).padding(16)
            HStack {
                SignalHuntTabs(selection: $page)
                Spacer(minLength: 12)
                if let recording = hunt.recording {
                    Label(recording, systemImage: "record.circle.fill").foregroundStyle(.red)
                    Button("Stop & Save") { hunt.finishRecording() }
                } else {
                    Button("Signal ID", systemImage: "waveform") { openWindow(id: "signal-id") }
                }
            }.frame(height: 26).padding(.horizontal, 16).padding(.bottom, 12)
            Divider()
            if hunt.hunting {
                HStack {
                    Image(systemName: "radio").foregroundStyle(.cyan)
                    Text(hunt.index.season.map { "HFCC " + $0 } ?? "No HFCC schedule").bold()
                    if hunt.index.season != ShortwaveSchedule.season(at: .now) {
                        Text("Update for this season").foregroundStyle(.orange)
                    } else if hunt.detector.floor == nil || (hunt.signals.first?.source.mode ?? session.radio.snapshot().mode) != .shortwaveAM {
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
                case .watch: watchlist
                case .report: HuntHeatmap(report: hunt.report)
                case .events: events
                case .overnight: OvernightView(session: session, hunt: hunt, monitor: hunt.overnight)
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Circle().fill(hunt.enabled && hunt.detector.floor != nil ? Color.mint : .secondary).frame(width: 8, height: 8)
                Text(!hunt.enabled ? "Detection off" : hunt.detector.floor == nil ? "Waiting for live SDR" : "\(hunt.signals.count) live")
                if !hunt.issue.isEmpty {
                    Text(hunt.issue).foregroundStyle(.orange).lineLimit(2)
                    Button("Dismiss") { hunt.issue = "" }
                } else if let event = hunt.banner {
                    Button(event.message) { page = .events }.buttonStyle(.link).lineLimit(1)
                }
                Spacer()
                Text("\(hunt.index.references) references · \(hunt.watches.count) watched").foregroundStyle(.secondary)
                Button("Reload local references", systemImage: "arrow.clockwise") { Task { await hunt.prepare() } }
                    .labelStyle(.iconOnly).help("Reload the local library and HFCC cache")
            }.font(.callout).padding(12)
        }
        .frame(minWidth: 850, minHeight: 550)
        .task { await hunt.prepare() }
    }

    private var liveView: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 6) {
                TextField("Frequency or signal", text: $search).textFieldStyle(.roundedBorder).padding(10)
                if hunt.hunting { Toggle("Scheduled only", isOn: $scheduledOnly).padding(.horizontal, 12) }
                List(live, selection: $selection) { signal in
                    let hint = hunt.hints[signal.id]
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            if hint?.watched == true { Image(systemName: "star.fill").foregroundStyle(.yellow) }
                            Text(SignalReference.hz(signal.observedHz.rounded())).bold()
                            Spacer()
                            Text(String(format: "%+.0f dB", signal.margin)).foregroundStyle(.mint)
                        }.monospacedDigit()
                        Text(hint?.title ?? signal.kind).lineLimit(1)
                            .foregroundStyle(hint?.stations.isEmpty == false ? Color.cyan : .secondary)
                    }.padding(.vertical, 4)
                }.listStyle(.inset)
            }.frame(minWidth: 255, idealWidth: 310, maxWidth: 415)
            if let signal = live.first(where: { $0.id == selection }) ?? (selection == nil ? live.first : nil) {
                ScrollView { detail(signal, hint: hunt.hints[signal.id] ?? HuntHint()).padding(18) }
                    .frame(minWidth: 500, maxWidth: .infinity)
            } else {
                VStack(spacing: 12) {
                    ContentUnavailableView(selection == nil ? "No matching signals" : "Trace no longer visible",
                        systemImage: "waveform.path.ecg", description: Text("Enable Detect Signals and start an SDR in Receiver Desk. Use the waterfall list for recent traces."))
                    if selection != nil { Button("Follow live signals") { selection = nil } }
                }.frame(minWidth: 500, maxWidth: .infinity)
            }
        }
    }

    private func detail(_ signal: WaterfallSignal, hint: HuntHint) -> some View {
        let hz = hint.stations.first?.frequency ?? UInt32(signal.observedHz.rounded())
        let mode = hint.stations.first?.mode ?? signal.source.mode
        let dial = SignalDial(frequency: hz, mode: mode)
        let suggestion = SignalRecommendation(frequency: hz, mode: mode,
            widths: signal.shortwave && signal.margin < 14 ? [5_000] : [])
        let unavailable = dial.issue(session)
        let values = hunt.strengths[signal.id] ?? []
        let observed = SignalReference.hz(signal.observedHz.rounded())
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(observed).font(.title.bold()).monospacedDigit()
                Spacer()
                Button(hint.watched ? "Watching" : "Watch", systemImage: hint.watched ? "star.fill" : "star") {
                    if let watch = hunt.watch(for: signal) { hunt.watches.removeAll { $0.id == watch.id } }
                    else { hunt.watch(hz, name: hint.stations.first?.broadcaster ?? hint.reference ?? observed) }
                }
            }
            Text([hint.reference.map { "Possible " + $0 } ?? signal.kind, hint.persistent ? "Weak persistent carrier" : "",
                  String(format: "%.1f s observed", signal.duration)].filter { !$0.isEmpty }.joined(separator: " · "))
                .foregroundStyle(.secondary)
            if let similarity = hint.similarity {
                Text("Waterfall similarity \(similarity)% · Local reference").font(.callout).foregroundStyle(.mint)
            }
            ForEach(hint.stations.prefix(2)) { station in
                Divider()
                Label(station.broadcaster, systemImage: "radio").font(.headline).foregroundStyle(.cyan)
                Text(([SignalReference.hz(Double(station.frequency)), station.timeLabel, station.site] + station.languages)
                    .filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(.secondary)
                if station.mode == nil { Text("Unsupported modulation · Tune uses the current mode.").font(.caption) }
            }
            if hint.stations.count > 2 {
                Text("Identify to review all \(hint.stations.count) scheduled broadcasts.").font(.callout)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Peak above noise").bold()
                    Spacer()
                    Text(String(format: "%+.1f dB", signal.margin)).foregroundStyle(.mint).monospacedDigit()
                }
                HuntStrength(values: values).frame(height: 68)
                Text(String(format: "Last %d samples · %.0f to %.0f dB above noise · %.0f dBFS now",
                            values.count, values.min() ?? signal.margin, values.max() ?? signal.margin, signal.level))
                    .font(.caption).foregroundStyle(.secondary)
            }.padding(12).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                Button("Tune") { dial.tune(session) }.disabled(busy || unavailable != nil)
                Button("Identify") {
                    desk.inspectDetection(session, signal: signal, measurements: hunt.detector.measurement(for: signal), live: true)
                    openWindow(id: "signal-id")
                }.disabled(busy)
                Button("Record 10 s", systemImage: "record.circle") {
                    if !hunt.record(signal, session: session) { hunt.issue = "Check the live dial and receiver." }
                }.disabled(!hunt.canRecord(signal, session: session))
            }
            if unavailable == nil {
                Text(signal.onDial ? "Record saves the tuned audio and trace in the Signal ID journal." :
                    "Tune to this signal before recording. Identify leaves the dial alone.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let suggestion, hint.stations.isEmpty || hint.stations.first?.mode != nil {
                SignalApplyView(session: session, suggestion: suggestion, busy: busy)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var watchlist: some View {
        HStack(alignment: .top, spacing: 20) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Watched frequencies").font(.headline)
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
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Monitoring").font(.headline)
                    Text("Keep Receiver Desk open and listening. Watches cover the current RF capture only. Alerts appear after a second of activity and repeat after a minute of absence.")
                    Toggle("Alert for scheduled shortwave broadcasts", isOn: $hunt.scheduleAlerts)
                    Toggle("Play a sound for alerts", isOn: $hunt.sound)
                    Divider()
                    Text("Automatic saves").font(.headline)
                    Toggle("Record watched signals on the dial", isOn: $hunt.autoRecord)
                    Toggle("Journal unknown signals lasting 5 s", isOn: $hunt.journalUnknown)
                    Text("The journal saves up to 10 seconds of tuned audio for watched signals. Unknowns save a waterfall only. A frequency can be saved automatically every 30 minutes, up to 30 clips and 100 traces per launch outside a timed session. Overnight has separate limits.")
                        .font(.callout).foregroundStyle(.secondary)
                    Text("Monitoring never retunes. Auto saves start off each time Skywave opens.").font(.callout).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(width: 365)
        }.padding(18)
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
                                let records = try await SignalJournalStore.shared.list()
                                guard let record = records.records.first(where: { $0.id == id }) else {
                                    hunt.issue = "This journal entry is no longer available."
                                    return
                                }
                                let media = try await SignalJournalStore.shared.media(id)
                                guard !desk.analyzing && !desk.finishing && !desk.loading else { return }
                                desk.reopen(record, media: media)
                                openWindow(id: "signal-id")
                            } catch { hunt.issue = error.localizedDescription }
                        }
                    }.disabled(busy)
                }
            }.padding(.vertical, 5)
        }.overlay {
            if hunt.report.events.isEmpty { ContentUnavailableView("No alerts or saves yet", systemImage: "bell") }
        }
    }
}

/// Keep the same hit targets while the live receiver updates the rest of the window.
struct SignalHuntTabs: View {
    typealias Page = SignalHuntView.Page
    @Binding var selection: Page
    @FocusState private var focused: Page?

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Page.allCases, id: \.self) { page in
                Button {
                    selection = page
                } label: {
                    Text(page.rawValue)
                        .lineLimit(1)
                        .frame(width: 110, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background {
                    if selection == page {
                        RoundedRectangle(cornerRadius: 5)
                            .fill(Color.primary.opacity(0.15))
                            .padding(1)
                    }
                }
                .focused($focused, equals: page)
                .accessibilityAddTraits(selection == page ? .isSelected : [])
            }
        }
        .fixedSize()
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("View")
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
    let report: HuntReport
    var body: some View {
        let now = HuntReport.hour(.now)
        let rows = report.activity.values.filter { HuntReport.hour($0.last) > now - 24 }.sorted { $0.total > $1.total }
        let saves = report.events.filter { $0.discovery != nil }.count
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Activity by UTC hour").font(.headline)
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
                }
                Text("Peak").frame(width: 56)
            }.font(.caption.monospacedDigit())
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(rows) { row in
                        HStack(spacing: 3) {
                            Text(SignalReference.hz(Double(row.frequency))).frame(width: 112, alignment: .leading)
                            ForEach((now-23)...now, id: \.self) { hour in
                                let hits = row.hours[hour] ?? 0
                                RoundedRectangle(cornerRadius: 3).fill(hits == 0 ? Color.secondary.opacity(0.12) :
                                    Color.mint.opacity(min(1, 0.18 + log10(Double(hits)) / 4)))
                                    .frame(height: 22).help("\(row.title) · \(hour % 24) UTC · \(hits) samples")
                            }
                            Text(String(format: "+%.0f dB", row.peak)).frame(width: 56)
                        }.font(.callout.monospacedDigit())
                    }
                }
            }.overlay {
                if rows.isEmpty { ContentUnavailableView("No monitored activity yet", systemImage: "square.grid.3x3") }
            }
            Text("Sampled about once a second, grouped to 1 kHz. Empty cells can also mean the receiver was elsewhere or off.").font(.caption).foregroundStyle(.secondary)
        }.padding(18)
    }
}
