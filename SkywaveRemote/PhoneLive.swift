import SwiftUI

private struct PhoneLiveKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var phoneLive: Bool {
        get { self[PhoneLiveKey.self] }
        set { self[PhoneLiveKey.self] = newValue }
    }
}

/// The dark receiver palette from Skywave Live. Native editors inherit the
/// window's appearance and keep their platform controls and focus behavior.
enum PhoneLive {
    private static func color(_ rgb: Int) -> Color {
        Color(red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    static let canvas = color(0x090e14)
    static let surface = color(0x101822)
    static let nav = color(0x0e151e)
    static let border = color(0x263341)
    static let accent = color(0x61dff5)
    static let mint = color(0x64eac1)
    static let amber = color(0xffba66)
    static let secondary = color(0x9eb1c7)
    static let text = color(0xeef4fb)
    static let selection = color(0x152c3d)

    static func icon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.body.weight(.medium))
            .foregroundStyle(accent).frame(width: 38, height: 38)
            .background(selection, in: RoundedRectangle(cornerRadius: 11))
            .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(accent.opacity(0.14)) }
            .accessibilityHidden(true)
    }

    static func title(_ title: String) -> some View {
        Text(title).font(.title2.bold()).foregroundStyle(text)
            .accessibilityAddTraits(.isHeader)
    }

    static func badge(_ title: String, active: Bool = true) -> some View {
        HStack(spacing: 6) {
            Circle().frame(width: 6, height: 6).accessibilityHidden(true)
            Text(title).font(.caption.weight(.semibold))
        }
        .foregroundStyle(active ? mint : secondary)
        .padding(.horizontal, 9).padding(.vertical, 5)
        .background(active ? color(0x10332e) : border, in: Capsule())
    }

    static var brand: some View {
        HStack(spacing: 7) {
            Canvas { context, size in
                var path = Path()
                for (x, length) in [(2, 0), (9, 6), (15, 14), (21, 9), (27, 13), (33, 6), (37, 0)] {
                    path.move(to: CGPoint(x: x, y: 18 - length))
                    path.addLine(to: CGPoint(x: length == 0 ? x + 3 : x, y: 18 + length))
                }
                context.scaleBy(x: size.width / 42, y: size.height / 36)
                context.stroke(path, with: .color(accent), style: StrokeStyle(lineWidth: 3.2, lineCap: .round))
            }
            .frame(width: 29, height: 25).accessibilityHidden(true)
            HStack(spacing: 4) {
                Text("Skywave").foregroundStyle(text)
                Text("Remote").foregroundStyle(accent)
            }.font(.headline.bold()).lineLimit(1).minimumScaleFactor(0.8)
        }.accessibilityElement(children: .combine)
    }
}

extension View {
    func livePanel(padding: CGFloat = 0) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PhoneLive.surface)
            .clipShape(shape)
            .overlay { shape.strokeBorder(PhoneLive.border).allowsHitTesting(false) }
    }
}

struct PhoneLiveHeader<MenuItems: View>: View {
    @ObservedObject var client: RemoteClient
    let connect: () -> Void
    @ViewBuilder let menu: () -> MenuItems
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        HStack(spacing: 8) {
            if type.isAccessibilitySize {
                Image(systemName: "waveform").foregroundStyle(PhoneLive.accent)
                    .accessibilityLabel("Skywave Remote")
            } else {
                PhoneLive.brand.layoutPriority(1)
            }
            Spacer(minLength: 0)
            Button(action: connect) {
                let status = client.connectedMacName ?? (client.connecting ? "Connecting" : "Mac offline")
                HStack(spacing: 5) {
                    Image(systemName: client.connected ? "desktopcomputer" : client.connecting ? "ellipsis" : "wifi.slash")
                    Text(status).lineLimit(1).truncationMode(.middle)
                }
                .font(.caption.weight(.semibold)).padding(7)
                .background(PhoneLive.selection, in: RoundedRectangle(cornerRadius: 8))
                .foregroundStyle(client.connected ? PhoneLive.accent : PhoneLive.amber)
                .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Mac connection")
            .accessibilityValue(client.connectionStatus)
            Menu {
                menu()
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3)
                    .foregroundStyle(PhoneLive.text).frame(width: 44, height: 44)
            }.buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("Menu and settings")
        }
        .padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 3)
        .background(PhoneLive.nav).overlay(alignment: .bottom) { PhoneLive.border.frame(height: 1) }
    }
}
