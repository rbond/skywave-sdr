import Foundation
import Accelerate

/// Positions refer to the original FFT bins, never the zoomed or downsampled display.
struct WaterfallSignal: Identifiable {
    let id = UUID()
    let source: RadioSnapshot
    let binCount: Int
    let first: Date
    var last: Date
    let startRow: Int
    var endRow: Int
    var bins: Range<Int>
    var peak: Int
    var level: Float
    var margin: Float
    var confirmed = false
    var burst = false
    var saved: SignalMeasurements?

    var step: Double { Double(source.inputRate) / Double(binCount) }
    var origin: Double { Double(source.tunedFrequency) + Double(source.tunerOffset) - Double(source.inputRate) / 2 }
    var low: Double { origin + Double(bins.lowerBound) * step }
    var high: Double { origin + Double(bins.upperBound) * step }
    var frequency: Double { (low + high) / 2 }
    var duration: Double { max(0, last.timeIntervalSince(first)) }
    var ended: Bool { saved != nil }
    var kind: String {
        if burst { return "Short burst" }
        if bins.count <= 2 { return "Unresolved peak" }
        if high - low >= 65_000 && (88e6...108e6).contains(frequency) { return "Possible broadcast FM" }
        if high - low >= 30_000 { return "Wideband" }
        if high - low <= 1_500 { return "Tone-like" }
        if (6_000...20_000).contains(high - low) && frequency > 30e6 { return "Possible narrow FM" }
        return "Narrowband"
    }

    func measurements(_ rows: [[Float]], row: Int) -> SignalMeasurements {
        if let saved { return saved }
        var m = SignalMeasurements()
        m.waterfallBinHz = step
        m.seconds = duration
        if burst && duration > 0 { m.burst = duration }
        m.margin = Double(margin)
        m.peakOffset = origin + (Double(peak) + 0.5) * step - frequency
        m.clipped = bins.lowerBound == 0 || bins.upperBound == binCount
        if !m.clipped {
            m.lowEdge = low - frequency
            m.highEdge = high - frequency
            // An unresolved peak does not provide a reliable matching bandwidth.
            if bins.count > 2 { m.width = high - low }
        }
        let padding = max(8, bins.count / 2)
        let left = max(0, bins.lowerBound - padding), right = min(binCount, bins.upperBound + padding)
        m.lower = origin + Double(left) * step - frequency
        m.upper = origin + Double(right) * step - frequency
        // Bound retained memory even for wide signals on an 8192-bin waterfall.
        let stride = max(1, (right - left + 511) / 512)
        m.rows = rows.dropFirst(max(0, row - endRow)).prefix(min(64, endRow - startRow + 9)).compactMap { bins in
            guard bins.count == binCount else { return nil }
            if stride == 1 { return Array(bins[left..<right]) }
            return Swift.stride(from: left, to: right, by: stride).map { i in
                bins[i..<min(right, i + stride)].max() ?? -120
            }
        }
        return m
    }
}

/// One update per displayed RF row. Keep a small set of tracks and only save a
/// cropped waterfall when a transmission ends. No I/Q, audio or tuning commands.
struct WaterfallDetector {
    enum Sensitivity: String, CaseIterable {
        case low = "Low", normal = "Normal", high = "High"
        var threshold: Float {
            switch self { case .low: 17; case .normal: 12; case .high: 8 }
        }
    }
    private struct Peak {
        var bins: Range<Int>
        var index: Int
        var level: Float
    }
    private var persistence = [Float]()
    private var samples = 0
    private var tracks = [WaterfallSignal]()
    private(set) var history = [WaterfallSignal]()
    private(set) var row = 0
    private(set) var floor: Float?
    private var previous = [[Float]]()
    private var source: RadioSnapshot?
    private var updated = Date.distantPast
    var active: [WaterfallSignal] { tracks.filter { $0.confirmed } }
    var visible: [WaterfallSignal] { active + history.filter { row - $0.endRow < 100 } }
    func measurement(for signal: WaterfallSignal) -> SignalMeasurements {
        signal.measurements(previous, row: row)
    }

    mutating func clearHistory() { history.removeAll() }

    private mutating func archive(_ signal: WaterfallSignal, faded: Bool = false) {
        guard signal.confirmed else { return }
        var item = signal
        item.burst = faded && item.duration < 0.8
        item.saved = measurement(for: item)
        history.insert(item, at: 0)
        if history.count > 50 { history.removeLast() }
    }

    mutating func interrupt() {
        guard source != nil else { return }
        for signal in tracks { archive(signal) }
        tracks.removeAll()
        persistence.removeAll()
        samples = 0
        previous.removeAll()
        source = nil
        floor = nil
        row += 100 // keep earlier captures in history, never draw them on a different band
    }

    mutating func expire(at now: Date) {
        if source != nil && now.timeIntervalSince(updated) > 1.5 { interrupt() }
    }

