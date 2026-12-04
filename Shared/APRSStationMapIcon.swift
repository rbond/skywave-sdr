import SwiftUI

/// One station badge for every APRS radio/input on Mac and iPhone. Size the
/// symbol independently of MapKit so its radio waves stay inside the circle.
struct APRSStationMapIcon: View {
    var isWeather: Bool
    var isSelected: Bool

    var body: some View {
        Image(systemName: isWeather ? "cloud.sun.fill" : "antenna.radiowaves.left.and.right")
            .resizable()
            .scaledToFit()
            .frame(width: 18, height: 18)
            .foregroundStyle(.white)
            .frame(width: 32, height: 32)
            .background(isWeather ? Color.orange : Color.cyan, in: Circle())
            .overlay {
                Circle().strokeBorder(.black, lineWidth: isSelected ? 4 : 3)
            }
    }
}
