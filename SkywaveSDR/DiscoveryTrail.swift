import SwiftUI

/// Newest slice first. A missing detection is an empty slice, never a
/// repetition of its last good measurement.
struct DiscoveryTrail: Codable, Sendable {
    var slices = [[UInt8]]()
    var margins = [Float?]()
    var updated: Date?
    mutating func append(_ slice: [UInt8], margin: Float?, at now: Date) {
        guard updated.map({ now.timeIntervalSince($0) >= 0.9 }) ?? true else { return }
        updated = now
        slices.insert(slice, at: 0)
        margins.insert(margin, at: 0)
        if slices.count > 60 { slices.removeLast(); margins.removeLast() }
    }

    // Relative reception potential only. Absolute dBFS varies with receiver gain.
    var quality: Int {
        let levels = margins.compactMap { $0.map(Double.init) }
        guard !levels.isEmpty else { return 0 }
        let mean = levels.reduce(0, +) / Double(levels.count)
        let deviation = sqrt(levels.reduce(0) { $0 + pow($1 - mean, 2) } / Double(levels.count))
        let strength = min(1, max(0, (mean - 4) / 21))
        let continuity = Double(levels.count) / Double(margins.count)
        let stability = max(0, 1 - deviation / 10)
        let duration = min(1, Double(levels.count) / 15)
        return Int(((50 * strength + 25 * stability + 25 * duration) * continuity).rounded())
    }
}

struct SignalTrailView: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let trail: DiscoveryTrail
    var body: some View {
        Canvas { context, size in
            let height = size.height / 60
            for (i, row) in trail.slices.enumerated() where !row.isEmpty {
                let width = size.width / CGFloat(row.count)
                for (j, level) in row.enumerated() where level > 0 {
                    let value = Double(level) / 255
                    let rect = CGRect(x: CGFloat(j)*width, y: CGFloat(i)*height, width: width + 0.3, height: height + 0.2)
                    let color = Color(hue: 0.62 - 0.49 * value, saturation: 0.8, brightness: 0.3 + 0.7 * value)
                    context.fill(Path(rect), with: .color(color))
                }
            }
        }
        .background(studio ? StudioDeskColors.scope : Color(red: 0.035, green: 0.065, blue: 0.11), in: RoundedRectangle(cornerRadius: 4))
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .accessibilityLabel("Signal trail, \(trail.margins.compactMap { $0 }.count) detections in \(trail.margins.count) samples")
        .help("Newest at top · up to 60 samples · dark gaps mark missing detections")
    }
}

struct DiscoveryBookmark: Codable, Sendable {
    let trail: DiscoveryTrail
    let strengths: [Float]
    let group: UInt32
}
