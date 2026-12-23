import Foundation

/// Five-minute bins start with reception, not at a UTC clock boundary. Only
/// fresh measured intervals add coverage. Elapsed time between them is missing.
struct MonitorCoverage: Codable, Sendable {
    struct Bucket: Codable, Identifiable, Sendable {
        let start: Date
        var id: Date { start }
        var covered: TimeInterval = 0
        var active: TimeInterval = 0
        var checks = 0
        var detected = 0
        var noiseSeconds: TimeInterval = 0
        var noiseTotal = 0.0

        var noise: Double? { noiseSeconds > 0 ? noiseTotal / noiseSeconds : nil }
        func elapsed(through end: Date) -> Double { min(300, max(0, end.timeIntervalSince(start))) }
        func missing(through end: Date) -> Double { max(0, elapsed(through: end) - covered) }
        func activity(band: Bool) -> Double {
            if band { return checks > 0 ? Double(detected) / Double(checks) : 0 }
            return covered > 0 ? active / covered : 0
        }
    }

    struct Gap: Codable, Identifiable, Sendable {
        let start: Date
        var end: Date
        let reason: String
        var id: Date { start }
    }

    struct Band: Codable, Identifiable, Sendable {
        let id: Int
        var covered: TimeInterval = 0
        var visits = 0
        var checks = 0
        var detected = 0
    }

    let start: Date
    var buckets: [Bucket] = []
    var gaps: [Gap] = []
    var bands: [Band]
    var highlights: [String] = []

    init(start: Date, ranges: [ActivityMonitorRange]) {
        self.start = start
        bands = ranges.indices.map { Band(id: $0) }
    }

    // Runs split every 24 hours. Bound allocation even across system-clock jumps.
    private mutating func index(at date: Date) -> Int {
        let offset = min(86_400, max(0, date.timeIntervalSince(start)))
        let index = min(287, Int(offset / 300))
        while buckets.count <= index {
            buckets.append(Bucket(start: start.addingTimeInterval(Double(buckets.count * 300))))
        }
        return index
    }

    mutating func measure(_ period: DateInterval, noise: Float?, active: Bool?) {
        var cursor = max(start, period.start)
        let end = min(period.end, start.addingTimeInterval(86_400))
        while cursor < end {
            let index = index(at: cursor)
            let boundary = min(end, buckets[index].start.addingTimeInterval(300))
            let seconds = boundary.timeIntervalSince(cursor)
            guard seconds > 0 else { return }
            buckets[index].covered += seconds
            if active == true { buckets[index].active += seconds }
            if let noise, noise.isFinite {
                buckets[index].noiseSeconds += seconds
                buckets[index].noiseTotal += seconds * Double(noise)
            }
            cursor = boundary
        }
    }

    mutating func check(at date: Date, bandIndex: Int?, detected: Bool) {
        let index = index(at: date)
        buckets[index].checks += 1
        if detected { buckets[index].detected += 1 }
        if let bandIndex {
            bands[bandIndex].checks += 1
            if detected { bands[bandIndex].detected += 1 }
        }
    }

    mutating func interrupt(from previous: Date, until now: Date, reason: String, continuing: Bool = false) {
        guard now >= previous else { return }
        _ = index(at: now)
        if continuing && !gaps.isEmpty {
            gaps[gaps.count - 1].end = now
        } else {
            gaps.append(Gap(start: previous, end: now, reason: reason))
            if gaps.count > 256 { gaps.removeFirst() }
        }
    }

