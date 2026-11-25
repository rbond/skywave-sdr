import Foundation

struct SatelliteTransfer: Sendable {
    let id: UUID
    private(set) var nextIndex = 0
    private var count: Int?
    private(set) var records: [SatelliteRecord] = []
    private(set) var profiles: [SatelliteRadioProfile] = []
    private(set) var saved: [SatelliteSavedPass] = []
    private(set) var locations: [SatelliteSavedLocation] = []
    var complete: Bool { count == nextIndex }
    var progress: String { "Downloading from Mac: \(nextIndex) of \(count ?? 0)…" }

    mutating func accept(_ chunk: SatelliteCatalogChunk) throws {
        guard chunk.requestID == id, chunk.index == nextIndex, (1...2048).contains(chunk.count),
              chunk.index < chunk.count, count == nil || count == chunk.count,
              chunk.records.count + chunk.profiles.count + chunk.saved.count + (chunk.locations?.count ?? 0) <= 1,
              chunk.records.allSatisfy(\.valid), chunk.profiles.allSatisfy(\.valid), chunk.saved.allSatisfy(\.valid),
              records.count + chunk.records.count <= 1200, profiles.count + chunk.profiles.count <= 100,
              saved.count + chunk.saved.count <= 200, (chunk.locations ?? []).allSatisfy(\.valid),
              locations.count + (chunk.locations?.count ?? 0) <= 200 else {
            throw SatellitePlannerError.invalid("Invalid or out-of-order satellite download. Existing saved passes are unchanged.")
        }
        count = chunk.count; nextIndex += 1
        records += chunk.records; profiles += chunk.profiles; saved += chunk.saved; locations += chunk.locations ?? []
        guard Set(records.map(\.id)).count == records.count, Set(profiles.map(\.id)).count == profiles.count,
              Set(saved.map(\.id)).count == saved.count, Set(locations.map(\.id)).count == locations.count else { throw SatellitePlannerError.invalid("Duplicate records in satellite download.") }
    }

    static func chunks(id: UUID, library: SatelliteLibrary, includeLocations: Bool = false) -> [SatelliteCatalogChunk] {
        // One validated item per frame bounds encoded size even for long citations
        // and profiles with many bands. The pull protocol avoids transport queue bursts.
        let locations = includeLocations ? library.savedLocations : []
        let count = max(1, library.catalog.count + library.profiles.count + library.saved.count + locations.count)
        return (0..<count).map { index in
            let profileIndex = index - library.catalog.count
            let savedIndex = profileIndex - library.profiles.count
            let locationIndex = savedIndex - library.saved.count
            var bookmarks: [SatelliteSavedPass] = []
            if library.saved.indices.contains(savedIndex) {
                var bookmark = library.saved[savedIndex]
                // Reconstruct the complete track locally, instead of sending megabytes of coordinates.
                bookmark.pass.track = [bookmark.pass.track.first!, bookmark.pass.track.last!]
                bookmarks = [bookmark]
            }
            return .init(requestID: id, index: index, count: count,
                         records: library.catalog.indices.contains(index) ? [library.catalog[index]] : [],
                         profiles: library.profiles.indices.contains(profileIndex) ? [library.profiles[profileIndex]] : [], saved: bookmarks,
                         locations: locations.indices.contains(locationIndex) ? [locations[locationIndex]] : nil)
        }
    }
}
