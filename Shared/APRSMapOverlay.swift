import Foundation

/// A view-only projection of independently owned histories. No receive/merge
/// method on a saved history, inbox, watchlist or radio is involved. In
/// particular, an Internet object's withdrawal cannot erase its RF observation.
enum APRSMapOverlay {
    typealias Station = APRSStationHistory.Station
    typealias PositionSample = APRSStationHistory.PositionSample

    /// Passing nil keeps the Internet layer out of the projection. Both sources
    /// retain their own archive bounds; there is no shared 500-station eviction.
    static func stations(radio: APRSStationHistory, internet: APRSStationHistory?) -> [Station] {
        let radioStations = liveStations(in: radio)
        var combined = Dictionary(uniqueKeysWithValues: radioStations.map { ($0.id, $0) })
        if let internet {
            for station in liveStations(in: internet) {
                if let existing = combined[station.id] { combined[station.id] = combine(existing, station) }
                else { combined[station.id] = station }
            }
        }
        return prioritized(Array(combined.values), radioIDs: Set(radioStations.map(\.id)))
    }

    /// Source and age filters apply to the combined position observations, not
    /// to the newest status packet. Restore radio priority after the filter's
    /// chronological sort, so a rendering cap cannot be consumed by newer
    /// Internet-only stations. Coordinates still follow the selected input.
    static func mappedStations(radio: APRSStationHistory, internet: APRSStationHistory?,
                               filter: APRSMapFilter, at date: Date) -> [Station] {
        let radioIDs = Set(liveStations(in: radio).map(\.id))
        let mapped = filter.mappedStations(from: stations(radio: radio, internet: internet), at: date)
        return prioritized(mapped, radioIDs: radioIDs)
    }

    private static func prioritized(_ stations: [Station], radioIDs: Set<String>) -> [Station] {
        stations.sorted {
            let leftRadio = radioIDs.contains($0.id), rightRadio = radioIDs.contains($1.id)
            if leftRadio != rightRadio { return leftRadio }
            if $0.packet.time != $1.packet.time { return $0.packet.time > $1.packet.time }
            return $0.id < $1.id
        }
    }

    private static func combine(_ radio: Station, _ internet: Station) -> Station {
        // Keep an actual packet and its original header. Never construct a path
        // from both receptions or guess the input of an older unknown sample.
        let internetNewer = internet.packet.time > radio.packet.time
        var result = internetNewer ? internet : radio
        let older = internetNewer ? radio : internet
        let observations = PositionSample.ordered(radio.positionObservations + internet.positionObservations)
        result.trail = Array(observations.suffix(32))
        result.latestPositions = latestPositions(in: observations)
        result.position = result.trail.last?.position ?? result.position ?? older.position
        result.weather = result.weather ?? older.weather
        result.lastRFHeardAt = [radio.lastRFHeardAt, internet.lastRFHeardAt].compactMap { $0 }.max()
        result.lastInternetHeardAt = [radio.lastInternetHeardAt, internet.lastInternetHeardAt].compactMap { $0 }.max()
        return result
    }

    private static func latestPositions(in observations: [PositionSample]) -> [PositionSample] {
        var buckets: [Int: PositionSample] = [:]
        for sample in PositionSample.ordered(observations) where sample.valid {
            let bucket = sample.receivedVia.map { $0.isRF ? 1 : 2 } ?? 0
            buckets[bucket] = sample
        }
        return PositionSample.ordered(Array(buckets.values))
    }

    private static func liveStations(in history: APRSStationHistory) -> [Station] {
        var withdrawals: [String: Date] = [:]
        for packet in history.recent where packet.isObjectRemoval && packet.time.timeIntervalSince1970.isFinite {
            withdrawals[packet.station] = max(withdrawals[packet.station] ?? packet.time, packet.time)
        }
        return history.stations.values.compactMap { station in
            guard !station.packet.isObjectRemoval else { return nil }
            guard let withdrawnAt = withdrawals[station.id] else { return station }
            // A delayed pre-withdrawal live packet can recreate a source's cache.
            // Ignore it only in that source; the other history is independent.
            guard station.packet.time > withdrawnAt else { return nil }
            var restored = station
            let observations = station.positionObservations.filter { $0.time > withdrawnAt }
            restored.trail = Array(PositionSample.ordered(observations).suffix(32))
            restored.latestPositions = latestPositions(in: observations)
            restored.position = restored.trail.last?.position
            return restored
        }
    }
}