    /// Compare only the same SDR, antenna, location and mode. A sweep checks
    /// each frequency intermittently, so a count never implies signal duration.
    static func highlights(for run: BackgroundMonitorRun, windows: [DiscoveryWindow],
                           history: [BackgroundMonitorRun]) -> [String] {
        let hits = run.signals.sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.frequency < $1.frequency
        }
        guard let leader = hits.first else { return [] }
        func label(_ hit: BackgroundMonitorHit) -> String {
            SignalReference.hz(Double(hit.frequency)) + " · " + hit.mode.rawValue
        }
        var result = [String]()
        if leader.count > 1 {
            let unit = run.isBandDiscovery ? "checks" : "visits"
            result.append(label(leader) + " · Most frequent · \(leader.count) \(unit) with signal")
        }
        if let strongest = hits.max(by: { ($0.peak ?? -.infinity) < ($1.peak ?? -.infinity) }),
           let peak = strongest.peak {
            result.append(label(strongest) + String(format: " · Strongest peak · %.1f dB above noise", peak))
        }
        if !run.isBandDiscovery {
            // Quiet channels in older runs cannot be reconstructed from a hit
            // list. Only compare positive detections for tuned channels.
            let prior = history.filter { !$0.isBandDiscovery && $0.receiverID == run.receiverID &&
                $0.setup == run.setup && $0.through <= run.start && $0.id != run.id }
            if let peak = leader.peak,
               let previous = prior.compactMap({ $0.signals.first(where: { $0.id == leader.id })?.peak }).max(),
               peak >= previous + 6 {
                result.append(label(leader) + String(format: " · %.1f dB above prior peak on this setup", peak - previous))
            }
            return result
        }
        let prior = windows.filter { window in
            window.band.source.key == run.receiverID && window.band.source.setup == run.setup &&
            window.band.session != run.id && (window.lastSample ?? window.start) < run.start && window.samples >= 10
        }
        guard !prior.isEmpty else { return result }
        var found = Set<String>()
        // Bound work at handoff. Favor the frequencies heard most often.
        for hit in hits.prefix(16) where hit.count >= 5 {
            var observed = Set<Int>(), seen = Set<Int>()
            var highest: Double?
            for window in prior where window.band.mode == hit.mode && window.band.span.contains(hit.frequency) {
                guard window.checksOutsideDC(at: hit.frequency) >= 10 else { continue }
                if window.band.exclusions?.contains(where: { ($0.lower...$0.upper).contains(hit.frequency) }) == true { continue }
                observed.insert(window.day)
                guard let sample = window.signals[hit.frequency], sample.visible > 0 else { continue }
                seen.insert(window.day)
                if let peak = sample.visiblePeak ?? (sample.visible == sample.count ? sample.peak : nil) {
                    highest = max(highest ?? peak, peak)
                }
            }
            guard !observed.isEmpty else { continue }
            if seen.isEmpty, found.insert("new").inserted {
                result.append(label(hit) + " · New on this setup")
            } else if seen.count == 1 && observed.count >= 3, found.insert("rare").inserted {
                result.append(label(hit) + " · Rare · 1 of \(observed.count) previous UTC days")
            }
            if let highest, let peak = hit.peak, Double(peak) >= highest + 6, found.insert("strong").inserted {
                result.append(label(hit) + String(format: " · %.1f dB above prior peak on this setup", Double(peak) - highest))
            }
            if found.count == 3 { break }
        }
        return result
    }
}

extension BackgroundMonitorRun {
    var coverageLines: [String] {
        guard let coverage else { return [] }
        var lines = [String]()
        if !coverage.highlights.isEmpty { lines += ["Morning highlights"] + coverage.highlights }
        if !coverage.bands.isEmpty {
            lines += ["Band patrol", "Range\tMode\tVisits\tCovered\tChecks\tChecks with signal"]
            for band in coverage.bands where ranges.indices.contains(band.id) {
                let range = ranges[band.id]
                let label = SignalReference.hz(Double(range.lower)) + " – " + SignalReference.hz(Double(range.upper))
                lines.append([label, range.mode.rawValue, String(band.visits), OvernightSession.duration(band.covered),
                              String(band.checks), String(band.detected)].joined(separator: "\t"))
            }
        }
        if !coverage.gaps.isEmpty {
            lines.append("Interruptions · Latest \(coverage.gaps.count) of \(gaps)")
            for gap in coverage.gaps {
                lines.append(SignalDiscovery.utc(gap.start) + " – " + SignalDiscovery.utc(gap.end) + " · " + gap.reason)
            }
        }
        if !coverage.buckets.isEmpty {
            let activity = isBandDiscovery ? "Checks with signal / Checks" : "Active"
            lines += ["Five-minute intervals", "Start UTC\tCovered\tMissing\t\(activity)\tAverage floor"]
            for bucket in coverage.buckets {
                let value = isBandDiscovery ? "\(bucket.detected) / \(bucket.checks)" : OvernightSession.duration(bucket.active)
                lines.append([SignalDiscovery.utc(bucket.start), OvernightSession.duration(bucket.covered),
                              OvernightSession.duration(bucket.missing(through: through)), value,
                              bucket.noise.map { String(format: "%.1f dBFS", $0) } ?? "—"].joined(separator: "\t"))
            }
        }
        return lines
    }
}
