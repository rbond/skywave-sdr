import SwiftUI

/// The canvas and click handler share exactly the same clipped rectangles.
struct WaterfallMark: Identifiable {
    let signal: WaterfallSignal
    let rect: CGRect
    var label: CGRect?
    var hint: HuntHint?
    var id: UUID { signal.id }

    static func hit(_ point: CGPoint, in marks: [Self]) -> WaterfallSignal? {
        if let label = marks.first(where: { $0.label?.contains(point) == true }) { return label.signal }
        return marks.first { $0.rect.contains(point) }?.signal
    }

    static func layout(_ detector: WaterfallDetector, viewport: WaterfallViewport, size: CGSize, hints: [UUID: HuntHint] = [:]) -> [Self] {
        guard size.width > 0, size.height > 0 else { return [] }
        var occupied = [CGRect]()
        let ordered = detector.visible.sorted {
            func priority(_ signal: WaterfallSignal) -> Int {
                guard let hint = hints[signal.id] else { return 0 }
                return hint.watched ? 3 : !hint.stations.isEmpty ? 2 : hint.title != nil ? 1 : 0
            }
            return priority($0) > priority($1)
        }
        return ordered.compactMap { signal in
            guard signal.high > viewport.visible.lowerBound, signal.low < viewport.visible.upperBound else { return nil }
            let x = (signal.frequency - viewport.visible.lowerBound) / viewport.span * size.width
            let width = max(7, (signal.high - signal.low) / viewport.span * size.width)
            let top = Double(detector.row - signal.endRow) / 100 * size.height
            let bottom = Double(detector.row - signal.startRow + 1) / 100 * size.height
            let rect = CGRect(x: x - width / 2, y: top, width: width, height: max(7, bottom - top))
                .intersection(CGRect(origin: .zero, size: size))
            guard !rect.isEmpty else { return nil }
            var mark = Self(signal: signal, rect: rect, hint: hints[signal.id])
            let labelWidth: CGFloat = 146
            if !signal.ended && rect.height >= 19 && size.width >= labelWidth + 2 {
                let left = min(max(1, rect.midX - labelWidth / 2), size.width - labelWidth - 1)
                let tall = mark.hint?.title != nil && rect.height >= 34
                let label = CGRect(x: left, y: rect.minY + 3, width: labelWidth, height: tall ? 31 : 16)
                if !occupied.contains(where: { $0.intersects(label) }) {
                    occupied.append(label.insetBy(dx: -3, dy: 0))
                    mark.label = label
                }
            }
            return mark
        }
    }
}

struct WaterfallMarkers: View {
    let marks: [WaterfallMark]
    var body: some View {
        Canvas { context, _ in
            for mark in marks.reversed() {
                let path = Path(roundedRect: mark.rect, cornerRadius: 3)
                let color: Color = mark.signal.ended ? .orange : mark.hint?.watched == true ? .yellow : mark.hint?.stations.isEmpty == false ? .cyan : .mint
                context.fill(path, with: .color(color.opacity(0.07)))
                context.stroke(path, with: .color(.black.opacity(0.7)), lineWidth: 3)
                context.stroke(path, with: .color(color), lineWidth: 1.4)
            }
            for mark in marks {
                guard let rect = mark.label else { continue }
                let signal = mark.signal
                let text = String(format: "%.4f MHz · +%.0f dB", signal.observedHz / 1e6, signal.margin)
                let label = context.resolve(Text(text).font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundColor(.mint))
                context.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(.black.opacity(0.86)))
                context.draw(label, at: CGPoint(x: rect.midX, y: rect.minY + 8))
                if let title = mark.hint?.title, rect.height > 20 {
                    let caption = title.count > 21 ? String(title.prefix(20)) + "…" : title
                    context.draw(Text(caption).font(.system(size: 10, weight: .medium)).foregroundColor(.white),
                                 at: CGPoint(x: rect.midX, y: rect.minY + 22))
                }
            }
        }
        .allowsHitTesting(false)
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct WaterfallDetectionControls: View {
    @Environment(\.receiverDeskLayout) private var layout
    @Binding var enabled: Bool
    @Binding var sensitivity: WaterfallDetector.Sensitivity
    @Binding var detector: WaterfallDetector
    var locked = false
    var inspect: (WaterfallSignal) -> Void
    @State private var showingList = false
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        HStack(spacing: 4) {
            Toggle(isOn: $enabled) {
                ViewThatFits(in: .horizontal) {
                    Label("Detect Signals", systemImage: "scope").fixedSize()
                    Image(systemName: "scope").accessibilityLabel("Detect Signals")
                }
            }.toggleStyle(.button)
                .help("Detect Signals · Find and mark transmissions in the live RF waterfall")
            if enabled || !detector.history.isEmpty {
                Button {
                    showingList.toggle()
                } label: {
                    Label("\(detector.active.count)", systemImage: "list.bullet").monospacedDigit()
                }
                .fixedSize()
                .help("Detections · Sensitivity, active signals and recent history")
                .accessibilityLabel("Detections, \(detector.active.count) active")
                .popover(isPresented: $showingList) {
                    VStack(spacing: 0) {
                        WaterfallDetectionList(enabled: enabled, sensitivity: $sensitivity, detector: $detector, locked: locked) { signal in
                            showingList = false
                            inspect(signal)
                        }
                        Divider()
                        Button("Signal Discovery & Spectrum Explorer…", systemImage: "scope") {
                            showingList = false
                            openWindow(id: "signal-discovery")
                        }.padding(10)
                    }.frame(width: 415).studioDetailCanvas(layout == .studio)
                }
            }
        }
    }
}

