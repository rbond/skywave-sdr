import SwiftUI

/// Navigation does not observe receiver samples, gain telemetry or live plot frames.
struct ReceiverSidebar: View, Equatable {
    var layout: ReceiverDeskLayout = .classic
    @Environment(\.openWindow) private var openWindow
    @State private var collapsedSidebarSections: Set<String> = []
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.layout == rhs.layout }

    var body: some View {
        switch layout {
        case .classic: classicSidebar
        case .studio: StudioSidebar()
        }
    }

    private var classicSidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(ReceiverAppCatalog.categories) { category in
                    sidebarSection(category.title) {
                        if category.id == ReceiverAppCatalog.categories.first?.id {
                            Label("Receiver Desk", systemImage: "waveform")
                                .font(.headline)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                                .background(Color.cyan.opacity(0.13), in: RoundedRectangle(cornerRadius: 7))
                                .foregroundStyle(.cyan)
                                .accessibilityAddTraits(.isSelected)
                                .padding(.bottom, 8)
                        }
                        ForEach(category.apps) { app in
                            Button { openWindow(id: app.id) } label: {
                                Label { Text(app.title) } icon: { ReceiverAppIcon(app: app) }
                                    .labelStyle(.titleAndIcon)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .help("Open \(app.title)")
                        }
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 192)
        .background(.regularMaterial)
    }

    private func sidebarSection<Content: View>(_ title: String,
                                               @ViewBuilder content: () -> Content) -> some View {
        let expanded = !collapsedSidebarSections.contains(title)
        return VStack(alignment: .leading, spacing: 4) {
            Button {
                collapsedSidebarSections.formSymmetricDifference([title])
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .frame(width: 10)
                        .accessibilityHidden(true)
                    Text(title).fontWeight(.semibold)
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityAddTraits(.isHeader)
            if expanded { content() }
        }
    }
}

struct ReceiverAppIcon: View {
    let app: ReceiverApp

    var body: some View {
        if app.icon == "satellite" {
            Image("SatelliteIcon").resizable().scaledToFit().frame(width: 16, height: 16)
        } else {
            Image(systemName: app.icon)
        }
    }
}
