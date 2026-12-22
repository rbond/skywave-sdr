import SwiftUI

/// The original Desk archive keeps its chart, signal evidence and training links.
/// New schedules are managed exclusively in Background Monitoring.
struct ArchivedDiscoveryReport: View {
    let run: OvernightSession
    let session: RadioSession
    let fleet: DiscoveryFleet
    @Environment(\.dismiss) private var dismiss
    @Environment(\.receiverDeskLayout) private var layout
    @State private var contributions: TrainingContributions?
    @State private var copied = false

    var body: some View {
        let device = session.receiverDevices.first { $0.discoveryKey == run.receiverKey }
        let hunt = fleet.hunt(for: device)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Session report", systemImage: "sunrise").font(.title2.bold())
                Spacer()
                SkywaveHelpButton(.report)
                Button(copied ? "Copied" : "Copy report", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    let text = run.summary + (contributions?.report(for: [run]) ?? "")
                    copied = NSPasteboard.general.setString(text, forType: .string)
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ScrollView {
                OvernightDetails(run: run, session: session, hunt: hunt, contributions: $contributions,
                                 reviewOnly: device == nil)
            }
        }.padding(18).frame(width: 800, height: 545).studioDetailCanvas(layout == .studio)
    }
}

private struct OvernightDetails: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let run: OvernightSession
    @ObservedObject var session: RadioSession
    @ObservedObject var hunt: SignalHunt
    @Binding var contributions: TrainingContributions?
    let reviewOnly: Bool
    @State private var selected: OvernightSignal?
    @State private var search = ""
    @State private var records = [SignalDiscovery]()
    @State private var journalError = ""
    @State private var sort = Sort.duration
    @State private var recurringOnly = false
    enum Sort: String, CaseIterable { case duration = "Duration", returns = "Appearances", peak = "Strength" }

    private var rows: [OvernightSignal] {
        let filtered = run.ranked.filter { row in
            guard !recurringOnly || (row.unknown && row.appearances > 1) else { return false }
            return search.isEmpty || String(row.frequency).contains(search) ||
                SignalReference.hz(Double(row.frequency)).contains(search) ||
                [row.station, row.context, row.suggestion].compactMap { $0 }.contains { $0.localizedStandardContains(search) }
        }
        switch sort {
        case .duration: return filtered
        case .returns: return filtered.sorted { $0.appearances > $1.appearances }
        case .peak: return filtered.sorted { $0.peak > $1.peak }
        }
    }
    private func stat(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.headline.monospacedDigit())
                .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text([run.receiver, run.dialLabel, run.mode.rawValue].joined(separator: " · ")).bold()
            Text(run.start.formatted(date: .abbreviated, time: .shortened) + " – " +
                 run.through.formatted(date: .abbreviated, time: .shortened) + " · " + (run.completion ?? "In progress"))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                stat("Coverage", String(format: "%.1f%%", run.coverage))
                stat("Active", OvernightSession.duration(run.busy))
                stat("Quiet", OvernightSession.duration(run.covered - run.busy))
                stat("Missing", OvernightSession.duration(run.expectedSeconds - run.covered))
            }.padding(10).discoverySurface(studio, classicOpacity: 0.5, radius: 8)
            if let setup = run.setup { Text(setup.label).font(.callout).foregroundStyle(.secondary) }
            if let settings = run.explorerSettings { Text(settings).font(.caption).foregroundStyle(.secondary) }
            if let range = run.monitoredRange { Text(range.label).font(.callout.monospacedDigit()) }
            TrainingContributionPanel(runs: [run], store: hunt.journalStore.training,
                contributions: $contributions, reload: 0)
            PatrolReportView(run: run, notebook: hunt.notebook, training: hunt.journalStore.training) { selected = $0 }
            if !run.buckets.isEmpty { OvernightPlot(run: run).studioToolPanel(studio) }
            if let bucket = run.quietest, let noise = bucket.noise {
                Text("Lowest average floor " + String(format: "%.1f dBFS", noise) + " at " + bucket.start.formatted(date: .omitted, time: .standard))
            }
            if let busy = run.busiest { Text("Busiest interval began at " + busy.start.formatted(date: .omitted, time: .standard)) }
            if run.gapCount > 0 {
                DisclosureGroup(run.gapCount == 1 ? "1 monitoring gap" : "\(run.gapCount) monitoring gaps") {
                    ForEach(run.gaps.suffix(20).reversed()) { gap in
                        HStack {
                            Text(gap.start, style: .time)
                            Text(gap.reason.rawValue)
                            Spacer()
                            Text(OvernightSession.duration(gap.end.timeIntervalSince(gap.start)))
                        }.font(.caption.monospacedDigit())
                    }
                }.foregroundStyle(.orange)
            }
            if run.storagePauses > 0 { Text("Storage pauses · \(run.storagePauses)").foregroundStyle(.orange) }
            Divider()
            let scheduled = run.signals.values.filter { $0.station != nil }.count
            let recurring = run.signals.values.filter { $0.unknown && $0.appearances > 1 }.count
            Text("\(run.signals.count) frequencies · \(scheduled) scheduled · \(recurring) recurring unknowns").font(.headline)
            Text("\(run.clips) audio clips · \(run.traces) waterfall saves").foregroundStyle(.secondary)
            if !journalError.isEmpty { Text(journalError).foregroundStyle(.orange) }
            if !records.isEmpty {
                ReportWaterfall(records: records, journal: hunt.journalStore)
                if run.discoveryIDs == nil {
                    Text("Older report · captures matched by time, receiver and dial.").font(.caption).foregroundStyle(.secondary)
                }
            }
            Picker("Rank by", selection: $sort) {
                ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            HStack {
                TextField("MHz, kHz or name", text: $search).textFieldStyle(.roundedBorder)
                Toggle("Recurring unknowns only", isOn: $recurringOnly)
            }
            Text("Select a frequency to review. Confidence refers to signal activity, not station identity.")
                .font(.caption).foregroundStyle(.secondary)
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(rows) { row in
                    HStack {
                        VStack(alignment: .leading) {
                            Button(SignalReference.hz(Double(row.frequency))) { selected = row }
                                .buttonStyle(.link).fontWeight(.semibold)
                            Text(row.station ?? row.context ?? row.suggestion ?? "Unknown").foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Text(row.confidence).foregroundStyle(row.confidence == "High" ? Color.mint : .secondary)
                            .font(.caption).frame(width: 50)
                        Text(OvernightSession.duration(row.duration))
                        Text("×\(row.appearances)").frame(minWidth: 40)
                        Text(String(format: "+%.0f dB", row.peak)).foregroundStyle(.mint).frame(minWidth: 60)
                    }.monospacedDigit()
                }
            }
            Text("Estimated from 1-second samples per frequency group. An absence of at least 10 monitored seconds separates appearances. Suggested identities are unconfirmed.")
                .font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
        .task(id: [run.clips, run.traces]) {
            do {
                let entries = try await hunt.journalStore.list().records
                guard !Task.isCancelled else { return }
                records = run.discoveries(in: entries)
                journalError = records.count < run.clips + run.traces ? "Some saved entries are unavailable." : ""
            } catch { journalError = error.localizedDescription }
        }
        .sheet(item: $selected) { row in
            ReportFrequency(run: run, row: row, records: records, session: session, hunt: hunt, reviewOnly: reviewOnly)
        }
    }
}

