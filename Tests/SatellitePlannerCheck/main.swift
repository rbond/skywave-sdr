import Foundation
import Darwin

@main struct SatellitePlannerCheck {
    static func require(_ value: Bool, _ message: String) {
        if !value { FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8)); Darwin.exit(1) }
    }
    static func rejects(_ message: String, _ work: () throws -> Void) {
        do { try work(); require(false, "Expected rejection: \(message)") } catch { }
    }
    @MainActor static func main() async {
        do { try await checks() }
        catch { FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8)); Darwin.exit(1) }
    }
    @MainActor static func checks() async throws {
        // Vallado's published SGP4 verification satellite 00005 (WGS-72).
        let elements = SatelliteElements(
            line1: "1 00005U 58002B   00179.78495062  .00000023  00000-0  28098-4 0  4753",
            line2: "2 00005  34.2682 348.7242 1859667 331.7664  19.3264 10.82419157413667")
        let parsed = try elements.parsed(name: "VANGUARD 1")
        let satellite = Satellite(elements: parsed)
        let r = try satellite.position(minsAfterEpoch: 0), v = try satellite.velocity(minsAfterEpoch: 0)
        require((r - Vector(7022.46529266, -1400.08296755, 0.03995155)).magnitude() < 0.01, "Vallado epoch position")
        require((v - Vector(1.893841015, 6.405893759, 4.534807250)).magnitude() < 0.00001, "Vallado epoch velocity")
        let r360 = try satellite.position(minsAfterEpoch: 360)
        require((r360 - Vector(-7154.03120202, -3783.17682504, -3536.19412294)).magnitude() < 0.01, "Vallado propagated position")
        var broken = elements; broken.line1 = "bad"
        rejects("short TLE") { _ = try broken.parsed(name: "Bad") }
        broken = elements; broken.line1 = String(broken.line1.dropLast()) + "0"
        rejects("checksum") { _ = try broken.parsed(name: "Bad") }
        func replaceID(_ line: String) -> String {
            var bytes = Array(line.utf8); bytes.replaceSubrange(2..<7, with: Array("A0005".utf8))
            let sum = bytes.prefix(68).reduce(0) { $0 + ((48...57).contains($1) ? Int($1 - 48) : $1 == 45 ? 1 : 0) }
            bytes[68] = UInt8(48 + sum % 10); return String(decoding: bytes, as: UTF8.self)
        }
        let alpha = SatelliteElements(line1: replaceID(elements.line1), line2: replaceID(elements.line2))
        require(try alpha.parsed(name: "Alpha5").noradIndex == 100005, "Alpha-5 six-digit identifiers")

        let epoch = Date(ds1950: parsed.t₀)
        let link = SatelliteDownlink(id: "test", name: "FM test", frequencyHz: 435_000_000,
                                     mode: "FM", source: "Verification fixture", reportedStatus: "Test fixture")
        let record = SatelliteRecord(id: 5, name: "Verification satellite", category: "Amateur", elements: elements,
                                     downlinks: [link], source: "Vallado verification", fetchedAt: epoch)
        require(record.valid, "Valid fixture")
        // A real importer regression: SO-50 is catalog-active but SatNOGS service is Unknown.
        let unknownTx = try JSONDecoder().decode(SatelliteCatalog.Transmitter.self, from: Data("""
        {"uuid":"unknown-service","description":"FM Voice","alive":true,"downlink_low":436795000,
         "mode":"FM","norad_cat_id":5,"status":"active","service":"Unknown","unconfirmed":false}
        """.utf8))
        let catalogTLE = SatelliteCatalog.TLEEntry(tle0: "0 SAUDISAT 1C", tle1: elements.line1, tle2: elements.line2, norad_cat_id: 5, tle_source: "Test")
        let amsatEntry = SatelliteCatalog.AmateurEntry(norad_cat_id: 5, display_name: "SO-50 [FM]")
        let classified = try SatelliteCatalog.assemble(elements: [catalogTLE], transmitters: [unknownTx], reports: [], fetchedAt: epoch, amateurCatalog: [amsatEntry])
        require(classified.count == 1 && classified[0].category == "Amateur", "AMSAT membership includes Unknown-service amateur transmitters")
        require(classified[0].matchesSearch("SO-50") && classified[0].matchesSearch("so50") && classified[0].matchesSearch("saudisat-1c"), "Aliases and punctuation-insensitive searches")
        var inactiveTx = unknownTx; inactiveTx.alive = false; inactiveTx.status = "inactive"
        rejects("inactive transmitter remains excluded") {
            _ = try SatelliteCatalog.assemble(elements: [catalogTLE], transmitters: [inactiveTx], reports: [], fetchedAt: epoch, amateurCatalog: [amsatEntry])
        }
        // ISS has more engineering/legacy transmitters than a bounded record holds.
        // A valid amateur voice repeater must survive even when late in feed order.
        let engineering = (0..<40).map { index -> SatelliteCatalog.Transmitter in
            var tx = unknownTx; tx.uuid = "engineering-\(index)"; tx.description = "Engineering channel \(index)"
            return tx
        }
        var repeater = unknownTx
        repeater.uuid = "voice-repeater"; repeater.description = "Mode V/U FM - Voice Repeater CTCSS 67.0 Hz"
        repeater.service = "Amateur"; repeater.downlink_low = 437_800_000
        var invalidPassband = repeater; invalidPassband.uuid = "invalid-passband"; invalidPassband.downlink_high = 100_000
        let crowded = engineering + [invalidPassband, repeater]
        let prioritized = try SatelliteCatalog.assemble(elements: [catalogTLE], transmitters: crowded, reports: [], fetchedAt: epoch, amateurCatalog: [amsatEntry])
        require(prioritized[0].downlinks.count == 24 && prioritized[0].downlinks.first?.id == repeater.uuid, "Amateur voice repeater survives the per-satellite limit")
        require(prioritized[0].downlinks.first?.frequencyHz == 437_800_000 && prioritized[0].downlinks.first?.mode == "FM", "Voice repeater remains distinct from telemetry at the same frequency")
        let reversed = try SatelliteCatalog.assemble(elements: [catalogTLE], transmitters: Array(crowded.reversed()), reports: [], fetchedAt: epoch, amateurCatalog: [amsatEntry])
        require(reversed[0].downlinks == prioritized[0].downlinks, "Downlink selection is independent of upstream ordering")
        let invalidFirst = (0..<30).map { index -> SatelliteCatalog.Transmitter in
            var tx = invalidPassband; tx.uuid = "invalid-\(index)"; return tx
        }
        let validatedBeforeLimit = try SatelliteCatalog.assemble(elements: [catalogTLE], transmitters: invalidFirst + [repeater], reports: [], fetchedAt: epoch, amateurCatalog: [amsatEntry])
        require(validatedBeforeLimit[0].downlinks.map(\.id) == [repeater.uuid], "Malformed early rows do not consume valid downlink slots")
        let legacyData = try JSONEncoder().encode(record)
        require(try JSONDecoder().decode(SatelliteRecord.self, from: legacyData).alternateNames.isEmpty, "Old cached/remote records without aliases remain readable")
        let observer = SatelliteObserver(name: "Test site", latitude: 37.5, longitude: -77.5, altitudeMeters: 80)
        var louisianaClock = SatelliteObserver(name: "Louisiana field site", latitude: 30.5, longitude: -90.9, timeZoneIdentifier: "America/Chicago")
        let winter = ISO8601DateFormatter().date(from: "2026-11-25T18:00:00Z")!
        let summer = ISO8601DateFormatter().date(from: "2026-07-01T18:00:00Z")!
        require(louisianaClock.valid && louisianaClock.timeZoneLabel == "America/Chicago", "Observing site stores an IANA time zone")
        require(louisianaClock.timeZone.secondsFromGMT(for: winter) == -6 * 3600, "Louisiana winter uses Central Standard Time")
        require(louisianaClock.timeZone.secondsFromGMT(for: summer) == -5 * 3600, "Louisiana summer uses Central Daylight Time")
        var easternClock = louisianaClock; easternClock.timeZoneIdentifier = "America/New_York"
        require(louisianaClock.format(winter) != easternClock.format(winter), "Display clock uses the selected zone, independent of device time")
        var centralCalendar = Calendar(identifier: .gregorian); centralCalendar.timeZone = louisianaClock.timeZone
        require(centralCalendar.component(.hour, from: winter) == 12 && centralCalendar.component(.hour, from: summer) == 13, "Seasonal local clock hours")
        let nearMidnight = ISO8601DateFormatter().date(from: "2026-11-25T00:30:00Z")!
        require(centralCalendar.component(.day, from: nearMidnight) == 24, "Site clock applies local date rollover")
        require(observer.timeZone.secondsFromGMT(for: winter) == 0 && observer.timeZoneLabel.contains("not set"), "Legacy observers use explicitly labeled UTC, not device time")
        require(try JSONDecoder().decode(SatelliteObserver.self, from: JSONEncoder().encode(observer)).timeZoneIdentifier == nil, "Older observers without a zone remain readable")
        louisianaClock.timeZoneIdentifier = "Invalid/Site"
        require(!louisianaClock.valid, "Invalid zone identifier is rejected")
        let engine = try SatellitePrediction(record: record, observer: observer)
        let p = try engine.point(at: epoch)
        var displayOnlyChange = observer; displayOnlyChange.timeZoneIdentifier = "America/Chicago"
        require(displayOnlyChange.sameSite(as: observer), "Clock-zone changes do not change observer geometry")
        require(try SatellitePrediction(record: record, observer: displayOnlyChange).point(at: epoch) == p, "Changing display zone leaves predicted position and Doppler unchanged")
        let before = try engine.point(at: epoch.addingTimeInterval(-0.5)), after = try engine.point(at: epoch.addingTimeInterval(0.5))
        require(abs((after.rangeKm - before.rangeKm) - p.rangeRateKmS) < 0.001, "Range rate includes Earth rotation and matches finite differences")
        require((p.shiftHz(link.frequencyHz) > 0) == (p.rangeRateKmS < 0), "Approaching downlinks shift higher")
        require(abs(p.shiftHz(2 * link.frequencyHz) - 2 * p.shiftHz(link.frequencyHz)) < 1e-8, "Doppler scales with carrier frequency")
        let subpoint = SatelliteObserver(latitude: p.latitude, longitude: p.longitude)
        let overhead = try SatellitePrediction(record: record, observer: subpoint).point(at: epoch)
        require(overhead.elevation > 89.99, "Geodetic subpoint is overhead")

        let sun = Vector(SatelliteSolarGeometry.auKm, 0, 0)
        require(try SatelliteSolarGeometry.illumination(satellite: Vector(7000, 0, 0), sun: sun) == .sunlit, "Day-side satellite is sunlit")
        require(try SatelliteSolarGeometry.illumination(satellite: Vector(-7000, 0, 0), sun: sun) == .eclipsed, "Anti-solar satellite is eclipsed")
        require(try SatelliteSolarGeometry.illumination(satellite: Vector(0, 7000, 0), sun: sun) == .sunlit, "Satellite clear of Earth's limb is sunlit")
        let limbAngle = asin(SatelliteSolarGeometry.earthRadiusKm / 7000)
        func nearLimb(_ angle: Double) -> Vector { Vector(-7000 * cos(angle), 7000 * sin(angle), 0) }
        require(try SatelliteSolarGeometry.illumination(satellite: nearLimb(limbAngle), sun: sun) == .penumbra, "Finite Sun disk produces partial eclipse at Earth's limb")
        require(try SatelliteSolarGeometry.illumination(satellite: nearLimb(limbAngle - 0.02), sun: sun) == .eclipsed, "Inside umbral boundary")
        require(try SatelliteSolarGeometry.illumination(satellite: nearLimb(limbAngle + 0.02), sun: sun) == .sunlit, "Outside penumbral boundary")
        require(try SatelliteSolarGeometry.illumination(satellite: Vector(-42164, 0, 0), sun: sun) == .eclipsed, "Geosynchronous night-side eclipse")
        rejects("invalid shadow vector") { _ = try SatelliteSolarGeometry.illumination(satellite: Vector(.nan, 0, 0), sun: sun) }
        require(SatelliteVisibility(illumination: .sunlit, elevation: 20, sunElevation: -10).potentiallyVisible, "Dark observer and sunlit satellite allow visual opportunity")
        require(!SatelliteVisibility(illumination: .eclipsed, elevation: 20, sunElevation: -10).potentiallyVisible, "Eclipse prevents reflected-light viewing estimate")
        require(!SatelliteVisibility(illumination: .sunlit, elevation: -5, sunElevation: -10).potentiallyVisible, "Sunlit satellite below horizon is not visible")
        require(!SatelliteVisibility(illumination: .sunlit, elevation: 20, sunElevation: 10).potentiallyVisible, "Daylight observer is distinguished from eclipse")
        let equinoxSun = SatelliteSolarGeometry.sunPosition(julianDay: 2451623.816)
        require(abs(asin(equinoxSun.z / equinoxSun.magnitude()) * 180 / .pi) < 0.2, "Solar direction at March 2000 equinox")
        let juneSun = SatelliteSolarGeometry.sunPosition(julianDay: 2451716.575)
        require(abs(asin(juneSun.z / juneSun.magnitude()) * 180 / .pi - 23.44) < 0.2, "Solar direction at June 2000 solstice")
        let visibility = try engine.visibility(at: epoch)
        require(abs(visibility.elevation - p.elevation) < 1e-9 && visibility.sunElevation.isFinite, "Visibility uses same observer and selected time")
        let jdEpoch = epoch.timeIntervalSince1970 / 86400 + 2440587.5
        let sunAtEpoch = SatelliteSolarGeometry.sunPosition(julianDay: jdEpoch)
        let angleAtEpoch = SatelliteSolarGeometry.siderealAngle(julianDay: jdEpoch)
        let subsolarLongitude = atan2(sunAtEpoch.y, sunAtEpoch.x) * 180 / .pi - angleAtEpoch * 180 / .pi
        let wrappedLongitude = (subsolarLongitude + 540).truncatingRemainder(dividingBy: 360) - 180
        let subsolarLatitude = asin(sunAtEpoch.z / sunAtEpoch.magnitude()) * 180 / .pi
        let solarNoon = try SatellitePrediction(record: record, observer: .init(latitude: subsolarLatitude, longitude: wrappedLongitude)).visibility(at: epoch)
        require(solarNoon.sunElevation > 89.99, "Sun overhead at subsolar observer")
        let midnightLongitude = (wrappedLongitude + 720).truncatingRemainder(dividingBy: 360) - 180
        let solarMidnight = try SatellitePrediction(record: record, observer: .init(latitude: -subsolarLatitude, longitude: midnightLongitude)).visibility(at: epoch)
        require(solarMidnight.sunElevation < -89.99, "Sun below horizon at anti-solar observer")

        let passes = try engine.passes(satelliteID: 5, from: epoch, days: 1, minimumElevation: 10)
        require(!passes.isEmpty, "Find passes")
        for pass in passes {
            require(pass.start < pass.peak && pass.peak < pass.end, "Peak ordering")
            require(pass.maximumElevation >= 10, "Pass elevation cutoff")
            require(pass.track.first!.date == pass.start && pass.track.last!.date == pass.end, "Track endpoints")
            if !pass.startsBeforeWindow { require(abs(pass.track.first!.elevation - 10) < 0.01, "Refined rise crossing") }
            if !pass.endsAfterWindow { require(abs(pass.track.last!.elevation - 10) < 0.01, "Refined set crossing") }
        }
        let selected = passes.first!
        let inProgress = try engine.passes(satelliteID: 5, from: selected.peak, days: 1, minimumElevation: 10)
        require(inProgress.first!.startsBeforeWindow, "Ongoing pass marked as clipped")
        rejects("stale orbit") { _ = try engine.point(at: epoch.addingTimeInterval(31 * 86400)) }
        let otherSite = SatelliteObserver(latitude: 45, longitude: -100)
        let other = try SatellitePrediction(record: record, observer: otherSite).point(at: selected.peak)
        require(abs(other.elevation - (try engine.point(at: selected.peak)).elevation) > 1, "Recompute for field location")
        require(SatelliteObserver.maidenhead("FN31pr")?.valid == true, "Maidenhead six character")
        require(SatelliteObserver.maidenhead("FN31pr20")?.valid == true, "Maidenhead eight character")
        require(SatelliteObserver.maidenhead("ZZ99") == nil, "Reject invalid locator")
        require(SatelliteObserver(name: "Marietta", latitude: 33.9526, longitude: -84.5499).gridSquare == "EM73", "Marietta grid square")
        require(SatelliteObserver(latitude: 51.5074, longitude: -0.1278).gridSquare == "IO91", "London grid square")
        require(SatelliteObserver(latitude: 0, longitude: 0).gridSquare == "JJ00", "Grid boundary belongs to north/east cell")
        require(SatelliteObserver(latitude: -90, longitude: -180).gridSquare == "AA00", "South/west coordinate endpoints")
        require(SatelliteObserver(latitude: 90, longitude: 180).gridSquare == "RR99", "North/east coordinate endpoints")
        require(SatelliteObserver(latitude: .nan, longitude: 0).gridSquare == nil, "Reject nonfinite grid coordinate")
        require(SatelliteObserver(latitude: 0, longitude: 181).gridSquare == nil, "Reject out-of-range grid coordinate")
        for grid in ["EM73", "IO91", "AA00", "RR99", "FN31"] {
            require(SatelliteObserver.maidenhead(grid)?.gridSquare == grid, "Grid square round trip: \(grid)")
        }

        var profile = SatelliteRadioProfile(name: "Future radio", bands: [.init(minimumMHz: 430, maximumMHz: 440, modes: "FM", stepHz: 5000)])
        let rows = SatelliteTuning.rows(pass: selected, nominal: link.frequencyHz, mode: "FM", profile: profile)
        require(!rows.isEmpty && rows.allSatisfy { $0.radioHz.truncatingRemainder(dividingBy: 5000) == 0 }, "Programmable tuning grid")
        require(SatelliteTuning.rows(pass: selected, nominal: link.frequencyHz, mode: "USB", profile: profile).isEmpty, "Reject incompatible mode")
        profile.bands[0].gridOriginHz = 1250
        let shifted = SatelliteTuning.rows(pass: selected, nominal: link.frequencyHz, mode: "FM", profile: profile)
        require(shifted.allSatisfy { ($0.radioHz - 1250).truncatingRemainder(dividingBy: 5000) == 0 }, "Offset tuning grid")
        profile.memoryCapacity = 1
        let limited = SatelliteTuning.rows(pass: selected, nominal: link.frequencyHz, mode: "FM", profile: profile)
        require(Set(limited.filter { !$0.channel.isEmpty }.map(\.radioHz)).count <= 1, "Memory capacity is enforced")
        profile.memoryCapacity = 100
        require(SatelliteRadioProfile.starters.map(\.id) == SatelliteRadioProfile.starters.map(\.id), "Stable starter profile IDs")
        let csv = SatelliteTuning.csv(pass: selected, satellite: record, observer: observer, nominal: link.frequencyHz, mode: "FM", profile: profile)
        require(csv.contains("TimeUTC") && csv.contains("RadioReceiveHz") && csv.contains("Z,"), "Programming worksheet includes UTC and receive settings")

        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("skywave-satellite-test-\(UUID())")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = SatellitePlannerStore(directory: folder)
        var library = store.library; library.catalog = [record]; library.observer = observer; library.profiles = [profile]
        try store.commit(library)
        let saved = SatelliteSavedPass(satellite: record, observer: observer, minimumElevation: 10, pass: selected, savedAt: epoch)
        store.save(saved)
        let reloaded = SatellitePlannerStore(directory: folder)
        require(reloaded.library.saved.count == 1 && reloaded.library.saved[0] == saved, "Saved passes survive a cold launch")
        require(reloaded.library.profiles == [profile], "Editable profiles survive a cold launch")
        let data = try Data(contentsOf: store.fileURL)
        var invalid = store.library; invalid.observer?.latitude = .nan
        rejects("invalid library") { try store.commit(invalid) }
        require(try Data(contentsOf: store.fileURL) == data, "Failed write preserves previous library")
        rejects("empty Mac catalog") { try store.merge(records: [], profiles: [], saved: []) }
        require(try Data(contentsOf: store.fileURL) == data, "Empty Mac catalog cannot erase offline data")

        let request = UUID(), chunks = SatelliteTransfer.chunks(id: request, library: store.library)
        require(chunks.first(where: { !$0.saved.isEmpty })!.saved[0].pass.track.count == 2, "Transfer uses lightweight pass bookmarks")
        var transfer = SatelliteTransfer(id: request)
        for chunk in chunks {
            let encoded = try JSONEncoder().encode(chunk)
            require(encoded.count < 262_000, "Chunk fits remote frame")
            try transfer.accept(chunk)
        }
        require(transfer.complete, "Download completes")
        var interrupted = SatelliteTransfer(id: request)
        var badChunk = chunks[0]; badChunk.index = 1
        rejects("out-of-order transfer") { try interrupted.accept(badChunk) }
        require(store.library.saved[0] == saved, "Interrupted transfer does not mutate durable passes")
        let phone = SatellitePlannerStore(directory: folder.appendingPathComponent("phone"))
        try phone.merge(records: transfer.records, profiles: transfer.profiles, saved: transfer.saved)
        require(phone.library.saved[0].pass.track.count > 2, "Phone reconstructs complete offline map")
        require(phone.library.saved[0].pass.track == saved.pass.track, "Mac and phone predictions are identical")
        let offlineVisibility = try SatellitePrediction(record: phone.library.saved[0].satellite, observer: phone.library.saved[0].observer).visibility(at: selected.peak)
        require(offlineVisibility == (try engine.visibility(at: selected.peak)), "Offline saved passes derive identical visibility without new archive fields")
        require(SatellitePlannerStore(directory: folder.appendingPathComponent("phone")).library.saved.count == 1, "Downloaded pass survives phone restart")
        let clocks = SatellitePlannerStore(directory: folder.appendingPathComponent("clocks"))
        var clockLibrary = store.library; clockLibrary.saved = [saved]
        try clocks.commit(clockLibrary)
        try clocks.setTimeZone("America/Chicago", for: observer)
        require(clocks.library.observer?.timeZoneIdentifier == "America/Chicago" && clocks.library.saved[0].observer.timeZoneIdentifier == "America/Chicago", "Resolved site zone is persisted with current and saved observers")
        require(clocks.observerForDisplay(observer).timeZoneIdentifier == "America/Chicago", "An open legacy pass adopts the resolved site clock")
        require(clocks.library.saved[0].pass == selected, "Resolving a zone does not shift pass instants or track")
        require(SatellitePlannerStore(directory: folder.appendingPathComponent("clocks")).library.saved[0].observer.timeZoneIdentifier == "America/Chicago", "Site time zone survives offline cold reopen")
        var manualUTC = observer; manualUTC.timeZoneIdentifier = "UTC"
        try clocks.setObserver(manualUTC)
        try clocks.setTimeZone("America/Chicago", for: observer)
        require(clocks.library.observer?.timeZoneIdentifier == "UTC" && clocks.library.saved[0].observer.timeZoneIdentifier == "UTC", "A late automatic lookup cannot override an explicit time-zone selection")
        var obsoleteClock = observer; obsoleteClock.timeZoneIdentifier = "America/Chicago"
        require(clocks.observerForDisplay(obsoleteClock).timeZoneIdentifier == "UTC", "Open pass views adopt a corrected site time zone instead of retaining stale display metadata")

        // Named sites are independent from the active observer and immutable saved-pass geometry.
        let sites = SatellitePlannerStore(directory: folder.appendingPathComponent("sites"))
        try sites.commit(library)
        sites.save(saved)
        var homeObserver = observer; homeObserver.name = "Home"; homeObserver.timeZoneIdentifier = "America/New_York"
        let home = SatelliteSavedLocation(observer: homeObserver, modifiedAt: epoch)
        try sites.saveLocation(home, useForPlanning: true)
        var fieldObserver = SatelliteObserver(name: "Stoney Point", latitude: 30.6, longitude: -90.9, altitudeMeters: 26)
        var field = SatelliteSavedLocation(observer: fieldObserver, modifiedAt: epoch)
        try sites.saveLocation(field, useForPlanning: false)
        require(sites.library.observer == homeObserver && sites.library.selectedLocationID == home.id, "Preparing future locations leaves active plan unchanged")
        try sites.setTimeZone("America/Chicago", for: fieldObserver)
        require(sites.library.savedLocations[1].observer.timeZoneIdentifier == "America/Chicago", "Automatic zone enrichment reaches inactive future sites")
        require(sites.library.savedLocations[1].modifiedAt == epoch && sites.library.observer == homeObserver, "Resolving a future site's zone is not a user edit or active-location change")
        fieldObserver.timeZoneIdentifier = "America/Chicago"; field.observer = fieldObserver
        try sites.selectLocation(field.id)
        require(sites.library.observer == fieldObserver && sites.library.selectedLocationID == field.id, "Named site selection includes coordinates, altitude and time zone")
        let reopened = SatellitePlannerStore(directory: folder.appendingPathComponent("sites"))
        require(reopened.library.savedLocations == sites.library.savedLocations && reopened.library.observer == fieldObserver, "Named locations and selection survive offline relaunch")
        var editedField = field; editedField.observer.latitude = 31; editedField.modifiedAt = epoch.addingTimeInterval(10)
        try sites.saveLocation(editedField, useForPlanning: false)
        require(sites.library.observer == fieldObserver && sites.library.selectedLocationID == nil, "Editing a site without Use now preserves the current observing snapshot")
        try sites.selectLocation(editedField.id)
        try sites.removeLocation(editedField.id)
        require(sites.library.observer == editedField.observer && sites.library.selectedLocationID == nil && sites.library.saved[0] == saved, "Deleting a location retains the current snapshot and saved pass geometry")
        var blank = home; blank.observer.name = "  "
        rejects("blank named location") { try sites.saveLocation(blank, useForPlanning: false) }
        var invalidZone = home; invalidZone.observer.timeZoneIdentifier = "Invalid/Zone"
        rejects("invalid named location zone") { try sites.saveLocation(invalidZone, useForPlanning: false) }
        var brokenSelection = sites.library; brokenSelection.selectedLocationID = UUID()
        rejects("missing selected location") { try sites.commit(brokenSelection) }
        var oldJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(sites.library)) as! [String: Any]
        oldJSON.removeValue(forKey: "locations"); oldJSON.removeValue(forKey: "selectedLocationID")
        let legacy = try JSONDecoder().decode(SatelliteLibrary.self, from: JSONSerialization.data(withJSONObject: oldJSON))
        require(SatellitePlannerStore.valid(legacy) && legacy.savedLocations.isEmpty, "Build-15 caches decode without named-location fields")

        let siteRequest = UUID()
        var siteTransfer = SatelliteTransfer(id: siteRequest)
        let siteChunks = SatelliteTransfer.chunks(id: siteRequest, library: sites.library, includeLocations: true)
        for chunk in siteChunks {
            let decoded = try JSONDecoder().decode(SatelliteCatalogChunk.self, from: JSONEncoder().encode(chunk))
            try siteTransfer.accept(decoded)
        }
        require(siteTransfer.complete && siteTransfer.locations == [home], "Named sites and zones transfer through encoded frames")
        require(SatelliteTransfer.chunks(id: UUID(), library: sites.library).allSatisfy { $0.locations == nil }, "Legacy peers receive no location chunks")
        var duplicate = SatelliteTransfer(id: siteRequest)
        try duplicate.accept(.init(requestID: siteRequest, index: 0, count: 2, records: [], profiles: [], saved: [], locations: [home]))
        rejects("duplicate named location frame") { try duplicate.accept(.init(requestID: siteRequest, index: 1, count: 2, records: [], profiles: [], saved: [], locations: [home])) }
        try phone.merge(records: [record], profiles: [], saved: [], locations: siteTransfer.locations)
        try phone.selectLocation(home.id)
        var newerHome = home; newerHome.observer.longitude = -80; newerHome.modifiedAt = epoch.addingTimeInterval(20)
        try phone.merge(records: [record], profiles: [], saved: [], locations: [newerHome])
        require(phone.library.savedLocations == [newerHome] && phone.library.observer == homeObserver && phone.library.selectedLocationID == nil, "Updated Mac bookmark does not silently move the iPhone plan")
        try phone.merge(records: [record], profiles: [], saved: [], locations: [home])
        require(phone.library.savedLocations == [newerHome], "A stale Mac download cannot overwrite a newer local site")
        var unresolved = field; unresolved.observer.timeZoneIdentifier = nil
        try phone.saveLocation(unresolved, useForPlanning: true)
        try phone.merge(records: [record], profiles: [], saved: [], locations: [field])
        require(phone.library.observer == fieldObserver && phone.library.selectedLocationID == field.id, "Same-version automatic zone enrichment updates the selected site atomically")
        var manualField = field; manualField.observer.timeZoneIdentifier = "UTC"; manualField.modifiedAt = epoch.addingTimeInterval(30)
        try phone.saveLocation(manualField, useForPlanning: true)
        try phone.setTimeZone("America/Chicago", for: fieldObserver)
        require(phone.library.observer == manualField.observer && phone.library.savedLocations.last?.observer == manualField.observer, "Late automatic lookup preserves a named site's manual zone")
        print("PASS: named location CRUD, future-site independence, offline zones, legacy decode, negotiated location chunks and merge conflicts")

        // Optional real-feed schema validation; these files are not needed by the regression suite.
        let inputs = URL(fileURLWithPath: ".build/satellite-planner")
        if let tle = try? Data(contentsOf: inputs.appendingPathComponent("tle.json")),
           let tx = try? Data(contentsOf: inputs.appendingPathComponent("transmitters.json")) {
            let amsat = (try? Data(contentsOf: inputs.appendingPathComponent("amsat-catalog.json")))
                .flatMap { try? JSONDecoder().decode(SatelliteCatalog.AmateurCatalog.self, from: $0).data } ?? []
            let records = try SatelliteCatalog.assemble(elements: JSONDecoder().decode([SatelliteCatalog.TLEEntry].self, from: tle),
                transmitters: JSONDecoder().decode([SatelliteCatalog.Transmitter].self, from: tx), reports: [], fetchedAt: Date(), amateurCatalog: amsat)
            require(records.count > 20, "Public catalog imports")
            require(records.contains { $0.id == 25544 }, "ISS is present in the catalog")
            if !amsat.isEmpty {
                let iss = records.first { $0.id == 25544 }!
                require(iss.downlinks.contains { $0.frequencyHz == 437_800_000 && $0.mode == "FM" && $0.name.contains("Repeater") }, "Real ISS V/U FM voice repeater is retained")
                print("Validated ISS voice repeater: 437.800 MHz FM")
            }
            if !amsat.isEmpty {
                require(records.contains { $0.id == 27607 && $0.category == "Amateur" && $0.matchesSearch("SO-50") }, "Real SO-50 is included and searchable")
            }
            print("Validated \(records.count) real catalog satellites")
        }
        print("PASS: Vallado propagation, Doppler, solar eclipse/visibility geometry, pass boundaries, location changes, profiles, CSV, offline persistence and transactional transfer")
    }
}
