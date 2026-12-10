import AppKit
import SwiftUI

/// The unmodified received image, with a contrasting backdrop for alpha-only areas.
struct HDWeatherImageView: View {
    let frame: HDWeatherFrame

    var body: some View {
        ZStack {
            Color(white: 0.16)
            if let image = NSImage(data: frame.data) {
                Image(nsImage: image).resizable().interpolation(.none).scaledToFit()
                    .background(HDWeatherTransparencyGrid())
                    .padding(12)
                    .accessibilityLabel(Self.description(of: frame))
            }
            if frame.isFullyTransparent {
                Text("Received image is fully transparent")
                    .font(.headline).padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    static func description(of frame: HDWeatherFrame) -> String {
        let size = "\(frame.pixelWidth) × \(frame.pixelHeight) pixels"
        if frame.isFullyTransparent { return "\(size) · fully transparent image. This does not establish conditions in the covered area." }
        guard frame.hasTransparency else { return "\(size) · opaque broadcast image" }
        let percent = frame.visiblePixelFraction * 100
        let coverage = percent < 1 ? "less than 1%" : String(format: "%.0f%%", percent)
        return "\(size) · transparent overlay · \(coverage) of pixels visible. Image Only uses a checkerboard for transparent areas."
    }
}

private struct HDWeatherTransparencyGrid: View {
    var body: some View {
        Canvas { context, size in
            let side: CGFloat = 12
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(white: 0.94)))
            for row in 0..<Int(ceil(size.height / side)) {
                for column in 0..<Int(ceil(size.width / side)) where (row + column).isMultiple(of: 2) {
                    context.fill(Path(CGRect(x: CGFloat(column) * side, y: CGFloat(row) * side, width: side, height: side)),
                                 with: .color(Color(white: 0.83)))
                }
            }
        }.accessibilityHidden(true)
    }
}
