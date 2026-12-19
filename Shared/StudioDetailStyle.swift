import SwiftUI

// Mac windows and the phone app opt in at their presentation boundaries.
// Sheets, popovers and navigation destinations inherit the same choice.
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
        #elseif os(iOS)
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return self.padding(studio ? padding : 0)
            .background { if studio { shape.fill(PhoneStudio.surface) } }
            .overlay { if studio { shape.strokeBorder(PhoneStudio.border).allowsHitTesting(false) } }
        #else
        self
        #endif
    }

    func studioDetailCanvas(_ studio: Bool) -> some View {
        #if os(macOS)
        background { if studio { StudioDeskColors.workArea } }
        #elseif os(iOS)
        background { if studio { PhoneStudio.canvas.ignoresSafeArea() } }
        #else
        self
        #endif
    }

    func studioDetailList(_ studio: Bool) -> some View {
        #if os(macOS) || os(iOS)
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
        #elseif os(iOS)
        modifier(PhoneDetailPage(title: title, symbol: symbol, subtitle: subtitle, onDone: onDone))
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
        #elseif os(iOS)
        HStack(spacing: 10) {
            PhoneStudio.heading(title, symbol: symbol, subtitle: subtitle)
            if let onDone {
                Button("Done", action: onDone).font(.body.weight(.semibold))
                    .frame(minHeight: 44).fixedSize(horizontal: true, vertical: false)
            }
        }
        .padding(.horizontal).padding(.vertical, 8)
        .background(PhoneStudio.surface)
        .overlay(alignment: .bottom) { Divider() }
        #else
        EmptyView()
        #endif
    }
}

#if os(iOS)
/// Resolve colors inside each presentation, including a sheet that's already open.
enum PhoneStudio {
    private static func pair(_ light: Int, _ dark: Int) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }
    static let canvas = pair(0xeff4fa, 0x141a22)
    static let surface = pair(0xffffff, 0x242c37)
    static let accent = pair(0x005eb5, 0x82ccff)
    static let secondary = pair(0x4f6075, 0xb5c3d4)
    static let border = Color.primary.opacity(0.12)

    static func heading(_ title: String, symbol: String, subtitle: String = "") -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol).font(.headline).foregroundStyle(accent)
                .frame(width: 36, height: 36)
                .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).foregroundStyle(.primary).accessibilityAddTraits(.isHeader)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.caption.monospacedDigit()).foregroundStyle(secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct PhoneDetailPage: ViewModifier {
    @Environment(\.studioMapDetail) private var studio
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.dynamicTypeSize) private var type
    let title: String
    let symbol: String
    let subtitle: String
    let onDone: (() -> Void)?

    func body(content: Content) -> some View {
        content
            .studioDetailList(studio)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(studio ? .inline : .automatic)
            .safeAreaInset(edge: .top, spacing: 0) {
                // Leave the editor and its keyboard room in landscape and at large text sizes.
                if studio, height != .compact, !type.isAccessibilitySize, !subtitle.isEmpty {
                    Label(subtitle, systemImage: symbol)
                        .font(.footnote.weight(.medium)).foregroundStyle(PhoneStudio.accent)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal).padding(.vertical, 9)
                        .background(PhoneStudio.surface)
                        .overlay(alignment: .bottom) { Divider() }
                }
            }
            .toolbar {
                if studio, let onDone {
                    ToolbarItem(placement: .confirmationAction) { Button("Done", action: onDone) }
                }
            }
    }
}
#endif
