import SwiftUI

enum SatelliteColors {
    static func accent(_ studio: Bool) -> Color {
        #if os(macOS)
        if studio { return StudioDeskColors.highlight }
        #elseif os(iOS)
        if studio { return PhoneStudio.accent }
        #endif
        return .cyan
    }
}

extension SatelliteIllumination {
    var color: Color {
        switch self { case .sunlit: .yellow; case .penumbra: .orange; case .eclipsed: .purple }
    }
    var symbol: String {
        switch self { case .sunlit: "sun.max.fill"; case .penumbra: "sun.haze.fill"; case .eclipsed: "moon.fill" }
    }
}

struct SatelliteVisibilityIndicator: View {
    let visibility: SatelliteVisibility
    let minimumElevation: Double
    @Environment(\.studioMapDetail) private var studio

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("Sunlight: \(visibility.illumination.rawValue)", systemImage: visibility.illumination.symbol)
                .font(.headline).foregroundStyle(studio ? Color.primary : visibility.illumination.color, visibility.illumination.color)
            Label(visibility.aboveHorizon ? "Above your horizon" : "Below your horizon",
                  systemImage: visibility.aboveHorizon ? "arrow.up.right" : "arrow.down.right")
            // Pass-boundary refinement is accurate to 0.1 seconds; avoid a false
            // below-cutoff warning for a few thousandths of a degree at acquisition.
            if visibility.aboveHorizon && visibility.elevation + 0.01 < minimumElevation {
                Text("Below your \(Int(minimumElevation))° pass cutoff").font(.caption).foregroundStyle(.secondary)
            }
            Label("Visual spotting: \(visibility.visualDescription)", systemImage: "eye")
            Text("Sun elevation at your location: \(visibility.sunElevation.formatted(.number.precision(.fractionLength(1))))°")
                .font(.caption).foregroundStyle(.secondary)
            Text("Approximate geometric prediction. Brightness, clouds and obstructions are not modeled; sunlight does not establish whether a radio transmitter is operating.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(visibility.illumination.color.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .studioDetailPanel(studio, padding: 0)
    }
}
