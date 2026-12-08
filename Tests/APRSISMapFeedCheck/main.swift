import Foundation
import MapKit

@main @MainActor struct MapFeedChecks {
    static func main() throws {
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) {
            precondition(condition(), message); count += 1
        }
        func region(_ latitude: Double, _ longitude: Double, _ height: Double, _ width: Double) -> MKCoordinateRegion {
            .init(center: .init(latitude: latitude, longitude: longitude),
                span: .init(latitudeDelta: height, longitudeDelta: width))
        }
        func reject(_ area: MKCoordinateRegion, calls: [String] = []) {
            do {
                _ = try APRSISMapFeedArea.subscription(for: area, preserving: .init(callsigns: calls))
                preconditionFailure("Invalid viewport/subscription was accepted")
            } catch { count += 1 }
        }
        let area = region(0, 0, 0.2, 0.2)
        let feed = try APRSISMapFeedArea.subscription(for: area, preserving: .init(callsigns: ["n0call-is", "N0CALL-IS"]))
        check(feed.range?.radiusKM == 16, "A 0.2-degree equatorial square needs a 16 km covering radius")
        check(feed.range?.center == APRSPosition(latitude: 0, longitude: 0), "The filter uses the chosen viewport center")
        check(feed.callsigns == ["N0CALL-IS"], "Existing exact sources remain normalized and deduplicated")
        let dateline = try APRSISMapFeedArea.subscription(for: region(0, 179.95, 0.2, 0.2), preserving: .init())
        check(dateline.range?.radiusKM == 16, "Date-line crossing must stay local rather than span the world")
        check(dateline.range?.center.longitude == 179.95, "The area center remains on the selected side of the date line")
        let negative = try APRSISMapFeedArea.subscription(for: region(0, -179.95, 0.2, 0.2), preserving: .init())
        check(negative.range?.radiusKM == dateline.range?.radiusKM, "East and west date-line coverage must agree")
        let polar = try APRSISMapFeedArea.subscription(for: region(89.9, 0, 0.1, 360), preserving: .init())
        check(polar.range?.radiusKM == 28, "A full-longitude polar band has a finite local covering circle")
        let pole = try APRSISMapFeedArea.subscription(for: region(90, 180, 0.2, 360), preserving: .init())
        check(pole.range?.radiusKM == 12, "Polar viewports clamp latitude edges to valid coordinates")
        let tiny = try APRSISMapFeedArea.subscription(for: region(40, -74, 0.00000001, 0.00000001), preserving: .init())
        check(tiny.range?.radiusKM == 1, "Tiny visible regions use the protocol's one-kilometer minimum")
        let invalidOldRange = APRSISSubscription(range: .init(center: .init(latitude: .nan, longitude: 0), radiusKM: 0), callsigns: ["N0CALL"])
        let replacement = try APRSISMapFeedArea.subscription(for: area, preserving: invalidOldRange)
        check(replacement.range?.radiusKM == 16 && replacement.callsigns == ["N0CALL"], "A new viewport can replace an invalid old draft area")
        for invalid in [region(.nan, 0, 1, 1), region(0, .infinity, 1, 1), region(91, 0, 1, 1),
                        region(0, -181, 1, 1), region(0, 0, 0, 1), region(0, 0, 1, 0),
                        region(0, 0, -1, 1), region(0, 0, 1, .nan), region(0, 0, 181, 1),
                        region(0, 0, 1, 361), region(0, 0, 30, 30), region(0, 0, 10, 360)] {
            reject(invalid)
        }
        reject(area, calls: (0..<33).map { "W\($0)ABC" })
        reject(area, calls: ["N0CALL\r\n#filter"])
        let route = APRSISActivityRoute()
        check(route.event == nil && route.source.isEmpty, "No notification route is manufactured at startup")
        route.open("n0call-is")
        check(route.source == "N0CALL-IS" && route.event != nil, "Internet notification routes accept alphanumeric SSIDs")
        let first = route.event
        route.open("N0CALL-IS")
        check(route.event != first, "A later notification for the same source creates a new navigation event")
        let previous = route.event
        route.open("N0CALL\nBAD")
        check(route.event == previous && route.source == "N0CALL-IS", "Malformed notification data cannot replace a valid route")
        route.open("n0call-0")
        check(route.source == "N0CALL", "Zero SSID matches the canonical Internet source")
        route.clear()
        check(route.event == nil, "Opening retained details consumes the navigation event without another connection")
        print("PASS: \(count) map-feed and notification-route assertions; covering radii, polar/date-line bounds, atomic source preservation and Internet-only station navigation. No network or radio.")
    }
}
