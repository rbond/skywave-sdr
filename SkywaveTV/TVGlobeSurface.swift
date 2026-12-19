import SwiftUI
import simd

private typealias GlobeVector = SIMD3<Double>

private func globePosition(_ latitude: Double, _ longitude: Double) -> GlobeVector {
    let lat = latitude * .pi / 180, lon = longitude * .pi / 180
    return GlobeVector(cos(lat) * sin(lon), sin(lat), cos(lat) * cos(lon))
}

struct TVGlobeSpot: Identifiable {
    let decode: RemoteDigitalDecode
    var id: String { decode.id }
    fileprivate let point: GlobeVector?
    fileprivate let arc: [GlobeVector]
    let kilometers: Int?

    init(_ decode: RemoteDigitalDecode, home: SatelliteObserver?) {
        self.decode = decode
        guard let lat = decode.latitude, let lon = decode.longitude else {
            point = nil; kilometers = nil; arc = []; return
        }
        let end = globePosition(lat, lon)
        point = end
        guard let home else { kilometers = nil; arc = []; return }
        let start = globePosition(home.latitude, home.longitude)
        let angle = acos(min(1, max(-1, simd_dot(start, end))))
        kilometers = Int((angle * 6371).rounded())
        guard angle > 0.00001, angle < .pi - 0.00001 else { arc = []; return }
        // Spherical interpolation follows the short path, including across the date line.
        arc = (0...96).map { i in
            let t = Double(i) / 96
            let route = sin(angle * (1 - t)) * start + sin(angle * t) * end
            return route * ((1 + 0.11 * sin(.pi * t) * sin(angle * 0.5)) / sin(angle))
        }
    }
}

private enum Geography {
    // Natural Earth 1:110m land, also used by Skywave's offline satellite map.
    static let rings: [[GlobeVector]] = TVSatelliteMap.outlines.map { ring in
        let pairs = ring.filter { $0.count >= 2 }
        let points = pairs.map { globePosition($0[1], $0[0]) }
        // Give holes the same clockwise clipping direction as the exteriors.
        // Even-odd fill then subtracts them from the combined path.
        var area = 0.0
        for (a, b) in zip(pairs, pairs.dropFirst()) { area += a[0] * b[1] - b[0] * a[1] }
        return area > 0 ? Array(points.reversed()) : points
    }

    static let grid: [[GlobeVector]] = {
        var lines = [[GlobeVector]]()
        for lat in stride(from: -75, through: 75, by: 15) {
            lines.append(stride(from: -180, through: 180, by: 3).map { globePosition(Double(lat), Double($0)) })
        }
        for lon in stride(from: -180, to: 180, by: 15) {
            lines.append(stride(from: -90, through: 90, by: 3).map { globePosition(Double($0), Double(lon)) })
        }
        return lines
    }()

}

private struct GlobeCamera {
    let center: CGPoint
    let radius: CGFloat
    private let x: GlobeVector, y: GlobeVector, normal: GlobeVector

    init(center: CGPoint, radius: CGFloat, latitude: Double, longitude: Double) {
        self.center = center
        self.radius = radius
        normal = globePosition(latitude, longitude)
        x = globePosition(0, longitude + 90)
        y = simd_cross(x, normal)
    }

    func project(_ p: GlobeVector) -> CGPoint {
        CGPoint(x: center.x + radius * simd_dot(p, x), y: center.y + radius * simd_dot(p, y))
    }

    func visible(_ p: GlobeVector) -> Bool { simd_dot(p, normal) >= 0 }

    func trace(_ points: [GlobeVector], into path: inout Path, raised: Bool = false) {
        var drawing = false
        for p in points {
            let projected = project(p)
            let outside = raised && hypot(projected.x - center.x, projected.y - center.y) >= radius
            if visible(p) || outside {
                if drawing { path.addLine(to: projected) } else { path.move(to: projected) }
                drawing = true
            } else { drawing = false }
        }
    }

