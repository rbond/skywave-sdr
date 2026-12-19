import SwiftUI

/// Keep the native content subtree mounted across layout switches. Only the
/// label and the surface change so field focus and pending sheets survive.
struct StudioRadioSectionStyle: GroupBoxStyle {
    let studio: Bool

    func makeBody(configuration: Configuration) -> some View {
        GroupBox {
            configuration.content.frame(maxWidth: studio ? .infinity : nil, alignment: .leading)
        } label: {
            if studio {
                configuration.label.font(.headline).foregroundStyle(StudioDeskColors.highlight)
                    .accessibilityAddTraits(.isHeader)
            } else {
                configuration.label
            }
        }
        .groupBoxStyle(.automatic)
        .studioToolPanel(studio, padding: 0)
    }
}

/// Keep the packet connection controls and their sheets mounted as the inspector
/// changes sides. Classic uses the same two columns without Studio chrome.
struct KenwoodWorkspace<Content: View, Inspector: View>: View {
    @Environment(\.receiverDeskLayout) private var layout
    @AppStorage(StudioDock.preferenceKey) private var dock = StudioDock.automatic
    @AppStorage(StudioPreference.controls) private var expanded = true
    let title: String
    @ViewBuilder var content: () -> Content
    @ViewBuilder var inspector: (Bool) -> Inspector

    var body: some View {
        GeometryReader { proxy in
            let studio = layout == .studio
            let below = studio && dock.isBelow(width: proxy.size.width)
            let visible = !studio || expanded
            let height = min(208, max(114, proxy.size.height * 0.31))
            let stack = below
                ? AnyLayout(VStackLayout(spacing: visible ? 10 : 0))
                : AnyLayout(HStackLayout(alignment: .top, spacing: visible ? 12 : 0))
            stack {
                content().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                VStack(alignment: .leading, spacing: 0) {
                    if studio {
                        HStack {
                            StudioSectionHeader(title: title, symbol: "slider.horizontal.3")
                            Spacer()
                            StudioDockMenu(below: below)
                            StudioIconButton("Hide " + title, "xmark") {
                                expanded = false
                            }
                        }
                        .padding(.horizontal, 12).padding(.vertical, 5)
                        Divider()
                    }
                    ScrollView {
                        inspector(below).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    }
                }
                .frame(width: below ? nil : (studio ? StudioMetrics.inspectorWidth : 255),
                       height: below ? height : nil)
                .background {
                    if studio { Color.clear.studioPanel(padding: 0) }
                    else { RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.28)) }
                }
                .frame(width: visible ? nil : 0, height: visible ? nil : 0)
                .opacity(visible ? 1 : 0).allowsHitTesting(visible).accessibilityHidden(!visible)
            }
        }
    }
}

struct StudioKenwoodHeader<Connection: View>: View {
    @AppStorage(StudioPreference.controls) private var expanded = true
    let title: String
    let phase: String
    let connected: Bool
    var packets = false
    @ViewBuilder var connection: () -> Connection

    var body: some View {
        HStack(spacing: 10) {
            StudioSectionHeader(title: title, symbol: packets ? "antenna.radiowaves.left.and.right" : "waveform")
            StudioStatus(label: phase, color: connected ? .green : StudioDeskColors.secondary)
            Spacer(minLength: 4)
            connection()
            if !expanded {
                StudioIconButton(packets ? "Show Packet Controls" : "Show Signal Controls", "sidebar.right") {
                    expanded = true
                }
            }
        }
    }
}

struct StudioKenwoodAudioPlots: View {
    let audio: KenwoodDeskAudioState
    let output: KenwoodAudioOutput
    let trace: ReceiverSpectrumTrace
    let rows: [[Float]]
    let range: SpectrumLevelRange
    @Binding var expanded: Bool
    let compact: Bool

    var body: some View {
        let ready = audio.frames > 0
        let detect = output == .detect
        let limits = range.limits(noiseFloor: trace.noiseFloor, peak: trace.bins.max())
        VStack(spacing: compact ? 3 : 6) {
            HStack(spacing: 8) {
                Button { expanded.toggle() } label: {
                    Label(detect ? "Detect spectrum" : "Audio spectrum", systemImage: expanded ? "chevron.down" : "chevron.right")
                        .font(.headline)
                }
                .buttonStyle(.plain).accessibilityValue(expanded ? "Expanded" : "Collapsed")
                Spacer(minLength: 4)
                if ready {
                    Text(String(format: "%.1f dBFS", audio.level)).monospacedDigit().foregroundStyle(StudioDeskColors.highlight)
                }
                Text("USB \(output.label) · 48 kHz mono").foregroundStyle(StudioDeskColors.secondary)
            }.font(.callout)
            if expanded {
                SpectrumView(bins: ready ? trace.bins : [], levels: limits)
                    .frame(minHeight: 86, maxHeight: .infinity)
                    .accessibilityLabel(detect ? "Detect baseband spectrum" : "Audio spectrum, zero to 24 kilohertz")
                    .accessibilityValue(ready ? "Live" : "No current samples")
                HStack {
                    Text("0 Hz")
                    ForEach(1...4, id: \.self) { index in Spacer(); Text("\(index * 6) kHz") }
                }.font(.caption.monospacedDigit()).foregroundStyle(StudioDeskColors.secondary)
                WaterfallView(rows: ready ? rows : [])
                    .frame(minHeight: compact ? 24 : 38, maxHeight: .infinity)
                    .accessibilityLabel("Waterfall, newest samples at the top")
                    .accessibilityValue(ready ? "Live" : "No current samples")
                if !compact {
                    HStack {
                        Text(detect ? "Detect baseband waterfall" : "Audio waterfall")
                        Spacer()
                        Text("No RF I/Q")
                    }.font(.caption).foregroundStyle(StudioDeskColors.secondary)
                }
            }
        }
        .studioPanel(padding: compact ? 6 : 10)
    }
}
