import Foundation

enum APRSOfflineMapError: LocalizedError {
    case invalid(String)
    var errorDescription: String? { switch self { case .invalid(let text): text } }
}

struct APRSOfflineTile: Codable, Hashable, Sendable {
    let z: Int
    let x: Int
    let y: Int
    var valid: Bool { (0...22).contains(z) && x >= 0 && y >= 0 && x < (1 << z) && y < (1 << z) }
    var relativePath: String { "tiles/\(z)/\(x)/\(y).pbf" }
}

struct APRSOfflineBounds: Codable, Equatable, Sendable {
    static let latitudeLimit = 85.05112878
    let south: Double
    let north: Double
    let west: Double
    let east: Double
    var longitudeSpan: Double { east > west ? east - west : 360 + east - west }
    var valid: Bool {
        [south, north, west, east].allSatisfy(\.isFinite)
            && south >= -Self.latitudeLimit && north <= Self.latitudeLimit && north > south
            && (-180...180).contains(west) && (-180...180).contains(east)
            && west != east && longitudeSpan > 0 && longitudeSpan <= 360
    }
}

enum APRSOfflineDetail: String, Codable, CaseIterable, Identifiable, Sendable {
    case overview, street
    var id: Self { self }
    var label: String { self == .overview ? "Overview" : "Street detail" }
    var maxZoom: Int { self == .overview ? 12 : 14 }
}

struct APRSOfflineMapPlan: Equatable, Sendable {
    static let maximumTiles = 3_000
    static let maximumBytes: Int64 = 50_000_000
    static let maximumPackages = 10
    let bounds: APRSOfflineBounds
    let detail: APRSOfflineDetail
    let tiles: [APRSOfflineTile]
    /// Vector tiles vary substantially by density; the actual byte cap is
    /// enforced during transfer and a failed partial area is never published.
    var estimatedBytes: Int64 { Int64(tiles.count) * 150_000 }

    static func make(bounds: APRSOfflineBounds, detail: APRSOfflineDetail) throws -> Self {
        guard bounds.valid else { throw APRSOfflineMapError.invalid("Choose a valid map area between the Mercator latitude limits (85° south and north).") }
        var tiles: [APRSOfflineTile] = []
        for z in 0...detail.maxZoom {
            let n = 1 << z
            func x(_ longitude: Double) -> Int { min(n - 1, max(0, Int(floor((longitude + 180) / 360 * Double(n))))) }
            func y(_ latitude: Double) -> Int {
                let radians = latitude * .pi / 180
                return min(n - 1, max(0, Int(floor((1 - asinh(tan(radians)) / .pi) / 2 * Double(n)))))
            }
            let rows = y(bounds.north)...y(bounds.south)
            let columns: [ClosedRange<Int>] = bounds.east > bounds.west
                ? [x(bounds.west)...x(bounds.east)] : [x(bounds.west)...(n - 1), 0...x(bounds.east)]
            var seen: Set<APRSOfflineTile> = []
            for range in columns {
                let count = Int64(range.count) * Int64(rows.count)
                guard count <= Int64(maximumTiles) else { throw tooLarge }
                for column in range {
                    for row in rows {
                        let tile = APRSOfflineTile(z: z, x: column, y: row)
                        if seen.insert(tile).inserted { tiles.append(tile) }
                        guard tiles.count <= maximumTiles else { throw tooLarge }
                    }
                }
            }
        }
        return .init(bounds: bounds, detail: detail, tiles: tiles)
    }
    private static var tooLarge: APRSOfflineMapError {
        .invalid("This area exceeds 3,000 tiles. Choose a smaller area or Overview detail. You can start separate downloads for other areas.")
    }
}

/// References an existing app location; the saved name is a display fallback
/// when that location is renamed, removed, or unavailable to another caller.
struct APRSOfflineMapLocation: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    var valid: Bool {
        !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && id.utf8.count <= 160
            && !id.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
            && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.utf8.count <= 320
            && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}

enum APRSOfflineMapPurpose: Sendable {
    case aprs, hdWeather
}

struct APRSOfflineMapPackage: Codable, Identifiable, Equatable, Sendable {
    var formatVersion = 1
    let id: UUID
    var name: String
    let bounds: APRSOfflineBounds
    let minZoom: Int
    let maxZoom: Int
    let tileCount: Int
    let byteCount: Int64
    let downloadedAt: Date
    let sourceTemplate: String
    /// Optional so packages downloaded before location association still load.
    var location: APRSOfflineMapLocation? = nil
    var valid: Bool {
        formatVersion == 1 && Self.validName(name) && bounds.valid && minZoom == 0 && (0...14).contains(maxZoom)
            && (1...APRSOfflineMapPlan.maximumTiles).contains(tileCount)
            && byteCount > 0 && byteCount <= APRSOfflineMapPlan.maximumBytes
            && downloadedAt.timeIntervalSince1970.isFinite
            && APRSOfflineProvider.validTemplate(sourceTemplate)
            && (location?.valid ?? true)
    }
    static func validName(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.utf8.count <= 80
            && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}

struct APRSOfflineTileSource: Equatable, Sendable {
    let package: APRSOfflineMapPackage
    let directory: URL
}

struct APRSOfflineDownloadProgress: Equatable, Sendable {
    let name: String
    let completedTiles: Int
    let totalTiles: Int
    let bytes: Int64
}

enum APRSOfflineProvider {
    static let metadataURL = URL(string: "https://tiles.openfreemap.org/planet")!
    static let attribution = "OpenFreeMap · © OpenMapTiles · © OpenStreetMap contributors"
    static let userAgent = "Skywave/1.0 (APRS offline maps; https://github.com/rbond/skywave-sdr)"
    static func validURL(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "tiles.openfreemap.org" && url.port == nil
            && url.user == nil && url.password == nil && url.fragment == nil && url.query == nil
    }
    static func validTemplate(_ text: String) -> Bool {
        guard text.utf8.count <= 512, text.contains("/{z}/{x}/{y}.pbf"),
              let url = URL(string: text.replacingOccurrences(of: "{z}", with: "0")
                .replacingOccurrences(of: "{x}", with: "0").replacingOccurrences(of: "{y}", with: "0")),
              validURL(url), url.path.hasPrefix("/planet/") else { return false }
        return !url.path.contains("..") && !text.contains("%")
    }
    static func tileURL(template: String, tile: APRSOfflineTile) throws -> URL {
        guard tile.valid, tile.z <= 14, validTemplate(template),
              let url = URL(string: template.replacingOccurrences(of: "{z}", with: String(tile.z))
                .replacingOccurrences(of: "{x}", with: String(tile.x)).replacingOccurrences(of: "{y}", with: String(tile.y))) else {
            throw APRSOfflineMapError.invalid("The map service supplied an unsupported tile address.")
        }
        return url
    }
}
