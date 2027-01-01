import SwiftUI

/// Only this part of the desk observes each new RF frame. The readout, trace,
/// frequency scale and waterfall all refer to the same selected receiver.
struct LiveSpectrum: View {
    @ObservedObject var model: RemoteSpectrumModel
    let radio: RemoteRadioStatus
    let expanded: Bool
    let supported: Bool
    let zoom: Int
    let edit: () -> Void
    let expand: () -> Void
    let tune: (UInt32, String) -> Void
    @Environment(\.dynamicTypeSize) private var type

    private var current: RemoteSpectrumFrame? {
        guard supported, let frame = model.frame, radio.matchesSpectrum(frame) else { return nil }
        return frame
    }

    var body: some View {
        let frame = current
        let window = frame.map { LiveSpectrumWindow(frame: $0, zoom: expanded ? zoom : 1) }
        let layout = type >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                                      : AnyLayout(HStackLayout(spacing: 6))
        layout {
            Button(action: edit) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(PhoneTuningReadout.digits(radio.frequency))
                        .font(.system(.largeTitle, design: .monospaced, weight: .bold))
                        .tracking(-1.4).lineLimit(1).minimumScaleFactor(0.48)
                    Text("MHz").font(.subheadline.weight(.semibold))
                        .foregroundStyle(PhoneLive.secondary).fixedSize()
                }
                .frame(minHeight: 44)
            }
            .buttonStyle(.plain).foregroundStyle(PhoneLive.text)
            .accessibilityLabel("Frequency \(PhoneTuningReadout.digits(radio.frequency)) MHz")
            .accessibilityHint("Edit frequency and mode")
            .disabled(!radio.canControl)
            if let frame, let window, let peak = frame.levels[window.bins].max() {
                if type < .xxLarge { Spacer(minLength: 0) }
                HStack(spacing: 5) {
                    Image(systemName: "cellularbars").foregroundStyle(PhoneLive.accent).accessibilityHidden(true)
                    Text(String(format: "Peak %.1f dBFS", Double(peak) * 0.5 - 128))
                        .font(.system(.caption2, design: .monospaced))
                }
                .foregroundStyle(PhoneLive.secondary).fixedSize()
            }
        }
        .padding(.horizontal, 14).padding(.bottom, 10)
        if let frame, let window {
            VStack(spacing: 0) {
                if expanded {
                    tappable(frame, window, height: 132) {
                        LiveTrace(frame: frame, window: window, compact: false)
                    }
                    scale(window)
                    if let image = model.waterfall,
                       let crop = image.cropping(to: CGRect(x: window.bins.lowerBound, y: 0,
                                                          width: window.bins.count, height: image.height)) {
                        tappable(frame, window, height: 145) {
                            Image(decorative: crop, scale: 1).resizable().interpolation(.none)
                                .accessibilityLabel("Waterfall, newest at top")
                        }
                    }
                } else {
                    Button(action: expand) {
                        VStack(spacing: 0) {
                            LiveTrace(frame: frame, window: window, compact: true)
                                .frame(height: 95)
                                .overlay(alignment: .topTrailing) {
                                    Label("Spectrum", systemImage: "arrow.up.left.and.arrow.down.right")
                                        .font(.caption2.weight(.semibold)).foregroundStyle(PhoneLive.text)
                                        .padding(6).background(PhoneLive.nav.opacity(0.9), in: RoundedRectangle(cornerRadius: 6))
                                        .padding(7)
                                }
                            scale(window)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("Open Spectrum")
                    .accessibilityHint("Shows the full spectrum and waterfall without retuning")
                }
            }
            .background(PhoneLive.canvas)
        } else if expanded || (supported && radio.supportsRFPlot && radio.running && radio.canControl) {
            Text(unavailable).font(.subheadline).foregroundStyle(PhoneLive.secondary)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: expanded ? 305 : 122)
                .background(PhoneLive.canvas)
        }
    }

    private var unavailable: String {
        if !supported { return "Update Skywave on the Mac to see the spectrum and waterfall." }
        if !radio.supportsRFPlot { return "Select an SDR to see the RF spectrum. This receiver supplies audio only." }
        if !radio.canControl { return radio.detail }
        return radio.running ? "Waiting for a fresh spectrum from the Mac…" : "Start this receiver in Radio to see its spectrum."
    }

    private func scale(_ window: LiveSpectrumWindow) -> some View {
        let mid = (window.lowerHz + window.upperHz) / 2
        let decimals = window.upperHz - window.lowerHz < 100_000 ? 5 : 3
        return HStack(spacing: 0) {
            ForEach(0..<3, id: \.self) { tick in
                let value = [window.lowerHz, mid, window.upperHz][tick]
                Text(String(format: "%.*f", decimals, value / 1e6))
                    .foregroundStyle(abs(value - Double(radio.frequency)) < 1 ? PhoneLive.amber : PhoneLive.secondary)
                    .accessibilityLabel("\(value / 1e6, specifier: "%.6f") MHz")
                    .lineLimit(1).minimumScaleFactor(0.65)
                    .frame(maxWidth: .infinity, alignment: tick == 0 ? .leading : tick == 1 ? .center : .trailing)
            }
        }
        .font(.system(.caption2, design: .monospaced))
        .padding(.horizontal, 7).padding(.vertical, 7).background(PhoneLive.nav)
    }

    private func tappable<Content: View>(_ frame: RemoteSpectrumFrame, _ window: LiveSpectrumWindow,
                                         height: CGFloat, @ViewBuilder content: @escaping () -> Content) -> some View {
        GeometryReader { proxy in
            content().frame(width: proxy.size.width, height: height)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { tap in
                    guard let current, current.lowerHz == frame.lowerHz, current.upperHz == frame.upperHz,
                          proxy.size.width > 0,
                          let hz = window.frequency(at: tap.location.x / proxy.size.width),
                          hz >= radio.minimumFrequency, hz <= radio.maximumFrequency else { return }
                    tune(hz, frame.mode)
                })
        }
        .frame(height: height)
        .accessibilityAction(named: "Tune frequency", edit)
    }
}

