import MapKit

/// Builds a receive filter from an explicitly chosen viewport. Panning never
/// applies it, and neither the viewport nor its center is a position beacon.
enum APRSISMapFeedArea {
    static func subscription(for region: MKCoordinateRegion, preserving subscription: APRSISSubscription) throws -> APRSISSubscription {
        let center = region.center, span = region.span
        guard center.latitude.isFinite, center.longitude.isFinite,
              (-90...90).contains(center.latitude), (-180...180).contains(center.longitude),
              span.latitudeDelta.isFinite, span.longitudeDelta.isFinite,
              span.latitudeDelta > 0, span.latitudeDelta <= 180,
              span.longitudeDelta > 0, span.longitudeDelta <= 360 else {
            throw APRSISConfigurationError.invalid("Choose a valid map area before copying it to the feed draft.")
        }
        let south = max(-90, center.latitude - span.latitudeDelta / 2) * .pi / 180
        let north = min(90, center.latitude + span.latitudeDelta / 2) * .pi / 180
        let latitude = center.latitude * .pi / 180
        let longitudeDelta = span.longitudeDelta * .pi / 360
        let a = sin(latitude), b = cos(latitude) * cos(longitudeDelta)
        // Maximum spherical distance occurs at the longitude edges. Include
        // latitude extrema as well as corners for polar/date-line viewports.
        var latitudes = [south, north]
        let stationary = atan2(a, b)
        for turn in -1...1 {
            let candidate = stationary + Double(turn) * .pi
            if (south...north).contains(candidate) { latitudes.append(candidate) }
        }
        let distance = latitudes.map { acos(min(1, max(-1, a * sin($0) + b * cos($0)))) * 6_371 }
            .max() ?? 0
        guard distance.isFinite, distance <= 1_000 else {
            throw APRSISConfigurationError.invalid("Zoom in before using this map area. APRS-IS area subscriptions are limited to a 1000 km radius.")
        }
        return try APRSISSubscription(range: .init(center: .init(latitude: center.latitude, longitude: center.longitude),
            radiusKM: max(1, Int(ceil(distance)))), callsigns: subscription.callsigns).validated()
    }
}
