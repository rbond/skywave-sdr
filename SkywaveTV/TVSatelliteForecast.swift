import Foundation

/// The Mac sends just the endpoints of each saved pass. Always propagate the
/// latest elements locally, including for sites recovered from saved passes.
struct TVSatelliteTarget: Equatable, Sendable {
    let record: SatelliteRecord
    let site: SatelliteObserver?

    static func preferred(in library: SatelliteLibrary, id: Int?) -> SatelliteRecord? {
        let records = library.catalog
        if let id, let selected = records.first(where: { $0.id == id }) { return selected }
        return records.first(where: { $0.id == 25544 }) ?? records.first
    }

    static func sites(in library: SatelliteLibrary) -> [SatelliteObserver] {
        var seen = Set<SatelliteObserver>()
        let candidates = [library.observer].compactMap { $0 } + library.savedLocations.map(\.observer)
            + library.saved.sorted(by: { $0.savedAt > $1.savedAt }).map(\.observer)
        return candidates.filter { seen.insert($0).inserted }
    }

    func predictor() throws -> SatellitePrediction {
        // The ground track is independent of the observer. Never show local
        // measurements or predict passes until an actual observer is available.
        try SatellitePrediction(record: record, observer: site ?? .init(latitude: 0, longitude: 0))
    }

    func forecast(at now: Date) async throws -> TVSatelliteForecast {
        let engine = try predictor()
        guard let epoch = record.elements.epoch, abs(now.timeIntervalSince(epoch)) < 30 * 86_400 else {
            throw SatellitePlannerError.invalid("Orbit data is out of date. Refresh the catalog on your Mac, then sync again.")
        }
        let current = try engine.point(at: now)
        let end = min(now.addingTimeInterval(86_400), epoch.addingTimeInterval(30 * 86_400 - 1))
        var track: [SatelliteTrackPoint] = []
        for seconds in stride(from: -1800, through: 3600, by: 30) {
            try Task.checkCancellation()
            let date = now.addingTimeInterval(Double(seconds))
            if abs(date.timeIntervalSince(epoch)) < 30 * 86_400 {
                track.append(try engine.point(at: date))
            }
        }
        // Include the peak of a pass that is already descending when the
        // tracker opens. Ignore any completed passes in the look-back window.
        let start = current.elevation >= 10
            ? max(now.addingTimeInterval(-5400), epoch.addingTimeInterval(-30 * 86_400 + 1))
            : now
        let passes = try site != nil && end > now
            ? engine.passes(satelliteID: record.id, from: start, until: end, minimumElevation: 10)
                .filter { $0.end > now }
            : []
        return TVSatelliteForecast(target: self, epoch: epoch, track: track, end: end, passes: passes)
    }
}

struct TVSatelliteForecast: Sendable {
    let target: TVSatelliteTarget
    let epoch: Date
    let track: [SatelliteTrackPoint]
    let end: Date
    let passes: [SatellitePass]

    static func countdown(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(interval.rounded(.up)))
        return String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
}
