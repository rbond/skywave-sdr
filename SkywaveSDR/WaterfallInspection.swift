import Foundation

/// A read-only snapshot. A window stays on the selected capture even while the
/// reviewer moves on, changes their draft or disconnects a receiver.
struct WaterfallInspection {
    let entry: SignalDiscovery
    let rows: [[Float]]
    let waterfall: Axis
    let ages: [Double]?
    let detail: TrainingDetail?
    let fine: Axis?
    var isAudio: Bool { entry.recording != nil }

    /// Positions are normalized to the whole image. Cell centers correspond to
    /// measured FFT bins. Fine spectrum is a line between its first and last bins.
    struct Axis {
        let first: Double
        let step: Double
        let count: Int
        var line = false

        var last: Double { frequency(count - 1) }
        var span: Double { step * Double(line ? count - 1 : count) }
        var lower: Double { first - (line ? 0 : step / 2) }

        func frequency(_ index: Int) -> Double { first + Double(index) * step }
        func position(_ hz: Double) -> Double { (hz - lower) / span }
        func column(_ x: Double) -> Int {
            let bounded = min(1, max(0, x))
            return min(count - 1, line ? Int((bounded * Double(count - 1)).rounded()) : Int(bounded * Double(count)))
        }
    }

    static func axis(for entry: SignalDiscovery, width: Int) -> Axis? {
        let m = entry.measurements
        let start = (entry.recording == nil ? entry.frequency : 0) + m.lower
        let span = m.upper - m.lower
        guard width > 0, start.isFinite, span.isFinite, span > 0,
              (start + span).isFinite, entry.frequency.isFinite else { return nil }
        if let bin = m.waterfallBinHz, bin.isFinite, bin > 0 {
            // Detector bounds are half-open. Wide captures can pool several
            // bins per column. Keep the original stride even for a short tail.
            let original = (span / bin).rounded()
            let stride = max(1, (original / 512).rounded(.up))
            if original.isFinite, original > 0, (original / stride).rounded(.up) == Double(width) {
                let bucket = entry.mode == .broadcastFM ? 0.5 : 0.0
                return Axis(first: start + ((stride - 1) / 2 + bucket) * bin,
                            step: stride * bin, count: width)
            }
        }
        // The desk analyzer saves inclusive endpoints. Frozen snapshots may
        // have only their selected span, without any original bin metadata.
        if m.seconds > 0, m.waterfallBinHz == nil, width > 1 {
            return Axis(first: start, step: span / Double(width - 1), count: width)
        }
        let step = span / Double(width)
        return Axis(first: start + step / 2, step: step, count: width)
    }

    init?(entry: SignalDiscovery, rows: [[Float]], detail: TrainingDetail? = nil) {
        guard let width = rows.first?.count, let axis = Self.axis(for: entry, width: width),
              axis.span.isFinite, axis.span > 0, axis.first.isFinite,
              rows.allSatisfy({ $0.count == width && $0.allSatisfy(\.isFinite) }) else { return nil }
        self.entry = entry
        self.rows = rows
        waterfall = axis
        // Detector duration can include rows no longer in the capture. Never
        // stretch a rolling buffer or pre-roll to fit that duration.
        if let times = entry.measurements.waterfallAges, times.count == rows.count,
           times.first == 0, times.allSatisfy(\.isFinite), zip(times, times.dropFirst()).allSatisfy(<) {
            ages = times
        } else {
            ages = nil
        }
        if entry.recording == nil, let detail, detail.levels.count >= 2,
           detail.binHz.isFinite, detail.binHz > 0, detail.lowerHz.isFinite,
           detail.levels.allSatisfy(\.isFinite),
           (detail.lowerHz + Double(detail.levels.count - 1) * detail.binHz).isFinite {
            self.detail = detail
            fine = Axis(first: detail.lowerHz, step: detail.binHz, count: detail.levels.count, line: true)
        } else {
            self.detail = nil
            fine = nil
        }
    }

