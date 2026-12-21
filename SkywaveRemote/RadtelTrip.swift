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

    enum Sort: String, CaseIterable {
        case newest = "Newest", nearest = "Nearest"
    }

    static let sortKey = "radtelCarPlaySort"
    static let ages: [APRSMapFilter.MaximumAge] = [.minutes15, .minutes30, .minutes60]
    static let groupKey = "radtelCarPlayGroup"
    static let ageKey = "radtelCarPlayAge"
    var sort: Sort
    var group: Group
    var age: APRSMapFilter.MaximumAge

    init(group: Group = .trip, age: APRSMapFilter.MaximumAge = .minutes30, sort: Sort = .newest) {
        self.sort = sort
        self.group = group
        self.age = Self.ages.contains(age) ? age : .minutes30
    }

    init(defaults: UserDefaults) {
        self.init(group: Group(rawValue: defaults.string(forKey: Self.groupKey) ?? "") ?? .trip,
                  age: .init(rawValue: defaults.string(forKey: Self.ageKey) ?? "") ?? .minutes30,
                  sort: Sort(rawValue: defaults.string(forKey: Self.sortKey) ?? "") ?? .newest)
    }
}

/// A page is always derived from one snapshot, including its range and next action.
struct RadtelTripPage<Item> {
    let items: [Item]
    let total: Int
    let index: Int
    let range: String
    let nextIndex: Int
    let buttonTitle: String?

    init(_ matches: [Item], index requested: Int, size: Int = RadtelTrip.pinLimit) {
        let limit = max(1, size)
        total = matches.count
        let last = max(0, total - 1) / limit
        index = min(max(0, requested), last)
        let start = index * limit
        items = Array(matches.dropFirst(start).prefix(limit))
        range = total == 0 ? "0 of 0" : "\(start + 1)–\(start + items.count) of \(total)"
        nextIndex = index < last ? index + 1 : 0
        buttonTitle = last == 0 ? nil : nextIndex == 0 ? "First \(limit)" : "Next \(limit)"
    }
}

struct RadtelTrip {
    struct Fix {
        let position: APRSPosition
        let time: Date
        let accuracy: Double

        func recent(at now: Date) -> APRSPosition? {
            guard position.valid, accuracy.isFinite, accuracy >= 0,
                  (-5...90).contains(now.timeIntervalSince(time)) else { return nil }
            return position
        }
    }

    struct Station: Equatable {
        let id: String
        let lastHeard: Date
        let pin: Pin?
    }

    struct Pin: Identifiable, Equatable {
        let id: String
        let position: APRSPosition
        let heard: Date
        let kind: APRSMapFilter.StationKind
        let favorite: Bool
        let meters: Double?

        var distance: String? { meters.map { String(format: "%.1f mi", $0 / 1_609.344) } }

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
    let options: RadtelTripOptions
    let effectiveSort: RadtelTripOptions.Sort
    let stations: [Station]
    var stationsHeard: Int { stations.count }
    let validPositions: Int
    let pins: [Pin]
    let heardFavorites: [String]
    let favoriteCount: Int

    init(history: APRSStationHistory, radioID: UUID, startedAt: Date, favorites: Set<String>,
         options: RadtelTripOptions, now: Date, fix: Fix? = nil) {
        self.options = options
        let origin = options.sort == .nearest ? fix?.recent(at: now) : nil
        effectiveSort = origin == nil ? .newest : .nearest
        let input = APRSReceiveSource(kind: .radtelBluetooth, radioID: radioID)
        let filter = APRSMapFilter(input: .rf, maxAge: options.age, oldPresentation: .hide)
        let stations = APRSMapOverlay.stations(radio: history, internet: nil)
        func recent(_ date: Date) -> Bool {
            date >= startedAt && !filter.isOld(positionAt: date, at: now)
        }
        // Count each retained station once, before type, viewport and pin limits.
        // A status packet counts as heard without refreshing an old position.
        var heard: [Station] = []
        var starred: [String] = []
        for station in stations {
            let packet = station.packet
            let position = station.positionObservations.last {
                $0.valid && $0.receivedVia == input && recent($0.time)
            }
            let packetTime = packet.receivedVia == input && recent(packet.time) ? packet.time : nil
            guard let lastHeard = packetTime ?? position?.time else { continue }
            let favorite = favorites.contains(station.id)
            if favorite { starred.append(station.id) }
            let pin = position.map { sample in
                Pin(id: station.id, position: sample.position, heard: sample.time,
                    kind: .kind(for: sample.symbol), favorite: favorite, meters: origin?.distance(to: sample.position))
            }
            heard.append(Station(id: station.id, lastHeard: lastHeard, pin: pin))
        }
        // Status-only stations stay in the list, after the distance-ranked stations.
        self.stations = heard.sorted {
            let a = $0.pin?.meters ?? .infinity, b = $1.pin?.meters ?? .infinity
            if a != b { return a < b }
            return $0.lastHeard == $1.lastHeard ? $0.id < $1.id : $0.lastHeard > $1.lastHeard
        }
        let positioned = heard.compactMap(\.pin)
        validPositions = positioned.count
        favoriteCount = favorites.count
        heardFavorites = starred
        pins = positioned.filter { options.group.includes($0.kind, favorite: $0.favorite) }.sorted {
            if let a = $0.meters, let b = $1.meters, a != b { return a < b }
            return $0.heard == $1.heard ? $0.id < $1.id : $0.heard > $1.heard
        }
    }

    /// Panning changes the eligible set before the page is selected.
    func page(_ index: Int, includes: (APRSPosition) -> Bool = { _ in true }) -> RadtelTripPage<Pin> {
        RadtelTripPage(pins.filter { includes($0.position) }, index: index)
    }
}
