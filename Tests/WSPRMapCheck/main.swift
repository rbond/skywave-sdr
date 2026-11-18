import Foundation
import MapKit

func spot(_ call: String, _ grid: String?, seconds: Double = 0, source: WSPRSpot.Source = .live) -> WSPRSpot {
    WSPRSpot(time: Date(timeIntervalSince1970: 1_800_000_000 + seconds), callsign: call, locator: grid,
             frequency: 14.0971, snr: -20, power: 37, source: source, timingOffset: 0)
}

func contains(_ rect: MKMapRect, _ grid: WSPRGrid) -> Bool {
    let world = MKMapRect.world.width
    let point = MKMapPoint(grid.coordinate)
    return [-world, 0, world].contains { shift in
        rect.contains(MKMapPoint(x: point.x + shift, y: min(world, max(0, point.y))))
    }
}

let older = spot("K1ABC", "FN42", seconds: -120)
let latest = spot("K1ABC", "FN42")
let imported = spot("G1ABC", "IO91", source: .imported)
let missing = spot("N0GRID", nil)
let invalid = spot("N0BAD", "ZZ99")
let plotted = WSPRMapLayout.plottedSpots([older, missing, imported, invalid, latest], selectedID: nil)
precondition(plotted.count == 2 && plotted.contains(latest) && !plotted.contains(older))
precondition(WSPRMapLayout.plottedSpots([latest, older], selectedID: nil).map(\.stationKey) == [latest.stationKey])
precondition(WSPRMapLayout.plottedSpots([older, latest], selectedID: nil).map(\.stationKey) == [latest.stationKey],
             "New decodes must retain a station's marker identity")
precondition(WSPRMapLayout.plottedSpots([latest, imported], selectedID: nil, limit: 0).isEmpty)
let many = (0..<400).map { spot("K\($0)ABC", "FN42", seconds: Double($0)) }
let capped = WSPRMapLayout.plottedSpots(many, selectedID: nil)
precondition(capped.count == 350 && !capped.contains(many[0]))
let selected = WSPRMapLayout.plottedSpots(many, selectedID: many[0].stationKey)
precondition(selected.count == 350 && selected.contains(many[0]), "Selecting an older station must show its marker")
precondition(WSPRMapLayout.plottedSpots(many, selectedID: many[0].stationKey, limit: 1) == [many[0]])
let live = WSPRMapLayout.plottedSpots([latest, imported].filter { $0.source == .live }, selectedID: nil)
precondition(live == [latest])
print("PASS: newest valid station positions, stable marker identities, source filtering, and selected stations beyond the marker limit")

precondition(WSPRMapLayout.fittingRect(for: [], origin: nil) == nil)
precondition(WSPRMapLayout.fittingRect(for: [missing, invalid], origin: nil) == nil)
let home = WSPRGrid("EM74")!
let homeOnly = WSPRMapLayout.fittingRect(for: [], origin: home)!
precondition(contains(homeOnly, home) && homeOnly.width > 0 && homeOnly.height > 0)
let single = WSPRMapLayout.fittingRect(for: [latest], origin: nil)!
let singleGrid = WSPRGrid("FN42")!
let widthMeters = single.width * MKMetersPerMapPointAtLatitude(singleGrid.latitude)
precondition(contains(single, singleGrid) && (399_000...401_000).contains(widthMeters))
let globalSpots = [latest, imported, spot("VK2ABC", "QF56"), spot("JA1ABC", "PM95")]
let global = WSPRMapLayout.fittingRect(for: globalSpots, origin: home)!
precondition(globalSpots.allSatisfy { contains(global, WSPRGrid($0.locator!)!) } && contains(global, home),
             "Fit Map must include every displayed station and the receiver")
let again = WSPRMapLayout.fittingRect(for: globalSpots.reversed(), origin: home)!
precondition(global.origin.x == again.origin.x && global.origin.y == again.origin.y &&
             global.width == again.width && global.height == again.height,
             "Fitting must be independent of spot ordering")
let datelineSpots = [spot("EAST", "RJ90"), spot("WEST", "AJ00")]
let dateline = WSPRMapLayout.fittingRect(for: datelineSpots, origin: nil)!
precondition(dateline.width < MKMapRect.world.width / 20)
precondition(datelineSpots.allSatisfy { contains(dateline, WSPRGrid($0.locator!)!) },
             "Stations across the date line must fit in the same narrow view")
for locator in ["AR09", "AA00", "RR99", "RA90"] {
    let grid = WSPRGrid(locator)!
    let polar = WSPRMapLayout.fittingRect(for: [], origin: grid)!
    precondition(polar.origin.x.isFinite && polar.origin.y.isFinite && polar.width.isFinite && polar.height.isFinite)
    precondition(polar.minY >= 0 && polar.maxY <= MKMapRect.world.maxY && contains(polar, grid))
}
print("PASS: explicit map bounds, receiver-only and single-station framing, international paths, date-line wrapping, and polar grids")
