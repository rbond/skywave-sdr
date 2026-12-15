import Foundation

enum OvernightHealth: String, Codable, Sendable {
    case active = "Receiving"
    case quiet = "Quiet band"
    case disconnected = "Receiver disconnected or stream failed"
    case stopped = "Receiver stopped"
    case stalled = "No fresh waterfall frames"
    case unavailable = "Receiver unavailable or replaying"
    case changed = "Receiver or dial changed"
    case interrupted = "Monitoring interrupted"

    var covered: Bool { self == .active || self == .quiet }
}

struct OvernightBucket: Codable, Identifiable, Sendable {
    let start: Date
    var id: Date { start }
    var covered = 0.0
    var busy = 0.0
    var missing = 0.0
    var noiseTotal = 0.0
    var noise: Double? { covered > 0 ? noiseTotal / covered : nil }
    var elapsed: Double { covered + missing }
}

struct OvernightSignal: Codable, Identifiable, Sendable {
    let frequency: UInt32
    var id: UInt32 { frequency }
    var duration = 0.0
    var appearances = 0
    var peak: Float = 0
    var lastCovered = 0.0
    var suggestion: String?
    var station: String?
    var unknown: Bool { station == nil && suggestion == nil }
}

struct OvernightGap: Codable, Identifiable, Sendable {
    let start: Date
    var id: Date { start }
    var end: Date
    let reason: OvernightHealth
}

struct OvernightSession: Codable, Identifiable, Sendable {
    private(set) var id = UUID()
    let start: Date
    let deadline: Date
    let device: UInt32
    let receiver: String
    let dial: UInt32
    let mode: ReceiverMode
    let keepAwake: Bool
    var through: Date
    var completion: String?
    var buckets = [OvernightBucket]()
    var signals = [UInt32: OvernightSignal]()
    var gaps = [OvernightGap]()
    var gapCount = 0
    var clips = 0
    var traces = 0
    var storagePauses = 0

    init(start: Date, deadline: Date, device: UInt32, receiver: String, dial: UInt32, mode: ReceiverMode, keepAwake: Bool) {
        self.start = start
        self.through = start
        self.deadline = deadline
        self.device = device
        self.receiver = receiver
        self.dial = dial
        self.mode = mode
        self.keepAwake = keepAwake
    }

    var elapsed: Double { through.timeIntervalSince(start) }
    var covered: Double { buckets.reduce(0) { $0 + $1.covered } }
    var busy: Double { buckets.reduce(0) { $0 + $1.busy } }
    var coverage: Double { elapsed > 0 ? min(100, covered * 100 / elapsed) : 0 }
    var ranked: [OvernightSignal] {
        signals.values.sorted {
            if $0.duration != $1.duration { return $0.duration > $1.duration }
            if $0.appearances != $1.appearances { return $0.appearances > $1.appearances }
            return $0.peak > $1.peak
        }
    }
    var quietest: OvernightBucket? {
        buckets.filter { $0.noise != nil }.min { ($0.noise ?? 0) < ($1.noise ?? 0) }
    }
    var busiest: OvernightBucket? {
        buckets.filter { $0.busy > 0 }.max { $0.busy < $1.busy }
    }

