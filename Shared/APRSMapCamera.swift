import MapKit

/// Packet rows and map pins share station focus; activating it again closes its actions.
enum APRSMapSelection {
    static func toggled(current: String?, selecting id: String) -> String? {
        current == id ? nil : id
    }
}

/// Only the filtered positions actually offered to this map. Camera work never
/// receives a radio service, packet sender, location provider or feed settings.
struct APRSMapTarget: Identifiable, Equatable {
    let id: String
    let position: APRSPosition
}

/// Camera-only actions accept coordinates and a viewport, never feed settings
/// or radio state. The same region commands work with online and saved maps.
enum APRSMapCameraPolicy {
    static let minimumSpan = 0.0005
    static let maximumLatitudeSpan = 180.0
    static let maximumLongitudeSpan = 360.0

    static func isValid(_ region: MKCoordinateRegion) -> Bool {
        CLLocationCoordinate2DIsValid(region.center)
            && region.span.latitudeDelta.isFinite && region.span.longitudeDelta.isFinite
            && region.span.latitudeDelta > 0 && region.span.latitudeDelta <= 180
            && region.span.longitudeDelta > 0 && region.span.longitudeDelta <= 360
    }

    /// Factors below one zoom in. Bound each span before multiplication so even
    /// repeated clicks and extreme finite factors cannot overflow the camera.
    static func zoomed(_ region: MKCoordinateRegion, factor: Double) -> MKCoordinateRegion? {
        guard isValid(region), factor.isFinite, factor > 0 else { return nil }
        return MKCoordinateRegion(center: region.center, span: .init(
            latitudeDelta: scaled(region.span.latitudeDelta, by: factor, maximum: maximumLatitudeSpan),
            longitudeDelta: scaled(region.span.longitudeDelta, by: factor, maximum: maximumLongitudeSpan)))
    }

    /// Recentring retains the current zoom. An automatic/unknown viewport gets
    /// local context without inventing a location when none is available.
    static func centered(on position: APRSPosition, preserving region: MKCoordinateRegion?) -> MKCoordinateRegion? {
        guard position.valid else { return nil }
        let span = region.flatMap { isValid($0) ? $0.span : nil }
            ?? MKCoordinateSpan(latitudeDelta: 0.12, longitudeDelta: 0.12)
        return MKCoordinateRegion(center: .init(latitude: position.latitude, longitude: position.longitude),
            span: span)
    }

    private static func scaled(_ value: Double, by factor: Double, maximum: Double) -> Double {
        if value >= maximum / factor { return maximum }
        // Native gestures can already be tighter than our button floor. Keep
        // that span on zoom-in rather than widening the map to the floor.
        return max(min(value, minimumSpan), value * factor)
    }
}

struct APRSMapNavigation: Equatable {
    static let maximumTracked = 20
    var followingID: String?
    var trackedIDs: Set<String> = []

    mutating func setTracked(_ id: String, enabled: Bool) {
        if !enabled { trackedIDs.remove(id) }
        else if trackedIDs.count < Self.maximumTracked { trackedIDs.insert(id) }
    }

    mutating func reconcile(with targets: [APRSMapTarget], cameraMovedByUser: Bool = false) {
        if cameraMovedByUser { followingID = nil; return }
        if let followingID, !targets.contains(where: { $0.id == followingID && $0.position.valid }) {
            self.followingID = nil
        }
    }

    func trackedTargets(in targets: [APRSMapTarget]) -> [APRSMapTarget] {
        targets.filter { trackedIDs.contains($0.id) && $0.position.valid }
    }

    /// Choose the shortest longitude interval, including around the date line.
    /// A single station gets useful street context rather than a zero-size rect.
    static func region(fitting targets: [APRSMapTarget]) -> MKCoordinateRegion? {
        let positions = targets.map(\.position).filter(\.valid)
        guard !positions.isEmpty else { return nil }
        let latitudes = positions.map { min(85, max(-85, $0.latitude)) }
        let south = latitudes.min()!, north = latitudes.max()!
        let longitudes = positions.map { $0.longitude < 0 ? $0.longitude + 360 : $0.longitude }.sorted()
        var largestGap = -Double.infinity, start = longitudes[0]
        for i in longitudes.indices {
            let next = i + 1 < longitudes.count ? longitudes[i + 1] : longitudes[0] + 360
            let gap = next - longitudes[i]
            if gap > largestGap { largestGap = gap; start = next.truncatingRemainder(dividingBy: 360) }
        }
        let longitudeSpan = max(0, 360 - largestGap)
        let midpoint = (start + longitudeSpan / 2).truncatingRemainder(dividingBy: 360)
        let centerLongitude = midpoint > 180 ? midpoint - 360 : midpoint
        return MKCoordinateRegion(
            center: .init(latitude: (south + north) / 2, longitude: centerLongitude),
            span: .init(latitudeDelta: min(170, max(0.025, (north - south) * 1.35)),
                        longitudeDelta: min(360, max(0.025, longitudeSpan * 1.35))))
    }
}

