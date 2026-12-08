import Foundation

extension APRSMapFilter {
    /// Relay packets and displayed positions can come from different inputs.
    /// Never infer the position's provenance from the most recent status packet.
    func mappedStations(from stations: [RemoteAPRSStation], at date: Date) -> [RemoteAPRSStation] {
        stations.compactMap { station in
            var observations = (station.positionObservations ?? []) + (station.trail ?? [])
            if let latitude = station.latitude, let longitude = station.longitude, let time = station.positionAt {
                observations.append(.init(latitude: latitude, longitude: longitude, time: time,
                    receivedVia: station.positionReceivedVia, symbol: station.positionSymbol))
            }
            guard let selected = selectedPosition(from: observations.map(\.positionSample)) else {
                // Older Macs can omit both position time and input metadata.
                // Keep that position available only in the unfiltered All view.
                guard input == .all, station.latitude != nil, station.longitude != nil,
                      oldPresentation == .fade || maxAge == .any, includes(symbol: nil) else { return nil }
                var legacy = station
                legacy.positionSymbol = nil
                return legacy
            }
            guard oldPresentation != .hide || !isOld(positionAt: selected.time, at: date) else { return nil }
            guard includes(symbol: selected.symbol) else { return nil }
            let trail = filteredTrail(from: (station.trail ?? []).map(\.positionSample), at: date)
            return RemoteAPRSStation(id: station.id, source: station.source, heardAt: station.heardAt,
                latitude: selected.position.latitude, longitude: selected.position.longitude, positionAt: selected.time,
                detail: station.detail, weather: station.weather,
                trail: trail.map { .init(latitude: $0.position.latitude, longitude: $0.position.longitude,
                    time: $0.time, receivedVia: $0.receivedVia, symbol: $0.symbol) },
                reception: station.reception, receivedVia: station.receivedVia,
                lastRFHeardAt: station.lastRFHeardAt, lastInternetHeardAt: station.lastInternetHeardAt,
                positionReceivedVia: selected.receivedVia, positionObservations: station.positionObservations,
                positionSymbol: selected.symbol)
        }
    }
}

private extension RemoteAPRSTrailPoint {
    var positionSample: APRSStationHistory.PositionSample {
        .init(position: .init(latitude: latitude, longitude: longitude), time: time, receivedVia: receivedVia, symbol: symbol)
    }
}
