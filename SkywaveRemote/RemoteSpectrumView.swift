import Combine
import CoreGraphics
import SwiftUI

extension RemoteRadioStatus {
    func matchesSpectrum(_ frame: RemoteSpectrumFrame) -> Bool {
        supportsRFPlot && receiving && canControl && frame.frequency == frequency && frame.mode == mode
    }

    var supportsRFPlot: Bool {
        dstarAudio == nil && listeningBand == nil
            && receivers?.first(where: { $0.id == selectedReceiverID })?.kind != "kenwood"
    }
}

struct PhoneSpectrumDemand: Equatable {
    let visible: Bool
    let preview: Bool
    let palette: LivePalette?

    init(tab: Int, live: Bool, direct: Bool, radio: RemoteRadioStatus?, palette: LivePalette) {
        preview = live && tab == 1 && !direct && radio?.supportsRFPlot == true
            && radio?.receiving == true && radio?.canControl == true
        visible = preview || (tab == 2 && (!live || radio?.supportsRFPlot == true))
        self.palette = live ? palette : nil
    }
}

enum LivePalette: String, CaseIterable {
    case ocean = "Ocean", ember = "Ember", mono = "Mono"

    // Skywave Live's default -102 dBFS floor and 80 dB range.
    var colors: [[UInt8]] {
        let stops: [[Double]] = switch self {
        case .ocean: [[4,9,30], [9,33,89], [9,81,170], [12,199,228], [69,243,174], [255,226,84], [255,127,54]]
        case .ember: [[12,6,27], [54,18,83], [121,34,106], [195,49,78], [246,102,47], [255,202,85], [255,250,207]]
        case .mono: [[5,9,17], [246,249,255]]
        }
        return (0...255).map { level in
            let value = min(1, max(0, (Double(level) * 0.5 - 26) / 80)) * Double(stops.count - 1)
            let index = min(stops.count - 2, Int(value))
            let fraction = value - Double(index)
            let rgb = zip(stops[index], stops[index + 1]).map { a, b in
                UInt8((a + fraction * (b - a)).rounded())
            }
            return rgb + [255]
        }
    }
}

/// Use the same whole bins for the trace, history image, labels and taps.
/// The tuned frequency can be offset from the middle of the actual capture.
struct LiveSpectrumWindow {
    let bins: Range<Int>
    let lowerHz: Double
    let upperHz: Double

    init(frame: RemoteSpectrumFrame, zoom: Int) {
        let total = frame.levels.count
        let width = max(1, total / max(1, zoom))
        let binWidth = (frame.upperHz - frame.lowerHz) / Double(total)
        let dial = min(1, max(0, (Double(frame.frequency) - frame.lowerHz) / (frame.upperHz - frame.lowerHz)))
        let start = max(0, min(total - width, Int((dial * Double(total)).rounded()) - width / 2))
        bins = start..<(start + width)
        lowerHz = frame.lowerHz + Double(start) * binWidth
        upperHz = frame.lowerHz + Double(start + width) * binWidth
    }

    func frequency(at fraction: Double) -> UInt32? {
        guard fraction.isFinite, (0...1).contains(fraction) else { return nil }
        return UInt32(clamping: Int64((lowerHz + fraction * (upperHz - lowerHz)).rounded()))
    }
}

@MainActor
final class RemoteSpectrumModel: ObservableObject {
    @Published private(set) var frame: RemoteSpectrumFrame?
    @Published private(set) var waterfall: CGImage?
    private var history = RemoteWaterfallHistory()
    private var coloredRows: [Data] = []
    private var palette: LivePalette?
    private var colors = RemoteSpectrumModel.standardColors
    private var previewOnly = false

    func configure(palette: LivePalette?, previewOnly: Bool) {
        guard self.palette != palette || self.previewOnly != previewOnly else { return }
        self.palette = palette
        self.previewOnly = previewOnly
        colors = palette?.colors ?? Self.standardColors
        // Accumulate raw rows during preview. Build the image only for the
        // full Spectrum tab and recolor its existing history on palette changes.
        coloredRows = previewOnly ? [] : history.rows.map(colorize)
        if previewOnly { waterfall = nil }
        else if let frame { renderHistory(width: frame.levels.count) }
    }

    func clear() {
        guard frame != nil else { return }
        history.clear(); coloredRows = []; frame = nil; waterfall = nil
    }

    func accept(_ next: RemoteSpectrumFrame?) {
        guard let next else { clear(); return }
        guard history.append(next) else { return }
        frame = next
        guard !previewOnly else { return }
        if history.rows.count == 1 { coloredRows = [] }
        coloredRows.insert(colorize(next.levels), at: 0)
        if coloredRows.count > history.depth { coloredRows.removeLast(coloredRows.count - history.depth) }
        renderHistory(width: next.levels.count)
    }