private struct LiveTrace: View {
    let frame: RemoteSpectrumFrame
    let window: LiveSpectrumWindow
    let compact: Bool

    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            func y(_ db: Double) -> CGFloat { h * min(1, max(0, (-db - 5) / 105)) }
            var grid = Path()
            for i in 0...10 {
                let x = w * CGFloat(i) / 10
                grid.move(to: .init(x: x, y: 0))
                grid.addLine(to: .init(x: x, y: h))
            }
            for db in stride(from: -20, through: -100, by: -20) {
                let offset = y(Double(db))
                grid.move(to: .init(x: 0, y: offset))
                grid.addLine(to: .init(x: w, y: offset))
            }
            context.stroke(grid, with: .color(PhoneLive.border), lineWidth: 0.8)
            var trace = Path()
            for (i, bin) in window.bins.enumerated() {
                let x = w * (CGFloat(i) + 0.5) / CGFloat(window.bins.count)
                let point = CGPoint(x: x, y: y(Double(frame.levels[bin]) * 0.5 - 128))
                if i == 0 { trace.move(to: CGPoint(x: 0, y: point.y)) }
                trace.addLine(to: point)
            }
            context.stroke(trace, with: .color(PhoneLive.accent), lineWidth: 1.2)
            trace.addLine(to: CGPoint(x: w, y: h))
            trace.addLine(to: CGPoint(x: 0, y: h))
            context.fill(trace, with: .linearGradient(Gradient(colors: [.cyan.opacity(0.5), .cyan.opacity(0.04)]),
                                                      startPoint: .zero, endPoint: CGPoint(x: 0, y: h)))
            for db in stride(from: -20, through: -100, by: compact ? -40 : -20) {
                let offset = min(h - 7, y(Double(db)))
                context.fill(Path(CGRect(x: 0, y: offset - 6, width: 31, height: 12)), with: .color(PhoneLive.canvas.opacity(0.85)))
                context.draw(Text("\(db)").font(.system(size: 10, design: .monospaced)).foregroundColor(PhoneLive.secondary),
                             at: .init(x: 5, y: offset), anchor: .leading)
            }
            let position = (Double(frame.frequency) - window.lowerHz) / (window.upperHz - window.lowerHz)
            if (0...1).contains(position) {
                let x = position * w
                var marker = Path()
                marker.move(to: .init(x: x, y: 0))
                marker.addLine(to: .init(x: x, y: h))
                context.stroke(marker, with: .color(PhoneLive.amber), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                var tip = Path()
                tip.addLines([.init(x: x - 5, y: 0), .init(x: x + 5, y: 0), .init(x: x, y: 8)])
                context.fill(tip, with: .color(PhoneLive.amber))
            }
        }
        .accessibilityLabel("RF spectrum, relative dBFS")
    }
}
