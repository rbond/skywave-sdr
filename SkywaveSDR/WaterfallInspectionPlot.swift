import SwiftUI

struct WaterfallInspectionPlot: View {
    let capture: WaterfallInspection
    let fine: Bool
    let showBand: Bool
    let snapToPeak: Bool
    @Binding var state: InspectorPlotState
    @Binding var cursor: WaterfallInspection.Reading?
    @State private var cache = WaterfallImageCache()
    private var viewport: InspectionViewport { state.viewport }
    private var axis: WaterfallInspection.Axis { fine ? capture.fine ?? capture.waterfall : capture.waterfall }
    private let left: CGFloat = 65
    private let bottom: CGFloat = 35
    private let right: CGFloat = 25
    private let bandColor = Color(red: 1, green: 0.81, blue: 0.28)

    private var levelRange: ClosedRange<Double> {
        guard fine, let detail = capture.detail, let minDB = detail.levels.min(),
              let maxDB = detail.levels.max() else { return -85 ... -20 }
        let high = Double(maxDB) + 3
        return max(high - 80, min(high - 10, Double(minDB) - 1))...high
    }

    var body: some View {
        let image = fine ? nil : cache.image(rows: capture.rows, historyDepth: capture.rows.count,
                                             horizontalRange: 0...1, maximumColumns: capture.waterfall.count)
        let levels = levelRange
        GeometryReader { proxy in
            let size = CGSize(width: max(1, proxy.size.width - left - right),
                              height: max(1, proxy.size.height - bottom))
            ZStack(alignment: .topLeading) {
                Canvas { context, _ in
                    axes(&context, size, levels)
                }
                Canvas { context, _ in
                    if let image {
                        let v = viewport
                        let frame = CGRect(x: -v.origin.x * size.width * v.zoom,
                                           y: -v.origin.y * size.height * v.heightZoom,
                                           width: size.width * v.zoom, height: size.height * v.heightZoom)
                        context.draw(Image(decorative: image, scale: 1).interpolation(.none), in: frame)
                        if showBand, let coverage = capture.coverage { band(&context, size, coverage) }
                    } else if let detail = capture.detail {
                        spectrum(&context, size, levels, detail)
                    }
                    if let cursor { draw(&context, size, levels, cursor, name: nil) }
                    if let a = state.markers.a { draw(&context, size, levels, a, name: "A") }
                    if let b = state.markers.b { draw(&context, size, levels, b, name: "B") }
                }
                .frame(width: size.width, height: size.height)
                .clipped()
                .overlay {
                    InspectionSurface(viewport: $state.viewport) { point in
                        cursor = point.map { reading(at: $0, size: size) }
                    } mark: { point in
                        state.markers.mark(reading(at: point, size: size))
                    }
                }
                .offset(x: left)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(fine ? "Saved fine spectrum" : "Captured waterfall, newest at the top")
            .accessibilityValue("\(SignalReference.hz(axis.first)) to \(SignalReference.hz(axis.last))")
        }
    }

    private func reading(at point: CGPoint, size: CGSize) -> WaterfallInspection.Reading {
        guard fine && snapToPeak else { return capture.reading(at: point, fine: fine) }
        let radius = 5 / (size.width * viewport.zoom)
        let visible = viewport.origin.x...(viewport.origin.x + 1 / viewport.zoom)
        let range = (point.x - radius)...(point.x + radius)
        return capture.reading(at: point, fine: true, snapWithin: range.clamped(to: visible))
    }

    private func axes(_ context: inout GraphicsContext, _ size: CGSize, _ levels: ClosedRange<Double>) {
        let secondary = Color.white.opacity(0.78)
        func text(_ title: String, _ x: CGFloat, _ y: CGFloat, anchor: UnitPoint = .center) {
            context.draw(Text(title).font(.caption.monospacedDigit()).foregroundColor(secondary),
                         at: CGPoint(x: x, y: y), anchor: anchor)
        }
        let count = min(fine ? 8 : capture.rows.count, max(2, Int(size.height / 54)))
        var lastY = -1.0
        for i in 0..<count {
            var fraction = Double(i) / Double(max(1, count - 1))
            let title: String
            if fine {
                title = String(format: "%.1f", levels.upperBound - fraction * (levels.upperBound - levels.lowerBound))
            } else {
                let reading = capture.reading(at: viewport.imagePoint(CGPoint(x: 0, y: fraction)), fine: false)
                fraction = viewport.visiblePoint(reading.location).y
                title = reading.age.map { String(format: "%.3f s", $0) } ?? "Row " + String(reading.row ?? 0)
            }
            let y = min(size.height - 8, max(8, size.height * fraction))
            guard y - lastY >= 15 || lastY < 0 else { continue }
            text(title, left - 10, y, anchor: .trailing)
            lastY = y
            let mark = max(0, min(size.height, size.height * fraction))
            line(&context, CGPoint(x: left - 6, y: mark), CGPoint(x: left, y: mark), secondary)
        }

        let span = axis.span / viewport.zoom
        let start = axis.lower + viewport.origin.x * axis.span
        let tick = span / max(2, floor(size.width / 103))
        let decade = pow(10, floor(log10(tick)))
        let spacing = ([1.0, 2, 2.5, 5, 10].first { $0 * decade >= tick } ?? 10) * decade
        let first = ceil(start / spacing) * spacing
        // Bound the loop even for a malformed archive with an extreme scale.
        guard spacing > 0, spacing.isFinite, first.isFinite else { return }
        for i in 0...Int(size.width / 90) + 1 {
            let hz = first + Double(i) * spacing
            let x = left + (hz - start) / span * size.width
            if x > left + size.width { break }
            let value = capture.isAudio ? String(format: "%.1f Hz", hz) :
                (hz / 1e6).formatted(.number.precision(.fractionLength(4...6))) + " MHz"
            let labelX = min(x, left + size.width - 24)
            text(value, labelX, size.height + 18)
            line(&context, CGPoint(x: x, y: size.height), CGPoint(x: x, y: size.height + 5), secondary)
        }
    }

    private func line(_ context: inout GraphicsContext, _ from: CGPoint, _ to: CGPoint,
                      _ color: Color, dash: [CGFloat] = []) {
        var p = Path()
        p.move(to: from)
        p.addLine(to: to)
        context.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: 1, dash: dash))
    }

    private func band(_ context: inout GraphicsContext, _ size: CGSize, _ range: ClosedRange<Double>) {
        let low = viewport.visiblePoint(CGPoint(x: range.lowerBound, y: 0)).x * size.width
        let high = viewport.visiblePoint(CGPoint(x: range.upperBound, y: 0)).x * size.width
        guard high >= 0, low <= size.width else { return }
        line(&context, CGPoint(x: max(0, low), y: 1), CGPoint(x: min(size.width, high), y: 1), bandColor)
        for x in [low, high] where (0...size.width).contains(x) {
            line(&context, CGPoint(x: x, y: 0), CGPoint(x: x, y: size.height), bandColor, dash: [6, 4])
        }
    }

    private func levelY(_ level: Float, _ levels: ClosedRange<Double>, _ size: CGSize) -> CGFloat {
        min(1, max(0, (levels.upperBound - Double(level)) / (levels.upperBound - levels.lowerBound))) * size.height
    }

    private func spectrum(_ context: inout GraphicsContext, _ size: CGSize, _ levels: ClosedRange<Double>,
                          _ detail: TrainingDetail) {
        let grid = Color.white.opacity(0.11)
        for i in 1..<8 {
            let x = size.width * Double(i) / 8
            line(&context, CGPoint(x: x, y: 0), CGPoint(x: x, y: size.height), grid)
        }
        var trace = Path()
        for (i, value) in detail.levels.enumerated() {
            let x = Double(i) / Double(detail.levels.count - 1)
            let point = CGPoint(x: (x - viewport.origin.x) * viewport.zoom * size.width,
                                y: levelY(value, levels, size))
            if i == 0 { trace.move(to: point) } else { trace.addLine(to: point) }
        }
        context.stroke(trace, with: .color(.cyan), lineWidth: 1.4)
        trace.addLine(to: CGPoint(x: size.width * viewport.zoom, y: size.height))
        trace.addLine(to: CGPoint(x: -size.width * viewport.zoom, y: size.height))
        trace.closeSubpath()
        context.fill(trace, with: .linearGradient(Gradient(colors: [.cyan.opacity(0.24), .clear]),
                                                  startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
    }

    private func draw(_ context: inout GraphicsContext, _ size: CGSize, _ levels: ClosedRange<Double>,
                      _ reading: WaterfallInspection.Reading, name: String?) {
        let position = viewport.visiblePoint(reading.location)
        let x = position.x * size.width
        let y = fine ? levelY(reading.level, levels, size) : position.y * size.height
        guard (0...size.width).contains(x), (0...size.height).contains(y) else { return }
        let color: Color = name == "A" ? .white : name == "B" ? .pink : .white.opacity(0.75)
        line(&context, CGPoint(x: x, y: 0), CGPoint(x: x, y: size.height), color, dash: [4, 3])
        if name == nil {
            line(&context, CGPoint(x: 0, y: y), CGPoint(x: size.width, y: y), color, dash: [4, 3])
        }
        let dot = Path(ellipseIn: CGRect(x: x - 4, y: y - 4, width: 8, height: 8))
        context.fill(dot, with: .color(color))
        context.stroke(dot, with: .color(.black.opacity(0.8)), lineWidth: 1.25)
        if let name {
            let label = CGPoint(x: x + (x > size.width - 30 ? -15 : 15), y: y < 25 ? y + 15 : y - 15)
            context.fill(Path(ellipseIn: CGRect(x: label.x - 10, y: label.y - 10, width: 20, height: 20)),
                         with: .color(color))
            context.draw(Text(name).bold().font(.caption).foregroundColor(.black), at: label)
        }
    }
}

/// Keep clicks and drags mutually exclusive. In particular a drag that hits
/// the pan limit or returns to its starting point must not replace a marker.
private struct InspectionSurface: NSViewRepresentable {
    @Binding var viewport: InspectionViewport
    let hover: (CGPoint?) -> Void
    let mark: (CGPoint) -> Void

    func makeNSView(context: Context) -> Surface { Surface(frame: .zero) }
    func updateNSView(_ view: Surface, context: Context) { view.actions = self }
    static func dismantleNSView(_ view: Surface, coordinator: ()) { view.actions = nil }

    final class Surface: NSView {
        var actions: InspectionSurface?
        private var start: (point: CGPoint, viewport: InspectionViewport)?
        private var dragged = false
        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            for area in trackingAreas where area.owner === self { removeTrackingArea(area) }
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.inVisibleRect, .mouseMoved,
                .mouseEnteredAndExited, .activeInKeyWindow], owner: self))
        }

        private func point(_ event: NSEvent) -> CGPoint {
            convert(event.locationInWindow, from: nil)
        }

        private func unit(_ position: CGPoint) -> CGPoint {
            CGPoint(x: position.x / max(1, bounds.width), y: position.y / max(1, bounds.height))
        }

        override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
        override func mouseExited(with event: NSEvent) { actions?.hover(nil) }

        override func mouseMoved(with event: NSEvent) {
            guard let actions else { return }
            let location = point(event)
            actions.hover(bounds.contains(location) ? actions.viewport.imagePoint(unit(location)) : nil)
        }

        override func mouseDown(with event: NSEvent) {
            guard let actions else { return }
            start = (point(event), actions.viewport)
            dragged = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start, let actions else { return }
            let p = point(event)
            let dx = p.x - start.point.x, dy = p.y - start.point.y
            guard dragged || hypot(dx, dy) >= 4 else { return }
            dragged = true
            var next = start.viewport
            next.pan(by: CGSize(width: dx / max(1, bounds.width), height: dy / max(1, bounds.height)))
            actions.viewport = next
            actions.hover(nil)
        }

        override func mouseUp(with event: NSEvent) {
            defer { start = nil }
            guard let actions, start != nil, !dragged, bounds.contains(point(event)) else { return }
            let location = actions.viewport.imagePoint(unit(point(event)))
            actions.mark(location)
            actions.hover(location)
        }

        override func magnify(with event: NSEvent) {
            guard let actions else { return }
            var next = actions.viewport
            next.scale(next.zoom * (1 + event.magnification), anchor: unit(point(event)))
            actions.viewport = next
            actions.hover(nil)
        }
    }
}