struct WaterfallDetectionList: View {
    @Environment(\.receiverDeskLayout) private var layout
    private var studio: Bool { layout == .studio }
    let enabled: Bool
    @Binding var sensitivity: WaterfallDetector.Sensitivity
    @Binding var detector: WaterfallDetector
    var locked = false
    var inspect: (WaterfallSignal) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                if studio {
                    StudioSectionHeader(title: "Signal detections", symbol: "waveform")
                } else { Text("Signal detections").font(.headline) }
                Spacer()
                if let floor = detector.floor {
                    Text(String(format: "Noise floor  %.0f dBFS", floor)).monospacedDigit()
                } else { Text(enabled ? "Waiting for live RF" : "Detection off") }
                SkywaveHelpButton(.waterfall, status: locked ? "Sensitivity is locked during the timed session." :
                    enabled ? "\(detector.active.count) active and \(detector.history.count) recent detections. Select a row to inspect it in Signal ID." :
                    "Detection is off. Turn on Detect Signals to look for new activity.", compact: true)
            }
            Picker("Sensitivity", selection: $sensitivity) {
                ForEach(WaterfallDetector.Sensitivity.allCases, id: \.self) { value in
                    Text(value.rawValue).tag(value)
                }
            }.pickerStyle(.segmented).disabled(locked)
            Text("Peaks at least \(Int(sensitivity.threshold)) dB above noise. Select an estimate to inspect it in Signal ID without tuning.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    Text("Live · \(detector.active.count)").font(.headline).foregroundStyle(studio ? StudioDeskColors.highlight : Color.mint)
                    ForEach(detector.active.sorted { $0.frequency < $1.frequency }) { entry($0) }
                    if detector.active.isEmpty { Text("No active signals").foregroundStyle(.secondary) }
                    Divider()
                    HStack {
                        Text("Recent · \(detector.history.count)").font(.headline).foregroundStyle(.orange)
                        Spacer()
                        Button("Clear history") { detector.clearHistory() }.disabled(detector.history.isEmpty)
                    }
                    ForEach(detector.history) { entry($0) }
                    if detector.history.isEmpty {
                        Text("The last 50 ended signals stay here until you switch receivers or close the desk.")
                            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(.trailing, 6)
            }
        }
        .padding(16).frame(width: 415, height: 398)
        .studioDetailCanvas(studio)
    }

    private func entry(_ signal: WaterfallSignal) -> some View {
        Button {
            inspect(signal)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(SignalReference.hz(signal.observedHz.rounded())).bold()
                        Text(signal.kind)
                        Spacer()
                        Text(signal.last, style: .time).foregroundStyle(.secondary)
                    }
                    let width = SignalReference.hz((signal.high - signal.low).rounded())
                    Text((signal.bins.count <= 2 ? "Unresolved" : "≈ " + width) +
                         String(format: "   %.0f dBFS   +%.0f dB   ", signal.level, signal.margin) +
                         (signal.duration == 0 ? "1 frame" : String(format: "%.1f s", signal.duration)))
                        .foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
            .font(.callout.monospacedDigit()).padding(7)
            .background(.quaternary.opacity(studio ? 0 : 0.55), in: RoundedRectangle(cornerRadius: 6))
            .studioToolPanel(studio, padding: 0)
        }.buttonStyle(.plain)
    }
}
