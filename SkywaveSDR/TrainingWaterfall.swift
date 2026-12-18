/// A normalized RF crop in row-major order, newest row first.
struct TrainingWaterfall: Sendable {
    static let columns = 32
    static let rows = 32
    let pixels: [UInt8]
    let originalRows: Int
    let originalColumns: Int
    /// Mean width of a stored column before resizing, including detector pooling.
    let effectiveBinHz: Double

    enum Issue: String, Error, Sendable {
        case dimensions = "Invalid waterfall dimensions"
        case nonFinite = "Invalid waterfall levels"
        case flat = "Flat waterfall"
        case lowContrast = "Too little waterfall contrast"
        case clipped = "Signal clipped at the capture edge"
        case measurements = "Invalid signal measurements"
    }

    static func prepare(_ input: [[Float]], binHz: Double, confirmedControl: Bool = false) throws -> TrainingWaterfall {
        // Use the fingerprint minimum and the detector's saved crop limits.
        guard (6...64).contains(input.count), let width = input.first?.count,
              (8...512).contains(width), input.allSatisfy({ $0.count == width }) else {
            throw Issue.dimensions
        }
        guard input.allSatisfy({ $0.allSatisfy(\.isFinite) }) else { throw Issue.nonFinite }
        guard binHz.isFinite, binHz > 0 else { throw Issue.measurements }

        // The lower quartile stays in the background even for a broad trace.
        // Taking the upper quartile of row peaks preserves a single-bin carrier
        // without letting one transient set the scale for the entire capture.
        var floors = [Float](), peaks = [Float]()
        var minimum = Float.infinity
        for row in input {
            let levels = row.sorted()
            minimum = min(minimum, levels[0])
            floors.append(levels[width / 4])
            peaks.append(levels[width - 1])
        }
        floors.sort()
        peaks.sort()
        guard peaks[input.count - 1] > minimum else { throw Issue.flat }
        let background = Double(floors[input.count / 2])
        let measured = Double(peaks[(input.count - 1) * 3 / 4]) - background
        guard measured >= 4 || confirmedControl else { throw Issue.lowContrast }
        // Only an explicitly reviewed control may lack a clear signal peak.
        // Keep the 4 dB floor to avoid stretching faint noise to full scale.
        let contrast = max(4, measured)

        // Pool across frequency before averaging over time. Narrow traces survive
        // resizing, and a short bright impulse does not fill a whole time cell.
        func sourceRange(_ index: Int, from count: Int, to size: Int) -> Range<Int> {
            let start = index * count / size
            return start..<max(start + 1, (index + 1) * count / size)
        }
        var pixels = [UInt8]()
        pixels.reserveCapacity(rows * columns)
        for y in 0..<rows {
            let times = sourceRange(y, from: input.count, to: rows)
            for x in 0..<columns {
                let bins = sourceRange(x, from: width, to: columns)
                var sum = 0.0
                for t in times {
                    let level = Double(input[t][bins].max()!)
                    sum += min(1, max(0, (level - background) / contrast))
                }
                pixels.append(UInt8((255 * sum / Double(times.count)).rounded()))
            }
        }
        if confirmedControl, pixels.min() == pixels.max() { throw Issue.flat }
        return Self(pixels: pixels, originalRows: input.count, originalColumns: width, effectiveBinHz: binHz)
    }
}
