import Foundation

struct FullFMSpectrum {
    static let lowerHz: UInt32 = 88_000_000
    static let upperHz: UInt32 = 108_000_000
    static let binWidth: UInt32 = 8_000
    static let binCount = Int((upperHz - lowerHz) / binWidth)

    struct Slice {
        let center: UInt32
        let source: Range<Int>
    }

    // The regular 256-bin FFT covers 2.048 MHz. Use the middle of each capture
    // and discard the edges where the tuner filter can roll off.
    static let slices = slices(lowerHz: lowerHz, binCount: binCount)

    static func slices(lowerHz: UInt32, binCount: Int) -> [Slice] {
        stride(from: 0, to: binCount, by: 200).map { start in
            let count = min(200, binCount - start)
            let center = lowerHz + UInt32(start + count / 2) * binWidth
            let first = 128 - count / 2
            return Slice(center: center, source: first..<(first + count))
        }
    }

    let bins: [Float]
    let capturedAt: Date
    let duration: TimeInterval
}

struct SetupFMCandidate: Identifiable {
    let id: UInt32
    let margin: Float

    static func from(_ sweep: FullFMSpectrum) -> [Self] {
        guard sweep.bins.count == FullFMSpectrum.binCount else { return [] }
        let candidates: [Self] = FMScanSignal.frequencies.compactMap { frequency in
            let center = Int((frequency - FullFMSpectrum.lowerHz) / FullFMSpectrum.binWidth)
            let peak = sweep.bins[(center - 4)...(center + 4)].sorted()[4]
            let edges = (9...11).flatMap { [sweep.bins[center - $0], sweep.bins[center + $0]] }.sorted()
            let margin = peak - edges[2]
            return margin >= 8 ? Self(id: frequency, margin: margin) : nil
        }
        return Array(candidates.sorted { $0.margin > $1.margin }.prefix(6))
    }
}
