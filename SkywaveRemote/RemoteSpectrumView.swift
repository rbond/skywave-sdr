import Combine
import CoreGraphics
import SwiftUI

@MainActor
final class RemoteSpectrumModel: ObservableObject {
    @Published private(set) var frame: RemoteSpectrumFrame?
    @Published private(set) var waterfall: CGImage?
    private var history = RemoteWaterfallHistory()
    private var coloredRows: [Data] = []

    func clear() {
        guard frame != nil else { return }
        history.clear(); coloredRows = []; frame = nil; waterfall = nil
    }

    func accept(_ next: RemoteSpectrumFrame?) {
        guard let next else { clear(); return }
        guard history.append(next) else { return }
        if history.rows.count == 1 { coloredRows = [] }
        var row = Data(capacity: next.levels.count * 4)
        for level in next.levels { row.append(contentsOf: Self.palette[Int(level)]) }
        coloredRows.insert(row, at: 0)
        if coloredRows.count > history.depth { coloredRows.removeLast(coloredRows.count - history.depth) }
        var pixels = Data(capacity: next.levels.count * history.depth * 4)
        for row in coloredRows { pixels.append(row) }
        let blank = Data(repeating: 0, count: next.levels.count * 4)
        for _ in coloredRows.count..<history.depth { pixels.append(blank) }
        if let provider = CGDataProvider(data: pixels as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) {
            waterfall = CGImage(width: next.levels.count, height: history.depth, bitsPerComponent: 8,
                bitsPerPixel: 32, bytesPerRow: next.levels.count * 4, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
        frame = next
    }

    private static let palette: [[UInt8]] = (0...255).map { level in
        let power = Double(level) * 0.5 - 128
        let strength = min(1, max(0, (power + 100) / 80))
        let hue = (0.68 - strength * 0.55) * 6
        let value = 0.08 + strength * 0.92
        let sector = Int(hue), f = hue - Double(sector)
        let p = value * 0.1, q = value * (1 - 0.9 * f), t = value * (1 - 0.9 * (1 - f))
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

struct RemoteSpectrumView: View {
    @ObservedObject var client: RemoteClient
    var body: some View {
        Group {
            if !client.connected {
                ContentUnavailableView("Connect to your Mac", systemImage: "desktopcomputer",
                    description: Text("Connect to Skywave to see the listening SDR’s spectrum and waterfall."))
            } else if !client.spectrumSupported {
                ContentUnavailableView("Update Skywave on the Mac", systemImage: "arrow.down.app",
                    description: Text("This Mac version supports controls and audio. Run the updated Mac app to enable the spectrum and waterfall."))
            } else if client.radio?.dstarAudio != nil || client.radio?.receivers?.first(where: { $0.id == client.radio?.selectedReceiverID })?.kind == "kenwood" {
                ContentUnavailableView("Kenwood USB audio", systemImage: "waveform",
                    description: Text("The TH-D74 supplies demodulated audio. Select an SDR in Radio for an RF spectrum and waterfall."))
            } else {
                RemoteSpectrumDisplay(model: client.spectrum, radio: client.radio,
                    listening: client.listening, setListening: client.setListening,
                    tune: { hz, mode in client.tune(frequency: hz, mode: mode) })
            }
        }
        .onAppear { client.setSpectrumVisible(true) }
        .onDisappear { client.setSpectrumVisible(false) }
    }
}

private struct RemoteSpectrumDisplay: View {
    @ObservedObject var model: RemoteSpectrumModel
    let radio: RemoteRadioStatus?
    let listening: Bool
    let setListening: (Bool) -> Void
    let tune: (UInt32, String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(radio?.receiver ?? "Listening SDR").font(.headline)
                        Text("\(String(format: "%.6f", Double(radio?.frequency ?? 0) / 1_000_000)) MHz")
                            .font(.system(.title2, design: .monospaced).bold()).minimumScaleFactor(0.6).lineLimit(1)
                        Text(radio?.mode ?? "").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { setListening(!listening) } label: {
                        Label(listening ? "Mute" : "Listen", systemImage: listening ? "speaker.wave.2.fill" : "speaker.slash")
                    }.buttonStyle(.bordered).disabled(radio?.running != true || radio?.canControl != true)
                }
                if let frame = model.frame {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("RF Spectrum").font(.headline)
                        RemoteSpectrumPlot(frame: frame).frame(height: 190)
                            .contentShape(Rectangle())
                            .gesture(SpatialTapGesture().onEnded { value in tuneAt(value.location, frame: frame) })
                            .overlay { GeometryReader { proxy in Color.clear.preference(key: PlotWidthKey.self, value: proxy.size.width) }.allowsHitTesting(false) }
                            .onPreferenceChange(PlotWidthKey.self) { plotWidth = $0 }
                        axis(frame)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Waterfall").font(.headline)
                            Spacer()
                            Text("Newest at top · 32 s").font(.caption).foregroundStyle(.secondary)
                        }
                        if let image = model.waterfall {
                            Image(decorative: image, scale: 1).resizable().interpolation(.none)
                                .frame(height: 260).clipped().contentShape(Rectangle())
                                .gesture(SpatialTapGesture().onEnded { value in tuneAt(value.location, frame: frame) })
                                .accessibilityLabel("Live radio waterfall, newest signal at the top")
                        }
                        axis(frame)
                    }
                    Text("Tap either display to tune. Levels are relative dBFS, not calibrated signal strength. The Mac supplies up to five frames per second.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    ContentUnavailableView("Waiting for signal", systemImage: "waveform.path",
                        description: Text(radio?.canControl == false ? (radio?.detail ?? "The SDR is in use on the Mac.")
                            : "Start the listening SDR in the Radio tab. Live displays appear when samples arrive."))
                }
            }
            .padding()
        }
    }

    @State private var plotWidth: CGFloat = 1
    private func tuneAt(_ location: CGPoint, frame: RemoteSpectrumFrame) {
        guard radio?.canControl == true, let hz = frame.frequency(at: location.x / max(1, plotWidth)),
              let radio, (radio.minimumFrequency...radio.maximumFrequency).contains(hz) else { return }
        tune(hz, frame.mode)
    }
    private func axis(_ frame: RemoteSpectrumFrame) -> some View {
        HStack {
            Text(label(frame.lowerHz, frame))
            Spacer()
            Text("MHz").foregroundStyle(.secondary)
            Spacer()
            Text(label(frame.upperHz, frame))
        }.font(.caption2.monospacedDigit())
    }
    private func label(_ hz: Double, _ frame: RemoteSpectrumFrame) -> String {
        String(format: frame.upperHz - frame.lowerHz < 100_000 ? "%.4f" : "%.3f", hz / 1_000_000)
    }
}

