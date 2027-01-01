import SwiftUI

struct PlaybackEqualizerButton: View {
    @ObservedObject var equalizer: PlaybackEqualizer
    var sampleRate: Double = 48_000
    @State private var showing = false

    private var summary: String {
        equalizer.settings.enabled ? equalizer.settings.preset?.rawValue ?? "Custom" : "Bypassed"
    }

    var body: some View {
        #if os(macOS)
        Button { showing.toggle() } label: {
            Text("EQ").font(.callout.weight(.semibold))
                .foregroundStyle(equalizer.settings.enabled ? Color.accentColor : .primary)
        }
        .buttonStyle(.bordered)
        .fixedSize()
        .accessibilityLabel("Playback equalizer")
        .accessibilityValue(summary)
        .help("Playback equalizer · \(summary)")
        .popover(isPresented: $showing) {
            PlaybackEqualizerPanel(equalizer: equalizer, sampleRate: sampleRate)
                .controlSize(.regular)
                .padding(18).frame(width: 370)
        }
        #elseif os(iOS)
        Button { showing = true } label: {
            HStack {
                Label("Equalizer", systemImage: "slider.vertical.3")
                Spacer()
                Text(summary).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
            }
        }
        .sheet(isPresented: $showing) {
            NavigationStack {
                let panel = PlaybackEqualizerPanel(equalizer: equalizer, sampleRate: sampleRate)
                    .padding(20).frame(maxWidth: 480)
                ViewThatFits(in: .vertical) {
                    panel
                    ScrollView { panel }
                }
                .navigationTitle("Equalizer")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showing = false }
                    }
                }
            }
            .presentationDetents([.height(490), .large])
            .presentationContentInteraction(.scrolls)
            .presentationDragIndicator(.visible)
        }
        #endif
    }
}

struct PlaybackEqualizerPanel: View {
    @ObservedObject var equalizer: PlaybackEqualizer
    let sampleRate: Double
    var phoneReceiver: String? = nil
    var accent: Color = .accentColor
    private let labels = ["100 Hz", "350 Hz", "1 kHz", "2.5 kHz", "8 kHz"]

    var body: some View {
        let settings = equalizer.settings
        let trim = settings.trim(sampleRate: sampleRate)
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                #if os(macOS)
                Label("Equalizer", systemImage: "slider.vertical.3").font(.title3.bold())
                #else
                if let phoneReceiver {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("iPhone playback").font(.subheadline.weight(.semibold))
                        Text(phoneReceiver).font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    Text("iPhone playback only").font(.subheadline).foregroundStyle(.secondary)
                }
                #endif
                Spacer()
                Toggle(isOn: Binding(get: { equalizer.settings.enabled }, set: equalizer.setEnabled)) {
                    if phoneReceiver == nil { Text(settings.enabled ? "On" : "Bypassed") }
                }
                .toggleStyle(.switch)
                .accessibilityLabel("Enable equalizer")
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { presets }
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())]) { presets }
            }
            HStack(spacing: 0) {
                ForEach(labels.indices, id: \.self) { index in
                    let available = PlaybackEqualizerSettings.frequencies[index] < sampleRate / 2
                    EqualizerBand(label: labels[index], gain: settings.gains[index],
                                  enabled: settings.enabled, available: available, accent: accent) { gain in
                        equalizer.setGain(gain, at: index)
                    }
                }
            }
            .padding(.vertical, 12)
            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
            HStack {
                #if os(macOS)
                Text("Mac playback only")
                #else
                Text("±12 dB per band")
                #endif
                Spacer()
                if trim > 0 {
                    Text("Auto trim −\(trim) dB").monospacedDigit()
                }
            }
            .font(.caption).foregroundStyle(.secondary)
            if sampleRate <= 16_000 {
                Text("8 kHz is unavailable with this audio source.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var presets: some View {
        ForEach(PlaybackEqualizerPreset.allCases, id: \.self) { preset in
            let selected = equalizer.settings.preset == preset
            Button { equalizer.apply(preset) } label: {
                Text(preset.rawValue).font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(selected ? accent : .primary)
                    .padding(.horizontal, 7).padding(.vertical, 7)
                    .frame(maxWidth: .infinity)
                    .background(selected ? accent.opacity(0.15) : Color.primary.opacity(0.06),
                                in: RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}

private struct EqualizerBand: View {
    let label: String
    let gain: Int
    let enabled: Bool
    let available: Bool
    let accent: Color
    let change: (Int) -> Void

    private var value: String { gain > 0 ? "+\(gain) dB" : "\(gain) dB" }
    private var tint: Color { enabled ? accent : .secondary }

    var body: some View {
        VStack(spacing: 6) {
            Text(available ? value : "—").fontWeight(.semibold).monospacedDigit()
                .foregroundStyle(enabled && gain != 0 ? tint : Color.secondary)
            GeometryReader { proxy in
                let center = proxy.size.height / 2
                let step = (center - 12) / 12
                let shift = -CGFloat(gain) * step
                ZStack {
                    ForEach(-2...2, id: \.self) { mark in
                        Rectangle().fill(.primary.opacity(mark == 0 ? 0.22 : 0.09))
                            .frame(height: 1).offset(y: CGFloat(mark * 6) * step)
                    }
                    Capsule().fill(.primary.opacity(0.13)).frame(width: 5, height: step * 24)
                    if available {
                        Capsule().fill(tint).frame(width: 5, height: abs(shift)).offset(y: shift / 2)
                        Circle().fill(.background)
                            .overlay(Circle().strokeBorder(tint, lineWidth: 2.5))
                            .frame(width: 19, height: 19)
                            .shadow(color: .black.opacity(0.16), radius: 1.5, y: 1)
                            .offset(y: shift)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                    guard available else { return }
                    let db = min(12, max(-12, Int(((center - drag.location.y) / step).rounded())))
                    if db != gain || !enabled { change(db) }
                })
                #if os(macOS)
                .focusable()
                .onMoveCommand { direction in
                    switch direction {
                    case .up, .right: change(gain + 1)
                    case .down, .left: change(gain - 1)
                    default: break
                    }
                }
                #endif
            }
            .frame(height: 168)
            Text(label).fontWeight(.medium)
        }
        .font(.caption).lineLimit(1).minimumScaleFactor(0.7)
        .disabled(!available).opacity(available ? 1 : 0.45)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(available ? value : "Unavailable")
        .accessibilityAdjustableAction { direction in
            if available { change(gain + (direction == .increment ? 1 : -1)) }
        }
    }
}