private struct OvernightPlot: View {
    let run: OvernightSession
    var body: some View {
        let levels = run.buckets.compactMap(\.noise)
        let low = (levels.min() ?? -100) - 1
        let high = (levels.max() ?? -80) + 1
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Noise floor · 5 min averages").bold()
                Spacer()
                if !levels.isEmpty { Text(String(format: "%.0f to %.0f dBFS", low + 1, high - 1)).font(.caption) }
            }
            Canvas { context, size in
                let width = size.width / Double(max(1, run.buckets.count))
                var previous: CGPoint?
                for (i, bucket) in run.buckets.enumerated() {
                    let x = Double(i) * width
                    let height = size.height - 22
                    let total = max(0.001, bucket.elapsed)
                    let segment = CGRect(x: x, y: height + 8, width: width, height: 12)
                    context.fill(Path(segment), with: .color(.secondary.opacity(0.35)))
                    context.fill(Path(CGRect(x: x, y: segment.minY, width: width, height: 12 * bucket.busy / total)), with: .color(.mint))
                    let missing = 12 * bucket.missing / total
                    context.fill(Path(CGRect(x: x, y: segment.maxY - missing, width: width, height: missing)), with: .color(.orange))
                    guard let noise = bucket.noise else { previous = nil; continue }
                    let point = CGPoint(x: x + width / 2, y: (high - noise) / (high - low) * height)
                    if let previous, bucket.missing == 0 {
                        var line = Path()
                        line.move(to: previous)
                        line.addLine(to: point)
                        context.stroke(line, with: .color(.cyan), lineWidth: 1.5)
                    }
                    context.fill(Path(ellipseIn: CGRect(x: point.x-2, y: point.y-2, width: 4, height: 4)), with: .color(.cyan))
                    previous = bucket.missing == 0 ? point : nil
                }
            }.frame(height: 86)
            HStack {
                Text(run.start, style: .time)
                Spacer()
                Text("● Active").foregroundStyle(.mint)
                Text("● Quiet").foregroundStyle(.secondary)
                Text("● Missing").foregroundStyle(.orange)
                Spacer()
                Text(run.through, style: .time)
            }.font(.caption)
        }
    }
}

