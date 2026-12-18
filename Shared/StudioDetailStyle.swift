import SwiftUI

// A map opts in at the presentation boundary. Shared phone views and the
// independent radio windows keep their original presentation by default.
private struct StudioMapDetailKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var studioMapDetail: Bool {
        get { self[StudioMapDetailKey.self] }
        set { self[StudioMapDetailKey.self] = newValue }
    }
}

extension View {
    func studioDetailPanel(_ studio: Bool, padding: CGFloat = 10) -> some View {
        #if os(macOS)
        let shape = RoundedRectangle(cornerRadius: StudioMetrics.radius, style: .continuous)
        return self.padding(studio ? padding : 0)
            .background { if studio { shape.fill(StudioDeskColors.surface) } }
            .overlay { if studio { shape.strokeBorder(StudioDeskColors.border).allowsHitTesting(false) } }
        #else
        self
        #endif
    }

    func studioDetailCanvas(_ studio: Bool) -> some View {
        #if os(macOS)
        background { if studio { StudioDeskColors.workArea } }
        #else
        self
        #endif
    }

    func studioDetailList(_ studio: Bool) -> some View {
        #if os(macOS)
        scrollContentBackground(studio ? .hidden : .automatic)
            .studioDetailCanvas(studio)
        #else
        self
        #endif
    }

    // Keep native Save, Cancel and export toolbars for editors and reviews.
    // Adding a sibling header leaves current fields, focus and reviews mounted.
    func studioDetailPage(_ title: String, symbol: String, subtitle: String,
                          onDone: (() -> Void)? = nil) -> some View {
        #if os(macOS)
        modifier(StudioDetailPage(title: title, symbol: symbol, subtitle: subtitle, onDone: onDone))
        #else
        navigationTitle(title)
        #endif
    }
}

#if os(macOS)
private struct StudioDetailPage: ViewModifier {
    @Environment(\.studioMapDetail) private var studio
    let title: String
    let symbol: String
    let subtitle: String
    let onDone: (() -> Void)?

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            if studio { StudioDetailHeader(title: title, symbol: symbol, subtitle: subtitle, onDone: onDone) }
            content.studioDetailList(studio)
        }
        .navigationTitle(studio ? "" : title)
    }
}
#endif

struct StudioDetailHeader: View {
    let title: String
    let symbol: String
    let subtitle: String
    var onDone: (() -> Void)? = nil

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HStack(spacing: 11) {
                Image(systemName: symbol)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(StudioDeskColors.highlight)
                    .frame(width: 36, height: 36)
                    .background(StudioDeskColors.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    if !subtitle.isEmpty {
                        Text(subtitle).font(.callout.monospacedDigit())
                            .foregroundStyle(StudioDeskColors.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                if let onDone {
                    Button("Done", action: onDone)
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(.borderedProminent)
                        .onExitCommand(perform: onDone)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            Divider()
        }
        .background(StudioDeskColors.workArea)
        #else
        EmptyView()
        #endif
    }
}
