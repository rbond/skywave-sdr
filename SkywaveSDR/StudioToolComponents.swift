import SwiftUI

/// Attach at the window boundary, outside sheets and lifecycle callbacks.
/// A layout change must never replace a running scan, observation or draft.
private struct StudioToolWindow: ViewModifier {
    @AppStorage(ReceiverDeskLayout.preferenceKey) private var layout = ReceiverDeskLayout.classic

    func body(content: Content) -> some View {
        content.studioMapWindow(layout == .studio)
    }
}

extension View {
    func studioToolWindow() -> some View {
        modifier(StudioToolWindow())
    }

    /// Match inset surfaces without affecting the padding or identity of
    /// existing scroll views, disclosure groups and charts.
    func studioInsetBackground(_ studio: Bool, opacity: Double, radius: CGFloat = 9) -> some View {
        background {
            if !studio { RoundedRectangle(cornerRadius: radius).fill(.quaternary.opacity(opacity)) }
        }
        .studioToolPanel(studio, padding: 0)
    }

    func studioToolPanel(_ studio: Bool, padding: CGFloat = 10) -> some View {
        studioDetailPanel(studio, padding: padding)
    }
}

struct StudioToolHeading: View {
    let title: String
    let symbol: String
    var subtitle = ""

    var body: some View {
        HStack(spacing: 10) {
            Group {
                if symbol == "satellite" {
                    Image("SatelliteIcon").resizable().scaledToFit().frame(width: 21, height: 21)
                } else {
                    Image(systemName: symbol).font(.system(size: 18, weight: .medium))
                }
            }
            .foregroundStyle(StudioDeskColors.highlight)
            .frame(width: 36, height: 36)
            .background(StudioDeskColors.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.callout.monospacedDigit())
                        .foregroundStyle(StudioDeskColors.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

struct StudioToolTabs<Item: Hashable>: View {
    let label: String
    @Binding var selection: Item
    let items: [Item]
    let title: (Item) -> String
    let symbol: (Item) -> String

    init(_ label: String, selection: Binding<Item>, items: [Item],
         title: @escaping (Item) -> String, symbol: @escaping (Item) -> String) {
        self.label = label
        _selection = selection
        self.items = items
        self.title = title
        self.symbol = symbol
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 3) {
                ForEach(items, id: \.self) { item in
                    let selected = selection == item
                    Button { selection = item } label: {
                        Label(title(item), systemImage: symbol(item))
                            .font(.callout.weight(.medium))
                            .fixedSize().padding(.horizontal, 8)
                            .frame(maxWidth: .infinity, minHeight: 28)
                            .foregroundStyle(selected ? StudioDeskColors.highlight : StudioDeskColors.text)
                            .background(selected ? StudioDeskColors.accent.opacity(0.17) : .clear,
                                        in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(3).background(StudioDeskColors.surface, in: RoundedRectangle(cornerRadius: 10))
            .accessibilityElement(children: .contain).accessibilityLabel(label)
            Picker(label, selection: $selection) {
                ForEach(items, id: \.self) { item in
                    Label(title(item), systemImage: symbol(item)).tag(item)
                }
            }.pickerStyle(.menu)
        }
    }
}

/// Presents the active receiver's progress without owning its timer.
struct StudioScanProgress: View {
    let running: Bool
    let progress: Double
    let status: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                StudioStatus(label: status, color: running ? .green : .secondary)
                    .help(status)
                Spacer()
                if running {
                    Text(progress, format: .percent.precision(.fractionLength(0)))
                        .font(.callout.monospacedDigit()).foregroundStyle(StudioDeskColors.highlight)
                }
            }
            ProgressView(value: progress).accessibilityLabel("Scan progress")
        }
    }
}
