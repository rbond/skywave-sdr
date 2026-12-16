import MapKit
import SwiftUI

/// Equirectangular offline map. Natural Earth land already ships with the
/// satellite planner. Keep the expensive coastline path independent of RF ticks.
struct ShortwaveWorldMap: View, Equatable {
    // Skip repainting the coastlines and great circle on each receiver meter tick.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.now == rhs.now && lhs.listener == rhs.listener && lhs.selected.id == rhs.selected.id &&
            lhs.live == rhs.live && lhs.picks.elementsEqual(rhs.picks) { $0.id == $1.id }
    }

    let picks: [ShortwavePick]
    let selected: ShortwavePick
    let live: Set<Int>
    let listener: SpectrumLocation?
    let now: Date
    @Binding var selection: Int?
    @State private var zoom = 1.0

    private struct Site: Identifiable {
        let point: SpectrumLocation
        let pick: ShortwavePick
        let detected: Bool
        var id: String { "\(point.latitude),\(point.longitude)" }
    }

    private var sites: [Site] {
        var seen = Set<String>()
        return picks.compactMap { pick in
            guard let point = pick.station.transmitter else { return nil }
            let site = Site(point: point, pick: pick, detected: live.contains(pick.id))
            return seen.insert(site.id).inserted ? site : nil
        }
    }

    private static let land: Path = {
        var path = Path()
        for outline in SatelliteOfflineMap.outlines {
            var ring = Path()
            for pair in outline where pair.count >= 2 {
                let point = CGPoint(x: 180 + pair[0], y: 90 - pair[1])
                if ring.isEmpty { ring.move(to: point) } else { ring.addLine(to: point) }
            }
            ring.closeSubpath()
            path.addPath(ring)
        }
        return path
    }()

    private struct Projection {
        let scale: CGFloat
        let origin: CGPoint

        init(size: CGSize, zoom: Double, center: SpectrumLocation?) {
            let s = min(size.width / 360, size.height / 180) * zoom
            scale = s
            func offset(_ length: CGFloat, span: CGFloat, focus: CGFloat) -> CGFloat {
                if length >= span * s { return (length - span * s) / 2 }
                return min(0, max(length - span * s, length / 2 - focus * s))
            }
            origin = CGPoint(x: offset(size.width, span: 360, focus: 180 + (center?.longitude ?? 0)),
                             y: offset(size.height, span: 180, focus: 90 - (center?.latitude ?? 0)))
        }

        var transform: CGAffineTransform {
            CGAffineTransform(translationX: origin.x, y: origin.y).scaledBy(x: scale, y: scale)
        }

        func point(_ location: SpectrumLocation) -> CGPoint {
            CGPoint(x: 180 + location.longitude, y: 90 - location.latitude).applying(transform)
        }
    }

    private func background(_ context: inout GraphicsContext, projection: Projection) {
        let transform = projection.transform
        let rect = CGRect(x: 0, y: 0, width: 360, height: 180).applying(transform)
        context.clip(to: Path(rect))
        context.fill(Path(rect), with: .color(Color(red: 0.06, green: 0.17, blue: 0.25)))
        let land = Self.land.applying(transform)
        context.fill(land, with: .color(Color(red: 0.22, green: 0.43, blue: 0.48)), style: FillStyle(eoFill: true))
        context.stroke(land, with: .color(.white.opacity(0.38)), lineWidth: 0.6)
        var grid = Path()
        for x in stride(from: 30, to: 360, by: 30) {
            grid.move(to: CGPoint(x: x, y: 0))
            grid.addLine(to: CGPoint(x: x, y: 180))
        }
        for y in stride(from: 30, to: 180, by: 30) {
            grid.move(to: CGPoint(x: 0, y: y))
            grid.addLine(to: CGPoint(x: 360, y: y))
        }
        context.stroke(grid.applying(transform), with: .color(.white.opacity(0.12)), lineWidth: 0.75)

        let sun = ShortwaveSun(now)
        var boundary = Path()
        for lon in stride(from: -180.0, through: 180.0, by: 0.25) {
            let point = CGPoint(x: 180 + lon, y: 90 - sun.boundary(at: lon))
            if lon == -180 { boundary.move(to: point) } else { boundary.addLine(to: point) }
        }
        var night = boundary
        let y = 90 - sun.nightPole
        night.addLine(to: CGPoint(x: 360, y: y))
        night.addLine(to: CGPoint(x: 0, y: y))
        night.closeSubpath()
        context.fill(night.applying(transform), with: .color(.black.opacity(0.5)))
        context.stroke(boundary.applying(transform), with: .color(.orange.opacity(0.22)), lineWidth: 9)
        context.stroke(boundary.applying(transform), with: .color(.orange), lineWidth: 1.4)
        guard let listener, let tx = selected.station.transmitter else { return }
        let endpoints = [listener, tx].map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
        let route = MKGeodesicPolyline(coordinates: endpoints, count: endpoints.count)
        var path = Path()
        for i in 0..<route.pointCount {
            let p = route.points()[i].coordinate
            let next = projection.point(.init(latitude: p.latitude, longitude: p.longitude))
            if let previous = path.currentPoint, abs(next.x - previous.x) <= rect.width / 2 {
                path.addLine(to: next)
            } else { path.move(to: next) }
        }
        context.stroke(path, with: .color(selected.twilight ? .orange : .cyan), lineWidth: 2)
    }

    var body: some View {
        let listing = sites
        let tx = selected.station.transmitter
        let sameSite = picks.filter { $0.station.transmitter == tx }
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geometry in
                let projection = Projection(size: geometry.size, zoom: zoom, center: tx)
                ZStack(alignment: .topLeading) {
                    Canvas { context, _ in background(&context, projection: projection) }
                    ForEach(listing) { site in
                        let chosen = site.point == tx
                        Button { selection = site.pick.id } label: {
                            Circle().fill(site.detected ? Color.mint : Color.purple)
                                .frame(width: chosen ? 10 : 7, height: chosen ? 10 : 7)
                                .overlay(Circle().stroke(.white, lineWidth: 1))
                                .padding(3)
                                .background(chosen ? Color.orange : .clear, in: Circle())
                        }.buttonStyle(.plain).help(site.pick.station.site + " · " + site.pick.khz)
                            .accessibilityLabel(site.pick.station.site)
                            .position(projection.point(site.point)).zIndex(chosen ? 2 : site.detected ? 1 : 0)
                    }
                    if let listener {
                        Image(systemName: "antenna.radiowaves.left.and.right.circle.fill")
                            .symbolRenderingMode(.palette).foregroundStyle(.white, .blue)
                            .font(.title3).position(projection.point(listener)).zIndex(3)
                            .allowsHitTesting(false).accessibilityLabel("Receiver")
                    }
                }.clipped()
            }.background(Color.black.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
            HStack {
                Label("Live", systemImage: "circle.fill").foregroundStyle(.mint)
                Label("Scheduled", systemImage: "circle.fill").foregroundStyle(.purple)
                Label("Gray line", systemImage: "sun.horizon").foregroundStyle(.orange)
                Spacer()
                if sameSite.count > 1 {
                    Menu("\(sameSite.count) at site") {
                        ForEach(sameSite) { pick in
                            Button(pick.khz + " · " + pick.station.broadcaster) { selection = pick.id }
                        }
                    }.fixedSize()
                }
                Picker("Zoom", selection: $zoom) {
                    ForEach([1.0, 2, 4], id: \.self) { Text("\(Int($0))×").tag($0) }
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }.font(.caption)
            Text("Shaded night · \(listing.count) possible sites. Orange paths have both ends within 6° of the horizon.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
