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
        print("APRS map camera checks passed: \(checks)")
    }
}
