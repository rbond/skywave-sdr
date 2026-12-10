import Foundation
import MapKit

@main @MainActor struct APRSMapCameraCheck {
    static var checks = 0
    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        precondition(condition(), message); checks += 1
    }
    static func target(_ id: String, _ latitude: Double, _ longitude: Double) -> APRSMapTarget {
        .init(id: id, position: .init(latitude: latitude, longitude: longitude))
    }
    static func main() {
        let firstPacket = APRSPacket(tnc2: "N0LOCAL-7>APRS:>First retained packet")!
        let nextPacket = APRSPacket(tnc2: "N0LOCAL-7>APRS:>Another packet from the same station")!
        var history = APRSStationHistory(); history.receive(firstPacket); history.receive(nextPacket)
        let receivedIDs = history.recent.map(\.id)
        var selected: String?
        selected = APRSMapSelection.toggled(current: selected, selecting: firstPacket.station)
        expect(selected == "N0LOCAL-7", "The first station activation selects it")
        selected = APRSMapSelection.toggled(current: selected, selecting: firstPacket.station)
        expect(selected == nil, "Activating the selected station again clears the selection")
        selected = APRSMapSelection.toggled(current: selected, selecting: "N0OTHER-9")
        expect(selected == "N0OTHER-9", "A different station can be selected after deselection")
        selected = APRSMapSelection.toggled(current: selected, selecting: firstPacket.station)
        expect(selected == firstPacket.station, "Activating a different station replaces the current focus")
        selected = APRSMapSelection.toggled(current: selected, selecting: nextPacket.station)
        expect(selected == nil && firstPacket.id != nextPacket.id,
               "Packet rows share station focus, so another packet from that same station clears its focus")
        selected = APRSMapSelection.toggled(current: "N0LOCAL-7", selecting: "N0LOCAL-9")
        expect(selected == "N0LOCAL-9", "Distinct SSIDs remain distinct station selections")
        let submittedID = "submitted:N0LOCAL-7"
        selected = APRSMapSelection.toggled(current: firstPacket.station, selecting: submittedID)
        expect(selected == submittedID, "A submitted marker and a received station retain separate selection identities")
        selected = APRSMapSelection.toggled(current: selected, selecting: submittedID)
        expect(selected == nil, "Submitted markers support the same repeat-to-deselect behavior")
        var radioSelection: String? = "N0LOCAL-7"
        let internetSelection: String? = "N0LOCAL-7"
        radioSelection = APRSMapSelection.toggled(current: radioSelection, selecting: "N0LOCAL-7")
        expect(radioSelection == nil && internetSelection == "N0LOCAL-7", "Deselecting one map does not clear another map's focus")
        expect(history.recent.map(\.id) == receivedIDs && history.stations.count == 1,
               "Selection changes preserve received packets and station history")
        let local = target("LOCAL", 39.75, -104.99), distant = target("DISTANT", 42, -70)
        expect(APRSMapNavigation.region(fitting: []) == nil, "Empty maps must not jump to a fabricated region")
        expect(APRSMapNavigation.region(fitting: [target("BAD", .nan, 0)]) == nil, "Invalid positions must not affect the camera")
        let one = APRSMapNavigation.region(fitting: [local])!
        expect(abs(one.center.latitude - 39.75) < 0.00001, "A single station should be centered")
        expect(abs(one.center.longitude + 104.99) < 0.00001, "Western longitudes should remain western")
        expect(one.span.latitudeDelta >= 0.025 && one.span.longitudeDelta >= 0.025, "Single-station framing needs useful context")
        let pair = APRSMapNavigation.region(fitting: [local, distant])!
        expect(pair.span.latitudeDelta > 2.25, "Fit should include north/south extent and padding")
        expect(pair.span.longitudeDelta > 34.99, "Fit should include east/west extent and padding")
        let dateline = APRSMapNavigation.region(fitting: [target("E", 10, 179.9), target("W", 10, -179.9)])!
        expect(abs(abs(dateline.center.longitude) - 180) < 0.00001, "Date-line neighbors belong together")
        expect(dateline.span.longitudeDelta < 1, "Date-line neighbors must not cause a world view")
        let prime = APRSMapNavigation.region(fitting: [target("W", 0, -0.1), target("E", 0, 0.1)])!
        expect(abs(prime.center.longitude) < 0.00001, "Prime-meridian crossing should center near zero")
        expect(prime.span.longitudeDelta < 1, "Prime-meridian crossing should remain local")
        let poles = APRSMapNavigation.region(fitting: [target("N", 90, 180), target("S", -90, -180)])!
        expect(poles.center.latitude.isFinite && poles.span.latitudeDelta <= 170, "Polar inputs need finite MapKit camera bounds")
        var radio = APRSMapNavigation(), internet = APRSMapNavigation()
        radio.followingID = local.id; radio.setTracked(local.id, enabled: true)
        expect(internet.followingID == nil && internet.trackedIDs.isEmpty, "Radio and Internet map camera state must be independent")
        expect(radio.trackedTargets(in: [local, distant]) == [local], "Fit tracked must exclude untracked stations")
        expect(radio.trackedTargets(in: [distant]).isEmpty, "Filtered/capped positions cannot be put back by tracking")
        radio.reconcile(with: [local])
        expect(radio.followingID == local.id, "A retained followed station stays followed")
        radio.reconcile(with: [local], cameraMovedByUser: true)
        expect(radio.followingID == nil, "A report during a user pan must not re-arm or recenter following")
        radio.followingID = local.id
        radio.reconcile(with: [distant])
        expect(radio.followingID == nil, "Following stops when its reported position disappears from the map")
        expect(radio.trackedIDs == [local.id], "A temporarily hidden station can stay in the user's tracked list")
        radio.followingID = "BAD"; radio.reconcile(with: [target("BAD", 100, 0)])
        expect(radio.followingID == nil, "Invalid coordinates cannot keep following armed")
        for i in 0...APRSMapNavigation.maximumTracked { internet.setTracked("S\(i)", enabled: true) }
        expect(internet.trackedIDs.count == APRSMapNavigation.maximumTracked, "Tracked menu stays bounded")
        internet.setTracked("S0", enabled: false); internet.setTracked("NEW", enabled: true)
        expect(internet.trackedIDs.contains("NEW") && !internet.trackedIDs.contains("S0"), "Removing a tracked station frees capacity")
        radio = .init()
        expect(radio.followingID == nil && radio.trackedIDs.isEmpty, "Changing map source resets camera ownership state")
        controlChecks()
        print("APRS map camera checks passed: \(checks)")
    }

    static func controlChecks() {
        let visible = MKCoordinateRegion(center: .init(latitude: 37.5, longitude: 179.9),
            span: .init(latitudeDelta: 4, longitudeDelta: 6))
        let zoomed = APRSMapCameraPolicy.zoomed(visible, factor: 0.5)!
        expect(zoomed.center.latitude == visible.center.latitude && zoomed.center.longitude == visible.center.longitude,
               "Zooming preserves the viewed center, including beside the date line")
        expect(zoomed.span.latitudeDelta == 2 && zoomed.span.longitudeDelta == 3,
               "Zoom in halves both visible spans")
        let restored = APRSMapCameraPolicy.zoomed(zoomed, factor: 2)!
        expect(restored.span.latitudeDelta == visible.span.latitudeDelta && restored.span.longitudeDelta == visible.span.longitudeDelta,
               "Zoom out reverses an ordinary zoom in")

        let world = MKCoordinateRegion(center: .init(latitude: 0, longitude: 0),
            span: .init(latitudeDelta: 180, longitudeDelta: 360))
        expect(APRSMapCameraPolicy.isValid(world), "A native full-world viewport is a valid starting region")
        let boundedWorld = APRSMapCameraPolicy.zoomed(world, factor: 2)!
        expect(boundedWorld.span.latitudeDelta == 180 && boundedWorld.span.longitudeDelta == 360,
               "Zoom out stops at finite map-world bounds")
        let extremeOut = APRSMapCameraPolicy.zoomed(visible, factor: .greatestFiniteMagnitude)!
        expect(extremeOut.span.latitudeDelta == 180 && extremeOut.span.longitudeDelta == 360,
               "An extreme finite zoom-out factor cannot overflow a span")
        let extremeIn = APRSMapCameraPolicy.zoomed(visible, factor: .leastNonzeroMagnitude)!
        expect(extremeIn.span.latitudeDelta == APRSMapCameraPolicy.minimumSpan
            && extremeIn.span.longitudeDelta == APRSMapCameraPolicy.minimumSpan,
               "An extreme finite zoom-in factor cannot underflow the usable minimum")

        var repeated = visible
        for _ in 0..<1_000 { repeated = APRSMapCameraPolicy.zoomed(repeated, factor: 0.5)! }
        expect(APRSMapCameraPolicy.isValid(repeated) && repeated.span.latitudeDelta == APRSMapCameraPolicy.minimumSpan
            && repeated.span.longitudeDelta == APRSMapCameraPolicy.minimumSpan,
               "Repeated zoom-in clicks settle at the minimum without zero or nonfinite spans")
        for _ in 0..<1_000 { repeated = APRSMapCameraPolicy.zoomed(repeated, factor: 2)! }
        expect(APRSMapCameraPolicy.isValid(repeated) && repeated.span.latitudeDelta == 180 && repeated.span.longitudeDelta == 360,
               "Repeated zoom-out clicks settle at the world bounds")

        let subminimum = MKCoordinateRegion(center: visible.center,
            span: .init(latitudeDelta: 0.0001, longitudeDelta: 0.0002))
        let subminimumCenter = APRSMapCameraPolicy.centered(on: .init(latitude: 0, longitude: 0), preserving: subminimum)!
        expect(subminimumCenter.span.latitudeDelta == subminimum.span.latitudeDelta
            && subminimumCenter.span.longitudeDelta == subminimum.span.longitudeDelta,
               "Centering preserves a valid native viewport tighter than the button zoom floor")
        let subminimumIn = APRSMapCameraPolicy.zoomed(subminimum, factor: 0.5)!
        expect(subminimumIn.span.latitudeDelta == subminimum.span.latitudeDelta
            && subminimumIn.span.longitudeDelta == subminimum.span.longitudeDelta,
               "Zoom in at a subminimum native viewport stays there instead of zooming out")
        let subminimumOut = APRSMapCameraPolicy.zoomed(subminimum, factor: 2)!
        expect(subminimumOut.span.latitudeDelta == 0.0002 && subminimumOut.span.longitudeDelta == 0.0004,
               "Zoom out from a subminimum native viewport still scales by the requested factor")
        for latitudeSpan in [Double.leastNonzeroMagnitude, 0.0001, 0.0005, 1, 175, 180] {
            let region = MKCoordinateRegion(center: visible.center,
                span: .init(latitudeDelta: latitudeSpan, longitudeDelta: min(360, latitudeSpan * 2)))
            let inward = APRSMapCameraPolicy.zoomed(region, factor: 0.5)!
            let outward = APRSMapCameraPolicy.zoomed(region, factor: 2)!
            expect(inward.span.latitudeDelta <= region.span.latitudeDelta && inward.span.longitudeDelta <= region.span.longitudeDelta,
                   "Zoom in never widens a valid native viewport")
            expect(outward.span.latitudeDelta >= region.span.latitudeDelta && outward.span.longitudeDelta >= region.span.longitudeDelta,
                   "Zoom out never narrows a valid native viewport")
        }

        for factor in [Double.nan, .infinity, -.infinity, 0, -1] {
            expect(APRSMapCameraPolicy.zoomed(visible, factor: factor) == nil,
                   "Invalid zoom factors cannot produce a camera command")
        }
        let badRegions: [MKCoordinateRegion] = [
            .init(center: .init(latitude: .nan, longitude: 0), span: visible.span),
            .init(center: .init(latitude: 0, longitude: .infinity), span: visible.span),
            .init(center: .init(latitude: 91, longitude: 0), span: visible.span),
            .init(center: .init(latitude: 0, longitude: 181), span: visible.span),
            .init(center: visible.center, span: .init(latitudeDelta: .nan, longitudeDelta: 1)),
            .init(center: visible.center, span: .init(latitudeDelta: 1, longitudeDelta: .infinity)),
            .init(center: visible.center, span: .init(latitudeDelta: 0, longitudeDelta: 1)),
            .init(center: visible.center, span: .init(latitudeDelta: 1, longitudeDelta: -1)),
            .init(center: visible.center, span: .init(latitudeDelta: 181, longitudeDelta: 1)),
            .init(center: visible.center, span: .init(latitudeDelta: 1, longitudeDelta: 361))
        ]
        for region in badRegions {
            expect(!APRSMapCameraPolicy.isValid(region) && APRSMapCameraPolicy.zoomed(region, factor: 0.5) == nil,
                   "Invalid coordinates and spans cannot reach the map through zoom controls")
        }

        let known = APRSPosition(latitude: -33.9, longitude: 151.2)
        let centered = APRSMapCameraPolicy.centered(on: known, preserving: visible)!
        expect(centered.center.latitude == known.latitude && centered.center.longitude == known.longitude,
               "Center on location uses the supplied known coordinates")
        expect(centered.span.latitudeDelta == visible.span.latitudeDelta && centered.span.longitudeDelta == visible.span.longitudeDelta,
               "Center on location preserves the current zoom")
        let initial = APRSMapCameraPolicy.centered(on: known, preserving: nil)!
        expect(initial.span.latitudeDelta == 0.12 && initial.span.longitudeDelta == 0.12,
               "Center on location gives an automatic map useful local context")
        let recovered = APRSMapCameraPolicy.centered(on: known, preserving: badRegions[0])!
        expect(APRSMapCameraPolicy.isValid(recovered) && recovered.span.latitudeDelta == initial.span.latitudeDelta,
               "A known location can replace an invalid prior viewport with local context")
        expect(APRSMapCameraPolicy.centered(on: .init(latitude: .nan, longitude: 0), preserving: visible) == nil
            && APRSMapCameraPolicy.centered(on: .init(latitude: 0, longitude: 181), preserving: visible) == nil,
               "Unknown or invalid locations never fabricate a map center")
        let polar = APRSMapCameraPolicy.centered(on: .init(latitude: -90, longitude: -180), preserving: world)!
        expect(APRSMapCameraPolicy.isValid(polar) && polar.center.latitude == -90 && polar.center.longitude == -180
            && polar.span.latitudeDelta == 180 && polar.span.longitudeDelta == 360,
               "Polar and date-line positions remain finite with bounded retained world spans")
        var radioRegion = visible
        let internetRegion = visible
        radioRegion = APRSMapCameraPolicy.centered(on: known,
            preserving: APRSMapCameraPolicy.zoomed(radioRegion, factor: 0.5))!
        expect(radioRegion.center.latitude == known.latitude && internetRegion.center.latitude == visible.center.latitude
            && internetRegion.span.latitudeDelta == visible.span.latitudeDelta,
               "Camera commands for one map leave another map's viewport unchanged")
    }
}
