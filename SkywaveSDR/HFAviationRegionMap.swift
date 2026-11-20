import SwiftUI

/// Original schematic outlines, with a fixed full-world projection. They are a
/// browsing backdrop, not operational MWARA polygons or propagation coverage.
struct HFAviationRegionMap: View {
    let regions: [HFAviationRegion]
    @Binding var selection: String

    static func point(latitude: Double, longitude: Double, size: CGSize) -> CGPoint {
        CGPoint(x: 20 + (longitude + 180) / 360 * max(0, size.width - 40),
                y: 28 + (90 - latitude) / 180 * max(0, size.height - 64))
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Canvas { context, size in
                    context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.035, green: 0.065, blue: 0.11)))
                    var grid = Path()
                    for longitude in stride(from: -180.0, through: 180.0, by: 60) {
                        grid.move(to: Self.point(latitude: -80, longitude: longitude, size: size))
                        grid.addLine(to: Self.point(latitude: 80, longitude: longitude, size: size))
                    }
                    for latitude in stride(from: -60.0, through: 60.0, by: 30) {
                        grid.move(to: Self.point(latitude: latitude, longitude: -180, size: size))
                        grid.addLine(to: Self.point(latitude: latitude, longitude: 180, size: size))
                    }
                    context.stroke(grid, with: .color(.white.opacity(0.1)), style: StrokeStyle(lineWidth: 0.6, dash: [3, 4]))
                    for outline in Self.outlines {
                        var path = Path()
                        for (index, coordinate) in outline.enumerated() {
                            let point = Self.point(latitude: coordinate[1], longitude: coordinate[0], size: size)
                            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                        }
                        path.closeSubpath()
                        context.fill(path, with: .color(Color(red: 0.12, green: 0.24, blue: 0.29)))
                        context.stroke(path, with: .color(.cyan.opacity(0.2)), lineWidth: 0.7)
                    }
                }.accessibilityHidden(true)
                ForEach(regions) { region in
                    Button { selection = region.id } label: {
                        Text(region.id).font(.caption.bold()).padding(.horizontal, 7).padding(.vertical, 5)
                            .foregroundStyle(selection == region.id ? Color.black : .white)
                            .background(selection == region.id ? Color.cyan : Color(red: 0.06, green: 0.1, blue: 0.17), in: Capsule())
                            .overlay(Capsule().stroke(selection == region.id ? Color.cyan : .white.opacity(0.3), lineWidth: 1))
                    }
                    .buttonStyle(.plain).help("\(region.name) · Browse frequencies")
                    .accessibilityLabel("Browse \(region.name) HF frequencies")
                    .accessibilityValue(selection == region.id ? "Selected" : "")
                    .position(Self.point(latitude: region.latitude, longitude: region.longitude, size: geometry.size))
                }
            }
        }
        .overlay(alignment: .topLeading) { Label("World regions", systemImage: "globe").font(.caption).foregroundStyle(.secondary).padding(9) }
        .overlay(alignment: .bottomLeading) { Text("Schematic overview · select a region to browse").font(.caption2).foregroundStyle(.secondary).padding(9) }
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    // [longitude, latitude], deliberately simplified rather than a boundary dataset.
    private static let outlines: [[[Double]]] = [
        [[-168,71],[-141,70],[-125,73],[-110,72],[-85,73],[-62,60],[-54,48],[-70,45],[-81,26],[-88,21],[-85,15],[-78,8],[-96,17],[-110,30],[-126,49],[-150,59],[-168,60]],
        [[-81,12],[-66,10],[-50,1],[-35,-6],[-42,-23],[-54,-35],[-68,-55],[-74,-45],[-76,-15]],
        [[-52,60],[-42,60],[-21,76],[-40,83],[-60,78]],
        [[-10,36],[-10,44],[5,50],[7,58],[20,71],[31,70],[32,58],[45,47],[40,36],[25,40],[15,38]],
        [[30,70],[70,76],[110,73],[150,65],[178,62],[165,50],[142,43],[135,34],[120,23],[110,4],[102,0],[98,15],[89,23],[80,8],[70,24],[57,25],[45,12],[34,30],[40,45],[30,55]],
        [[-17,35],[5,37],[32,31],[43,12],[51,11],[42,-12],[35,-26],[19,-35],[11,-18],[8,4],[-5,5],[-17,15]],
        [[113,-22],[123,-14],[136,-12],[145,-17],[154,-27],[146,-39],[130,-33],[115,-35]],
        [[47,-13],[51,-17],[49,-25],[44,-25]],
        [[130,31],[141,42],[145,44],[141,33]],
        [[166,-34],[178,-39],[173,-47],[167,-45]],
        [[96,5],[110,-7],[132,-8],[141,-6],[137,-3],[115,-3]],
    ]
}
