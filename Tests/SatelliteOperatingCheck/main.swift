import Foundation
import Darwin

@main struct SatelliteOperatingCheck {
    static func require(_ value: Bool, _ message: String) {
        if !value { FileHandle.standardError.write(Data("FAIL: \(message)\n".utf8)); Darwin.exit(1) }
    }
    static func rejects(_ message: String, _ work: () throws -> Void) {
        do { try work(); require(false, "Expected rejection: \(message)") } catch { }
    }
    static func utc(_ value: String) -> Date { ISO8601DateFormatter().date(from: value)! }
    static func main() async {
        do { try await checks() }
        catch { FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8)); Darwin.exit(1) }
    }
    static func checks() async throws {
        let central = TimeZone(identifier: "America/Chicago")!
        let winter = SatellitePlanningWindow.tonight(now: utc("2026-11-26T18:00:00Z"), timeZone: central)
        require(winter.start == utc("2026-11-27T00:00:00Z") && winter.end == utc("2026-11-27T12:00:00Z"), "Louisiana tonight follows site-local 18:00–06:00")
        let eastern = SatellitePlanningWindow.tonight(now: utc("2026-11-26T18:00:00Z"), timeZone: TimeZone(identifier: "America/New_York")!)
        require(eastern.start != winter.start && eastern.end != winter.end, "Device/site timezone differences change evening boundaries")
        let during = utc("2026-11-27T02:30:00Z")
        require(SatellitePlanningWindow.tonight(now: during, timeZone: central).start == during, "Evening in progress begins now")
        let afterMidnight = utc("2026-11-27T08:30:00Z")
        let night = SatellitePlanningWindow.tonight(now: afterMidnight, timeZone: central)
        require(night.start == afterMidnight && night.end == winter.end, "After midnight finishes current night instead of skipping a day")
        let atSix = SatellitePlanningWindow.tonight(now: utc("2026-11-27T12:00:00Z"), timeZone: central)
        require(atSix.start == utc("2026-11-28T00:00:00Z"), "At 06:00, plan next evening")
        let spring = SatellitePlanningWindow.tonight(now: utc("2026-03-07T18:00:00Z"), timeZone: central)
        let fall = SatellitePlanningWindow.tonight(now: utc("2026-10-31T18:00:00Z"), timeZone: central)
        require(spring.duration == 11 * 3600 && fall.duration == 13 * 3600, "DST nights preserve 18:00 and 06:00 local clocks")
        let tokyo = SatellitePlanningWindow.tonight(now: utc("2026-11-26T10:00:00Z"), timeZone: TimeZone(identifier: "Asia/Tokyo")!)
        require(tokyo.end == utc("2026-11-26T21:00:00Z"), "Evening uses site-local calendar date east of UTC")

        let elements = SatelliteElements(
            line1: "1 00005U 58002B   00179.78495062  .00000023  00000-0  28098-4 0  4753",
            line2: "2 00005  34.2682 348.7242 1859667 331.7664  19.3264 10.82419157413667")
        let epoch = elements.epoch!
        let link = SatelliteDownlink(id: "voice", name: "FM", frequencyHz: 435_000_000, mode: "FM", source: "Fixture", reportedStatus: "Fixture")
        let record = SatelliteRecord(id: 5, name: "Verification satellite", category: "Amateur", elements: elements,
            downlinks: [link], source: "Vallado", fetchedAt: epoch)
        let observer = SatelliteObserver(name: "Field", latitude: 37.5, longitude: -77.5, altitudeMeters: 80, timeZoneIdentifier: "America/Chicago")
        let engine = try SatellitePrediction(record: record, observer: observer)
        let profile = SatelliteRadioProfile(name: "Future radio", bands: [.init(minimumMHz: 430, maximumMHz: 440, modes: "FM", stepHz: 1000)])
        let interval = DateInterval(start: epoch, duration: 86400)
        let recommendations = try SatellitePassRecommendations.calculate(records: [record], observer: observer,
            profiles: [profile], interval: interval, minimumElevation: 10)
        require(!recommendations.passes.isEmpty && recommendations.failedSatellites == 0, "Ranked pass calculation works without network or model-specific radios")
        require(recommendations.passes.allSatisfy { $0.compatible && $0.choice.profileID == profile.id }, "Recommendations retain selected generic receive profile")
        require(zip(recommendations.passes, recommendations.passes.dropFirst()).allSatisfy { $0.score >= $1.score }, "Results ordered by opportunity score")
        let pass = recommendations.passes.first!.pass
        let clipStart = pass.peak
        let clipEnd = pass.peak.addingTimeInterval(min(30, pass.end.timeIntervalSince(pass.peak) / 2))
        let clipped = try engine.passes(satelliteID: record.id, from: clipStart, until: clipEnd, minimumElevation: 10)
        require(clipped.count == 1 && clipped[0].start == clipStart && clipped[0].end == clipEnd && clipped[0].startsBeforeWindow && clipped[0].endsAfterWindow, "Exact windows clip ongoing passes at both boundaries")
        rejects("invalid custom interval") { _ = try engine.passes(satelliteID: 5, from: epoch, until: epoch, minimumElevation: 10) }
        rejects("unbounded custom interval") { _ = try SatellitePassRecommendations.calculate(records: [record], observer: observer, profiles: [profile], interval: .init(start: epoch, duration: 8 * 86400), minimumElevation: 10) }
        let wrongMode = try SatellitePassRecommendations.calculate(records: [record], observer: observer, profiles: [profile], interval: interval, minimumElevation: 10, mode: "USB")
        require(wrongMode.passes.isEmpty && wrongMode.eligibleSatellites == 0, "Mode filters exclude unsupported signals")
        let noRadio = try SatellitePassRecommendations.calculate(records: [record], observer: observer, profiles: [], interval: interval, minimumElevation: 10)
        require(noRadio.passes.isEmpty, "Compatible-only excludes missing profiles")
        let tracking = try SatellitePassRecommendations.calculate(records: [record], observer: observer, profiles: [], interval: interval, minimumElevation: 10, compatibleOnly: false)
        require(tracking.passes.count == recommendations.passes.count && tracking.passes.allSatisfy { !$0.compatible && $0.choice.profileID == nil }, "Tracking-only opportunities are explicit when compatibility filter is off")
        let veryNarrow = SatelliteRadioProfile(name: "Band edge", bands: [.init(minimumMHz: 435, maximumMHz: 435.000001, modes: "FM", stepHz: 1)])
        let outside = try SatellitePassRecommendations.calculate(records: [record], observer: observer, profiles: [veryNarrow], interval: interval, minimumElevation: 10)
        require(outside.passes.isEmpty, "Compatibility checks Doppler tuning throughout pass rather than nominal alone")
        var transponder = record
        transponder.downlinks = [.init(id: "linear", name: "Passband", frequencyHz: 434_900_000, upperHz: 435_100_000, mode: "USB", source: "Fixture", reportedStatus: "Fixture")]
        let interior = SatelliteRadioProfile(name: "Interior band", bands: [.init(minimumMHz: 434.98, maximumMHz: 435.02, modes: "USB", stepHz: 100)])
        let choices = SatelliteReceiveChoice.choices(record: transponder, profiles: [interior], mode: "USB")
        require(choices.count == 1 && choices[0].nominalHz == 435_000_000, "Interior passband overlap is eligible even when lower edge is outside radio band")
        var malformed = record; malformed.elements.line1 = "bad"
        let partial = try SatellitePassRecommendations.calculate(records: [malformed, record], observer: observer, profiles: [profile], interval: interval, minimumElevation: 10)
        require(partial.failedSatellites == 1 && partial.passes.count == recommendations.passes.count, "One bad orbit cannot discard other recommendations")
        let stale = try SatellitePassRecommendations.calculate(records: [record], observer: observer, profiles: [profile], interval: .init(start: epoch.addingTimeInterval(31 * 86400), duration: 3600), minimumElevation: 10)
        require(stale.failedSatellites == 1 && stale.passes.isEmpty, "Expired orbital data yields explicit skipped-satellite count")
        var high = pass; high.maximumElevation = 80; high.end = high.start.addingTimeInterval(600)
        var low = high; low.maximumElevation = 15; low.end = low.start.addingTimeInterval(120)
        require(SatelliteRankedPass.score(pass: high, compatible: true, olderElements: false) > SatelliteRankedPass.score(pass: low, compatible: true, olderElements: false), "High and long opportunities outrank short low ones")
        require(SatelliteRankedPass.score(pass: high, compatible: true, olderElements: false) - SatelliteRankedPass.score(pass: high, compatible: true, olderElements: true) == 10, "Older elements receive documented score penalty")

        func snapshot(_ date: Date, radio: SatelliteRadioProfile? = profile) throws -> SatelliteOperatingSnapshot {
            try .make(satellite: record, observer: observer, pass: pass, date: date, nominalHz: link.frequencyHz, mode: link.mode, profile: radio)
        }
        let before = try snapshot(pass.start.addingTimeInterval(-3600))
        require(before.phase == .upcoming && before.date == pass.start && before.countdown == 3600, "Before pass shows acquisition point and start countdown")
        let start = try snapshot(pass.start)
        require(start.phase == .active && start.countdown == pass.duration, "At start enters live mode")
        let middle = try snapshot(pass.peak)
        require(middle.phase == .active && abs(middle.point.elevation - pass.maximumElevation) < 0.001, "Live dashboard propagates selected pass at actual selected time")
        require(abs(middle.exactHz! - middle.point.receiveHz(link.frequencyHz)) < 1e-7, "Live receive frequency includes downlink Doppler")
        let band = profile.bands[0]
        require(middle.radioHz == band.rounded(middle.exactHz!), "Live setting uses editable radio tuning grid")
        let finish = try snapshot(pass.end)
        let after = try snapshot(pass.end.addingTimeInterval(3600))
        require(finish.phase == .ended && after.phase == .ended && after.date == pass.end && after.nextChange == nil, "Ended pass holds final point instead of following a different orbit")
        require(after.point == finish.point && after.countdown == 0, "Ended countdown never goes negative")
        let unsupported = try snapshot(pass.peak, radio: nil)
        require(unsupported.radioHz == nil && unsupported.nextChange == nil && unsupported.exactHz != nil, "Missing profile retains exact prediction without fabricated setting")
        var checkedNext = 0
        for point in pass.track {
            let value = try snapshot(point.date.addingTimeInterval(0.2))
            if let next = value.nextChange {
                require(next.date > value.date && next.radioHz != value.radioHz && band.supports(next.radioHz, mode: link.mode), "Next step is later, different and within selected receive band")
                let first = pass.track.first { $0.date > value.date && band.rounded($0.receiveHz(link.frequencyHz)) != value.radioHz }
                require(next.date == first?.date, "Next tuning change is first sampled change from actual current setting")
                checkedNext += 1
            }
        }
        require(checkedNext > 0, "Fixture exercises receive step transitions")
        require(SatelliteOperatingSnapshot.countdown(-1) == "00:00" && SatelliteOperatingSnapshot.countdown(3601) == "1:00:01", "Countdown handles ended and long passes")
        let cancelled = Task.detached {
            while !Task.isCancelled { await Task.yield() }
            return try SatellitePassRecommendations.calculate(records: [record], observer: observer, profiles: [profile], interval: interval, minimumElevation: 10)
        }
        cancelled.cancel()
        do { _ = try await cancelled.value; require(false, "Cancelled rankings must not publish") } catch is CancellationError { }
        print("PASS: site-local tonight/DST, ranked receive compatibility, passband overlap, exact intervals, stale/error handling, acquisition/live/end phases, editable Doppler tuning and next-step transitions")
    }
}
