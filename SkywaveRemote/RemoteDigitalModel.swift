import Combine
import CoreGraphics
import Foundation

@MainActor
final class RemoteDigitalModel: ObservableObject {
    @Published private(set) var state: RemoteDigitalState?
    @Published private(set) var pending: UUID?
    @Published private(set) var result: String?
    let signal = RemoteDigitalSignalModel()
    func clear() { state = nil; pending = nil; result = nil; signal.clear() }
    func accept(_ next: RemoteDigitalState) {
        if state?.sessionID != next.sessionID || !next.receiving { signal.clear() }
        state = next
    }
    func begin(_ id: UUID) { pending = id; result = nil }
    func accept(_ next: RemoteDigitalResult) {
        guard pending == next.id else { return }
        pending = nil; result = next.message
    }
    func timedOut() { pending = nil; result = "The Mac did not confirm the command. Check its current Digital status before retrying." }
}

/// High-rate signal updates stay out of the receiver controls, station list and map.
@MainActor
final class RemoteDigitalSignalModel: ObservableObject {
    @Published private(set) var frame: RemoteDigitalSpectrum?
    @Published private(set) var waterfall: CGImage?
    private var rows: [Data] = []
    func clear() { frame = nil; waterfall = nil; rows = [] }
    func accept(_ next: RemoteDigitalSpectrum) {
        guard next.valid else { return }
        if let frame {
            if frame.sessionID != next.sessionID { clear() }
            else {
                guard next.end > frame.end else { return }
                let gap = Int(min(300, max(0, next.end.timeIntervalSince(frame.end) / 0.2 - 1)))
                if gap > 0 { rows.insert(contentsOf: Array(repeating: Data(repeating: 0, count: 321), count: gap), at: 0) }
            }
        }
        rows.insert(next.waterfall, at: 0)
        if rows.count > 300 { rows.removeLast(rows.count - 300) }
        var pixels = Data(capacity: 321 * 300 * 4)
        for row in rows {
            for byte in row {
                let t = Double(byte) / 255
                pixels.append(UInt8(255 * max(0, (t - 0.55) / 0.45)))
                pixels.append(UInt8(255 * min(1, t * 1.5)))
                pixels.append(UInt8(255 * (0.12 + (1 - t) * 0.45)))
                pixels.append(255)
            }
        }
        let blank = Data(repeating: 0, count: 321 * 4)
        for _ in rows.count..<300 { pixels.append(blank) }
        if let provider = CGDataProvider(data: pixels as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) {
            waterfall = CGImage(width: 321, height: 300, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: 321 * 4, space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
        frame = next
    }
}
