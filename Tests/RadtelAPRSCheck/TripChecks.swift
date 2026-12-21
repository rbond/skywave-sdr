import Foundation
@testable import SkywaveSDR

func checkRadtelTrip() -> Int {
    var checks = 0
    func check(_ result: Bool, _ message: String) {
        precondition(result, message)
        checks += 1
    }
    let id = UUID(), now = Date(timeIntervalSince1970: 10_000)
    let radio = APRSReceiveSource(kind: .radtelBluetooth, radioID: id)
    var history = APRSStationHistory()
    func hear(_ call: String, _ seconds: Double, _ body: String = "!3400.00N/08400.00W>", via: APRSReceiveSource? = nil) {
        let packet = APRSPacket(tnc2: "\(call)>APRS:\(body)", time: now.addingTimeInterval(-seconds))!
        history.receive(packet.received(on: via ?? radio))
    }
    func trip(_ group: RadtelTripOptions.Group = .trip, _ age: APRSMapFilter.MaximumAge = .minutes30) -> RadtelTrip {
        RadtelTrip(history: history, radioID: id, startedAt: now.addingTimeInterval(-2400),
                   favorites: ["N0FIX", "N0OLD"], options: .init(group: group, age: age), now: now)
    }
    check(trip(.all).stationsHeard == 0 && trip(.all).validPositions == 0, "New trip has no stations")
    hear("N0CAR", 900)
    hear("N0WX", 910, "!3500.00N/08400.00W_")
    hear("N0FIX", 15, "!3500.00N/08400.00W-")
    hear("N0BASE", 1, "!3500.00N/08400.00W-")
    hear("N0OLD", 1801)
    hear("N0OLD", 0, ">status")
    hear("N0PAST", 2401)
    hear("N0TIME", -10)
    hear("N0NET", 14, via: .init(kind: .aprsIS))
    hear("N0USB", 13, via: .init(kind: .radtelUSB, radioID: id))
    hear("N0ELSE", 12, via: .init(kind: .radtelBluetooth, radioID: UUID()))
    check(trip().pins.map(\.id) == ["N0FIX", "N0CAR", "N0WX"], "Trip filters input, identity, date and station kind")
    check(trip(.vehicles, .minutes15).pins.map(\.id) == ["N0CAR"], "Includes exact cutoff")
    check(trip(.weather, .minutes15).pins.isEmpty && trip(.weather).pins.first?.id == "N0WX", "Weather filter follows position age")
    check(trip(.favorites).pins.map(\.id) == ["N0FIX"] && trip().heardFavorites == ["N0OLD", "N0FIX"],
          "Status counts for the check without refreshing coordinates")
    check(trip(.favorites, .minutes60).pins.last?.heard == now.addingTimeInterval(-1801), "Wider window preserves actual position time")
    check(trip(.vehicles, .minutes60).pins.count == 2, "No positions before connection start or from another receiver")
    check(RadtelTripOptions(age: .any).age == .minutes30, "CarPlay always has a finite age limit")
    check(trip().stationsHeard == 5 && trip().validPositions == 4 && trip().pins.count == 3,
          "Heard, valid and group matches are distinct, excluding other sources and trips")
    check(trip(.all).pins.map(\.id) == ["N0BASE", "N0FIX", "N0CAR", "N0WX"],
          "All Stations includes non-favorite fixed stations")
    check(trip(.weather, .minutes15).stationsHeard == 4 && trip(.weather, .minutes15).validPositions == 3,
          "The time window applies independently to packets and positions even with no group matches")
    check(trip(.favorites, .minutes60).stationsHeard == 5 && trip(.favorites, .minutes60).validPositions == 5,
          "A wider window recovers positions without counting previous sessions")
    for index in 0..<16 { hear("V\(100 + index)", Double(index)) }
    let many = trip()
    check(many.page(0).items.count == 12 && many.page(0).items.last?.id == "V111", "Newest 12 positions first")
    check(many.page(0, includes: { $0.latitude > 34.5 }).items.map(\.id) == ["N0FIX", "N0WX"], "Region selection precedes the pin cap")
    check(many.stationsHeard == 21 && many.validPositions == 20 && many.pins.count == 19,
          "The pin cap and viewport do not change the breakdown")
    hear("N0DIG", 100, "!3400.00N/08400.00W#")
    hear("N0WALK", 100, "!3400.00N/08400.00W[")
    hear("N0UNK", 100, "!3400.00N/08400.00W~")
    hear("N0NOTE", 10, ">no coordinates")
    hear("N0NOTE", 3, ">another status")
    hear("N0CAR", 6, "!3500.00N/08400.00W>")
    hear("N0CAR", 2, ">still driving")
    let all = trip(.all)
    check(all.stationsHeard == 25 && all.validPositions == 23 && all.pins.count == 23,
          "Repeated packets and status updates count once per station")
    check(Set(all.pins.map(\.kind)) == Set(APRSMapFilter.StationKind.allCases),
          "All Stations covers every APRS symbol group")
    check(all.pins.first { $0.id == "N0CAR" }?.heard == now.addingTimeInterval(-6),
          "A later status leaves the latest position time intact")
    check(all.pins.first { $0.id == "N0DIG" }?.label == "Digipeater"
          && all.pins.first { $0.id == "N0WALK" }?.icon == "figure.walk"
          && all.pins.first { $0.id == "N0UNK" }?.label == "Other station",
          "Non-vehicle reports keep their own labels and icons")
    for group in RadtelTripOptions.Group.allCases {
        let filtered = trip(group)
        check(filtered.stationsHeard == all.stationsHeard && filtered.validPositions == all.validPositions,
              "Changing station type never changes reception totals")
    }
    let name = "RadtelTripChecks.\(UUID())"
    let settings = UserDefaults(suiteName: name)!
    defer { settings.removePersistentDomain(forName: name) }
    check(RadtelTripOptions(defaults: settings).group == .trip, "Keep the existing default")
    settings.set("All Stations", forKey: RadtelTripOptions.groupKey)
    check(RadtelTripOptions(defaults: settings).group == .all, "CarPlay reads the iPhone's saved All Stations choice")
    check(RadtelTripOptions(defaults: settings).sort == .newest, "Existing installations keep Newest")
    settings.set("Nearest", forKey: RadtelTripOptions.sortKey)
    let nearest = RadtelTripOptions(defaults: settings)
    check(nearest.sort == .nearest && nearest.group == .all, "Shared sort preserves All Stations")
    func sortedTrip(_ fix: RadtelTrip.Fix?) -> RadtelTrip {
        RadtelTrip(history: history, radioID: id, startedAt: now.addingTimeInterval(-2400),
                   favorites: ["N0FIX", "N0OLD"], options: nearest, now: now, fix: fix)
    }
    let here = APRSPosition(latitude: 35, longitude: -84)
    let near = sortedTrip(.init(position: here, time: now, accuracy: 30))
    check(near.effectiveSort == .nearest && near.pins.prefix(4).map(\.id) == ["N0BASE", "N0CAR", "N0FIX", "N0WX"],
          "Distance precedes age and breaks ties by position time")
    check(near.pins.first?.meters == 0 && (near.pins.last?.meters ?? 0) > 100_000,
          "Distance is measured from the device")
    check(near.stations.count == 25 && Set(near.stations.suffix(2).map(\.id)) == ["N0OLD", "N0NOTE"],
          "Heard list includes stations without a position after distance-ranked stations")
    check(trip(.weather).stations == all.stations && all.stations.first { $0.id == "N0CAR" }?.lastHeard == now.addingTimeInterval(-2),
          "Heard list ignores map filters and shows latest reception")
    for fix: RadtelTrip.Fix? in [nil, .init(position: here, time: now.addingTimeInterval(-91), accuracy: 10),
                                .init(position: here, time: now.addingTimeInterval(30), accuracy: 10),
                                .init(position: here, time: now, accuracy: -1),
                                .init(position: .init(latitude: .nan, longitude: 0), time: now, accuracy: 5)] {
        let fallback = sortedTrip(fix)
        check(fallback.effectiveSort == .newest && fallback.pins == all.pins,
              "Missing, stale or invalid locations safely use Newest")
    }
    let first = near.page(0), second = near.page(first.nextIndex)
    check(first.range == "1–12 of 23" && first.buttonTitle == "Next 12" && second.range == "13–23 of 23",
          "Page shows its range and partial final page")
    check(first.items + second.items == near.pins && second.nextIndex == 0 && second.buttonTitle == "First 12",
          "Next and First cover each match once")
    check(near.page(1) { $0.latitude > 34.5 }.items.count == 4 && near.page(1) { $0.latitude > 34.5 }.buttonTitle == nil,
          "Panning to a smaller set clamps the page and hides paging")
    check(near.page(2) { _ in false }.items.isEmpty && near.page(2) { _ in false }.index == 0,
          "No positions in the viewport")
    for count in [0, 1, 11, 12, 13, 24, 25, 500] {
        let ids = Array(0..<count)
        var seen: [Int] = []
        var page = RadtelTripPage(ids, index: 0)
        for _ in 0..<max(1, (count + 11) / 12) {
            seen += page.items
            page = RadtelTripPage(ids, index: page.nextIndex)
        }
        check(seen == ids && page.index == 0 && (page.buttonTitle == nil) == (count <= 12),
              "All pages are reachable, bounded and wrap at the end")
    }
    check(RadtelTripPage(near.stations, index: 2, size: 10).items.count == 5,
          "Heard list honors smaller car display limits")
    return checks
}
