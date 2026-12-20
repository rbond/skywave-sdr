import SwiftUI

/// Retain the watch color at every zoom level and while selected. Size
/// distinguishes the selected plane independently of the red watch ring.
struct FlightAlertMarker: View {
    let title: String
    let trackDegrees: Double?
    let diameter: CGFloat

    var body: some View {
        Image(systemName: "airplane")
            .font(.system(size: diameter * 0.54, weight: .bold))
            .rotationEffect(.degrees((trackDegrees ?? 90) - 90))
            .foregroundStyle(.red)
            .frame(width: diameter, height: diameter)
            .background(.white, in: Circle())
            .overlay(Circle().stroke(.red, lineWidth: diameter * 0.075))
            .shadow(radius: 3)
            .accessibilityLabel("Watched flight \(title)")
    }
}