    /// Clip at the horizon, connecting each visible coastline to the next entry
    /// along the rim. A straight closure across hidden land would cross the ocean.
    func land(_ ring: [GlobeVector], fill: inout Path, coast: inout Path) {
        guard ring.contains(where: visible) else { return }
        guard let first = ring.firstIndex(where: { !visible($0) }) else {
            let points = ring.map(project)
            fill.addLines(points); coast.addLines(points)
            return
        }

        var strips = [[CGPoint]]()
        var last = ring[first]
        for i in 1...ring.count {
            let p = ring[(first + i) % ring.count]
            let a = simd_dot(last, normal), b = simd_dot(p, normal)
            if (a >= 0) != (b >= 0) {
                let crossing = project(simd_normalize(last + (p - last) * (a / (a - b))))
                if b >= 0 { strips.append([crossing]) }
                else { strips[strips.count - 1].append(crossing) }
            }
            if b >= 0 { strips[strips.count - 1].append(project(p)) }
            last = p
        }
        func angle(_ point: CGPoint) -> Double { atan2(point.y - center.y, point.x - center.x) }
        let starts = strips.map { angle($0[0]) }
        var visited = Set<Int>()
        for initial in strips.indices where !visited.contains(initial) {
            var index = initial
            fill.move(to: strips[index][0])
            while visited.insert(index).inserted {
                let points = strips[index]
                coast.addLines(points)
                for p in points.dropFirst() { fill.addLine(to: p) }
                let exit = angle(points[points.count - 1])
                func delta(_ i: Int) -> Double {
                    let d = starts[i] - exit
                    return d < 0 ? d + .pi * 2 : d
                }
                let next = strips.indices.min { delta($0) < delta($1) } ?? initial
                if delta(next) > 0 {
                    fill.addArc(center: center, radius: radius, startAngle: .radians(exit),
                                endAngle: .radians(exit + delta(next)), clockwise: false)
                }
                index = next
            }
            fill.closeSubpath()
        }
    }
}

