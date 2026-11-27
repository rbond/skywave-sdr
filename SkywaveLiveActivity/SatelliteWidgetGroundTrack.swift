import SwiftUI

/// A static offline overview, deliberately separate from live app tracking.
struct SatelliteWidgetGroundTrack: View {
    let map: SatelliteWidgetMap
    private static let outlines: [[SatelliteWidgetMapPoint]] = {
        guard let url = Bundle.main.url(forResource: "SatelliteOfflineLand", withExtension: "geojson"),
              let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let features = json["features"] as? [[String: Any]] else { return [] }
        return features.flatMap { feature -> [[SatelliteWidgetMapPoint]] in
            guard let geometry = feature["geometry"] as? [String: Any] else { return [] }
            let rings: [[[Double]]]
            if let polygons = geometry["coordinates"] as? [[[[Double]]]] { rings = polygons.flatMap { $0 } }
            else { rings = geometry["coordinates"] as? [[[Double]]] ?? [] }
            return rings.map { ring in
                ring.compactMap { pair in
                    guard pair.count >= 2 else { return nil }
                    let point = SatelliteWidgetMapPoint(latitude: pair[1], longitude: pair[0])
                    return point.valid ? point : nil
                }
            }
        }
    }()
    var body: some View {
        Canvas { context, size in
            let viewport = map.viewport
            func position(_ point: SatelliteWidgetMapPoint) -> CGPoint {
                let p = viewport.position(point)
                return .init(x: p.x * size.width, y: p.y * size.height)
            }
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.035, green: 0.10, blue: 0.16)))
            for ring in Self.outlines {
                var path = Path(), previous: SatelliteWidgetMapPoint?
                for point in ring {
                    let p = position(point)
                    if let previous, !viewport.crossesSeam(previous, point) { path.addLine(to: p) }
                    else { path.move(to: p) }
                    previous = point
                }
                context.stroke(path, with: .color(.white.opacity(0.45)), lineWidth: 0.7)
            }
            var track = Path(), previous: SatelliteWidgetMapPoint?
            for point in map.track {
                let p = position(point)
                if let previous, !viewport.crossesSeam(previous, point) { track.addLine(to: p) }
                else { track.move(to: p) }
                previous = point
            }
            context.stroke(track, with: .color(.cyan), lineWidth: 2.5)
            for index in [map.track.count / 3, 2 * map.track.count / 3] where index > 0 && index < map.track.count {
                let before = map.track[index - 1], point = map.track[index]
                guard !viewport.crossesSeam(before, point) else { continue }
                let a = position(before), b = position(point), angle = atan2(b.y - a.y, b.x - a.x)
                var arrow = Path()
                arrow.move(to: .init(x: b.x - 7 * cos(angle - 0.55), y: b.y - 7 * sin(angle - 0.55)))
                arrow.addLine(to: b)
                arrow.addLine(to: .init(x: b.x - 7 * cos(angle + 0.55), y: b.y - 7 * sin(angle + 0.55)))
                context.stroke(arrow, with: .color(.cyan), lineWidth: 2)
            }
            func marker(_ point: SatelliteWidgetMapPoint, label: String, color: Color, offset: CGFloat) {
                let p = position(point)
                context.fill(Path(ellipseIn: CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7)), with: .color(color))
                let labelPoint = CGPoint(x: min(size.width - 20, max(20, p.x)), y: min(size.height - 8, max(8, p.y + offset)))
                context.draw(Text(label).font(.system(size: 9, weight: .bold)).foregroundColor(color), at: labelPoint)
            }
            if let first = map.track.first { marker(first, label: "Start", color: .green, offset: 12) }
            if let last = map.track.last { marker(last, label: "End", color: .cyan, offset: -12) }
            marker(map.observer, label: "You", color: .orange, offset: -13)
        }
        .clipped().clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityLabel("Offline satellite ground track, with your saved observing location, start and end of the pass. Open the pass for live tracking.")
    }
}
