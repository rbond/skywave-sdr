import Foundation
import Darwin

@main struct SatelliteWidgetCheck {
    static func require(_ value: Bool, _ message: String) {
        if !value { FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8)); Darwin.exit(1) }
    }
    static func rejects(_ message: String, _ action: () throws -> Void) {
        do { try action(); require(false, "Expected rejection: \(message)") } catch { }
    }
    @MainActor static func main() async {
        do { try checks() }
        catch { FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8)); Darwin.exit(1) }
    }
    @MainActor static func checks() throws {
        let folder = URL.temporaryDirectory.appendingPathComponent("skywave-widget-check-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = ISO8601DateFormatter().date(from: "2026-11-27T12:00:00Z")!
        func row(_ index: Int, start: Double, duration: Double = 600, zone: String? = "America/Chicago") -> SatelliteWidgetPass {
            .init(id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", index))!,
                  satellite: "Satellite \(index)", site: "Louisiana", timeZoneIdentifier: zone,
                  start: now.addingTimeInterval(start), end: now.addingTimeInterval(start + duration), maximumElevation: 45)
        }
        let ended = row(1, start: -1200), ongoing = row(2, start: -300)
        let next = row(3, start: 900), later = row(4, start: 3600, zone: "Asia/Tokyo")
        let snapshot = SatelliteWidgetSnapshot(passes: [later, ended, next, ongoing])
        for count in [2, 63, 64, 65, 5000] {
            let indices = SatelliteWidgetMap.sampleIndices(count: count)
            require(indices.first == 0 && indices.last == count - 1 && indices.count == min(count, 64) && Set(indices).count == indices.count,
                    "Map sampling preserves endpoints with bounded unique indices")
        }
        let dateline = SatelliteWidgetMap(observer: .init(latitude: 30, longitude: 179), track: [
            .init(latitude: 10, longitude: 178), .init(latitude: 40, longitude: -179)])
        require(dateline.valid && !dateline.viewport.crossesSeam(dateline.track[0], dateline.track[1]), "Antimeridian pass stays joined around saved site")
        let opposite = SatelliteWidgetMap(observer: .init(latitude: 0, longitude: 0), track: [
            .init(latitude: 0, longitude: 170), .init(latitude: 0, longitude: -170)])
        require(opposite.viewport.crossesSeam(opposite.track[0], opposite.track[1]), "World overview splits track at map seam instead of crossing the wrong ocean")
        let polar = SatelliteWidgetMap(observer: .init(latitude: 89, longitude: -179), track: [
            .init(latitude: 80, longitude: 178), .init(latitude: 90, longitude: -170)])
        for map in [dateline, opposite, polar] {
            for point in map.track + [map.observer] {
                let projected = map.viewport.position(point)
                require(projected.x.isFinite && projected.y.isFinite && (0...1).contains(projected.x) && (0...1).contains(projected.y), "Map fit contains saved observer and full track, including poles/date line")
            }
        }
        var mapped = next; mapped.map = dateline
        let mapSnapshot = SatelliteWidgetSnapshot(passes: [mapped])
        let decodedMap = try JSONDecoder().decode(SatelliteWidgetSnapshot.self, from: JSONEncoder().encode(mapSnapshot))
        require(mapSnapshot.valid && decodedMap == mapSnapshot, "Map payload round-trips in optional compatible field")
        var oldRow = try JSONSerialization.jsonObject(with: JSONEncoder().encode(mapped)) as! [String: Any]
        oldRow.removeValue(forKey: "map")
        let legacy = try JSONDecoder().decode(SatelliteWidgetPass.self, from: JSONSerialization.data(withJSONObject: oldRow))
        require(legacy.valid && legacy.map == nil, "Build-20 widget snapshots decode with no map until app refresh")
        require(legacy.weather == nil, "Older snapshots remain readable without weather")
        let weatherHour = PlanningWeatherHour(date: now, temperatureC: 20, cloudCover: 0.25, rainChance: 0.4,
            windMPS: 5, gustMPS: nil, condition: "Cloudy", symbol: "cloud")
        let weather = PlanningPassWeather(hour: weatherHour, fetchedAt: now, expiresAt: now.addingTimeInterval(600))
        let mark = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a1ZkAAAAASUVORK5CYII=")!
        let attribution = PlanningWeatherAttribution(legalURL: URL(string: "https://weatherkit.apple.com/legal-attribution.html")!, mark: mark)
        var weatherPass = mapped; weatherPass.weather = weather
        let weatherSnapshot = SatelliteWidgetSnapshot(passes: [weatherPass], weatherAttribution: attribution)
        let decodedWeather = try JSONDecoder().decode(SatelliteWidgetSnapshot.self, from: JSONEncoder().encode(weatherSnapshot))
        require(weatherSnapshot.valid && decodedWeather == weatherSnapshot, "Forecast and required attribution round-trip in compatible optional fields")
        require(weatherSnapshot.transitionDates(from: now).contains(weather.expiresAt), "Closed-app widget receives an entry exactly when weather expires")
        require(weather.isFresh(at: now) && !weather.isFresh(at: weather.expiresAt), "Expired widget weather cannot be presented as current")
        require(!PlanningWeatherAttribution(legalURL: URL(string: "https://apple.com.example.org/")!, mark: mark).valid,
                "Attribution rejects an unrelated host impersonating Apple")
        var badMap = next
        badMap.map = .init(observer: .init(latitude: 91, longitude: 0), track: dateline.track)
        require(!badMap.valid, "Out-of-range map coordinates are rejected")
        badMap.map = .init(observer: dateline.observer, track: Array(repeating: dateline.track[0], count: 65))
        require(!badMap.valid, "Over-budget map tracks are rejected")
        require(snapshot.upcoming(at: now).map(\.id) == [ongoing.id, next.id, later.id], "Ongoing first, then absolute start-time order across sites/zones")
        require(snapshot.upcoming(at: ongoing.end).map(\.id) == [next.id, later.id], "Pass disappears exactly at its end")
        require(snapshot.upcoming(at: next.start).first?.id == next.id, "A pass remains at exact acquisition time")
        require(snapshot.upcoming(at: later.end).isEmpty, "Exhausted saved schedule has an empty state")
        let dates = snapshot.transitionDates(from: now)
        require(dates.first == now && dates == dates.sorted() && Set(dates).count == dates.count, "Timeline dates are sorted, unique and start now")
        require(dates.contains(next.start) && dates.contains(ongoing.end) && !dates.contains(ended.end), "Closed-app schedule covers future starts and ends only")
        require(dates.last == later.end, "Final entry clears the widget after its last pass")
        require(ongoing.zoneLabel(at: now) == "CST", "Winter site time uses Central Standard Time")
        let summer = ISO8601DateFormatter().date(from: "2026-07-01T12:00:00Z")!
        require(ongoing.zoneLabel(at: summer) == "CDT", "Time zone abbreviation follows pass-date DST")
        require(row(5, start: 100, zone: nil).zoneLabel(at: now).contains("UTC"), "Unresolved sites use explicitly labeled UTC")
        require(ongoing.timestamp(now) != later.timestamp(now), "Each row uses its saved site's time zone, not device time")
        require(SatelliteWidgetLink.parse(next.url) == .savedPass(next.id), "Row URL round-trips stable saved UUID")
        require(SatelliteWidgetLink.parse(SatelliteWidgetLink.listURL) == .savedPasses, "Widget background and empty state open saved passes")
        for value in ["skywave-remote://radio", "https://satellites/pass/\(next.id)", "skywave-remote://satellites/pass/bad", "skywave-remote://satellites/pass/\(next.id)/extra", "skywave-remote://satellites?pass=bad"] {
            require(SatelliteWidgetLink.parse(URL(string: value)!) == nil, "Reject malformed or unrelated widget links: \(value)")
        }
        require(try SatelliteWidgetFile.read(directory: folder) == nil, "Missing first-run snapshot is distinct from an empty schedule")
        try SatelliteWidgetFile.write(snapshot, directory: folder)
        require(try SatelliteWidgetFile.read(directory: folder) == snapshot, "Offline snapshot survives cold reads")
        let data = try Data(contentsOf: folder.appendingPathComponent(SatelliteWidgetFile.filename))
        let object = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let item = (object["passes"] as! [[String: Any]])[0]
        require(Set(item.keys) == Set(["id", "satellite", "site", "timeZoneIdentifier", "start", "end", "maximumElevation"]), "Shared snapshot contains only pass display data")
        rejects("duplicate pass IDs") { try SatelliteWidgetFile.write(.init(passes: [next, next]), directory: folder) }
        require(try SatelliteWidgetFile.read(directory: folder) == snapshot, "Invalid write leaves prior widget snapshot intact")
        rejects("unavailable shared container") { try SatelliteWidgetFile.write(snapshot, directory: nil) }
        var invalid = snapshot; invalid.version = 99
        rejects("unknown schema version") { try SatelliteWidgetFile.write(invalid, directory: folder) }
        let many = SatelliteWidgetSnapshot(passes: (1...200).map { row($0, start: Double($0 * 900)) })
        require(many.valid && many.transitionDates(from: now).count <= 401, "Maximum saved library has a bounded complete closed-app schedule")
        try SatelliteWidgetFile.write(many, directory: folder)
        var detailedTrack: [SatelliteWidgetMapPoint] = []
        for index in 0..<64 {
            let latitude = -80.123456789 + Double(index) * 2.123456789
            let longitude = -170.123456789 + Double(index) * 4.123456789
            detailedTrack.append(.init(latitude: latitude, longitude: longitude))
        }
        let detailedMap = SatelliteWidgetMap(observer: dateline.observer, track: detailedTrack)
        let fullMaps = SatelliteWidgetSnapshot(passes: many.passes.map { pass in
            var result = pass
            result.map = detailedMap
            result.weather = weather
            return result
        }, weatherAttribution: attribution)
        try SatelliteWidgetFile.write(fullMaps, directory: folder)
        require(try SatelliteWidgetFile.read(directory: folder) == fullMaps, "Maximum 200-pass map/weather snapshot fits the bounded on-disk budget")
        try Data(repeating: 0, count: SatelliteWidgetFile.maximumBytes + 1).write(to: folder.appendingPathComponent(SatelliteWidgetFile.filename))
        rejects("oversized snapshot") { _ = try SatelliteWidgetFile.read(directory: folder) }
        try Data("bad JSON".utf8).write(to: folder.appendingPathComponent(SatelliteWidgetFile.filename))
        rejects("corrupt snapshot") { _ = try SatelliteWidgetFile.read(directory: folder) }

        let elements = SatelliteElements(line1: "1 00005U 58002B   00179.78495062  .00000023  00000-0  28098-4 0  4753",
                                         line2: "2 00005  34.2682 348.7242 1859667 331.7664  19.3264 10.82419157413667")
        let record = SatelliteRecord(id: 5, name: "Fixture", category: "Amateur", elements: elements,
            downlinks: [], source: "Fixture", fetchedAt: now)
        let observer = SatelliteObserver(name: "Louisiana", latitude: 30.5, longitude: -90.9, altitudeMeters: 25, timeZoneIdentifier: "America/Chicago")
        let track = [0.0, 600].map { SatelliteTrackPoint(date: now.addingTimeInterval($0), latitude: 30, longitude: -90,
            azimuth: 120, elevation: 20, rangeKm: 800, rangeRateKmS: 0) }
        let pass = SatellitePass(id: "5:fixture", satelliteID: 5, start: now, peak: now.addingTimeInterval(300),
            end: now.addingTimeInterval(600), maximumElevation: 45, track: track)
        let saved = SatelliteSavedPass(satellite: record, observer: observer, minimumElevation: 10, pass: pass)
        let store = SatellitePlannerStore(directory: folder.appendingPathComponent("library"))
        var library = store.library; library.saved = [saved]
        try store.commit(library)
        var reloads = 0
        let publisher = SatelliteWidgetPublisher(directory: { folder }, reload: { reloads += 1 })
        publisher.start(store: store)
        let initial = try SatelliteWidgetFile.read(directory: folder)
        require(reloads == 1 && publisher.problem == nil && initial?.passes.first?.id == saved.id, "Startup exports previously saved passes without migration or Mac")
        require(initial?.passes.first?.map?.observer.latitude == observer.latitude && initial?.passes.first?.map?.track.count == track.count, "Publisher includes saved observer and sampled saved track for large map")
        try store.commit(store.library)
        require(reloads == 1, "Unrelated/unchanged library commits do not consume widget reloads")
        var renamed = store.library; renamed.saved[0].observer.name = "New site name"
        try store.commit(renamed)
        let updated = try SatelliteWidgetFile.read(directory: folder)
        require(reloads == 2 && updated?.passes.first?.site == "New site name", "Committed pass edits update shared snapshot")
        try Data("corrupt".utf8).write(to: folder.appendingPathComponent(SatelliteWidgetFile.filename))
        publisher.refresh()
        let repaired = try SatelliteWidgetFile.read(directory: folder)
        require(reloads == 3 && repaired?.passes.count == 1, "Foreground refresh repairs missing/corrupt widget state")
        store.removeSaved(saved.id)
        let empty = try SatelliteWidgetFile.read(directory: folder)
        require(reloads == 4 && empty?.passes.isEmpty == true, "Deleting last saved pass clears widget without deleting original library")
        var destination: URL? = nil
        let retrying = SatelliteWidgetPublisher(directory: { destination }, reload: {})
        retrying.start(store: store)
        require(retrying.problem != nil && store.library.saved.isEmpty, "Shared-container failure is visible and never corrupts app library")
        store.save(saved)
        require(retrying.problem != nil && store.library.saved.first?.id == saved.id, "Widget publication failure cannot prevent saving the offline pass")
        destination = folder
        retrying.refresh()
        let recovered = try SatelliteWidgetFile.read(directory: folder)
        require(retrying.problem == nil && recovered?.passes.first?.id == saved.id, "Failed publication can recover on next foreground")
        print("PASS: widget chronological/current filtering, complete future transitions, site-local/DST display, deep links, bounded atomic snapshots, startup publication, save/delete refresh and failure recovery")
    }
}
