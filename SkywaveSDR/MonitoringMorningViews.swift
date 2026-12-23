import SwiftUI

struct MonitoringMorningViews: View {
    let session: RadioSession
    let summary: DiscoverySummary
    let query: String
    let embedded: Bool
    @Environment(\.receiverDeskLayout) private var layout
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let channels = summary.monitored(bands: false, matching: query)
        let bands = summary.monitored(bands: true, matching: query)
        VStack(alignment: .leading, spacing: 10) {
            if !summary.runs.isEmpty { Text("Background Monitoring").font(.headline) }
            ForEach(summary.monitors) { run in
                sessionRow(run)
            }
            if channels.isEmpty && bands.isEmpty {
                let detected = summary.monitors.contains { !$0.signals.isEmpty }
                let measured = summary.monitors.contains { $0.checks > 0 }
                Text(detected ? "No background signals match this search." :
                     measured ? "No signals detected during background checks." : "No valid background measurements.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                if summary.monitors.contains(where: \.truncated) {
                    Text("Some sessions reached the limit of 2,048 distinct signals.").foregroundStyle(.orange).font(.callout)
                }
                if !channels.isEmpty { ranking(channels, bands: false) }
                if !bands.isEmpty { ranking(bands, bands: true) }
            }
        }
    }

    private func openHistory(_ id: UUID) {
        session.activityMonitors.request = .init(tab: .history, runID: id)
        if !embedded { openWindow(id: "background-monitoring") }
    }

    private func sessionRow(_ run: BackgroundMonitorRun) -> some View {
        let linked = summary.inboxCounts[run.id] ?? 0
        let description = run.receiverName + " · " + run.setup.label
        let state = run.completion ?? "Monitoring"
        let interval = run.start.formatted(date: .abbreviated, time: .shortened) + " – " +
            run.through.formatted(date: Calendar.current.isDate(run.start, inSameDayAs: run.through) ? .omitted : .abbreviated,
                                  time: .shortened)
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(run.name).font(.headline).lineLimit(1).help(run.name)
                Text(run.reportType).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Text(state).font(.callout).lineLimit(1).help(state)
                    .foregroundStyle(run.completion == nil ? Color.mint : .secondary)
                if run.journalIDs?.isEmpty == false {
                    MonitorCapturesButton(session: session, run: run)
                }
                if run.recordAudio || linked > 0 {
                    MonitorClipsButton(inbox: session.transmissionInbox, runID: run.id).fixedSize()
                }
                Button("History", systemImage: "clock.arrow.circlepath") { openHistory(run.id) }
                    .controlSize(.small).fixedSize()
                    .help("Open this session in Background Monitoring")
            }
            Text(description).lineLimit(1).truncationMode(.middle).help(description)
            HStack(spacing: 12) {
                Text(interval)
                Text(OvernightSession.duration(run.covered) + " covered")
                    .help("Session length " + OvernightSession.duration(run.reportElapsed))
                Text(run.checks.formatted() + (run.isBandDiscovery ? " check" : " visit") + (run.checks == 1 ? "" : "s"))
                if run.gaps > 0 {
                    Text(run.gaps == 1 ? "1 interruption" : "\(run.gaps) interruptions").foregroundStyle(.orange)
                }
            }.monospacedDigit()
            MonitorDCStatus(run: run)
            if (run.trainingCount ?? 0) > 0 { MonitorTrainingButton(run: run) }
            if let coverage = run.coverage, !coverage.buckets.isEmpty {
                MonitorCoverageView(run: run, coverage: coverage, compact: true)
            }
        }
        .font(.callout)
        .padding(10).discoverySurface(layout == .studio, classicOpacity: 0.3, radius: 8)
    }

    private func ranking(_ rows: [DiscoverySummary.MonitorEntry], bands: Bool) -> some View {
        let source = bands ? "Band Discovery" : "Channels"
        let count = bands ? "checks" : "visits"
        let journal = rows.contains { $0.run.journalIDs?.isEmpty == false }
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(source).font(.headline)
                let total = rows.count == 1 ? "1 result" : "\(rows.count) results"
                Text("Ranked by \(count) with a signal · \(total)").font(.callout).foregroundStyle(.secondary)
            }
            columns(nil, bands: bands, journal: journal)
                .padding(.vertical, 5)
                .foregroundStyle(.secondary)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            LazyVStack(alignment: .leading, spacing: 7) {
                ForEach(rows) { item in
                    columns(item, bands: bands, journal: journal)
                }
            }
        }
    }

    // Use identical widths for rows and headings. Give long plan and SDR
    // names flexible space so the signal count, peak and time remain readable.
    private func columns(_ entry: DiscoverySummary.MonitorEntry?, bands: Bool, journal: Bool) -> some View {
        HStack(spacing: 9) {
            Group {
                if let entry {
                    Button(SignalReference.hz(Double(entry.hit.frequency))) { openHistory(entry.run.id) }
                        .buttonStyle(.link).help("Review the session in History")
                } else { Text("Frequency") }
            }.frame(width: 120, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry?.run.name ?? "Plan and signal")
                if let hit = entry?.hit {
                    Text([hit.mode.rawValue, hit.name].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(entry?.run.receiverName ?? "Receiver")
                .truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                .help(entry.map { $0.run.receiverName + " · " + $0.run.setup.label } ?? "Receiver and profile")
            Text(entry?.hit.count.formatted() ?? (bands ? "Checks" : "Visits"))
                .frame(width: 56, alignment: .trailing)
            Text(entry == nil ? "Peak" : entry?.hit.peak.map { String(format: "%.1f dB", $0) } ?? "—")
                .frame(width: 73, alignment: .trailing)
            Text(entry?.hit.last.formatted(date: .omitted, time: .standard) ?? "Last heard")
                .frame(width: 89, alignment: .trailing)
                .help(entry?.hit.last.formatted(date: .abbreviated, time: .standard) ?? "Last detection")
            if journal {
                Group {
                    if let entry {
                        if entry.run.journalIDs?.isEmpty == false {
                            MonitorCapturesButton(session: session, run: entry.run, frequency: entry.hit.frequency, mode: entry.hit.mode)
                        } else { Text("—") }
                    } else { Text("Journal") }
                }.frame(width: 64, alignment: .trailing)
            }
            if !bands {
                Group {
                    if let entry {
                        MonitorClipsButton(inbox: session.transmissionInbox, runID: entry.run.id,
                                           frequency: entry.hit.frequency, mode: entry.hit.mode)
                    } else { Text("Clips") }
                }.frame(width: 62, alignment: .trailing)
            }
        }
        .font(.callout.monospacedDigit()).lineLimit(1).padding(.horizontal, 5)
    }
}
