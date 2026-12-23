import Foundation

extension BackgroundMonitorRun {
    var morning: String { OvernightSession.morning(for: start) }
    // A plan reserves the SDR only inside eligible schedule windows.
    var reportElapsed: Double { max(0, through.timeIntervalSince(start)) }
    var reportType: String {
        let kind = isBandDiscovery ? "Band Discovery" : "Channels"
        let label = startedBy.map { $0 + " · " + kind } ?? kind
        return listenAlong == true ? label + " · Listen Along" : label
    }

    private static func dcCheckLabel(_ count: Int) -> String {
        count == 1 ? "1 filtered check" : "\(count.formatted()) filtered checks"
    }

    var dcSpikeSummary: String? {
        guard let centers = dcSpikeChecks, let first = centers.first else { return nil }
        if centers.count == 1 {
            return "Suspected DC spike · \(SignalReference.hz(Double(first.key))) · \(Self.dcCheckLabel(first.value))"
        }
        return "Suspected DC spikes · \(centers.count) centers · \(Self.dcCheckLabel(centers.values.reduce(0, +)))"
    }

    var dcShiftSummary: String? {
        guard let shift = dcShift else { return nil }
        let moved = "RF center shifted from \(SignalReference.hz(Double(shift.original))) to \(SignalReference.hz(Double(shift.shifted)))"
        return shift.followed ? moved + " · Peak recurred at the new center" : moved
    }

    var dcSpikeDetails: [String] {
        guard let centers = dcSpikeChecks, centers.count > 1 else { return [] }
        return centers.sorted { $0.key < $1.key }.map { hz, count in
            SignalReference.hz(Double(hz)) + " · " + Self.dcCheckLabel(count)
        }
    }
}

/// Merge live sessions with persisted runs before choosing dates and receivers.
/// Only the selected morning needs signal counts, rankings or a clip lookup.
struct MonitoringMorning {
    let dates: [String]
    let receiverNames: [String: String]
    let filter: String?
    let summary: DiscoverySummary

    init(overnight: [UUID: OvernightSession], active: [OvernightSession],
         completed: [BackgroundMonitorRun], live: [BackgroundMonitorRun],
         inbox: [TransmissionClip], morning: String, receiver: String?) {
        var timed = overnight
        for run in active { timed[run.id] = run }
        var background = Dictionary(completed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for run in live { background[run.id] = run }
        let nights = Dictionary(grouping: timed.values, by: \.morning)
        let sessions = Dictionary(grouping: background.values, by: \.morning)
        let dates = Set(nights.keys).union(sessions.keys).sorted(by: >)
        let selection = dates.contains(morning) ? morning : (dates.first ?? "")
        let stored = nights[selection] ?? []
        let plans = sessions[selection] ?? []
        var names = [String: String]()
        for run in stored.sorted(by: { $0.start < $1.start }) { names[run.receiverGroup] = run.receiver }
        for run in plans.sorted(by: { $0.start < $1.start }) { names[run.receiverID] = run.receiverName }
        let filter = receiver.flatMap { names[$0] != nil ? $0 : nil }
        self.dates = dates
        receiverNames = names
        self.filter = filter
        summary = DiscoverySummary(stored, morning: selection, receiver: filter, monitors: plans, inbox: inbox)
    }
}

extension DiscoverySummary {
    struct MonitorEntry: Identifiable {
        struct ID: Hashable {
            let run: UUID
            let station: PinnedStation.ID
        }

        let run: BackgroundMonitorRun
        let hit: BackgroundMonitorHit
        var id: ID { ID(run: run.id, station: hit.id) }
    }

    /// One row per run, mode and frequency. A visit can span many seconds
    /// and a single spectrum check can find several signals at once.
    func monitored(bands: Bool, matching query: String = "") -> [MonitorEntry] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let exact = SignalDial.parseMHz(term, within: nil)
        var rows = [MonitorEntry]()
        for run in monitors where run.isBandDiscovery == bands {
            let matches = term.isEmpty || [run.name, run.receiverName, run.setup.label, run.reportType]
                .contains { $0.localizedStandardContains(term) }
            for hit in run.signals {
                if !matches && hit.frequency != exact {
                    let fields = [String(hit.frequency), SignalReference.hz(Double(hit.frequency)),
                                  hit.name ?? "", hit.mode.rawValue]
                    guard fields.contains(where: { $0.localizedStandardContains(term) }) else { continue }
                }
                rows.append(MonitorEntry(run: run, hit: hit))
            }
        }
        rows.sort { a, b in
            if a.hit.count != b.hit.count { return a.hit.count > b.hit.count }
            if a.hit.peak != b.hit.peak { return (a.hit.peak ?? -.infinity) > (b.hit.peak ?? -.infinity) }
            if a.hit.frequency != b.hit.frequency { return a.hit.frequency < b.hit.frequency }
            if a.hit.mode != b.hit.mode { return a.hit.mode.rawValue < b.hit.mode.rawValue }
            return a.run.id.uuidString < b.run.id.uuidString
        }
        return rows
    }

    var monitoringLines: [String] {
        var lines = ["", "Background Monitoring",
                     "Coverage uses fresh receiver time. Visits and spectrum checks are separate observations.",
                     "Inbox clips are still linked. Journal and training totals count the original saves."]
        for run in monitors {
            let unit = run.isBandDiscovery ? "checks" : "visits"
            lines += ["", [run.name, run.reportType, run.completion ?? "Monitoring"].joined(separator: " · "),
                      run.receiverName + " · " + run.setup.label,
                      SignalDiscovery.utc(run.start) + " – " + SignalDiscovery.utc(run.through),
                      OvernightSession.duration(run.covered) + " covered · " +
                      OvernightSession.duration(run.reportElapsed - run.covered) + " missing · \(run.gaps) interruptions",
                      "\(run.checks) \(unit) · \(run.signals.count) signals · \(inboxCounts[run.id] ?? 0) Inbox clips"]
            if let ids = run.journalIDs {
                lines.append("Signal Journal · \(ids.count) waterfall saves · \(run.journalClipCount ?? 0) with audio")
            }
            if let samples = run.trainingCount { lines.append("Training samples saved · \(samples)") }
            if let summary = run.dcSpikeSummary { lines.append(summary) }
            if let shift = run.dcShiftSummary { lines.append(shift) }
            lines += run.dcSpikeDetails
            for range in run.ranges {
                lines.append(SignalReference.hz(Double(range.lower)) + " – " +
                             SignalReference.hz(Double(range.upper)) + " · " + range.mode.rawValue)
            }
            if run.truncated { lines.append("Only the first 2,048 distinct signals are listed for this run.") }
            lines += run.coverageLines
        }
        for bands in [false, true] {
            let rows = monitored(bands: bands)
            guard !rows.isEmpty else { continue }
            let count = bands ? "Checks with signal" : "Visits with signal"
            lines += ["", "Plan\tReceiver\tSession start UTC\tFrequency\tMode\t\(count)\tPeak above noise\tFirst UTC\tLast UTC\tName"]
            for row in rows {
                let hit = row.hit
                let peak = hit.peak.map { String(format: "%.1f dB", $0) } ?? "—"
                let fields = [row.run.name, row.run.receiverName, SignalDiscovery.utc(row.run.start),
                              SignalReference.hz(Double(hit.frequency)), hit.mode.rawValue, String(hit.count),
                              peak, SignalDiscovery.utc(hit.first), SignalDiscovery.utc(hit.last), hit.name ?? ""]
                lines.append(fields.joined(separator: "\t"))
            }
        }
        return lines
    }
}
