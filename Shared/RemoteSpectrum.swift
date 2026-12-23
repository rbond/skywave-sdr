import Foundation

/// Bins are quantized to half-dB steps (-128...-0.5 dBFS). The frequency
/// interval belongs to these exact bins, including the radio's tuner offset.
struct RemoteSpectrumFrame: Codable, Sendable {
    let frequency: UInt32
    let mode: String
    let sequence: Int
    let lowerHz: Double
    let upperHz: Double
    let levels: Data

    var powers: [Float] { levels.map { Float($0) * 0.5 - 128 } }
    var valid: Bool {
        frequency > 0 && lowerHz.isFinite && upperHz.isFinite && lowerHz >= 0 && upperHz > lowerHz
            && upperHz - lowerHz <= 10_000_000 && upperHz <= 2_010_000_000
            && !levels.isEmpty && levels.count <= 512 && mode.count <= 80
    }
    func frequency(at position: Double) -> UInt32? {
        guard valid, position.isFinite else { return nil }
        return UInt32(clamping: Int64((lowerHz + max(0, min(1, position)) * (upperHz - lowerHz)).rounded()))
    }

    static func make(bins: [Float], frequency: UInt32, mode: String, sequence: Int,
                     sampleRate: UInt32, offset: UInt32, span: Double, range: ClosedRange<Double>? = nil) -> Self? {
        guard !bins.isEmpty, bins.count <= 16_384, frequency > 0, sampleRate > 0,
              sampleRate <= 10_000_000, span.isFinite, span > 0 else { return nil }
        let captureLow = Double(frequency) + Double(offset) - Double(sampleRate) / 2
        let captureHigh = captureLow + Double(sampleRate)
        // A monitored band can be off the dial center (e.g. after a DC shift).
        // Include bins intersecting that band and report the actual bin edges.
        let low = max(0, captureLow, range?.lowerBound ?? (Double(frequency) - span / 2))
        let high = min(captureHigh, range?.upperBound ?? (Double(frequency) + span / 2))
        guard high > low else { return nil }
        let firstNonnegative = max(0, Int((-captureLow / Double(sampleRate) * Double(bins.count)).rounded(.up)))
        let first = max(firstNonnegative, Int(((low - captureLow) / Double(sampleRate) * Double(bins.count)).rounded(range == nil ? .up : .down)))
        let end = min(bins.count, Int(((high - captureLow) / Double(sampleRate) * Double(bins.count)).rounded(range == nil ? .down : .up)))
        guard end > first else { return nil }
        let count = min(512, end - first)
        let levels = (0..<count).map { index -> UInt8 in
            let start = first + index * (end - first) / count
            let stop = max(start + 1, first + (index + 1) * (end - first) / count)
            let peak = bins[start..<stop].filter(\.isFinite).max() ?? -128
            let bounded = max(-128, min(-0.5, peak))
            return UInt8(((bounded + 128) * 2).rounded())
        }
        let frame = Self(frequency: frequency, mode: mode, sequence: sequence,
            lowerHz: captureLow + Double(first) / Double(bins.count) * Double(sampleRate),
            upperHz: captureLow + Double(end) / Double(bins.count) * Double(sampleRate), levels: Data(levels))
        return frame.valid ? frame : nil
    }
}

/// Bounded, newest-first history. Changing tuning or bin geometry starts a new
/// history so a waterfall can never mislabel old rows with a new frequency axis.
struct RemoteWaterfallHistory {
    let depth: Int
    private(set) var rows: [Data] = []
    private(set) var frame: RemoteSpectrumFrame?
    init(depth: Int = 160) { self.depth = max(1, min(600, depth)) }
    mutating func clear() { rows = []; frame = nil }
    @discardableResult mutating func append(_ next: RemoteSpectrumFrame) -> Bool {
        guard next.valid else { return false }
        if let frame {
            let same = frame.frequency == next.frequency && frame.mode == next.mode
                && frame.lowerHz == next.lowerHz && frame.upperHz == next.upperHz && frame.levels.count == next.levels.count
            if !same { rows = [] }
            else if next.sequence <= frame.sequence { return false }
        }
        rows.insert(next.levels, at: 0)
        if rows.count > depth { rows.removeLast(rows.count - depth) }
        frame = next
        return true
    }
}
