import SwiftUI

/// Visible even before the remote reaches it. The chevron distinguishes
/// controls that open another screen from immediate actions.
struct TVChoiceButton: View {
    let title: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 13) {
                Image(systemName: icon)
                Text(title).frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.down").font(.system(size: 20, weight: .bold))
            }
        }
        .buttonStyle(TVButtonStyle(choice: true))
        .accessibilityLabel(title)
        .accessibilityHint("Opens choices")
    }
}

struct TVChoice: Identifiable {
    let id: String
    let title: String
    var detail = ""
    var enabled = true
}

/// Don't rely on inherited sheet materials or platform list row colors.
/// Use the same safe margins as the dashboard, including on an HD set.
struct TVPanel<Content: View>: View {
    let title: String
    let close: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 25) {
            HStack(spacing: 32) {
                Text(title).font(.system(size: 48, weight: .bold)).lineLimit(1).minimumScaleFactor(0.75)
                Spacer()
                Button(action: close) { Label("Done", systemImage: "xmark") }
                    .buttonStyle(TVButtonStyle())
            }
            Divider().overlay(Color.white.opacity(0.25))
            content()
        }
        .font(.system(size: 27))
        .foregroundStyle(.white)
        .frame(maxWidth: 1450, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, 96).padding(.vertical, 70)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(TVBackground()).ignoresSafeArea()
        .preferredColorScheme(.dark)
        .onExitCommand(perform: close)
    }
}

/// Every option on a page is laid out eagerly. This keeps the focused row
/// visible on TV and avoids creating thousands of satellite buttons at once.
struct TVChoicePage {
    let count: Int
    let size: Int
    let index: Int
    var last: Int { max(0, count - 1) / size }
    var range: Range<Int> { index * size ..< min(count, (index + 1) * size) }

    init(count: Int, size: Int, requested: Int) {
        self.count = count
        self.size = size
        index = min(max(0, requested), max(0, count - 1) / size)
    }
}

struct TVChoiceList<Content: View>: View {
    let count: Int
    var size = 5
    var startAt = 0
    @ViewBuilder let content: (Range<Int>) -> Content
    @State private var requested: Int?

    var body: some View {
        let page = TVChoicePage(count: count, size: size, requested: requested ?? startAt / size)
        VStack(alignment: .leading, spacing: 15) {
            VStack(alignment: .leading, spacing: 14) { content(page.range) }
                .focusSection()
                .onMoveCommand { direction in
                    if direction == .left && page.index > 0 { requested = page.index - 1 }
                    if direction == .right && page.index < page.last { requested = page.index + 1 }
                }
            if page.last > 0 {
                HStack(spacing: 25) {
                    Button { requested = page.index - 1 } label: {
                        Label("Previous", systemImage: "chevron.left")
                    }.disabled(page.index == 0)
                    Spacer()
                    Text("Page \(page.index + 1) of \(page.last + 1)")
                        .monospacedDigit().foregroundStyle(Color.tvSky)
                    Spacer()
                    Button { requested = page.index + 1 } label: {
                        HStack { Text("Next"); Image(systemName: "chevron.right") }
                    }.disabled(page.index == page.last)
                }.buttonStyle(TVButtonStyle()).focusSection()
            }
        }.padding(9)
    }
}

struct TVChoiceRow: View {
    let title: String
    var detail = ""
    var selected = false
    var enabled = true
    let action: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: action) {
            HStack(spacing: 20) {
                Image(systemName: selected ? "checkmark.circle.fill" : enabled ? "circle" : "lock.fill")
                    .frame(width: 38)
                Text(title).font(.system(size: 30, weight: .semibold)).lineLimit(2)
                Spacer(minLength: 16)
                if !detail.isEmpty {
                    Text(detail).font(.system(size: 25)).lineLimit(2)
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 760, alignment: .trailing)
                }
            }
            .minimumScaleFactor(0.84)
            .padding(.horizontal, 28).frame(height: 90)
        }
        .buttonStyle(RowStyle(selected: selected, enabled: enabled, focused: focused))
        .focused($focused)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .disabled(!enabled)
    }

    private struct RowStyle: ButtonStyle {
        let selected: Bool
        let enabled: Bool
        let focused: Bool

        func makeBody(configuration: Configuration) -> some View {
            let shape = RoundedRectangle(cornerRadius: 19, style: .continuous)
            configuration.label
                .foregroundStyle(focused ? Color.tvInk : selected ? Color.tvMint : .white)
                .background(focused ? Color.white : selected ? Color.tvMint.opacity(0.15) : Color.tvPanel, in: shape)
                .overlay(shape.stroke(focused ? .white : selected ? Color.tvMint : .white.opacity(0.19), lineWidth: 2))
                .opacity(!enabled ? 0.7 : configuration.isPressed ? 0.84 : 1)
        }
    }
}

struct TVPickerScreen: View {
    let title: String
    let options: [TVChoice]
    let selectedID: String?
    var note = ""
    let choose: (String) -> Void
    let close: () -> Void
    @Namespace private var choices

    var body: some View {
        let preferred = options.first { $0.enabled && $0.id == selectedID } ?? options.first { $0.enabled }
        TVPanel(title: title, close: close) {
            if !note.isEmpty { Text(note).foregroundStyle(Color.tvSky) }
            if options.isEmpty {
                Text("No choices available. Check the connected devices on your Mac.")
            } else {
                TVChoiceList(count: options.count, startAt: options.firstIndex { $0.id == selectedID } ?? 0) { range in
                    ForEach(options[range]) { option in
                        TVChoiceRow(title: option.title, detail: option.detail,
                                    selected: option.id == selectedID, enabled: option.enabled) {
                            choose(option.id)
                        }
                        .prefersDefaultFocus(option.id == preferred?.id, in: choices)
                    }
                }
            }
        }
        .focusScope(choices)
    }
}

/// Listening has a separate receiver from the digital decoder. APRS data
/// and pass calculations continue to use their own sources.
struct TVListeningPicker: View {
    @ObservedObject var client: TVClient
    var compact = false
    @State private var presented = false

    var body: some View {
        TVChoiceButton(title: compact ? "Audio SDR" : "SDR / Receiver", icon: compact ? "speaker.wave.2" : "antenna.radiowaves.left.and.right") {
            presented = true
        }
        .frame(width: compact ? 224 : 276)
        .fullScreenCover(isPresented: $presented) {
            TVPickerScreen(title: "Listening receiver", options: (client.radio?.receivers ?? []).map {
                TVChoice(id: $0.id, title: $0.name, detail: $0.detail, enabled: $0.available)
            }, selectedID: client.radio?.selectedReceiverID,
            note: compact ? "Choose the receiver for TV audio and Live Spectrum. Press Play/Pause to listen. This leaves APRS and satellite tracking unchanged." :
                "Choose an SDR for the spectrum and TV audio. Switching receivers mutes the TV until you select Listen.",
            choose: { id in
                client.selectReceiver(id)
                presented = false
            }, close: { presented = false })
        }
    }
}