extension OvernightSession {
    func discoveries(in entries: [SignalDiscovery]) -> [SignalDiscovery] {
        if let discoveryIDs {
            let ids = Set(discoveryIDs)
            return entries.filter { ids.contains($0.id) }
        }
        // Older sessions did not record journal UUIDs.
        return entries.filter {
            $0.date >= start && $0.date <= through && $0.receiver == receiver &&
            $0.dial == dial && $0.mode == mode && $0.recording == nil
        }
    }
}

struct ReportFrequency: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let run: OvernightSession
    let row: OvernightSignal
    let records: [SignalDiscovery]
    @ObservedObject var session: RadioSession
    @ObservedObject var hunt: SignalHunt
    @Environment(\.dismiss) private var dismiss

    var reviewOnly = false

    private var nearby: [SignalDiscovery] {
        records.filter {
            let delta = Double(row.frequency) - $0.frequency
            return abs(delta) <= 500 || (delta >= $0.measurements.lower && delta <= $0.measurements.upper)
        }.sorted { abs($0.frequency - Double(row.frequency)) < abs($1.frequency - Double(row.frequency)) }
    }

    var body: some View {
        let dial = SignalDial(frequency: row.frequency, mode: run.mode)
        let title = row.station ?? row.context ?? row.suggestion ?? "Unknown"
        let watched = hunt.watches.contains { $0.frequency == row.frequency }
        let tuneIssue: String? = if reviewOnly {
            "Select the original receiver to tune or watch."
        } else if run.completion == nil {
            "Tuning is available after the session ends."
        } else {
            hunt.tuneIssue(dial, session)
        }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                if studio {
                    StudioToolHeading(title: SignalReference.hz(Double(row.frequency)), symbol: "waveform",
                                      subtitle: run.receiver + " · " + run.mode.rawValue)
                } else {
                    Text(SignalReference.hz(Double(row.frequency))).font(.title.bold()).monospacedDigit()
                }
                Spacer()
                SkywaveHelpButton(.reportDetail, status: tuneIssue ??
                    (watched ? "This frequency is already on the watchlist." : "Watch saves this frequency. Tune changes the receiver dial and mode."))
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(title).font(.headline)
                    Text("\(row.confidence) activity confidence · \(OvernightSession.duration(row.duration)) observed · \(row.appearances) appearances")
                    Text(String(format: "Peak %+.1f dB · Confidence uses observed time, strength and recurrence. Identity remains unconfirmed.", row.peak))
                        .foregroundStyle(.secondary)
                    if let candidates = row.candidates, !candidates.isEmpty {
                        Divider()
                        Text("Schedule matches during reception").font(.headline)
                        ForEach(candidates, id: \.self) { Text($0) }
                    } else if run.mode == .shortwaveAM && run.patrol == nil && row.lastDetection == nil {
                        let options = hunt.index.alternatives(for: row.frequency, during: run, listener: hunt.directory.location)
                        if !options.isEmpty {
                            Divider()
                            Text("HFCC · scheduled during this session").font(.headline)
                            Text("Rechecked with the local schedule. Exact detection times were not saved.").foregroundStyle(.secondary)
                            ForEach(Array(options.enumerated()), id: \.offset) { Text($0.element) }
                        }
                    }
                    if run.completion != nil {
                        ReceptionReviewButton(run: run, notebook: hunt.notebook, training: hunt.journalStore.training,
                                              frequency: row.frequency)
                    }
                    Divider()
                    if nearby.isEmpty {
                        Text("No journal waterfall overlaps this frequency.").foregroundStyle(.secondary)
                    } else {
                        Text("Captures covering this frequency").font(.headline)
                        ReportWaterfall(records: nearby, journal: hunt.journalStore)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.studioToolPanel(studio, padding: 12)
            if let tuneIssue { Text(tuneIssue).foregroundStyle(.secondary) }
            HStack {
                Button(watched ? "Watching" : "Watch", systemImage: "star") {
                    hunt.watch(row.frequency, name: title == "Unknown" ? SignalReference.hz(Double(row.frequency)) : title)
                }.disabled(watched || reviewOnly)
                Spacer()
                Button("Tune · " + run.mode.rawValue) {
                    guard !hunt.overnight.running else { return }
                    hunt.tune(dial, session)
                    dismiss()
                }.disabled(tuneIssue != nil)
            }
        }.padding(20).frame(width: 560, height: 480).studioDetailCanvas(studio)
    }
}

