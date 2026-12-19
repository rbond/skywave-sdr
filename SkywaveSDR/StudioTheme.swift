import SwiftUI

/// Resolve locally in each Studio window so other utility windows keep their appearance.
enum StudioDeskColors {
    private static func pair(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255,
                           green: CGFloat(rgb >> 8 & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }
    static let text = pair(0x182637, 0xf1f6fa)
    static let rail = pair(0xe9f0fa, 0x202a38)
    static let workArea = pair(0xfafcfe, 0x181c22)
    static let surface = pair(0xffffff, 0x242b35)
    static let secondary = pair(0x536276, 0xb3bfd0)
    static let highlight = pair(0x005daf, 0x83cdff)
    static let accent = pair(0x006acc, 0x339bff)
    static let border = Color.primary.opacity(0.115)
    static let scope = Color(.sRGB, red: 0.042, green: 0.080, blue: 0.137)
}

enum StudioMetrics {
    static let radius: CGFloat = 12
    static let inspectorWidth: CGFloat = 276
    static let stripHeight: CGFloat = 58
    static let caption = Font.system(size: 11, weight: .semibold)
}

extension View {
    func studioPanel(padding: CGFloat = 12) -> some View {
        let shape = RoundedRectangle(cornerRadius: StudioMetrics.radius, style: .continuous)
        return self.padding(padding)
            .background(StudioDeskColors.surface, in: shape)
            .overlay(shape.strokeBorder(StudioDeskColors.border).allowsHitTesting(false))
    }
}

struct StudioIconButton: View {
    let title: String
    let symbol: String
    var active = false
    let action: () -> Void
    @State private var hovered = false

    init(_ title: String, _ symbol: String, active: Bool = false, action: @escaping () -> Void) {
        self.title = title; self.symbol = symbol; self.active = active; self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly).font(.system(size: 14, weight: .medium))
                .foregroundStyle(active ? StudioDeskColors.highlight : Color.primary)
                .frame(width: 28, height: 28)
                .background(active ? StudioDeskColors.accent.opacity(0.15) : Color.primary.opacity(hovered ? 0.08 : 0),
                            in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovered = $0 }.help(title)
    }
}

struct StudioSectionHeader: View {
    let title: String
    let symbol: String
    var body: some View {
        Label(title, systemImage: symbol).font(.headline)
            .symbolRenderingMode(.hierarchical)
    }
}

struct StudioStatus: View {
    let label: String
    let color: Color
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(label).lineLimit(1)
        }
        .font(.callout.weight(.medium)).accessibilityElement(children: .combine)
    }
}

struct StudioDockMenu: View {
    @AppStorage(StudioDock.preferenceKey) private var dock = StudioDock.automatic
    let below: Bool
    var body: some View {
        Menu {
            Picker("Position", selection: $dock) {
                ForEach(StudioDock.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }.pickerStyle(.inline)
        } label: {
            Label("Inspector position", systemImage: below ? "rectangle.bottomthird.inset.filled" : "rectangle.rightthird.inset.filled")
                .labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Inspector position. Narrow windows always dock below.")
    }
}
