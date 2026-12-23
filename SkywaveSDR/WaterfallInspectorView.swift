import SwiftUI

struct WaterfallInspectorButton: View {
    let entry: SignalDiscovery
    let rows: [[Float]]
    var detail: TrainingDetail?
    @State private var failed = false

    var body: some View {
        Button("Inspect waterfall", systemImage: "viewfinder") {
            guard let capture = WaterfallInspection(entry: entry, rows: rows, detail: detail) else {
                failed = true
                return
            }
            WaterfallInspectorWindow.open(capture)
        }
        .controlSize(.small)
        .disabled(rows.isEmpty || WaterfallInspection.axis(for: entry, width: rows.first?.count ?? 0) == nil)
        .help("Open this saved waterfall in a separate window to zoom and measure peaks.")
        .alert("Unable to inspect this waterfall", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The saved rows or their frequency scale are incomplete.")
        }
    }
}

/// A document-like window can be opened from any review sheet. Keep the
/// capture in memory only while its window is open, never in restoration data.
@MainActor final class WaterfallInspectorWindow: NSWindowController, NSWindowDelegate {
    private static var windows = [UUID: WaterfallInspectorWindow]()

    @discardableResult static func open(_ capture: WaterfallInspection) -> NSWindow? {
        let entry = capture.entry
        if let existing = windows[entry.id], let window = existing.window {
            window.makeKeyAndOrderFront(nil)
            return window
        }
        let content = WaterfallInspectorView(capture: capture).studioToolWindow()
        let host = NSHostingController(rootView: content)
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isRestorable = false
        window.title = "Waterfall Inspector — " + (capture.isAudio ? entry.title : SignalReference.hz(entry.frequency))
        window.contentMinSize = NSSize(width: 760, height: 560)
        let screen = NSApp.keyWindow?.screen ?? NSScreen.main
        let available = screen?.visibleFrame.size ?? NSSize(width: 1020, height: 760)
        window.setContentSize(NSSize(width: min(1020, available.width), height: min(730, available.height - 36)))
        window.center()
        if let previous = windows.values.first?.window {
            window.cascadeTopLeft(from: NSPoint(x: previous.frame.minX + 22, y: previous.frame.maxY - 22))
        }
        let controller = WaterfallInspectorWindow(window: window)
        windows[entry.id] = controller
        window.delegate = controller
        window.makeKeyAndOrderFront(nil)
        return window
    }

    func windowWillClose(_ notification: Notification) {
        Self.windows = Self.windows.filter { $0.value !== self }
    }
}

struct InspectorPlotState {
    var viewport = InspectionViewport()
    var markers = InspectionMarkers()
}

