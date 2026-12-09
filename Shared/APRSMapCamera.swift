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

