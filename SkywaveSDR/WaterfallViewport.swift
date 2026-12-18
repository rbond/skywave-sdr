import Foundation

struct WaterfallViewport {
    let capture: ClosedRange<Double>
    let available: ClosedRange<Double>
    let visible: ClosedRange<Double>
    let minimumSpan: Double
    let maximumSpan: Double

    var span: Double { visible.upperBound - visible.lowerBound }
    var fitSpan: Double { available.upperBound - available.lowerBound }
    var isFit: Bool { abs(span - fitSpan) < 0.01 }
    var isOverview: Bool { visible.lowerBound < capture.lowerBound || visible.upperBound > capture.upperBound }
    var sampled: ClosedRange<Double> { visible.clamped(to: capture) }

    // Input bins and screen positions are different when the Desk shows more
    // than one tuner width. Never stretch edge bins into unmeasured frequencies.
    var normalized: ClosedRange<Double> {
        let width = capture.upperBound - capture.lowerBound
        return (sampled.lowerBound - capture.lowerBound) / width...(sampled.upperBound - capture.lowerBound) / width
    }

    func position(of frequency: Double) -> Double { (frequency - visible.lowerBound) / span }

    var plot: ClosedRange<Double> { position(of: sampled.lowerBound)...position(of: sampled.upperBound) }

    func columnPosition(at x: Double) -> Double? {
        let hz = frequency(at: x)
        guard (0..<1).contains(x), sampled.contains(hz), available.contains(hz) else { return nil }
        return (hz - sampled.lowerBound) / (sampled.upperBound - sampled.lowerBound)
    }

    func frequency(at position: Double) -> Double { visible.lowerBound + position * span }

    init?(frequency: UInt32, offset: UInt32, rate: UInt32, mode: ReceiverMode, bins: Int, zoom: Double,
          customRange: SpectrumRange? = nil, exploreRange: ClosedRange<UInt32>? = nil,
          receiverRange: ClosedRange<UInt32>? = nil) {
        guard frequency > 0, rate > 0, bins > 0 else { return nil }
        let tuned = Double(frequency)
        let center = tuned + Double(offset)
        let half = Double(rate) / 2
        capture = (center - half)...(center + half)
        let unrestricted = exploreRange.map { Double($0.lowerBound)...Double($0.upperBound) }
        let band = Self.serviceRanges(mode: mode, tuned: tuned).first { $0.contains(tuned) }
        guard let service = unrestricted ?? customRange?.hz ?? band else {
            return nil
        }
        let low = max(capture.lowerBound, service.lowerBound)
        let high = min(capture.upperBound, service.upperBound)
        guard high > low else { return nil }
        available = low...high
        let fit = high - low
        // Only the Desk supplies receiverRange. Detection and service tuning
        // always keep their original available interval, even in an overview.
        var bounds = available
        if let receiverRange, unrestricted == nil {
            // A narrow service can reveal the surrounding live samples. A
            // wider service can show its whole contiguous band for context.
            let extent: ClosedRange<Double>
            if let band, band.upperBound - band.lowerBound > Double(rate) { extent = band }
            else { extent = capture }
            let limits = Double(receiverRange.lowerBound)...Double(receiverRange.upperBound)
            let wider = extent.clamped(to: limits)
            bounds = min(low, wider.lowerBound)...max(high, wider.upperBound)
        }
        maximumSpan = bounds.upperBound - bounds.lowerBound
        minimumSpan = min(fit, 4 * Double(rate) / Double(bins))
        let width = zoom <= 0 ? maximumSpan : max(minimumSpan, min(maximumSpan, fit / zoom))
        if width <= fit { bounds = available }
        let focus = customRange == nil || unrestricted != nil ? tuned : (low + high) / 2
        let start = max(bounds.lowerBound, min(bounds.upperBound - width, focus - width / 2))
        visible = start...min(bounds.upperBound, start + width)
    }

    func zoomFactor(multiplier: Double) -> Double {
        let next = max(minimumSpan, min(maximumSpan, span * multiplier))
        if (next < fitSpan && span > fitSpan) || (next > fitSpan && span < fitSpan) { return 1 }
        if next == maximumSpan && maximumSpan > fitSpan { return 0 }
        return fitSpan / next
    }

    private static func serviceRanges(mode: ReceiverMode, tuned: Double) -> [ClosedRange<Double>] {
        // Broadcast limits follow 47 CFR Part 73. Personal radio groups use the Part 95
        // channel centers and applicable bandwidths. Split services never bridge their gaps.
        switch mode {
        case .broadcastFM, .hdRadio: [88_000_000...108_000_000]
        case .broadcastAM: [535_000...1_705_000]
        case .shortwaveAM: [Double(ReceiverMode.shortwaveRange.lowerBound)...Double(ReceiverMode.shortwaveRange.upperBound)]
        case .cbAM: [26_961_000...27_409_000]
        case .frsFM: [462_543_750...462_731_250, 467_556_250...467_718_750]
        case .gmrsFM: [462_540_000...462_735_000, 467_540_000...467_735_000]
        case .mursFM: [151_814_375...151_945_625, 154_560_000...154_610_000]
        case .weather: [162_400_000...162_550_000]
        case .railroadFM: [160_215_000...161_565_000]
        case .marineFM: [156_037_500...157_437_500, 161_587_500...162_012_500]
        case .amateurFM: [144_000_000...148_000_000, 420_000_000...450_000_000]
        case .amateurUSB, .amateurLSB, .amateurAM: amateurRanges
        case .adsb: [1_089_000_000...1_091_000_000]
        case .ais: [161_962_500...162_037_500]
        case .aviationAM: [118_000_000...137_000_000]
        case .aviationHF: [(tuned - 50_000)...(tuned + 50_000)]
        // Public safety frequencies are assigned individually. Limit the view to the receiver's channel.
        case .publicSafetyFM: [(tuned - 6_250)...(tuned + 6_250)]
        case .publicSafetyWideFM: [(tuned - 10_000)...(tuned + 10_000)]
        }
    }

    // U.S. receive display ranges. Keep each 60 m channel separate from the 15 kHz segment.
    private static let amateurRanges: [ClosedRange<Double>] = [
        135_700...137_800, 472_000...479_000, 1_800_000...2_000_000, 3_500_000...4_000_000,
        5_330_500...5_333_500, 5_346_500...5_349_500, 5_351_500...5_366_500,
        5_371_500...5_374_500, 5_403_500...5_406_400,
        7_000_000...7_300_000, 10_100_000...10_150_000, 14_000_000...14_350_000,
        18_068_000...18_168_000, 21_000_000...21_450_000, 24_890_000...24_990_000,
        28_000_000...29_700_000, 50_000_000...54_000_000, 144_000_000...148_000_000,
        222_000_000...225_000_000, 420_000_000...450_000_000, 902_000_000...928_000_000,
        1_240_000_000...1_300_000_000
    ]
}

/// Maps each displayed column to the same source bins for drawing and click-to-tune.
struct WaterfallColumns {
    let count: Int
    private let binCount: Int
    private let start: Double
    private let span: Double

    init(binCount: Int, normalized: ClosedRange<Double>) {
        self.binCount = binCount
        start = normalized.lowerBound * Double(binCount)
        span = (normalized.upperBound - normalized.lowerBound) * Double(binCount)
        count = min(256, max(1, Int(ceil(span))))
    }

    func bins(in column: Int) -> Range<Int> {
        let low = min(binCount - 1, max(0, Int(start + Double(column) * span / Double(count))))
        let high = min(binCount, max(low + 1, Int(ceil(start + Double(column + 1) * span / Double(count)))))
        return low..<high
    }
}
