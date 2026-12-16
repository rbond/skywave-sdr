import SwiftUI

/// Display the independent narrow FFT for human review, never as a model input.
struct TrainingSpectrumView: View {
    let detail: TrainingDetail
    let observedHz: Double
    @State private var cursor: Int?

    var body: some View {
        let levels = detail.levels
        if levels.count > 1, let under = levels.min(), let peak = levels.max(), levels.allSatisfy(\.isFinite),
           detail.binHz > 0, detail.lowerHz.isFinite {
            let width = CGFloat(levels.count - 1)
            let end = detail.lowerHz + Double(width) * detail.binHz
            HStack {
                Text(String(format: "Fine spectrum · %.2f Hz/bin", detail.binHz)).fontWeight(.medium)
                Spacer()
                if let cursor, levels.indices.contains(cursor) {
                    Text(String(format: "%.6f MHz · %.1f dBFS", (detail.lowerHz + Double(cursor) * detail.binHz)/1e6, levels[cursor]))
                } else {
                    Text("Move over the trace to inspect")
                }
            }.font(.caption).monospacedDigit()
            GeometryReader { proxy in
                Canvas { context, size in
                    let floor = max(under, peak - 65)
                    let dy = max(1, CGFloat(peak - floor))
                    var line = Path()
                    for index in levels.indices {
                        let point = CGPoint(x: size.width * CGFloat(index) / width,
                            y: size.height - 3 - max(0, CGFloat(levels[index] - floor)) / dy * (size.height - 6))
                        if index == 0 { line.move(to: point) } else { line.addLine(to: point) }
                    }
                    context.stroke(line, with: .color(.mint), lineWidth: 1)
                    let center = (observedHz - detail.lowerHz) / detail.binHz
                    let marker = (cursor.map { CGFloat($0) } ?? CGFloat(center)) / width * size.width
                    context.stroke(Path { path in
                        path.move(to: CGPoint(x: marker, y: 0))
                        path.addLine(to: CGPoint(x: marker, y: size.height))
                    }, with: .color(.white.opacity(0.65)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
                .background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 5))
                .onContinuousHover { phase in
                    if case .active(let point) = phase, proxy.size.width > 0 {
                        cursor = Int((width * min(1, max(0, point.x / proxy.size.width))).rounded())
                    } else { cursor = nil }
                }
            }.frame(height: 76)
            HStack {
                Text(SignalReference.hz(detail.lowerHz))
                Spacer()
                Text(SignalReference.hz(end))
            }.font(.caption2).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}