private struct ReportWaterfall: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let records: [SignalDiscovery]
    let journal: SignalJournalStore
    @State private var selection: UUID?
    @State private var loaded: UUID?
    @State private var media: SignalDiscoveryMedia?
    @State private var error = ""
    @ObservedObject private var desk = SignalIDDesk.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let record = records.first(where: { $0.id == selection }) ?? records.first {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Picker("Saved trace", selection: Binding(get: { record.id }, set: { selection = $0 })) {
                        ForEach(records) { item in
                            Text(item.date.formatted(date: .omitted, time: .standard) + " · " +
                                SignalReference.hz(item.frequency)).tag(item.id)
                        }
                    }.labelsHidden()
                    if let media, loaded == record.id {
                        Button(media.clip == nil ? "Open in Signal ID" : "Review audio") {
                            desk.reopen(record, media: media)
                            openWindow(id: "signal-id")
                        }.disabled(desk.loading || desk.analyzing || desk.finishing)
                    }
                }
                if let media, loaded == record.id, !media.rows.isEmpty {
                    WaterfallView(rows: media.rows, historyDepth: media.rows.count)
                        .id(record.id).frame(height: 92)
                        .clipShape(RoundedRectangle(cornerRadius: studio ? 7 : 0))
                    HStack {
                        Text(SignalReference.hz(record.frequency + record.measurements.lower))
                        Spacer()
                        Text(SignalReference.hz(record.frequency + record.measurements.upper))
                    }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                } else if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            }
            .task(id: record.id) {
                error = ""
                media = nil
                do {
                    let result = try await journal.media(record.id)
                    guard !Task.isCancelled else { return }
                    loaded = record.id
                    media = result
                } catch { if !Task.isCancelled { self.error = "This journal capture is unavailable." } }
            }
        }
    }
}
