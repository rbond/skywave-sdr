import Foundation

struct DiscoveryPeriod: Identifiable, Sendable {
    let id: String
    let title: String
    let windows: [DiscoveryWindow]
    var source: DiscoverySource { windows[0].band.source }
    var samples: Int { windows.reduce(0) { $0 + $1.samples } }
    var settings: Set<String> { Set(windows.map { $0.band.settings }) }
    var frequencies: Set<UInt32> {
        Set(windows.flatMap { $0.signals.compactMap { $1.visible > 0 ? $0 : nil } })
    }
    var summary: String {
        var names = Set<String>()
        var sums = [UInt32: Double]()
        var counts = [UInt32: Int]()
        for block in windows {
            for (hz, signal) in block.signals where signal.visible > 0 {
                if let name = signal.station { names.insert(name) }
                if signal.count > 0 {
                    sums[hz, default: 0] += signal.visibleSum
                    counts[hz, default: 0] += signal.visible
                }
            }
        }
        let values = sums.map { $0.value / Double(counts[$0.key] ?? 1) }.sorted()
        guard !values.isEmpty else { return "Prior report · approximate samples" }
        let median = (values[(values.count - 1) / 2] + values[values.count / 2]) / 2
        return String(format: "Median %+.1f dB · %d possible broadcasters", median, names.count)
    }

    var ranges: String {
        Set(windows.map { window in
            let band = window.band
            return "\(band.mode.rawValue) · \(SignalReference.hz(Double(band.lower))) – \(SignalReference.hz(Double(band.upper)))"
        }).sorted().joined(separator: " / ")
    }

    static func choices(_ windows: [DiscoveryWindow], now: Date) -> [DiscoveryPeriod] {
        let today = Int(now.timeIntervalSince1970 / 86400)
        var choices = [Self]()
        for (source, samples) in Dictionary(grouping: windows, by: { $0.band.source }) {
            for (day, values) in Dictionary(grouping: samples, by: \.day) {
                let date = String(SignalDiscovery.utc(values[0].start).prefix(10))
                let name: String
                switch today - day {
                case 0: name = "Today"
                case 1: name = "Yesterday"
                case 7: name = "Last week"
                default: name = date
                }
                choices.append(Self(id: "day-" + values[0].id.uuidString,
                    title: name + " UTC · " + source.label, windows: values))
            }
            for (id, values) in Dictionary(grouping: samples.filter { $0.band.session != nil }, by: { $0.band.session! }) {
                let start = values.map(\.start).min()!
                choices.append(Self(id: id.uuidString, title: "Session · " + SignalDiscovery.utc(start) + " · " + source.label,
                                    windows: values))
            }
        }
        return choices.sorted { a, b in
            let left = a.windows.first!.start, right = b.windows.first!.start
            return left == right ? a.id < b.id : left > right
        }
    }

    struct Reading: Sendable {
        var covered = 0
        var hits = 0
        var sum = 0.0
        var hasStrength = true
        var margin: Double? { hits > 0 && hasStrength ? sum / Double(hits) : nil }
        var activity: Double { 100 * Double(hits) / Double(max(1, covered)) }
        var label: String {
            String(format: "%.1f%%", activity) + (margin.map { String(format: " · %+.1f dB", $0) } ?? " · —")
        }
    }
    struct Row: Identifiable, Sendable {
        let frequency: UInt32
        let mode: ReceiverMode
        let left: Reading
        let right: Reading
        var id: String { mode.rawValue + String(frequency) }
    }
    func compared(to other: Self) -> [Row] {
        var result = [Row]()
        let left = Dictionary(grouping: windows, by: { $0.band.mode })
        let right = Dictionary(grouping: other.windows, by: { $0.band.mode })
        for (mode, a) in left {
            guard let b = right[mode] else { continue }
            let frequencies = Set((a + b).flatMap { $0.signals.keys })
            for hz in frequencies {
                func measure(_ blocks: [DiscoveryWindow]) -> Reading {
                    var result = Reading()
                    for block in blocks where block.band.span.contains(hz) {
                        if block.band.exclusions?.contains(where: { $0.lower <= hz && hz <= $0.upper }) == true { continue }
                        result.covered += block.checksOutsideDC(at: hz)
                        if let signal = block.signals[hz] {
                            if signal.count == 0 { result.hasStrength = false }
                            result.covered -= max(0, signal.count - signal.visible)
                            result.hits += signal.visible
                            result.sum += signal.visibleSum
                        }
                    }
                    return result
                }
                let x = measure(a), y = measure(b)
                guard min(x.covered, y.covered) > 0, x.hits + y.hits > 0 else { continue }
                result.append(Row(frequency: hz, mode: mode, left: x, right: y))
            }
        }
        return result.sorted { a, b in
            let diff = abs(a.left.activity - a.right.activity) - abs(b.left.activity - b.right.activity)
            return diff == 0 ? a.frequency < b.frequency : diff > 0
        }
    }
}

extension DiscoveryPeriod {
    // Old overnight reports contain seconds and peaks, but no mean. Preserve
    // the distinction when comparing them with sampled reception history.
    static func archives(_ runs: [OvernightSession], excluding windows: [DiscoveryWindow]) -> [Self] {
        let existing = Set(windows.compactMap { $0.band.session })
        return runs.sorted { $0.start > $1.start }.compactMap { run in
            guard run.patrol == nil, run.completion != nil, run.covered >= 1, !existing.contains(run.id),
                  let view = WaterfallViewport(frequency: run.dial, offset: run.mode.tunerOffset,
                    rate: run.mode.radioRate, mode: run.mode, bins: 8192, zoom: 1, customRange: run.monitoredRange) else { return nil }
            let source = DiscoverySource(key: run.receiverGroup, receiver: run.receiver, setup: run.setup ?? DiscoverySetup())
            let band = DiscoveryBand(source: source, mode: run.mode, lower: UInt32(view.available.lowerBound),
                upper: UInt32(view.available.upperBound), settings: "Archive · approximate coverage · strength unavailable",
                session: run.id)
            var window = DiscoveryWindow(start: run.start, band: band)
            window.samples = Int(run.covered.rounded())
            for (hz, item) in run.signals where item.duration > 0 {
                var sample = FrequencySample(first: run.start)
                sample.visible = min(window.samples, max(1, Int(item.duration.rounded())))
                sample.station = item.station
                window.signals[hz] = sample
            }
            return Self(id: run.id.uuidString, title: "Archive · " + SignalDiscovery.utc(run.start) + " · " + source.label,
                        windows: [window])
        }
    }
}
