import Foundation

enum SatellitePlanningWindow {
    /// Site-local 18:00–06:00. Before 06:00, finish the night already in progress.
    /// Calendar arithmetic preserves local clock boundaries across DST changes.
    static func tonight(now: Date, timeZone: TimeZone) -> DateInterval {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = calendar.startOfDay(for: now)
        let eveningDay = calendar.component(.hour, from: now) < 6
            ? calendar.date(byAdding: .day, value: -1, to: today)! : today
        let nextDay = calendar.date(byAdding: .day, value: 1, to: eveningDay)!
        let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: eveningDay)!
        let morning = calendar.date(bySettingHour: 6, minute: 0, second: 0, of: nextDay)!
        return DateInterval(start: max(now, evening), end: morning)
    }
}

struct SatelliteReceiveChoice: Equatable, Sendable {
    let downlinkID: String
    let profileID: UUID?
    let nominalHz: Double
    let mode: String

    /// Match an actual signal/passband against editable receive bands, including
    /// interior passband overlap. No model names or transmit capabilities are assumed.
    static func choices(record: SatelliteRecord, profiles: [SatelliteRadioProfile], mode: String?) -> [Self] {
        var result: [Self] = []
        for link in record.downlinks where mode == nil || SatelliteRadioBand.normalize(link.mode) == mode {
            for profile in profiles {
                for band in profile.bands {
                    let low = max(link.frequencyHz, band.minimumMHz * 1e6)
                    let high = min(link.upperHz ?? link.frequencyHz, band.maximumMHz * 1e6)
                    let nominal = low + (high - low) / 2
                    if low <= high, band.supports(nominal, mode: link.mode) {
                        result.append(.init(downlinkID: link.id, profileID: profile.id, nominalHz: nominal, mode: link.mode))
                        break
                    }
                }
            }
        }
        return result
    }

    func covers(pass: SatellitePass, profiles: [SatelliteRadioProfile]) -> Bool {
        guard let profile = profiles.first(where: { $0.id == profileID }),
              let band = profile.band(frequency: nominalHz, mode: mode) else { return false }
        return pass.track.allSatisfy { band.supports(band.rounded($0.receiveHz(nominalHz)), mode: mode) }
    }
}

struct SatelliteRankedPass: Identifiable, Sendable {
    let satellite: SatelliteRecord
    let observer: SatelliteObserver
    let pass: SatellitePass
    let minimumElevation: Double
    let choice: SatelliteReceiveChoice
    let compatible: Bool
    let score: Int
    let olderElements: Bool
    var id: String { pass.id }

    static func score(pass: SatellitePass, compatible: Bool, olderElements: Bool) -> Int {
        // A practical receive opportunity, never a probability of making a contact.
        let elevation = min(90, max(0, pass.maximumElevation)) / 90 * 60
        let duration = min(900, max(0, pass.duration)) / 900 * 25
        return max(0, Int((elevation + duration + (compatible ? 15 : 0) - (olderElements ? 10 : 0)).rounded()))
    }
}

struct SatelliteRecommendationResult: Sendable {
    var passes: [SatelliteRankedPass] = []
    var matchedPasses = 0
    var failedSatellites = 0
    var eligibleSatellites = 0
}

