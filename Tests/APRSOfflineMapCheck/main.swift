import Foundation

actor FakeMaps: APRSOfflineHTTPTransport {
    let tile: Data
    let delay: UInt64
    let failAt: Int?
    var requests = 0, active = 0, maximumActive = 0
    var deliveredBytes: Int64 = 0
    init(tile: Data, delay: UInt64 = 1_000_000, failAt: Int? = nil) { self.tile = tile; self.delay = delay; self.failAt = failAt }
    func data(from url: URL, maximumBytes: Int) async throws -> Data {
        requests += 1
        if url == APRSOfflineProvider.metadataURL {
            return Data(#"{"tiles":["https://tiles.openfreemap.org/planet/test/{z}/{x}/{y}.pbf"],"minzoom":0,"maxzoom":14}"#.utf8)
        }
        let count = requests
        active += 1; maximumActive = max(maximumActive, active)
        defer { active -= 1 }
        try await Task.sleep(nanoseconds: delay)
        if count == failAt { throw APRSOfflineMapError.invalid("Simulated transfer failure") }
        guard tile.count <= maximumBytes else { throw APRSOfflineMapError.invalid("Simulated response size limit") }
        deliveredBytes += Int64(tile.count)
        return tile
    }
}

@main @MainActor struct OfflineMapChecks {
    static var checks = 0
    static func check(_ value: @autoclosure () -> Bool, _ message: String) { precondition(value(), message); checks += 1 }
    static let bounds = APRSOfflineBounds(south: 39.7400, north: 39.7401, west: -104.9901, east: -104.9900)
    static func wait(_ store: APRSOfflineMapStore, attempts: Int = 2_000) async throws {
        for _ in 0..<attempts {
            if store.downloadProgress == nil { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        preconditionFailure("Download did not finish or cancel")
    }
    static func main() async throws {
        try await checkOfflineHTTPClient { check($0, $1) }
        let root = URL(fileURLWithPath: ".build/offline-map-store-check/data", isDirectory: true).appendingPathComponent(UUID().uuidString)
        let suite = "APRSOfflineQA." + UUID().uuidString, prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }
        let plan = try APRSOfflineMapPlan.make(bounds: bounds, detail: .street)
        check(plan.tiles.count >= 15 && plan.tiles.count <= 60, "A small street area includes a bounded complete zoom pyramid")
        check(Set(plan.tiles).count == plan.tiles.count && plan.tiles.allSatisfy(\.valid), "Plan has canonical unique tiles")
        check(Set(plan.tiles.map(\.z)) == Set(0...14), "Every saved area has useful low zoom fallback")
        let crossing = APRSOfflineBounds(south: -0.001, north: 0.001, west: 179.999, east: -179.999)
        let dateLine = try APRSOfflineMapPlan.make(bounds: crossing, detail: .street)
        check(dateLine.tiles.count < 100, "Date-line crossing downloads the narrow area rather than most of the planet")
        check(dateLine.tiles.contains { $0.z == 14 && $0.x == 0 } && dateLine.tiles.contains { $0.z == 14 && $0.x == 16383 }, "Both sides of the date line are included")
        for bad in [APRSOfflineBounds(south: .nan, north: 40, west: -105, east: -104),
                    .init(south: -90, north: 90, west: -180, east: 180),
                    .init(south: 40, north: 39, west: -105, east: -104),
                    .init(south: 39, north: 40, west: -105, east: -105)] {
            check((try? APRSOfflineMapPlan.make(bounds: bad, detail: .street)) == nil, "Invalid bounds cannot allocate a tile pyramid")
        }
        check((try? APRSOfflineMapPlan.make(bounds: .init(south: -80, north: 80, west: -180, east: 180), detail: .street)) == nil,
              "Oversized plans are refused before allocation/network activity")
        check(!APRSOfflineProvider.validTemplate("https://example.com/planet/{z}/{x}/{y}.pbf"), "Only the documented map provider is permitted")
        check(!APRSOfflineProvider.validTemplate("http://tiles.openfreemap.org/planet/{z}/{x}/{y}.pbf"), "Unencrypted tile sources are refused")
        check(!APRSOfflineProvider.validTemplate("https://tiles.openfreemap.org/planet/../{z}/{x}/{y}.pbf"), "Noncanonical path is refused")
        check(!APRSOfflineMapPackage.validName("bad\nname") && !APRSOfflineMapPackage.validName(String(repeating: "X", count: 81)), "Names remain bounded and printable")

        let fixture = try Data(contentsOf: URL(fileURLWithPath: "Tests/APRSOfflineVectorCheck/Fixtures/denver-13-1706-3108.pbf"))
        let fake = FakeMaps(tile: fixture)
        let store = APRSOfflineMapStore(directory: root, preferences: prefs, transport: fake)
        let home = APRSOfflineMapLocation(id: "receiver-profile:home", name: "Home")
        let field = APRSOfflineMapLocation(id: "receiver-profile:field", name: "Field site")
        let invalidLocation = APRSOfflineMapLocation(id: "", name: "Home")
        check(home.valid && !invalidLocation.valid && !APRSOfflineMapLocation(id: "home", name: "Bad\nname").valid,
              "Location associations keep a bounded printable identity and display name")
        check(store.packages.isEmpty && !store.useOfflineMaps, "Opening maps never starts a download or changes display mode")
        check((try? store.startDownload(name: "Invalid location", bounds: bounds, detail: .street, location: invalidLocation)) == nil
              && store.downloadProgress == nil, "Invalid location metadata cannot start a download")
        let requestsAfterInvalidLocation = await fake.requests
        check(requestsAfterInvalidLocation == 0, "Invalid location metadata is refused before contacting the provider")
        try store.startDownload(name: "  Denver  ", bounds: bounds, detail: .street, location: home)
        check(store.downloadProgress != nil && store.packages.isEmpty, "Partial downloads are not published as ready maps")
        try await wait(store)
        check(store.error == nil && store.packages.count == 1, "A complete validated area is published")
        let package = store.packages[0]
        check(package.name == "Denver" && package.tileCount == plan.tiles.count, "Stored metadata describes actual area and completed tiles")
        check(package.location == home && package.formatVersion == 1,
              "Downloads retain the chosen existing location without changing the package format")
        var legacyObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(package)) as! [String: Any]
        legacyObject.removeValue(forKey: "location")
        let legacyPackage = try JSONDecoder().decode(APRSOfflineMapPackage.self, from: JSONSerialization.data(withJSONObject: legacyObject))
        check(legacyPackage.location == nil && legacyPackage.valid && legacyPackage.id == package.id,
              "Previously downloaded packages without location metadata remain valid and unassigned")
        check(package.byteCount == Int64(fixture.count * plan.tiles.count), "Stored byte count matches actual tile data")
        let maximumActive = await fake.maximumActive
        check(maximumActive > 1 && maximumActive <= 3, "Actual download request concurrency stays within provider limit")
        check(store.sources.count == 1 && !store.useOfflineMaps, "Downloading alone does not switch map modes")
        let requestsBeforeReload = await fake.requests
        let saved = APRSOfflineMapStore(directory: root, preferences: prefs, transport: fake)
        let requestsAfterReload = await fake.requests
        check(saved.packages == store.packages, "Downloaded areas survive a new store without network access")
        check(saved.packages.first?.location == home, "Location association survives app/store reload")
        check(requestsBeforeReload == requestsAfterReload, "Restoring saved maps makes no map-server requests")
        try store.rename(id: package.id, name: "Field day")
        check(store.packages[0].name == "Field day" && store.packages[0].location == home,
              "Renaming an area preserves its location association")
        try store.setLocation(id: package.id, location: field)
        let reassigned = APRSOfflineMapStore(directory: root, preferences: prefs, transport: fake)
        check(store.packages[0].location == field && reassigned.packages[0].location == field,
              "Reassigning a saved map to another existing location persists immediately")
        check((try? store.setLocation(id: package.id, location: invalidLocation)) == nil && store.packages[0].location == field,
              "Invalid reassignment preserves the existing association")
        let afterInvalidReassignment = APRSOfflineMapStore(directory: root, preferences: prefs, transport: fake)
        check(afterInvalidReassignment.packages[0].location == field && afterInvalidReassignment.unreadablePackageIDs.isEmpty,
              "Invalid reassignment leaves readable on-disk metadata intact")
        try store.setLocation(id: package.id, location: nil)
        let unassigned = APRSOfflineMapStore(directory: root, preferences: prefs, transport: fake)
        check(store.packages[0].location == nil && unassigned.packages[0].location == nil,
              "Clearing a map's location persists without deleting its area")
        let requestsAfterLocationChanges = await fake.requests
        let retainedTile = try Data(contentsOf: root.appendingPathComponent(package.id.uuidString).appendingPathComponent(plan.tiles[0].relativePath))
        check(requestsAfterLocationChanges == requestsBeforeReload && retainedTile == fixture,
              "Location changes preserve downloaded tiles and make no provider requests")
        store.useOfflineMaps = true
        check(prefs.bool(forKey: "aprs.offlineMaps.useDownloaded"), "Offline display preference is device-local and persistent")
        store.setForeground(false)
        check((try? store.startDownload(name: "Background", bounds: bounds, detail: .street)) == nil && store.downloadProgress == nil,
              "Background state refuses new download work")
        store.setForeground(true)
        try store.remove(id: package.id)
        check(store.packages.isEmpty && !FileManager.default.fileExists(atPath: root.appendingPathComponent(package.id.uuidString).path), "Delete removes only that downloaded area")

        let slow = FakeMaps(tile: fixture, delay: 1_000_000_000)
        let cancelStore = APRSOfflineMapStore(directory: root, preferences: prefs, transport: slow)
        try cancelStore.startDownload(name: "Cancel", bounds: bounds, detail: .street)
        try await Task.sleep(for: .milliseconds(30)); cancelStore.setForeground(false)
        try await wait(cancelStore)
        check(cancelStore.packages.isEmpty && cancelStore.error == nil, "Background cancellation does not claim a completed area")
        let leftovers = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        check(!leftovers.contains { $0.lastPathComponent.hasPrefix(".partial-") }, "Cancellation cleans only unfinished staging data")

        let failing = APRSOfflineMapStore(directory: root, preferences: prefs, transport: FakeMaps(tile: fixture, failAt: 3))
        try failing.startDownload(name: "Failure", bounds: bounds, detail: .street)
        try await wait(failing)
        check(failing.packages.isEmpty && failing.error != nil, "Transfer errors preserve atomic ready-map semantics")
        // A valid unknown protobuf field pads a real tile to1MB without
        // inventing geometry. The transfer budget includes in-flight requests.
        var padded = fixture
        let paddingCount = 1_000_000 - fixture.count - 5
        padded.append(contentsOf: [0xfa, 0x01])
        var length = UInt64(paddingCount)
        repeat { padded.append(UInt8(length & 127) | (length > 127 ? 128 : 0)); length >>= 7 } while length > 0
        padded.append(Data(repeating: 0, count: paddingCount))
        try APRSOfflineVectorTile.validate(padded)
        let budgetTransport = FakeMaps(tile: padded, delay: 0)
        let budgetStore = APRSOfflineMapStore(directory: root, preferences: prefs, transport: budgetTransport)
        try budgetStore.startDownload(name: "Byte budget", bounds: .init(south: 39.70, north: 39.80, west: -105.05, east: -104.95), detail: .street)
        try await wait(budgetStore, attempts: 20_000)
        let delivered = await budgetTransport.deliveredBytes
        check(budgetStore.packages.isEmpty && budgetStore.error != nil, "A transfer that would exceed50MB never publishes a ready map")
        check(delivered > 40_000_000 && delivered <= APRSOfflineMapPlan.maximumBytes, "Actual responses including in-flight requests respect the byte budget")
        let corruptID = UUID(), corruptFolder = root.appendingPathComponent(corruptID.uuidString)
        try FileManager.default.createDirectory(at: corruptFolder, withIntermediateDirectories: true)
        try Data("bad metadata".utf8).write(to: corruptFolder.appendingPathComponent("package.json"))
        let recovered = APRSOfflineMapStore(directory: root, preferences: prefs, transport: fake)
        check(recovered.unreadablePackageIDs == [corruptID] && FileManager.default.fileExists(atPath: corruptFolder.path), "Malformed saved metadata remains visible for explicit removal without erasing data")
        try recovered.remove(id: corruptID)
        check(recovered.unreadablePackageIDs.isEmpty, "Explicit removal can clean an unreadable area")

        let denseFixture = try Data(contentsOf: URL(fileURLWithPath: "Tests/APRSOfflineVectorCheck/Fixtures/north-atlantic-2-1-1.pbf"))
        let denseStore = APRSOfflineMapStore(directory: root.appendingPathComponent("dense-dictionary"),
            preferences: prefs, transport: FakeMaps(tile: denseFixture))
        try denseStore.startDownload(name: "Multilingual map regression", bounds: bounds, detail: .overview)
        try await wait(denseStore)
        check(denseStore.error == nil && denseStore.packages.count == 1,
              "A download with real 39,818-value map dictionaries completes rather than rejecting its property table")
        check(denseStore.packages.first?.byteCount == Int64(denseFixture.count * 13),
              "Dense dictionary downloads publish their complete validated tile data")
        print("PASS: \(checks) offline map planning/store checks; bounded dateline-safe plans, atomic download/persistence, legacy packages, location association/reassignment, cancellation, foreground policy and device-local management. Fake map service; no radios or APRS network.")

        let liveNewYork = CommandLine.arguments.contains("--live-new-york")
        if CommandLine.arguments.contains("--live") || liveNewYork {
            let liveRoot = URL(fileURLWithPath: liveNewYork ? ".build/offline-map-live-new-york" : ".build/offline-map-live", isDirectory: true)
            let live = APRSOfflineMapStore(directory: liveRoot, preferences: prefs)
            let liveBounds = liveNewYork ? APRSOfflineBounds(south: 40.7100, north: 40.7101, west: -74.0001, east: -74.0000) : bounds
            try live.startDownload(name: liveNewYork ? "New York dense dictionary QA" : "Denver production download QA",
                bounds: liveBounds, detail: .overview)
            try await wait(live, attempts: 20_000)
            check(live.error == nil && !live.packages.isEmpty, "Actual provider download completes through production transport")
            print("PASS: live OpenFreeMap area saved through production downloader: \(live.packages[0].tileCount) tiles, \(live.packages[0].byteCount) bytes.")
        }
    }
}