struct WaterfallInspectorView: View {
    @Environment(\.receiverDeskLayout) private var layout
    let capture: WaterfallInspection
    @State private var fine = false
    @State private var showBand = true
    @State private var snapToPeak = true
    @State private var waterfall = InspectorPlotState()
    @State private var spectrum = InspectorPlotState(viewport: InspectionViewport(horizontalOnly: true))
    @State private var cursor: WaterfallInspection.Reading?
    private var active: Binding<InspectorPlotState> { fine ? $spectrum : $waterfall }
    private var view: InspectionViewport { active.wrappedValue.viewport }
    private var marks: InspectionMarkers { active.wrappedValue.markers }
    private var axis: WaterfallInspection.Axis { fine ? capture.fine ?? capture.waterfall : capture.waterfall }
    private var studio: Bool { layout == .studio }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            heading
            Divider()
            controls
            VStack(spacing: 0) {
                readout
                WaterfallInspectionPlot(capture: capture, fine: fine, showBand: showBand, snapToPeak: snapToPeak,
                                        state: active, cursor: $cursor)
                    .id(fine)
            }
            .background(StudioDeskColors.scope, in: RoundedRectangle(cornerRadius: 10))
            .foregroundStyle(.white)
            measurements
            HStack(spacing: 8) {
                Image(systemName: "hand.draw")
                Text("Click two points to measure. Pinch to zoom and drag to pan.")
                Spacer()
                if fine {
                    Text("Separate FFT · 128 ms · dBFS")
                } else if capture.ages == nil {
                    Text("Row timing unavailable · Newest at top")
                } else {
                    Text("Age from newest row · Newest at top")
                }
            }.font(.callout).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(minWidth: 760, minHeight: 560)
        .onChange(of: fine) { cursor = nil }
    }

    private var heading: some View {
        let entry = capture.entry
        let title = capture.isAudio ? entry.title : SignalReference.hz(entry.frequency)
        return HStack(spacing: 12) {
            Image(systemName: "waveform").font(.title2)
                .foregroundStyle(StudioDeskColors.highlight).frame(width: 38, height: 38)
                .background(StudioDeskColors.accent.opacity(0.13), in: RoundedRectangle(cornerRadius: 9))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.title2.bold()).lineLimit(1).truncationMode(.middle)
                Text([entry.monitorPlanName, entry.receiver].compactMap { $0 }.filter { !$0.isEmpty }
                    .joined(separator: "  ·  ")).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                Text(SignalDiscovery.utc(entry.date)).font(.callout.weight(.medium))
                Text(summary).font(.callout).foregroundStyle(.secondary)
            }.fixedSize().monospacedDigit()
        }
    }

    private var summary: String {
        let m = capture.entry.measurements
        var facts = [String]()
        if m.seconds > 0 { facts.append(String(format: "%.2f s observed", m.seconds)) }
        if let width = m.width { facts.append(SignalReference.hz(width) + " wide") }
        if let margin = m.margin { facts.append(String(format: "%.1f dB above noise", margin)) }
        return facts.joined(separator: "  ·  ")
    }

    private var controls: some View {
        HStack(spacing: 12) {
            if capture.fine != nil {
                Picker("View", selection: $fine) {
                    Text("Waterfall").tag(false)
                    Text("Fine spectrum").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                if fine {
                    Toggle("Snap to peak", isOn: $snapToPeak)
                        .help("Prefer the strongest nearby peak within five screen points. Turn off to select any bin.")
                } else {
                    Toggle("Fine span", isOn: $showBand)
                        .help("Show the frequencies covered by the separate fine spectrum snapshot.")
                }
            } else {
                Label(capture.isAudio ? "Audio waterfall" : "Waterfall", systemImage: "water.waves")
                    .font(.headline)
            }
            Spacer()
            HStack(spacing: 8) {
                Button("Zoom out", systemImage: "minus.magnifyingglass") { zoom(to: view.zoom / 2) }
                    .labelStyle(.iconOnly).disabled(view.zoom <= 1).help("Zoom out")
                    .keyboardShortcut("-", modifiers: .command)
                Slider(value: Binding(get: { log2(view.zoom) }, set: { zoom(to: pow(2, $0)) }), in: 0...4)
                    .frame(width: 100).accessibilityLabel("Zoom").accessibilityValue(zoomText)
                Button("Zoom in", systemImage: "plus.magnifyingglass") { zoom(to: view.zoom * 2) }
                    .labelStyle(.iconOnly).disabled(view.zoom >= 16).help("Zoom in")
                    .keyboardShortcut("=", modifiers: .command)
                Text(zoomText).font(.callout.monospacedDigit()).frame(width: 45)
                Button("Fit") { zoom(to: 1) }.disabled(view.zoom <= 1)
                    .keyboardShortcut("0", modifiers: .command)
                    .help("Fit the whole capture without clearing markers.")
            }
        }.controlSize(.small)
    }

    private var zoomText: String { String(format: "%.1f×", view.zoom) }

    private func zoom(to value: Double) {
        let point = (marks.b ?? marks.a).map { view.visiblePoint($0.location) }
        if let point, CGRect(x: 0, y: 0, width: 1, height: 1).contains(point) {
            active.wrappedValue.viewport.scale(value, anchor: point)
        } else {
            active.wrappedValue.viewport.scale(value)
        }
        cursor = nil
    }

    private var readout: some View {
        HStack(spacing: 8) {
            Image(systemName: "scope").foregroundStyle(.cyan)
            if let cursor {
                Text(frequency(cursor)).fontWeight(.semibold)
                Text(value(cursor)).foregroundStyle(.white.opacity(0.84))
            } else {
                Text(fine ? "Move over the trace to inspect a peak" : "Move over the waterfall to inspect a cell")
                    .foregroundStyle(.white.opacity(0.8))
            }
            Spacer()
            if !fine && showBand, let span = capture.coverage {
                let visible = view.origin.x...(view.origin.x + 1 / view.zoom)
                Label(visible.overlaps(span) ? "Fine span" : "Fine span off screen",
                      systemImage: "arrow.left.and.right").foregroundStyle(.yellow)
            }
            Text(String(format: "%.2f Hz/%@", axis.step, fine ? "bin" : "column"))
                .foregroundStyle(.white.opacity(0.72))
        }
        .font(.callout.monospacedDigit()).lineLimit(1)
        .padding(.horizontal, 14).frame(height: 38)
    }

    private func frequency(_ mark: WaterfallInspection.Reading) -> String {
        if capture.isAudio { return String(format: "%.1f Hz", mark.hz) }
        return String(format: "%.6f MHz", mark.hz / 1e6)
    }

    private func value(_ mark: WaterfallInspection.Reading) -> String {
        guard let row = mark.row else { return String(format: "%.1f dBFS", mark.level) }
        let age = mark.age.map { String(format: "Age %.3f s", $0) } ?? "Row \(row)"
        return age + String(format: "  ·  %.1f dB", mark.level)
    }

    private var measurements: some View {
        HStack(spacing: 14) {
            marker("A", marks.a, hint: "Click the first point")
            Divider().frame(height: 42)
            marker("B", marks.b, hint: "Click the second point")
            Divider().frame(height: 42)
            VStack(alignment: .leading, spacing: 4) {
                Text("Spacing").font(.callout.weight(.semibold)).foregroundStyle(.secondary)
                Text(marks.difference ?? "—").lineLimit(1).minimumScaleFactor(0.8)
                    .font(.callout.monospacedDigit()).textSelection(.enabled)
            }.frame(minWidth: 206, maxWidth: .infinity, alignment: .leading)
            .help("Absolute frequency and time separation, followed by the level change from A to B.")
            Button("Clear") { active.wrappedValue.markers = InspectionMarkers() }
                .disabled(marks.a == nil).help("Clear both markers in this view.")
        }
        .padding(12)
        .background(studio ? StudioDeskColors.surface : Color(nsColor: .controlBackgroundColor),
                    in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(StudioDeskColors.border))
    }

    private func marker(_ name: String, _ mark: WaterfallInspection.Reading?, hint: String) -> some View {
        HStack(spacing: 8) {
            Text(name).bold().frame(width: 23, height: 23)
                .background(StudioDeskColors.accent.opacity(0.14), in: Circle())
                .foregroundStyle(StudioDeskColors.highlight)
            if let mark {
                VStack(alignment: .leading, spacing: 4) {
                    Text(frequency(mark)).fontWeight(.medium)
                    Text(value(mark)).foregroundStyle(.secondary)
                }.font(.callout.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.8)
            } else {
                Text(hint).font(.callout).foregroundStyle(.secondary)
            }
        }.frame(minWidth: 152, maxWidth: .infinity, alignment: .leading)
    }
}
