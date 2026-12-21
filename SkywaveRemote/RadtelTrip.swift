import Foundation

/// Display preferences are independent of the phone's main map and radio configuration.
struct RadtelTripOptions: Equatable {
    enum Group: String, CaseIterable {
        case all = "All Stations"
        case trip = "Trip stations", vehicles = "Vehicles", weather = "Weather", favorites = "Favorites"

        func includes(_ kind: APRSMapFilter.StationKind, favorite: Bool) -> Bool {
            switch self {
            case .all: true
            case .trip: favorite || kind == .vehicles || kind == .weather
            case .vehicles: kind == .vehicles
            case .weather: kind == .weather
            case .favorites: favorite
            }
        }
    }

    static let ages: [APRSMapFilter.MaximumAge] = [.minutes15, .minutes30, .minutes60]
    static let groupKey = "radtelCarPlayGroup"
    static let ageKey = "radtelCarPlayAge"
    var group: Group
    var age: APRSMapFilter.MaximumAge

    init(group: Group = .trip, age: APRSMapFilter.MaximumAge = .minutes30) {
        self.group = group
        self.age = Self.ages.contains(age) ? age : .minutes30
    }

    init(defaults: UserDefaults) {
        self.init(group: Group(rawValue: defaults.string(forKey: Self.groupKey) ?? "") ?? .trip,
                  age: .init(rawValue: defaults.string(forKey: Self.ageKey) ?? "") ?? .minutes30)
    }
}

struct RadtelTrip {
    struct Pin: Identifiable, Equatable {
        let id: String
        let position: APRSPosition
        let heard: Date
        let kind: APRSMapFilter.StationKind
        let favorite: Bool

        var icon: String {
            if favorite { return "star.fill" }
            switch kind {
            case .vehicles: return "car.fill"
            case .weather: return "cloud.sun.fill"
            case .fixed: return "house.fill"
            case .digipeaters: return "antenna.radiowaves.left.and.right"
            case .people: return "figure.walk"
            case .other: return "mappin"
            }
        }
        var label: String {
            switch kind {
            case .vehicles: "Vehicle"
            case .weather: "Weather"
            case .fixed: "Fixed station"
            case .digipeaters: "Digipeater"
            case .people: "Person"
            case .other: "Other station"
            }
        }
    }

    static let pinLimit = 12
    let stationsHeard: Int
    let validPositions: Int
    let pins: [Pin]
    let heardFavorites: [String]
    let favoriteCount: Int

    init(history: APRSStationHistory, radioID: UUID, startedAt: Date, favorites: Set<String>,
         options: RadtelTripOptions, now: Date) {
        let input = APRSReceiveSource(kind: .radtelBluetooth, radioID: radioID)
        let filter = APRSMapFilter(input: .rf, maxAge: options.age, oldPresentation: .hide)
        let stations = APRSMapOverlay.stations(radio: history, internet: nil)
        func recent(_ date: Date) -> Bool {
            date >= startedAt && !filter.isOld(positionAt: date, at: now)
        }
        // Count each retained station once, before type, viewport and pin limits.
        // A status packet counts as heard without refreshing an old position.
        var heard = 0
        var starred: [String] = []
        var positioned: [Pin] = []
        for station in stations {
            let packet = station.packet
            let position = station.positionObservations.last {
                $0.valid && $0.receivedVia == input && recent($0.time)
            }
            guard position != nil || (packet.receivedVia == input && recent(packet.time)) else { continue }
            heard += 1
            let favorite = favorites.contains(station.id)
            if favorite { starred.append(station.id) }
            guard let position else { continue }
            positioned.append(Pin(id: station.id, position: position.position, heard: position.time,
                                  kind: .kind(for: position.symbol), favorite: favorite))
        }
        stationsHeard = heard
        validPositions = positioned.count
        favoriteCount = favorites.count
        heardFavorites = starred
        pins = positioned.filter { options.group.includes($0.kind, favorite: $0.favorite) }.sorted {
            $0.heard == $1.heard ? $0.id < $1.id : $0.heard > $1.heard
        }
    }

    /// Apply CarPlay's limit after panning so a busy area doesn't hide the rest of the trip.
    func visiblePins(includes: (APRSPosition) -> Bool = { _ in true }) -> [Pin] {
        Array(pins.filter { includes($0.position) }.prefix(Self.pinLimit))
    }
}