private struct PlotWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 1
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

struct RemoteSpectrumPlot: View {
    let frame: RemoteSpectrumFrame
    var audio = false
    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.02, green: 0.03, blue: 0.06)))
            for level in stride(from: -120, through: 0, by: 30) {
                let y = CGFloat(-level) / 120 * size.height
                var line = Path(); line.move(to: CGPoint(x: 0, y: y)); line.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(line, with: .color(.white.opacity(0.15)), lineWidth: 0.5)
                context.draw(Text("\(level)").font(.system(size: 9, design: .monospaced)).foregroundColor(.gray),
                             at: CGPoint(x: 4, y: min(size.height - 8, max(8, y))), anchor: .leading)
            }
            let powers = frame.powers
            var trace = Path()
            for (index, db) in powers.enumerated() {
                let point = CGPoint(x: (Double(index) + 0.5) / Double(powers.count) * size.width,
                                    y: CGFloat(max(0, min(1, -db / 120))) * size.height)
                if index == 0 { trace.move(to: point) } else { trace.addLine(to: point) }
            }
            context.stroke(trace, with: .color(.cyan), lineWidth: 1.2)
            let position = (Double(frame.frequency) - frame.lowerHz) / (frame.upperHz - frame.lowerHz)
            if !audio, (0...1).contains(position) {
                var tuned = Path(); let x = position * size.width
                tuned.move(to: CGPoint(x: x, y: 0)); tuned.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(tuned, with: .color(.orange), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }
        .accessibilityLabel(audio ? "Digital audio spectrum from zero to 3200 hertz, in relative dBFS" : "RF spectrum from \(frame.lowerHz / 1_000_000) to \(frame.upperHz / 1_000_000) megahertz, in relative dBFS")
    }
}
