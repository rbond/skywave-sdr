import MapKit

enum WSPRMapLayout {
    static let maximumMarkers = 350

    static func plottedSpots(_ spots: [WSPRSpot], selectedID: String?, limit: Int = maximumMarkers) -> [WSPRSpot] {
        guard limit > 0 else { return [] }
        var newest: [String: WSPRSpot] = [:]
        for spot in spots where spot.locator.flatMap(WSPRGrid.init) != nil {
            if newest[spot.stationKey].map({ $0.time < spot.time }) ?? true { newest[spot.stationKey] = spot }
        }
        let ordered = newest.values.sorted {
            $0.time == $1.time ? $0.stationKey < $1.stationKey : $0.time > $1.time
        }
        var plotted = Array(ordered.prefix(limit))
        if let selectedID, let selected = newest[selectedID], !plotted.contains(where: { $0.stationKey == selectedID }) {
            plotted[plotted.count - 1] = selected
        }
        return plotted
    }

    static func fittingRect(for spots: [WSPRSpot], origin: WSPRGrid?) -> MKMapRect? {
        var grids = spots.compactMap { $0.locator.flatMap(WSPRGrid.init) }
        if let origin { grids.append(origin) }
        guard !grids.isEmpty else { return nil }
        let world = MKMapRect.world.width
        let points = grids.map { MKMapPoint($0.coordinate) }
        let xs = points.map(\.x).sorted()
        // Exclude the largest empty longitude gap so stations either side of
        // the date line fit together instead of forcing a nearly global view.
        var gap = xs[0] + world - xs[xs.count - 1]
        var start = xs[0]
        for index in 1..<xs.count where xs[index] - xs[index - 1] > gap {
            gap = xs[index] - xs[index - 1]
            start = xs[index]
        }
        let wrapped = xs.map { $0 < start ? $0 + world : $0 }
        let minX = wrapped.min()!
        let maxX = wrapped.max()!
        let ys = points.map { min(world, max(0, $0.y)) }
        let minY = ys.min()!
        let maxY = ys.max()!
        let centerY = (minY + maxY) / 2
        let latitude = MKMapPoint(x: 0, y: centerY).coordinate.latitude
        let minimumSpan = min(world, 400_000 * MKMapPointsPerMeterAtLatitude(latitude))
        let width = min(world, max(minimumSpan, (maxX - minX) * 1.3))
        let height = min(world, max(minimumSpan, (maxY - minY) * 1.3))
        let centerX = ((minX + maxX) / 2).truncatingRemainder(dividingBy: world)
        return MKMapRect(x: centerX - width / 2, y: min(world - height, max(0, centerY - height / 2)),
                         width: width, height: height)
    }
}

extension WSPRGrid {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}
