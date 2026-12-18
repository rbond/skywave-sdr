import CoreGraphics
import Foundation

/// Converts the RF history to one image. A normal new frame converts only its
/// new top row; retained history doesn't repeat bin reduction or color work.
@MainActor final class WaterfallImageCache {
    private var previousRows: [[Float]] = []
    private var coloredRows: [[UInt8]] = []
    private var previousRange: ClosedRange<Double>?
    private var previousDepth = 0
    private var width = 0
    private var cachedImage: CGImage?
    private(set) var convertedRows = 0

    func image(rows: [[Float]], historyDepth: Int, horizontalRange: ClosedRange<Double>,
               maximumColumns: Int = 256) -> CGImage? {
        guard historyDepth > 0, horizontalRange.lowerBound.isFinite, horizontalRange.upperBound.isFinite,
              horizontalRange.lowerBound >= 0, horizontalRange.upperBound <= 1 else {
            clear(); return nil
        }
        let rows = Array(rows.prefix(historyDepth))
        let nextWidth = rows.filter { !$0.isEmpty }.map {
            WaterfallColumns(binCount: $0.count, normalized: horizontalRange, maximumColumns: maximumColumns).count
        }.max() ?? 0
        guard nextWidth > 0 else { clear(); return nil }
        let (stride, strideOverflow) = nextWidth.multipliedReportingOverflow(by: 4)
        let (byteCount, sizeOverflow) = stride.multipliedReportingOverflow(by: historyDepth)
        guard !strideOverflow, !sizeOverflow else { clear(); return nil }
        let sameFormat = nextWidth == width && previousRange == horizontalRange && previousDepth == historyDepth
        if sameFormat && rows == previousRows, let cachedImage { return cachedImage }

        let retained = max(0, rows.count - 1)
        if sameFormat, !rows.isEmpty, previousRows.count >= retained,
           rows.dropFirst().elementsEqual(previousRows.prefix(retained)) {
            coloredRows = [colorRow(rows[0], width: nextWidth, range: horizontalRange)] + coloredRows.prefix(retained)
        } else {
            coloredRows = rows.map { colorRow($0, width: nextWidth, range: horizontalRange) }
        }
        previousRows = rows; previousRange = horizontalRange; previousDepth = historyDepth; width = nextWidth

        var blank = [UInt8](repeating: 9, count: stride)
        for offset in Swift.stride(from: 3, to: blank.count, by: 4) { blank[offset] = 255 }
        var pixels: [UInt8] = []; pixels.reserveCapacity(byteCount)
        for index in 0..<historyDepth { pixels.append(contentsOf: index < coloredRows.count ? coloredRows[index] : blank) }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            cachedImage = nil; return nil
        }
        cachedImage = CGImage(width: width, height: historyDepth, bitsPerComponent: 8, bitsPerPixel: 32,
                              bytesPerRow: stride, space: space,
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        return cachedImage
    }

    private func clear() {
        previousRows = []; coloredRows = []; previousRange = nil; previousDepth = 0; width = 0; cachedImage = nil
    }

    private func colorRow(_ bins: [Float], width: Int, range: ClosedRange<Double>) -> [UInt8] {
        convertedRows += 1
        guard !bins.isEmpty else {
            var blank = [UInt8](repeating: 9, count: width * 4)
            for offset in stride(from: 3, to: blank.count, by: 4) { blank[offset] = 255 }
            return blank
        }
        let columns = WaterfallColumns(binCount: bins.count, normalized: range, maximumColumns: width)
        let colors = (0..<columns.count).map { column -> [UInt8] in
            let peak = bins[columns.bins(in: column)].max() ?? -120
            let strength = peak.isFinite ? min(1, max(0, (peak + 85) / 65)) : 0
            return Self.palette[Int((strength * 255).rounded())]
        }
        var pixels: [UInt8] = []; pixels.reserveCapacity(width * 4)
        for x in 0..<width { pixels.append(contentsOf: colors[min(columns.count - 1, x * columns.count / width)]) }
        return pixels
    }

    // The existing hue/saturation/brightness scale, quantized below 0.3 dB.
    private static let palette: [[UInt8]] = (0...255).map { level in
        let strength = Double(level) / 255, hue = (0.68 - strength * 0.55) * 6
        let value = 0.12 + strength * 0.88, saturation = 0.9
        let sector = Int(hue), fraction = hue - Double(sector)
        let p = value * (1 - saturation), q = value * (1 - saturation * fraction)
        let t = value * (1 - saturation * (1 - fraction))
        let rgb: [Double]
        switch sector {
        case 0: rgb = [value, t, p]
        case 1: rgb = [q, value, p]
        case 2: rgb = [p, value, t]
        case 3: rgb = [p, q, value]
        case 4: rgb = [t, p, value]
        default: rgb = [value, p, q]
        }
        return rgb.map { UInt8(($0 * 255).rounded()) } + [255]
    }
}
