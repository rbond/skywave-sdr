import SwiftUI

struct OvernightView: View {
    @ObservedObject var session: RadioSession
    @ObservedObject var hunt: SignalHunt
    @ObservedObject var monitor: OvernightMonitor
    @State private var until = true
    @State private var minutes = 480
    @State private var endTime = Calendar.current.nextDate(after: .now, matching: DateComponents(hour: 7, minute: 0), matchingPolicy: .nextTime) ?? Date().addingTimeInterval(28800)
    @State private var copied = false

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                if monitor.running, let run = monitor.report {
                    HStack {
                        Label("Monitoring", systemImage: "moon.stars.fill").font(.headline)
                        Spacer()
                        Text(OvernightSession.duration(run.deadline.timeIntervalSince(run.through)))
                            .font(.headline.monospacedDigit()).foregroundStyle(.mint)
                    }
                    HStack {
                        Text("Ends " + run.deadline.formatted(date: .abbreviated, time: .shortened))
                        if monitor.holdingAwake {
                            Image(systemName: "bolt.fill").foregroundStyle(.yellow).help("Preventing idle system sleep")
                        }
                    }
                    Label(monitor.health.rawValue, systemImage: monitor.health.covered ? "waveform" : "exclamationmark.triangle")
                        .foregroundStyle(monitor.health.covered ? Color.mint : .orange)
                    Button("End session & save report") { hunt.endOvernight(reason: "Ended manually") }
                        .buttonStyle(.borderedProminent)
                } else {
                    Label("Overnight monitoring", systemImage: "moon.stars").font(.headline)
                    Picker("End", selection: $until) {
                        Text("Duration").tag(false)
                        Text("End time").tag(true)
                    }.pickerStyle(.segmented).labelsHidden()
                    if until {
                        DatePicker("Local time", selection: $endTime, displayedComponents: [.date, .hourAndMinute])
                            .datePickerStyle(.field)
                    } else {
                        HStack {
                            TextField("Minutes", value: $minutes, format: .number.grouping(.never)).frame(width: 65)
                            Stepper("minutes", value: $minutes, in: 1...1440)
                            Spacer()
                            Text("\(minutes / 60) h \(minutes % 60) m").foregroundStyle(.secondary)
                        }
                    }
                    Toggle("Keep Mac awake, let display sleep", isOn: $monitor.keepAwake)
                    Button("Start overnight session") {
                        copied = false
                        let deadline = until ? endTime : Date().addingTimeInterval(Double(minutes) * 60)
                        monitor.start(session: session, hunt: hunt, deadline: deadline)
                    }.buttonStyle(.borderedProminent).disabled(!until && !(1...1440).contains(minutes))
                }
                if !monitor.issue.isEmpty {
                    Text(monitor.issue).font(.callout).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text("Automatic saves").font(.headline)
                            Spacer()
                            Text(monitor.freeBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) + " free" } ?? "Space unknown")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        Toggle("Record watched signals on the dial", isOn: $hunt.autoRecord)
                        Toggle("Journal unknowns after 5 seconds", isOn: $hunt.journalUnknown)
                        Group {
                            Stepper("Up to \(monitor.limits.clips) audio clips", value: $monitor.limits.clips, in: 0...500)
                            Stepper("Up to \(monitor.limits.traces) traces", value: $monitor.limits.traces, in: 0...1000, step: 5)
                            Stepper("Keep \(monitor.limits.reserveGB) GB free", value: $monitor.limits.reserveGB, in: 1...100)
                        }.monospacedDigit().disabled(monitor.running)
                        if monitor.storagePaused {
                            Text("Automatic saves paused. Free space is below the reserve or unavailable.")
                                .font(.callout).foregroundStyle(.orange)
                        }
                        Text("Keep Receiver Desk open, the lid open and the Mac plugged in. Other frequencies or receivers count as gaps. The timer stops detection and auto saves, leaving the receiver tuned.")
                            .foregroundStyle(.secondary).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.trailing, 6)
                }
            }.padding(16).frame(width: 322)
            Divider()
            if let run = monitor.report {
                VStack(spacing: 0) {
                    HStack {
                        Text(monitor.running ? "Session so far" : "Morning report").font(.title3.bold())
                        Spacer()
                        Button(copied ? "Copied" : "Copy report", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(run.summary, forType: .string)
                            copied = true
                        }
                        Button("Reports", systemImage: "folder") { NSWorkspace.shared.open(monitor.archive.folder) }
                    }.padding(14)
                    ScrollView {
                        OvernightDetails(run: run).padding(.horizontal, 16).padding(.bottom, 16)
                    }
                }
            } else {
                ContentUnavailableView {
                    Label("Ready for tonight", systemImage: "moon.stars")
                } description: {
                    Text("Start an SDR in Receiver Desk and choose a band. Use Shortwave AM with Shortwave Hunting Mode for scheduled broadcasts. The report will track coverage, noise, signal persistence and saved discoveries.")
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { monitor.load() }
        .onChange(of: monitor.limits.reserveGB) { _, _ in monitor.refreshSpace(at: .now) }
    }
}

private struct OvernightDetails: View {
    let run: OvernightSession
    @State private var sort = Sort.duration
    @State private var recurringOnly = false
    enum Sort: String, CaseIterable { case duration = "Duration", returns = "Appearances", peak = "Strength" }

    private var rows: [OvernightSignal] {
        let filtered = run.ranked.filter { !recurringOnly || ($0.unknown && $0.appearances > 1) }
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
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text([run.receiver, SignalReference.hz(Double(run.dial)), run.mode.rawValue].joined(separator: " · ")).bold()
            Text(run.start.formatted(date: .abbreviated, time: .shortened) + " – " +
                 run.through.formatted(date: .abbreviated, time: .shortened) + " · " + (run.completion ?? "In progress"))
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                stat("Coverage", String(format: "%.1f%%", run.coverage))
                stat("Active", OvernightSession.duration(run.busy))
                stat("Quiet", OvernightSession.duration(run.covered - run.busy))
                stat("Missing", OvernightSession.duration(run.elapsed - run.covered))
            }.padding(10).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            if !run.buckets.isEmpty { OvernightPlot(run: run) }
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
            Text("\(run.clips) audio clips · \(run.traces) waterfall saves · See Alerts & saves").foregroundStyle(.secondary)
            Picker("Rank by", selection: $sort) {
                ForEach(Sort.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            Toggle("Recurring unknowns only", isOn: $recurringOnly)
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(rows) { row in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(SignalReference.hz(Double(row.frequency))).bold()
                            Text(row.station ?? row.suggestion ?? "Unknown").foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Text(OvernightSession.duration(row.duration))
                        Text("×\(row.appearances)").frame(minWidth: 40)
                        Text(String(format: "+%.0f dB", row.peak)).foregroundStyle(.mint).frame(minWidth: 60)
                    }.monospacedDigit()
                }
            }
            Text("Estimated from 1-second samples in 1 kHz groups. An absence of at least 10 monitored seconds separates appearances. Suggested identities are unconfirmed.")
                .font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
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