struct TVGlobeSurface: View {
    let spots: [TVGlobeSpot]
    let home: SatelliteObserver?
    let latitude: Double
    let longitude: Double
    let rotationStart: Date?

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: rotationStart == nil)) { tick in
            let elapsed = rotationStart.map { tick.date.timeIntervalSince($0) } ?? 0
            Canvas(rendersAsynchronously: true) { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let r = min(size.width, size.height) * 0.444
                let camera = GlobeCamera(center: center, radius: r, latitude: latitude,
                                         longitude: longitude + elapsed * 3)
                drawEarth(&context, camera)
                drawReception(&context, camera, elapsed: elapsed)
            }
        }
        .accessibilityHidden(true)
    }

    private func drawEarth(_ c: inout GraphicsContext, _ camera: GlobeCamera) {
        let r = camera.radius, center = camera.center
        let disc = Path(ellipseIn: dot(center, r))
        let glow = Gradient(colors: [Color.tvSky.opacity(0.6), Color.blue.opacity(0.12), .clear])
        c.fill(Path(ellipseIn: dot(center, r * 1.3)), with: .radialGradient(glow, center: center, startRadius: r - 12, endRadius: 1.28 * r))
        let source = CGPoint(x: center.x - r * 0.37, y: center.y - r * 0.58)
        let ocean = Gradient(colors: [Color(red: 0.035, green: 0.30, blue: 0.52),
                                      Color(red: 0.02, green: 0.13, blue: 0.28),
                                      Color(red: 0.01, green: 0.04, blue: 0.11)])
        c.fill(disc, with: .radialGradient(ocean, center: source, startRadius: 0, endRadius: 1.58 * r))
        var land = Path(), coast = Path(), grid = Path()
        for ring in Geography.rings { camera.land(ring, fill: &land, coast: &coast) }
        let terrain = Gradient(colors: [Color(red: 0.27, green: 0.81, blue: 0.79),
                                         Color(red: 0.07, green: 0.42, blue: 0.53),
                                         Color(red: 0.03, green: 0.14, blue: 0.23)])
        c.fill(land, with: .radialGradient(terrain, center: source, startRadius: 0, endRadius: 1.5 * r), style: .init(eoFill: true))
        c.stroke(coast, with: .color(Color.tvMint.opacity(0.45)), lineWidth: 1.1)
        for line in Geography.grid { camera.trace(line, into: &grid) }
        c.stroke(grid, with: .color(.white.opacity(0.16)), lineWidth: 0.85)
        let atmosphere = Gradient(colors: [.clear, Color.tvSky.opacity(0.05), Color.tvSky.opacity(0.4)])
        c.fill(disc, with: .radialGradient(atmosphere, center: center, startRadius: r * 0.86, endRadius: r))
        c.stroke(disc, with: .color(Color.tvSky.opacity(0.8)), lineWidth: 2.5)
    }

    private func drawReception(_ c: inout GraphicsContext, _ camera: GlobeCamera, elapsed: Double) {
        let gold = Color(red: 1, green: 0.77, blue: 0.29)
        var links = Path()
        let farthest = spots.max { ($0.kilometers ?? 0) < ($1.kilometers ?? 0) }
        for (i, spot) in spots.enumerated() where i < 36 || spot.id == farthest?.id {
            camera.trace(spot.arc, into: &links, raised: true)
        }
        c.stroke(links, with: .color(gold.opacity(0.65)), lineWidth: 2)
        func beacon(_ point: CGPoint, color: Color, active: Bool) {
            if active {
                let pulse = 15 + 8 * sin(elapsed * 2.5)
                c.stroke(Path(ellipseIn: dot(point, pulse)), with: .color(color.opacity(0.8)), lineWidth: 2)
            }
            c.fill(Path(ellipseIn: dot(point, 11)), with: .color(color.opacity(0.35)))
            c.fill(Path(ellipseIn: dot(point, 6)), with: .color(color))
            c.stroke(Path(ellipseIn: dot(point, 6)), with: .color(.white), lineWidth: 1.5)
        }
        var selected: TVGlobeSpot?
        for spot in spots.reversed() {
            guard let p = spot.point, camera.visible(p) else { continue }
            let point = camera.project(p)
            let centered = abs(point.x - camera.center.x) < 1 && abs(point.y - camera.center.y) < 1
            if centered && rotationStart == nil { selected = spot }
            beacon(point, color: gold, active: centered || spot.id == spots.first?.id)
        }
        if let home {
            let p = globePosition(home.latitude, home.longitude)
            if camera.visible(p) { beacon(camera.project(p), color: .tvMint, active: true) }
        }
        // Keep the call sign attached to the rotating marker. A deliberate
        // "Farthest" selection takes priority when the globe is paused.
        if let spot = selected ?? spots.first, let p = spot.point, camera.visible(p) {
            let title = [spot.decode.station, spot.decode.grid].compactMap { $0 }.joined(separator: "  ")
            guard !title.isEmpty else { return }
            let text = c.resolve(Text(verbatim: String(title.prefix(22)))
                .font(.system(size: 22, weight: .semibold, design: .monospaced)).foregroundColor(.white))
            let size = text.measure(in: CGSize(width: 360, height: 40))
            let point = camera.project(p)
            let offset = point.y < camera.center.y - camera.radius * 0.75 ? 49.0 : -49.0
            let half = size.width / 2 + 13
            let anchor = CGPoint(x: min(max(point.x, half), camera.center.x * 2 - half), y: point.y + offset)
            let tag = CGRect(x: anchor.x - half, y: anchor.y - 21, width: half * 2, height: 42)
            c.fill(Path(roundedRect: tag, cornerRadius: 12), with: .color(.black.opacity(0.8)))
            c.draw(text, at: anchor)
        }
    }

    private func dot(_ center: CGPoint, _ radius: CGFloat) -> CGRect {
        CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius)
    }
}
