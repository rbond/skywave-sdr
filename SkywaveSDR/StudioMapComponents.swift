import SwiftUI

// Keep a single view tree for both layouts. Replacing a map or its service
// controls can reset the camera, trigger discovery or end a live session.
private struct StudioMapWindow: ViewModifier {
    let studio: Bool
    @AppStorage(StudioAppearance.preferenceKey) private var appearance = StudioAppearance.system

    func body(content: Content) -> some View {
        content
            .environment(\.receiverDeskLayout, studio ? .studio : .classic)
            .environment(\.studioMapDetail, studio)
            .background(studio ? StudioDeskColors.workArea : Color.clear)
            .preferredColorScheme(studio ? appearance.scheme : nil)
    }
}

extension View {
    func studioMapWindow(_ studio: Bool) -> some View {
        modifier(StudioMapWindow(studio: studio))
    }

    func studioMapPanel(_ studio: Bool, padding: CGFloat = 10) -> some View {
        studioDetailPanel(studio, padding: padding)
    }

    func studioMapCanvas(_ studio: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: studio ? 10 : 0, style: .continuous)
        return self.clipShape(shape)
            .overlay { if studio { shape.strokeBorder(StudioDeskColors.border).allowsHitTesting(false) } }
    }

    func mapSelectionBackground(_ studio: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        return background {
            if studio {
                shape.fill(StudioDeskColors.accent.opacity(0.08))
                    .overlay { shape.strokeBorder(StudioDeskColors.accent.opacity(0.24)) }
            } else {
                shape.fill(.quaternary.opacity(0.25))
            }
        }
    }
}

struct MapSelectionTitle: View {
    let title: String
    let symbol: String
    @Environment(\.studioMapDetail) private var studio

    var body: some View {
        HStack(spacing: 6) {
            if studio {
                Image(systemName: symbol).foregroundStyle(StudioDeskColors.highlight)
                    .accessibilityHidden(true)
            }
            Text(title).font(.headline).textSelection(.enabled)
        }
    }
}

struct StudioMapTitle: View {
    let title: String
    let symbol: String
    let subtitle: String
    let status: String
    let active: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(StudioDeskColors.highlight)
                .frame(width: 36, height: 36)
                .background(StudioDeskColors.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 10) {
                    Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    StudioStatus(label: status, color: active ? .green : .secondary)
                }
                Text(subtitle).font(.callout.monospacedDigit()).foregroundStyle(StudioDeskColors.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct StudioMapMetric: View {
    let title: String
    let value: Int
    let symbol: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).foregroundStyle(StudioDeskColors.highlight).accessibilityHidden(true)
            Text(value.formatted()).monospacedDigit().fontWeight(.semibold)
            Text(title).foregroundStyle(StudioDeskColors.secondary)
        }
        .font(.callout).fixedSize()
        .accessibilityElement(children: .combine)
    }
}

struct StudioMapGuide<Content: View>: View {
    @State private var open = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        Button("Antenna guide", systemImage: "antenna.radiowaves.left.and.right") { open.toggle() }
            .buttonStyle(.plain).font(.callout.weight(.medium)).foregroundStyle(StudioDeskColors.highlight)
            .fixedSize()
            .popover(isPresented: $open) {
                VStack(alignment: .leading, spacing: 10) {
                    StudioSectionHeader(title: "Antenna and reception guide", symbol: "antenna.radiowaves.left.and.right")
                    content().font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                .padding(16).frame(width: 410)
                .studioDetailCanvas(true)
            }
    }
}

struct StudioMapListHeader: View {
    let title: String
    let count: Int
    let symbol: String

    var body: some View {
        HStack {
            StudioSectionHeader(title: title, symbol: symbol)
            Spacer()
            Text(count.formatted()).font(.callout.monospacedDigit().weight(.medium))
                .foregroundStyle(StudioDeskColors.highlight)
                .padding(.horizontal, 7).padding(.vertical, 2)
                .background(StudioDeskColors.accent.opacity(0.12), in: Capsule())
        }
        .accessibilityElement(children: .combine)
    }
}

// Longer registry and vessel records get their own scroll area without
// pushing the list of other stations off the bottom of a compact window.
struct StudioMapDetails<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        ViewThatFits(in: .vertical) {
            content().fixedSize(horizontal: false, vertical: true)
            ScrollView { content() }.frame(maxHeight: 290)
        }
    }
}
