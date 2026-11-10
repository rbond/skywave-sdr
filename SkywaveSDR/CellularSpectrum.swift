import Foundation

enum CellularBand: String, CaseIterable, Identifiable {
    case low600 = "600 MHz"
    case low700 = "700 MHz"
    case low850 = "850 MHz"
    case pcs = "1900 MHz PCS"

    var id: Self { self }
    var downlink: ClosedRange<UInt32> {
        switch self {
        case .low600: 617_000_000...652_000_000
        case .low700: 716_000_000...768_000_000
        case .low850: 869_000_000...894_000_000
        case .pcs: 1_930_000_000...1_995_000_000
        }
    }
    var width: UInt32 { downlink.upperBound - downlink.lowerBound }
    var slices: [FullFMSpectrum.Slice] {
        FullFMSpectrum.slices(lowerHz: downlink.lowerBound, binCount: Int(width / FullFMSpectrum.binWidth))
    }

    func position(_ hz: UInt32) -> Double { (Double(hz) - Double(downlink.lowerBound)) / Double(width) }

    func supports(_ device: RadioDevice, antenna: ReceiverAntenna) -> Bool {
        let range = device.family.frequencyRange
        return range.contains(downlink.lowerBound) && range.contains(downlink.upperBound) &&
            (device.family != .sdrplay || antenna != .highZ)
    }
}

struct CellularSpectrum: Identifiable {
    static let historyDepth = 40
    let id = UUID()
    let band: CellularBand
    let bins: [Float]
    let plot: [Float]
    let capturedAt = Date.now
    let duration: TimeInterval

    init(band: CellularBand, bins: [Float], duration: TimeInterval) {
        self.band = band
        self.bins = bins
        self.duration = duration
        let count = min(512, bins.count)
        plot = (0..<count).map { column in
            let start = column * bins.count / count
            let end = (column + 1) * bins.count / count
            return bins[start..<end].max() ?? -120
        }
    }

    func peak(in range: Range<UInt32>) -> Float? {
        let base = band.downlink.lowerBound
        let lower = max(base, range.lowerBound)
        let upper = min(band.downlink.upperBound, range.upperBound)
        guard lower < upper else { return nil }
        // Bin centers are at base + index × binWidth. Round both boundaries up
        // to include only centers in the half-open license range.
        let width = FullFMSpectrum.binWidth
        let start = Int((lower - base + width - 1) / width)
        let end = min(bins.count, Int((upper - base + width - 1) / width))
        guard start < end else { return nil }
        return bins[start..<end].max()
    }
}
