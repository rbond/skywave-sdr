import Foundation

/// A map-only query over retained position observations. It does not change
/// reception, the station's latest status packet, archives or transmit routing.
struct APRSMapFilter: Equatable, Sendable {
    enum Input: String, CaseIterable, Identifiable, Sendable {
        case all, rf, internet
        var id: Self { self }
        var label: String {
            switch self { case .all: "All inputs"; case .rf: "RF inputs"; case .internet: "APRS-IS" }
        }
        func includes(_ input: APRSReceiveSource?) -> Bool {
            switch self {
            case .all: true
            case .rf: input?.isRF == true
            case .internet: input?.isRF == false
            }
        }
    }
    enum MaximumAge: String, CaseIterable, Identifiable, Sendable {
        case any, minutes15, minutes30, minutes60
        var id: Self { self }
        var label: String {
            switch self { case .any: "Any age"; case .minutes15: "15 min"; case .minutes30: "30 min"; case .minutes60: "60 min" }
        }
        var interval: TimeInterval? {
            switch self { case .any: nil; case .minutes15: 900; case .minutes30: 1_800; case .minutes60: 3_600 }
        }
    }
    enum OldPresentation: String, CaseIterable, Identifiable, Sendable {
        case fade, hide
        var id: Self { self }
        var label: String { self == .fade ? "Fade old positions" : "Hide old positions" }
    }
    enum StationKind: String, CaseIterable, Identifiable, Sendable {
        case vehicles, weather, fixed, digipeaters, people, other
        var id: Self { self }
        var label: String {
            switch self {
            case .vehicles: "Vehicles"
            case .weather: "Weather"
            case .fixed: "Fixed stations"
            case .digipeaters: "Digipeaters"
            case .people: "People"
            case .other: "Other"
            }
        }
        /// Classify the reported symbol, including its actual table. A cached
        /// weather report or Internet path cannot change a position's type.
        static func kind(for symbol: String?) -> Self {
            guard let symbol, APRSPacket.validSymbol(symbol) else { return .other }
            let bytes = Array(symbol.utf8), code = Character(UnicodeScalar(bytes[1]))
            if bytes[0] == 47 {
                if code == "#" { return .digipeaters }
                if "_W@".contains(code) { return .weather }
                if "[)".contains(code) { return .people }
                if "'(*<=>CFOPRSUXY^abfgjksuv".contains(code) { return .vehicles }
                if "!$%&+-?ABHIKNT`]cdhmnortwyz".contains(code) { return .fixed }
            } else {
                if code == "#" { return .digipeaters }
                if "(*:<@BDFGHIJTUW[_`befgptwy{".contains(code) { return .weather }
                if ">OS^ksuv".contains(code) { return .vehicles }
                if "$&+-89?LNPRVXhrz".contains(code) { return .fixed }
            }
            return .other
        }
    }

    var input: Input = .all
    var maxAge: MaximumAge = .minutes30
    var oldPresentation: OldPresentation = .fade
    /// Empty means all types, including unavailable or unassigned symbols.
    var stationKinds: Set<StationKind> = []

    func includes(symbol: String?) -> Bool {
        stationKinds.isEmpty || stationKinds.contains(StationKind.kind(for: symbol))
    }

    func selectedPosition(from observations: [APRSStationHistory.PositionSample]) -> APRSStationHistory.PositionSample? {
        filteredTrail(from: observations).last
    }

    /// Source selection happens on position reports, never on a station's newer
    /// status packet or on Internet markers in its RF path.
    func filteredTrail(from observations: [APRSStationHistory.PositionSample]) -> [APRSStationHistory.PositionSample] {
        APRSStationHistory.PositionSample.ordered(observations.filter { $0.valid && input.includes($0.receivedVia) })
    }

    func filteredTrail(from observations: [APRSStationHistory.PositionSample], at date: Date) -> [APRSStationHistory.PositionSample] {
        filteredTrail(from: observations).filter { oldPresentation == .fade || !isOld(positionAt: $0.time, at: date) }
    }

    /// Unknown/future position times cannot pass a finite freshness cutoff.
    func isOld(positionAt: Date?, at date: Date) -> Bool {
        guard let interval = maxAge.interval else { return false }
        guard let positionAt, positionAt.timeIntervalSince1970.isFinite, date.timeIntervalSince1970.isFinite else { return true }
        let age = date.timeIntervalSince(positionAt)
        return age < -3 || age > interval
    }

    func isOld(_ station: APRSStationHistory.Station, at date: Date) -> Bool {
        isOld(positionAt: station.positionAt, at: date)
    }

    func mappedStations(from stations: [APRSStationHistory.Station], at date: Date) -> [APRSStationHistory.Station] {
        stations.compactMap { station in
            var result = station
            let observations = station.positionObservations
            if let selected = selectedPosition(from: observations) {
                guard oldPresentation == .fade || !isOld(positionAt: selected.time, at: date) else { return nil }
                guard includes(symbol: selected.symbol) else { return nil }
                result.position = selected.position
                result.trail = Array(filteredTrail(from: observations, at: date).suffix(32))
                result.latestPositions = nil
                return result
            }
            // A legacy cached coordinate without a timestamp/input remains
            // available under All, visibly old when a cutoff is active.
            guard input == .all, station.position?.valid == true,
                  oldPresentation == .fade || !isOld(positionAt: nil, at: date),
                  includes(symbol: nil) else { return nil }
            result.trail = []; result.latestPositions = nil
            return result
        }.sorted {
            if $0.packet.time != $1.packet.time { return $0.packet.time > $1.packet.time }
            return $0.id < $1.id
        }
    }
}


extension APRSMapFilter {
    /// Submitted positions are display-only. A genuine newer received position
    /// replaces the local marker; filters never turn it into a reception.
    func submittedBeacon(_ beacon: APRSSubmittedBeacon?, latestReceivedAt: Date?, at date: Date) -> APRSSubmittedBeacon? {
        guard let beacon, beacon.valid, input != .rf, includes(symbol: beacon.symbol),
              oldPresentation == .fade || !isOld(positionAt: beacon.submittedAt, at: date),
              latestReceivedAt.map({ $0 < beacon.submittedAt }) ?? true else { return nil }
        return beacon
    }
}