    // Time without a new frame is missing coverage. Never interpolate across
    // sleep or a suspended main loop, even if a new frame arrives on wake.
    mutating func sample(until time: Date, health: OvernightHealth, noise: Float?,
                         detections: [WaterfallSignal], hints: [UUID: HuntHint]) {
        let end = min(time, deadline)
        let delta = end.timeIntervalSince(through)
        guard completion == nil, delta > 0 else { return }
        var state = health
        if state.covered && noise?.isFinite != true { state = .stalled }
        if delta > 2.5 { state = .interrupted }
        if !state.covered {
            if let last = gaps.last, last.end == through && last.reason == state {
                gaps[gaps.count - 1].end = end
            } else {
                gapCount += 1
                gaps.append(OvernightGap(start: through, end: end, reason: state))
                if gaps.count > 256 { gaps.removeFirst() }
            }
        } else {
            // Count a frequency only once per observation, even with multiple
            // peaks on that channel. A ten-second absence separates appearances.
            let monitored = covered
            var seen = Set<UInt32>()
            for signal in detections.sorted(by: { $0.margin > $1.margin }) {
                let hint = hints[signal.id]
                let hz = hint?.stations.first?.frequency ?? UInt32((signal.observedHz / 1000).rounded()) * 1000
                guard seen.insert(hz).inserted else { continue }
                var item = signals[hz] ?? OvernightSignal(frequency: hz)
                if item.appearances == 0 || monitored - item.lastCovered >= 10 { item.appearances += 1 }
                item.lastCovered = monitored + delta
                item.duration += delta
                item.peak = max(item.peak, signal.margin)
                if let ref = hint?.reference { item.suggestion = ref }
                if let station = hint?.stations.first { item.station = station.broadcaster }
                signals[hz] = item
            }
        }
        while through < end {
            if buckets.isEmpty || through >= start.addingTimeInterval(Double(buckets.count * 300)) {
                buckets.append(OvernightBucket(start: through))
            }
            let index = buckets.count - 1
            let boundary = min(end, start.addingTimeInterval(Double(buckets.count * 300)))
            let seconds = boundary.timeIntervalSince(through)
            if state.covered, let noise {
                buckets[index].covered += seconds
                buckets[index].noiseTotal += seconds * Double(noise)
                if !detections.isEmpty { buckets[index].busy += seconds }
            } else { buckets[index].missing += seconds }
            through = boundary
        }
    }

    static func duration(_ seconds: Double) -> String {
        let n = max(0, Int(seconds.rounded()))
        return String(format: "%02d:%02d:%02d", n / 3600, n / 60 % 60, n % 60)
    }

    var summary: String {
        let rows = ranked
        let scheduled = rows.filter { $0.station != nil }
        let recurring = rows.filter { $0.unknown && $0.appearances > 1 }
        var lines = ["Skywave SDR · Overnight report · " + (completion ?? "In progress"),
            SignalDiscovery.utc(start) + " – " + SignalDiscovery.utc(through),
            "\(receiver) · \(mode.rawValue) · \(SignalReference.hz(Double(dial)))",
            String(format: "%.1f%% monitored", coverage) + " · " + Self.duration(covered) + " received · " +
            Self.duration(covered - busy) + " quiet · " + Self.duration(elapsed - covered) + " missing",
            "\(rows.count) frequencies · \(scheduled.count) with a schedule match · \(recurring.count) recurring unknowns",
            "\(clips) recordings · \(traces) waterfall saves · \(storagePauses) storage pauses"]
        if let bucket = busiest {
            lines.append("Most active interval began " + SignalDiscovery.utc(bucket.start) + " · " + Self.duration(bucket.busy) + " active")
        }
        if let bucket = quietest, let noise = bucket.noise {
            lines.append("Lowest average noise began " + SignalDiscovery.utc(bucket.start) + String(format: " · %.1f dBFS", noise))
        }
        lines += ["", "Ranked by observed time · 1 kHz groups · Suggested identities are unconfirmed",
                  "Appearances are separated by at least 10 monitored seconds of absence.",
                  "Frequency\tObserved\tAppearances\tPeak above noise\tSuggestion"]
        for row in rows {
            lines.append([SignalReference.hz(Double(row.frequency)), Self.duration(row.duration), String(row.appearances),
                String(format: "%.1f dB", row.peak), row.station ?? row.suggestion ?? "Unknown"].joined(separator: "\t"))
        }
        lines += ["", "Monitoring gaps · \(gapCount) total · latest \(gaps.count) shown"]
        for gap in gaps {
            lines.append(SignalDiscovery.utc(gap.start) + " – " + SignalDiscovery.utc(gap.end) + " · " + gap.reason.rawValue)
        }
        lines += ["", "Five-minute intervals", "Start UTC\tMonitored\tActive\tMissing\tAverage floor"]
        for bucket in buckets {
            lines.append([SignalDiscovery.utc(bucket.start), Self.duration(bucket.covered), Self.duration(bucket.busy),
                Self.duration(bucket.missing), bucket.noise.map { String(format: "%.1f dBFS", $0) } ?? "—"].joined(separator: "\t"))
        }
        return lines.joined(separator: "\n")
    }
}
