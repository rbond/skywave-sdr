import SwiftUI

struct TVSatelliteMap: View {
    let track: [SatelliteTrackPoint]
    let point: SatelliteTrackPoint?
    let site: SatelliteObserver?
    let now: Date

    static let outlines: [[[Double]]] = {
        guard let url = Bundle.main.url(forResource: "SatelliteOfflineLand", withExtension: "geojson"),
              let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let features = json["features"] as? [[String: Any]] else { return [] }
        return features.flatMap { feature -> [[[Double]]] in
            guard let geometry = feature["geometry"] as? [String: Any] else { return [] }
            if let polygons = geometry["coordinates"] as? [[[[Double]]]] { return polygons.flatMap { $0 } }
            return geometry["coordinates"] as? [[[Double]]] ?? []
        }
    }()

    private static let land: Path = {
        var path = Path()
        for ring in outlines where ring.count >= 3 {
            path.addLines(ring.compactMap { pair in
                guard pair.count >= 2 else { return nil }
                return CGPoint(x: (pair[0] + 180) / 360, y: (90 - pair[1]) / 180)
            })
            path.closeSubpath()
        }
        return path
    }()

    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            func project(_ lat: Double, _ lon: Double) -> CGPoint {
                CGPoint(x: (lon + 180) * size.width / 360, y: (90 - lat) * size.height / 180)
            }
            let land = Self.land.applying(.init(scaleX: size.width, y: size.height))
            context.fill(Path(bounds), with: .color(Color(red: 0.04, green: 0.115, blue: 0.2)))
            context.fill(land, with: .color(Color(red: 0.14, green: 0.33, blue: 0.42)), style: .init(eoFill: true))
            context.stroke(land, with: .color(.tvSky.opacity(0.55)), lineWidth: 1)
            var grid = Path()
            for lat in stride(from: -60.0, through: 60.0, by: 30) {
                grid.move(to: project(lat, -180))
                grid.addLine(to: project(lat, 180))
            }
            for lon in stride(from: -150.0, through: 150.0, by: 30) {
                grid.move(to: project(90, lon))
                grid.addLine(to: project(-90, lon))
            }
            context.stroke(grid, with: .color(.white.opacity(0.12)), lineWidth: 1)
            context.fill(Self.night(at: now, project: project), with: .color(.black.opacity(0.43)))

            if let point {
                func route(_ points: [SatelliteTrackPoint]) -> Path {
                    var path = Path()
                    var previous: CGPoint?
                    for sample in points {
                        let p = project(sample.latitude, sample.longitude)
                        // Wrap the orbit at the antimeridian without drawing a chord across the world.
                        if let previous, abs(p.x - previous.x) > size.width / 2 {
                            let offset = p.x < previous.x ? size.width : -size.width
                            path.addLine(to: CGPoint(x: p.x + offset, y: p.y))
                            path.move(to: CGPoint(x: previous.x - offset, y: previous.y))
                        } else if previous == nil {
                            path.move(to: p)
                        }
                        path.addLine(to: p)
                        previous = p
                    }
                    return path
                }
                let past = route(track.filter { $0.date < now } + [point])
                let future = route([point] + track.filter { $0.date > now })
                context.stroke(past, with: .color(.white.opacity(0.65)), style: .init(lineWidth: 3, lineCap: .round, dash: [5, 9]))
                context.stroke(future, with: .color(.tvMint), lineWidth: 4)
            }
            func marker(_ p: CGPoint, _ tint: Color, radius: CGFloat) {
                func circle(_ r: CGFloat) -> Path {
                    Path(ellipseIn: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
                }
                context.fill(circle(radius * 3), with: .color(tint.opacity(0.18)))
                context.stroke(circle(radius * 2), with: .color(tint.opacity(0.7)), lineWidth: 2)
                context.fill(circle(radius + 3), with: .color(.black))
                context.fill(circle(radius), with: .color(tint))
            }
            if let site { marker(project(site.latitude, site.longitude), .orange, radius: 7) }
            if let point { marker(project(point.latitude, point.longitude), .tvMint, radius: 10) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Satellite ground track, day and night on Earth")
    }

    // At the solar terminator, dot(geocentric site, Sun) is zero. Shade the
    // side containing the pole tilted away from the Sun.
    private static func night(at date: Date, project: (Double, Double) -> CGPoint) -> Path {
        let day = date.timeIntervalSince1970 / 86400 + 2440587.5
        let sun = SatelliteSolarGeometry.sunPosition(julianDay: day)
        let longitude = atan2(sun.y, sun.x) - SatelliteSolarGeometry.siderealAngle(julianDay: day)
        let slope = sun.z / hypot(sun.x, sun.y)
        let pole = slope >= 0 ? -90.0 : 90.0
        let denominator = abs(slope) > 1e-9 ? slope : (slope < 0 ? -1e-9 : 1e-9)
        var night = Path()
        night.move(to: project(pole, -180))
        for lon in -180...180 {
            let lat = atan(-cos(Double(lon) * .pi / 180 - longitude) / denominator)
            night.addLine(to: project(lat * 180 / .pi, Double(lon)))
        }
        night.addLine(to: project(pole, 180))
        night.closeSubpath()
        return night
    }
}