    mutating func receive(_ snapshot: RadioSnapshot, rows: [[Float]], sensitivity: Sensitivity, hunting: Bool = false, now: Date = .now) {
        guard snapshot.receiving, !snapshot.replaying, snapshot.mode != .adsb, snapshot.mode != .ais,
              let bins = rows.first, bins.count >= 8,
              let view = WaterfallViewport(frequency: snapshot.tunedFrequency, offset: snapshot.tunerOffset,
                rate: snapshot.inputRate, mode: snapshot.mode, bins: bins.count, zoom: 1)
        else { interrupt(); return }
        expire(at: now)
        if let old = source, old.tuneEpoch != snapshot.tuneEpoch || old.mode != snapshot.mode ||
            old.tunedFrequency != snapshot.tunedFrequency || old.inputRate != snapshot.inputRate ||
            old.tunerOffset != snapshot.tunerOffset || previous.first?.count != bins.count { interrupt() }
        if source == nil {
            source = RadioSnapshot(inputRate: snapshot.inputRate, tunedFrequency: snapshot.tunedFrequency,
                tuneEpoch: snapshot.tuneEpoch, mode: snapshot.mode, tunerOffset: snapshot.tunerOffset,
                receiverAntenna: snapshot.receiverAntenna)
        }
        guard let source else { return }
        updated = now
        previous = rows
        row += 1
        let step = Double(snapshot.inputRate) / Double(bins.count)
        let noise = Self.noise(bins)
        floor = noise
        var peaks = Self.peaks(bins, noise: noise, threshold: sensitivity.threshold, step: step)
            .filter { view.available.contains(view.capture.lowerBound + (Double($0.index) + 0.5) * step) }
            .sorted { $0.level > $1.level }.prefix(24)
        if hunting && snapshot.mode == .shortwaveAM {
            // Integrate excess level per RF bin. A sustained weak carrier can surface
            // without admitting a single noisy frame or displacing a normal peak.
            if samples == 0 { persistence = [Float](repeating: 0, count: bins.count) }
            samples = min(20, samples + 1)
            for i in bins.indices {
                let extra = bins[i].isFinite ? min(12, max(-12, bins[i] - noise)) : 0
                persistence[i] += (extra - persistence[i]) / Float(samples)
            }
            if samples >= 16 && peaks.count < 24 {
                let limit = min(7, sensitivity.threshold - 1)
                let weak = Self.peaks(persistence, noise: 0, threshold: limit, step: step)
                    .filter { view.available.contains(view.capture.lowerBound + (Double($0.index) + 0.5) * step) }
                    .sorted { $0.level > $1.level }
                for peak in weak where peaks.count < 24 {
                    guard bins[peak.index].isFinite, bins[peak.index] >= noise + 3,
                          !peaks.contains(where: { $0.bins.overlaps(peak.bins) }) else { continue }
                    peaks.append(Peak(bins: peak.bins, index: peak.index, level: bins[peak.index]))
                }
            }
        } else if samples != 0 { samples = 0; persistence.removeAll() }
        var next = [WaterfallSignal]()
        for peak in peaks {
            let center = (peak.bins.lowerBound + peak.bins.upperBound) / 2
            func distance(_ track: WaterfallSignal) -> Int {
                abs(center - (track.bins.lowerBound + track.bins.upperBound) / 2)
            }
            if let i = tracks.indices.filter({ distance(tracks[$0]) <= max(1, max(tracks[$0].bins.count, peak.bins.count) / 2) })
                .min(by: { distance(tracks[$0]) < distance(tracks[$1]) }) {
                var signal = tracks.remove(at: i)
                signal.last = now
                signal.endRow = row
                signal.confirmed = true
                signal.bins = peak.bins
                signal.peak = peak.index
                signal.level = peak.level
                signal.margin = peak.level - noise
                next.append(signal)
            } else {
                var signal = WaterfallSignal(source: source, binCount: bins.count, first: now, last: now,
                    startRow: row, endRow: row, bins: peak.bins, peak: peak.index, level: peak.level, margin: peak.level - noise)
                // Strong one-frame bursts are worth keeping. Weaker peaks require a second sighting.
                if signal.margin >= sensitivity.threshold + 8 { signal.confirmed = true }
                next.append(signal)
            }
        }
        for signal in tracks {
            if row - signal.endRow >= 3 { archive(signal, faded: true) }
            else { next.append(signal) }
        }
        tracks = next
    }

    // Histogram percentile resists strong carriers. Smooth across three bins for
    // grouping, then use the unsmoothed peak for level and threshold checks.
    private static func noise(_ bins: [Float]) -> Float {
        var histogram = [Int](repeating: 0, count: 161)
        for value in bins where value.isFinite {
            histogram[Int(max(-140, min(20, value)).rounded()) + 140] += 1
        }
        var count = 0
        for (i, n) in histogram.enumerated() {
            count += n
            if count * 5 >= bins.count * 2 { return Float(i - 140) }
        }
        return 0
    }

    private static func peaks(_ bins: [Float], noise: Float, threshold: Float, step: Double) -> [Peak] {
        let smoothed = vDSP.slidingWindowSum(bins, usingWindowLength: 3)
        var results = [Peak]()
        var current: Peak?
        let gap = min(3, Int(9_000 / step))
        for i in bins.indices where bins[i].isFinite {
            let level = bins[i]
            guard level >= noise + threshold ||
                    (level > noise + threshold * 0.3 && smoothed[max(0, min(i - 1, smoothed.count - 1))] >= 1.5 * threshold + 3 * noise)
            else { continue }
            if var group = current, i - group.bins.upperBound <= gap {
                group.bins = group.bins.lowerBound..<(i + 1)
                if level > group.level { group.index = i; group.level = level }
                current = group
            } else {
                if let current, current.level >= noise + threshold { results.append(current) }
                current = Peak(bins: i..<(i + 1), index: i, level: level)
            }
        }
        if let current, current.level >= noise + threshold { results.append(current) }
        return results
    }
}