enum SatellitePassRecommendations {
    // Bound retained tracks on the phone even with a large, seven-day catalog.
    static let maximumResults = 500
    private static func better(_ lhs: SatelliteRankedPass, _ rhs: SatelliteRankedPass) -> Bool {
        if lhs.score != rhs.score { return lhs.score > rhs.score }
        if lhs.pass.start != rhs.pass.start { return lhs.pass.start < rhs.pass.start }
        return lhs.satellite.id < rhs.satellite.id
    }
    static func calculate(records: [SatelliteRecord], observer: SatelliteObserver,
                          profiles: [SatelliteRadioProfile], interval: DateInterval,
                          minimumElevation: Double, mode: String? = nil,
                          compatibleOnly: Bool = true) throws -> SatelliteRecommendationResult {
        guard observer.valid, interval.duration > 0, interval.duration <= 7 * 86400,
              minimumElevation.isFinite, (0...80).contains(minimumElevation) else {
            throw SatellitePlannerError.invalid("Choose a valid location, a window of up to seven days and an elevation from 0–80°.")
        }
        var result = SatelliteRecommendationResult()
        for record in records {
            try Task.checkCancellation()
            guard let fallbackLink = record.downlinks.first(where: { mode == nil || SatelliteRadioBand.normalize($0.mode) == mode }) else { continue }
            let choices = SatelliteReceiveChoice.choices(record: record, profiles: profiles, mode: mode)
            if compatibleOnly && choices.isEmpty { continue }
            result.eligibleSatellites += 1
            do {
                let engine = try SatellitePrediction(record: record, observer: observer)
                for pass in try engine.passes(satelliteID: record.id, from: interval.start, until: interval.end, minimumElevation: minimumElevation) {
                    try Task.checkCancellation()
                    let match = choices.first { $0.covers(pass: pass, profiles: profiles) }
                    if compatibleOnly && match == nil { continue }
                    let fallback = SatelliteReceiveChoice(downlinkID: fallbackLink.id, profileID: nil,
                        nominalHz: fallbackLink.frequencyHz + ((fallbackLink.upperHz ?? fallbackLink.frequencyHz) - fallbackLink.frequencyHz) / 2,
                        mode: fallbackLink.mode)
                    let older = record.elements.epoch.map { max(abs(pass.start.timeIntervalSince($0)), abs(pass.end.timeIntervalSince($0))) > 3 * 86400 } ?? true
                    result.matchedPasses += 1
                    result.passes.append(.init(satellite: record, observer: observer, pass: pass,
                        minimumElevation: minimumElevation, choice: match ?? choices.first ?? fallback,
                        compatible: match != nil, score: SatelliteRankedPass.score(pass: pass, compatible: match != nil, olderElements: older), olderElements: older))
                }
            } catch is CancellationError { throw CancellationError() }
            catch { result.failedSatellites += 1 }
            if result.passes.count > maximumResults {
                result.passes.sort(by: better)
                result.passes.removeLast(result.passes.count - maximumResults)
            }
        }
        result.passes.sort(by: better)
        return result
    }
}

enum SatelliteOperatingPhase: String, Sendable {
    case upcoming = "Before pass", active = "Pass in progress", ended = "Pass ended"
}

struct SatelliteOperatingSnapshot: Sendable {
    let date: Date
    let phase: SatelliteOperatingPhase
    let point: SatelliteTrackPoint
    let visibility: SatelliteVisibility
    let exactHz: Double?
    let radioHz: Double?
    let nextChange: SatelliteTuningRow?
    let countdown: TimeInterval

    static func make(satellite: SatelliteRecord, observer: SatelliteObserver, pass: SatellitePass,
                     date: Date, nominalHz: Double?, mode: String, profile: SatelliteRadioProfile?) throws -> Self {
        let phase: SatelliteOperatingPhase = date < pass.start ? .upcoming : date >= pass.end ? .ended : .active
        // Outside this pass, show its acquisition/loss direction and tuning, rather
        // than bearings from a different orbit. The UI explicitly labels endpoints.
        let sampleDate = min(pass.end, max(pass.start, date))
        let engine = try SatellitePrediction(record: satellite, observer: observer)
        let point = try engine.point(at: sampleDate)
        let exact = nominalHz.map { point.receiveHz($0) }
        let band = nominalHz.flatMap { profile?.band(frequency: $0, mode: mode) }
        let rounded = exact.flatMap { frequency -> Double? in
            guard let band else { return nil }
            let value = band.rounded(frequency)
            return band.supports(value, mode: mode) ? value : nil
        }
        // Use the worksheet's same sampling interval, but compare with the actual
        // setting at this instant so crossing a step cannot suggest the old setting.
        let next: SatelliteTuningRow? = phase == .ended ? nil : pass.track.lazy.filter { $0.date > sampleDate }.compactMap { p in
            guard let nominalHz, let band, let rounded else { return nil as SatelliteTuningRow? }
            let hz = band.rounded(p.receiveHz(nominalHz))
            guard hz != rounded, band.supports(hz, mode: mode) else { return nil }
            return SatelliteTuningRow(date: p.date, shift: p.shiftHz(nominalHz), exactHz: p.receiveHz(nominalHz), radioHz: hz, channel: "")
        }.first
        return .init(date: sampleDate, phase: phase, point: point, visibility: try engine.visibility(at: sampleDate),
                     exactHz: exact, radioHz: rounded, nextChange: next,
                     countdown: phase == .upcoming ? pass.start.timeIntervalSince(date) : phase == .active ? pass.end.timeIntervalSince(date) : 0)
    }

    static func countdown(_ interval: TimeInterval) -> String {
        let seconds = max(0, Int(ceil(interval)))
        if seconds >= 3600 { return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) }
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}