    /// The fine FFT is taken separately. Its band can be wider than the
    /// waterfall and its actual edges must not be moved onto the visible plot.
    var coverage: ClosedRange<Double>? {
        guard let fine else { return nil }
        return waterfall.position(fine.first)...waterfall.position(fine.last)
    }

    struct Reading: Equatable {
        let hz: Double
        let level: Float
        let row: Int?
        let age: Double?
        let location: CGPoint
    }

    func reading(at point: CGPoint, fine showFine: Bool, snapWithin range: ClosedRange<Double>? = nil) -> Reading {
        if showFine, let detail, let fine {
            var column = fine.column(point.x)
            if let range {
                // Restrict snapping to visible local maxima near the pointer.
                // A slope, a flat region or the edge of a zoom is not a peak.
                let levels = detail.levels
                let candidates = fine.column(range.lowerBound)...fine.column(range.upperBound)
                for i in candidates where i > 0 && i + 1 < levels.count &&
                    range.contains(fine.position(fine.frequency(i))) &&
                    levels[i] > levels[i - 1] && levels[i] > levels[i + 1] && levels[i] > levels[column] {
                    column = i
                }
            }
            let hz = fine.frequency(column)
            return Reading(hz: hz, level: detail.levels[column], row: nil, age: nil,
                           location: CGPoint(x: fine.position(hz), y: 0))
        }
        let column = waterfall.column(point.x), hz = waterfall.frequency(column)
        let row = min(rows.count - 1, Int(min(1, max(0, point.y)) * Double(rows.count)))
        return Reading(hz: hz, level: rows[row][column], row: row, age: ages?[row],
                       location: CGPoint(x: waterfall.position(hz), y: (Double(row) + 0.5) / Double(rows.count)))
    }
}

/// Clamp the viewport in image coordinates so zooming and resizing never
/// change a saved measurement. The fine spectrum pans in frequency only.
struct InspectionViewport: Equatable {
    private(set) var origin = CGPoint.zero
    private(set) var zoom = 1.0
    var heightZoom: Double { horizontalOnly ? 1 : zoom }
    var horizontalOnly = false

    func imagePoint(_ visible: CGPoint) -> CGPoint {
        CGPoint(x: origin.x + visible.x / zoom, y: origin.y + visible.y / heightZoom)
    }

    func visiblePoint(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - origin.x) * zoom, y: (point.y - origin.y) * heightZoom)
    }

    mutating func scale(_ target: Double, anchor: CGPoint = CGPoint(x: 0.5, y: 0.5)) {
        let fix = imagePoint(anchor)
        zoom = min(16, max(1, target))
        move(x: fix.x - anchor.x / zoom, y: fix.y - anchor.y / heightZoom)
    }

    mutating func pan(by distance: CGSize) {
        move(x: origin.x - distance.width / zoom, y: origin.y - distance.height / heightZoom)
    }

    private mutating func move(x: Double, y: Double) {
        origin = CGPoint(x: min(1 - 1 / zoom, max(0, x)), y: min(1 - 1 / heightZoom, max(0, y)))
    }
}

struct InspectionMarkers {
    typealias Reading = WaterfallInspection.Reading
    private(set) var a: Reading?
    private(set) var b: Reading?

    mutating func mark(_ reading: Reading) {
        if a == nil || b != nil { a = reading; b = nil }
        else { b = reading }
    }

    var difference: String? {
        guard let a, let b else { return nil }
        var parts = [String(format: "%.2f Hz", abs(a.hz - b.hz))]
        if let t1 = a.age, let t2 = b.age {
            parts.append(String(format: "%.3f s", abs(t1 - t2)))
        } else if let r1 = a.row, let r2 = b.row {
            let rows = abs(r1 - r2)
            parts.append(rows == 1 ? "1 row" : "\(rows) rows")
        }
        parts.append(String(format: "%+.1f dB", b.level - a.level))
        return parts.joined(separator: "  ·  ")
    }
}
