import SwiftUI

struct FTWideGraph: View {
    @Environment(\.studioMapDetail) private var studio
    let trace: ReceiverSpectrumTrace
    let levels: ClosedRange<Float>
    let history: [FTAudioSpectrumFrame]
    let selected: FTDecode?
    let period: Double
    let listening: Bool

    private static let utc = WSPRSpot.utcFormatter("HH:mm:ss")

    private var marker: Double? {
        guard let offset = selected?.audioOffset, (0...FTAudioSpectrumFrame.maximumFrequency).contains(offset) else { return nil }
        return Double(offset) / Double(FTAudioSpectrumFrame.maximumFrequency)
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Text("Hz").frame(width: 57, alignment: .trailing)
                frequencyScale
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)

            HStack(spacing: 6) {
                Text("dBFS")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: 57, alignment: .trailing)
                SpectrumView(bins: trace.bins, tuningPosition: marker, levels: levels)
                    .frame(height: 72)
                    .accessibilityLabel("USB audio spectrum in dBFS")
            }
            HStack(alignment: .top, spacing: 6) {
                timeScale.frame(width: 57)
                waterfall
            }
            .frame(minHeight: 85, maxHeight: .infinity)

            HStack {
                if studio {
                    Label("USB audio offset · Newest at top · UTC", systemImage: "waveform")
                        .foregroundStyle(StudioDeskColors.secondary)
                } else {
                    Text("USB audio offset · Newest at top · UTC")
                }
                Spacer()
                if let selected, marker != nil {
                    Text("Selected \(selected.audioOffset.formatted()) Hz")
                        .foregroundStyle(studio ? StudioDeskColors.highlight : Color.secondary)
                        .fontWeight(studio ? .semibold : nil)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var frequencyScale: some View {
        GeometryReader { geometry in
            ForEach([0, 500, 1_000, 1_500, 2_000, 2_500, 3_200], id: \.self) { hz in
                let x = Double(hz) / Double(FTAudioSpectrumFrame.maximumFrequency) * geometry.size.width
                Text("\(hz)")
                    .fixedSize()
                    .position(x: min(geometry.size.width - 14, max(6, x)), y: 7)
            }
        }
        .frame(height: 14)
        .accessibilityLabel("Audio frequency scale from 0 to 3,200 hertz")
    }

    private var timeScale: some View {
        GeometryReader { geometry in
            if let newest = history.last?.end {
                ForEach([0, 15, 30, 45], id: \.self) { seconds in
                    let y = max(7, Double(seconds) / 60 * geometry.size.height)
                    Text(Self.utc.string(from: newest.addingTimeInterval(-Double(seconds))))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .position(x: geometry.size.width / 2, y: min(geometry.size.height - 6, y))
                }
            }
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
        .accessibilityHidden(true)
    }

    private var waterfall: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            context.fill(Path(bounds), with: .color(studio ? StudioDeskColors.scope : Color(red: 0.035, green: 0.06, blue: 0.12)))
            if let image = waterfallImage() {
                context.draw(Image(decorative: image, scale: 1).interpolation(.none), in: bounds)
            }
            guard let marker else { return }
            let x = marker * size.width
            var line = Path()
            line.move(to: CGPoint(x: x, y: 0))
            line.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(line, with: .color(.white.opacity(0.55)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))

            if let selected, let newest = history.last?.end {
                let interval = FTAudioSpectrumFrame.rowDuration * Double(FTAudioSpectrumFrame.historyDepth)
                let top = max(0, newest.timeIntervalSince(selected.time.addingTimeInterval(period)) / interval) * size.height
                let bottom = min(1, newest.timeIntervalSince(selected.time) / interval) * size.height
                if bottom > top {
                    let halfWidth = max(4, 25.0 / Double(FTAudioSpectrumFrame.maximumFrequency) * size.width)
                    let slot = Path(CGRect(x: x - halfWidth, y: top, width: halfWidth * 2, height: bottom - top))
                    context.stroke(slot, with: .color(.white.opacity(0.9)), lineWidth: 1.5)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            if history.isEmpty {
                Text(listening ? "Waiting for receiver audio…" : "Start listening to see signals in the audio passband.")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
        .accessibilityLabel("Audio waterfall, last minute with the newest samples at the top")
    }

    private static let palette: [[UInt8]] = {
        let stops: [[Double]] = [[9, 15, 31], [14, 79, 155], [47, 204, 207], [255, 236, 139]]
        return (0...255).map { value in
            let position = Double(value) / 255 * Double(stops.count - 1)
            let index = min(stops.count - 2, Int(position))
            let fraction = position - Double(index)
            return zip(stops[index], stops[index + 1]).map {
                UInt8(($0 * (1 - fraction) + $1 * fraction).rounded())
            }
        }
    }()

    private func waterfallImage() -> CGImage? {
        guard let newest = history.last?.end else { return nil }
        let width = FTAudioSpectrumFrame.width
        let height = FTAudioSpectrumFrame.historyDepth
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for row in history {
            let y = Int((newest.timeIntervalSince(row.end) / FTAudioSpectrumFrame.rowDuration).rounded())
            guard (0..<height).contains(y) else { continue }
            for (x, level) in row.waterfall.enumerated() {
                let color = Self.palette[Int(level)]
                let offset = (y * width + x) * 4
                pixels[offset] = color[0]
                pixels[offset + 1] = color[1]
                pixels[offset + 2] = color[2]
                pixels[offset + 3] = 255
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}
