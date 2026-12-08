import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Every map uses the original reported symbol. RF/Internet provenance belongs
/// to a separate badge and never changes the APRS table, symbol or overlay.
struct APRSStationMapIcon: View {
    var symbol: String? = nil
    var isWeather: Bool = false
    var isSelected: Bool

    private var reported: APRSSymbol? { symbol.flatMap { APRSSymbol(rawValue: $0) } }

    var body: some View {
        Group {
            if let reported {
                APRSSymbolImage(symbol: reported)
            } else {
                Image(systemName: "questionmark")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(.gray)
            }
        }
        .frame(width: 28, height: 28)
        .padding(3)
        // Standard APRS artwork includes black and transparent detail. A light
        // backplate keeps it legible in dark mode without recolouring the art.
        .background(Color.white, in: RoundedRectangle(cornerRadius: 7))
        .overlay {
            RoundedRectangle(cornerRadius: 7)
                .strokeBorder(isSelected ? Color.accentColor : Color.black.opacity(0.25), lineWidth: isSelected ? 2 : 1)
        }
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: 2).padding(-3)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(reported?.accessibilityDescription ?? "APRS symbol not recorded")
        .accessibilityAddTraits(isSelected ? [.isImage, .isSelected] : .isImage)
    }
}

private struct APRSSymbolImage: View {
    let symbol: APRSSymbol

    var body: some View {
        ZStack {
            if let image = APRSSymbolArtwork.image(table: symbol.table, index: symbol.spriteIndex) {
                Image(decorative: image, scale: 2).resizable().interpolation(.high).scaledToFit()
            } else {
                Image(systemName: "questionmark").foregroundStyle(.gray)
            }
            if let overlay = symbol.overlay, let byte = overlay.utf8.first,
               let image = APRSSymbolArtwork.image(sheet: 2, index: Int(byte) - 33) {
                Image(decorative: image, scale: 2).resizable().interpolation(.high).scaledToFit()
            }
        }
    }
}

@MainActor
private enum APRSSymbolArtwork {
    private static var sheets: [Int: CGImage] = [:]
    private static var crops: [String: CGImage] = [:]

    static func image(table: APRSSymbol.Table, index: Int) -> CGImage? {
        image(sheet: table == .primary ? 0 : 1, index: index)
    }

    static func image(sheet: Int, index: Int) -> CGImage? {
        guard (0...2).contains(sheet), (0..<94).contains(index) else { return nil }
        let key = "\(sheet):\(index)"
        if let cached = crops[key] { return cached }
        let source: CGImage
        if let cached = sheets[sheet] { source = cached }
        else {
            let name = ["APRSSymbolPrimary", "APRSSymbolAlternate", "APRSSymbolOverlays"][sheet]
            #if os(macOS)
            guard let image = NSImage(named: name),
                  let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
            #else
            guard let cgImage = UIImage(named: name)?.cgImage else { return nil }
            #endif
            source = cgImage; sheets[sheet] = source
        }
        guard source.width % 16 == 0, source.height % 6 == 0,
              source.width / 16 == source.height / 6 else { return nil }
        let size = source.width / 16
        let rect = CGRect(x: index % 16 * size, y: index / 16 * size, width: size, height: size)
        guard let result = source.cropping(to: rect) else { return nil }
        crops[key] = result
        return result
    }
}

struct APRSMapSymbolSummary: View {
    let symbol: String?

    var body: some View {
        if let reported = symbol.flatMap({ APRSSymbol(rawValue: $0) }) {
            HStack(spacing: 6) {
                Text(reported.name)
                Text(reported.rawValue).monospaced()
                if let overlay = reported.overlay { Text("Overlay \(overlay)") }
            }.font(.caption).foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
        } else {
            Text("APRS symbol not recorded").font(.caption).foregroundStyle(.secondary)
        }
    }
}