    private func colorize(_ levels: Data) -> Data {
        var row = Data(capacity: levels.count * 4)
        for level in levels { row.append(contentsOf: colors[Int(level)]) }
        return row
    }

    private func renderHistory(width: Int) {
        var pixels = Data(capacity: width * history.depth * 4)
        for row in coloredRows { pixels.append(row) }
        let blank = Data(repeating: 0, count: width * 4)
        for _ in coloredRows.count..<history.depth { pixels.append(blank) }
        if let provider = CGDataProvider(data: pixels as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) {
            waterfall = CGImage(width: width, height: history.depth, bitsPerComponent: 8,
                bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: provider,
                decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
    }

    private static let standardColors: [[UInt8]] = (0...255).map { level in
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
    @Environment(\.studioMapDetail) private var studio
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
        .studioDetailCanvas(studio)
    }
}

struct RemoteSpectrumDisplay: View {
    @Environment(\.studioMapDetail) private var studio
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject var model: RemoteSpectrumModel
    let radio: RemoteRadioStatus?
    let listening: Bool
    let setListening: (Bool) -> Void
    let tune: (UInt32, String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: studio ? 12 : 16) {
                receiver.studioDetailPanel(studio, padding: 12)
                if let frame = model.frame, radio?.matchesSpectrum(frame) == true {
                    // The waterfall shares the plot's measured tap axis. Both surfaces
                    // must have identical horizontal insets at every text size.
                    VStack(alignment: .leading, spacing: 6) {
                        if studio {
                            RemotePlotHeading(title: "RF Spectrum", symbol: "waveform.path",
                                              detail: spanLabel(frame))
                        } else { Text("RF Spectrum").font(.headline) }
                        RemoteSpectrumPlot(frame: frame).frame(height: studio ? 164 : 190)
                            .clipShape(RoundedRectangle(cornerRadius: studio ? 8 : 0))
                            .contentShape(Rectangle())
                            .gesture(SpatialTapGesture().onEnded { value in tuneAt(value.location, frame: frame) })
                            .overlay { GeometryReader { proxy in Color.clear.preference(key: PlotWidthKey.self, value: proxy.size.width) }.allowsHitTesting(false) }
                            .onPreferenceChange(PlotWidthKey.self) { plotWidth = $0 }
                        axis(frame)
                    }
                    .studioDetailPanel(studio, padding: 10)
                    VStack(alignment: .leading, spacing: 6) {
                        RemotePlotHeading(title: "Waterfall", symbol: "water.waves", detail: "Newest at top · 32 s")
                        if let image = model.waterfall {
                            Image(decorative: image, scale: 1).resizable().interpolation(.none)
                                .frame(height: studio ? 205 : 260)
                                .clipShape(RoundedRectangle(cornerRadius: studio ? 8 : 0))
                                .contentShape(Rectangle())
                                .gesture(SpatialTapGesture().onEnded { value in tuneAt(value.location, frame: frame) })
                                .accessibilityLabel("Live radio waterfall, newest signal at the top")
                        }
                        axis(frame)
                    }
                    .studioDetailPanel(studio, padding: 10)
                    if studio {
                        if radio?.canControl == true {
                            Label("Tap the spectrum or waterfall to tune.", systemImage: "hand.tap")
                                .font(.footnote.weight(.medium)).foregroundStyle(PhoneStudio.accent)
                        }
                        Text("Levels are relative dBFS. The Mac supplies up to five frames per second.")
                            .font(.footnote).foregroundStyle(PhoneStudio.secondary)
                    } else {
                        Text("Tap either display to tune. Levels are relative dBFS, not calibrated signal strength. The Mac supplies up to five frames per second.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    ContentUnavailableView("Waiting for signal", systemImage: "waveform.path",
                        description: Text(radio?.canControl == false ? (radio?.detail ?? "The SDR is in use on the Mac.")
                            : "Start the listening SDR in the Radio tab. Live displays appear when samples arrive."))
                        .studioDetailPanel(studio)
                }
            }
            .padding(.all, studio ? 12 : nil)
        }
    }

    private var receiver: some View {
        let vertical = studio && typeSize >= .xxLarge
        let layout = vertical ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        return layout {
            VStack(alignment: .leading, spacing: 4) {
                Text(radio?.receiver ?? "Listening SDR").font(studio ? .subheadline.weight(.medium) : .headline)
                Text("\(String(format: "%.6f", Double(radio?.frequency ?? 0) / 1_000_000)) MHz")
                    .font(.system(.title2, design: .monospaced).bold())
                    .foregroundStyle(studio ? PhoneStudio.accent : Color.primary)
                    .minimumScaleFactor(0.6).lineLimit(1)
                Text(radio?.mode ?? "").font(.caption).foregroundStyle(.secondary)
            }
            if !vertical { Spacer() }
            Button { setListening(!listening) } label: {
                Label(listening ? "Mute" : "Listen", systemImage: listening ? "speaker.wave.2.fill" : "speaker.slash")
            }.buttonStyle(.bordered).disabled(radio?.running != true || radio?.canControl != true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func spanLabel(_ frame: RemoteSpectrumFrame) -> String {
        let width = frame.upperHz - frame.lowerHz
        return width >= 1_000_000 ? String(format: "%.2f MHz span", width / 1_000_000)
            : String(format: "%.1f kHz span", width / 1_000)
    }

    @State private var plotWidth: CGFloat = 1
    private func tuneAt(_ location: CGPoint, frame: RemoteSpectrumFrame) {
        guard let radio, radio.matchesSpectrum(frame), let current = model.frame,
              radio.matchesSpectrum(current), current.lowerHz == frame.lowerHz, current.upperHz == frame.upperHz,
              let hz = frame.frequency(at: location.x / max(1, plotWidth)),
              hz >= radio.minimumFrequency, hz <= radio.maximumFrequency else { return }
        tune(hz, frame.mode)
    }
    private func axis(_ frame: RemoteSpectrumFrame) -> some View {
        Group {
            if studio && typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Lower \(label(frame.lowerHz, frame)) MHz")
                    Text("Upper \(label(frame.upperHz, frame)) MHz")
                }
            } else {
                HStack {
                    Text(label(frame.lowerHz, frame))
                    Spacer()
                    Text("MHz").foregroundStyle(.secondary)
                    Spacer()
                    Text(label(frame.upperHz, frame))
                }
            }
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
    @Environment(\.studioMapDetail) private var studio
    let frame: RemoteSpectrumFrame
    var audio = false
    var body: some View {
        Canvas { context, size in
            let floor = studio ? Color(red: 0.042, green: 0.080, blue: 0.137) : Color(red: 0.02, green: 0.03, blue: 0.06)
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(floor))
            for level in stride(from: -120, through: 0, by: 30) {
                let y = CGFloat(-level) / 120 * size.height
                var line = Path(); line.move(to: CGPoint(x: 0, y: y)); line.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(line, with: .color(.white.opacity(0.15)), lineWidth: 0.5)
                context.draw(Text("\(level)").font(.system(size: studio ? 10 : 9, design: .monospaced))
                    .foregroundColor(studio ? .white.opacity(0.78) : .gray),
                             at: CGPoint(x: 4, y: min(size.height - 8, max(8, y))), anchor: .leading)
            }
            let powers = frame.powers
            var trace = Path()
            for (index, db) in powers.enumerated() {
                let point = CGPoint(x: (Double(index) + 0.5) / Double(powers.count) * size.width,
                                    y: CGFloat(max(0, min(1, -db / 120))) * size.height)
                if index == 0 { trace.move(to: point) } else { trace.addLine(to: point) }
            }
            if studio {
                var area = trace
                area.addLine(to: CGPoint(x: size.width, y: size.height))
                area.addLine(to: CGPoint(x: 0, y: size.height))
                area.closeSubpath()
                context.fill(area, with: .linearGradient(Gradient(colors: [.cyan.opacity(0.38), .blue.opacity(0.06)]),
                                                         startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            }
            context.stroke(trace, with: .color(.cyan), lineWidth: studio ? 1.5 : 1.2)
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

/// RF and digital displays share a compact label above each plot. At large
/// text sizes the units move below the title so the axis never widens.
struct RemotePlotHeading: View {
    @Environment(\.studioMapDetail) private var studio
    let title: String
    let symbol: String
    let detail: String

    var body: some View {
        if studio {
            ViewThatFits(in: .horizontal) {
                HStack { heading.fixedSize(); Spacer(minLength: 6); units.fixedSize() }
                VStack(alignment: .leading, spacing: 2) { heading; units }
            }
        } else {
            HStack { Text(title).font(.headline); Spacer(); units }
        }
    }

    private var heading: some View {
        Label(title, systemImage: symbol).font(.headline).accessibilityAddTraits(.isHeader)
    }

    private var units: some View {
        Text(detail).font(.caption).foregroundStyle(.secondary)
    }
}
