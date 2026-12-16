import Foundation

struct PatrolBand: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var low: String
    var high: String
    var minutes: Int = 10
    var listen: String? = nil
    var scheduled = false
    var from = "20:00"
    var until = "07:00"

    static var shortwave: [Self] {
        [Self(low: "9.30", high: "9.99", listen: "9.395"), Self(low: "7.20", high: "7.60", listen: "7.490"),
         Self(low: "5.90", high: "6.20", listen: "6.090"), Self(low: "4.75", high: "5.10", listen: "5.085"),
         Self(low: "3.90", high: "4.00")]
    }
    static var test: [Self] {
        [Self(low: "9.3", high: "9.49", minutes: 1), Self(low: "5.90", high: "6.20", minutes: 1)]
    }
    var range: SpectrumRange? { SpectrumRange(low, high) }

    private func minute(_ value: String) -> Int? {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count <= 2, parts[1].count == 2,
              let h = Int(parts[0]), let m = Int(parts[1]), (0..<24).contains(h), (0..<60).contains(m) else { return nil }
        return h * 60 + m
    }
    var validTime: Bool {
        !scheduled || (minute(from) != nil && minute(until) != nil && minute(from) != minute(until))
    }
    func active(at now: Date, calendar: Calendar = .current) -> Bool {
        guard scheduled else { return true }
        guard let a = minute(from), let b = minute(until) else { return false }
        let m = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
        return a < b ? (a..<b).contains(m) : m >= a || m < b
    }
}

struct PatrolStop: Sendable {
    let band: PatrolBand
    let range: SpectrumRange
    let dial: UInt32
}

struct PatrolClock {
    let stops: [PatrolStop]
    private(set) var index: Int?
    private(set) var changeAt: Date?
    private(set) var waiting = false

    init(_ stops: [PatrolStop]) { self.stops = stops }

    /// Re-evaluate local windows every tick, including midnight and DST.
    /// Skip missed dwells after sleep rather than replaying old commands.
    mutating func advance(at now: Date, calendar: Calendar = .current) -> Bool {
        if let index, let changeAt, now < changeAt, stops[index].band.active(at: now, calendar: calendar) {
            return false
        }
        let previous = index
        for step in stops.indices {
            let candidate = ((index ?? -1) + 1 + step) % stops.count
            let band = stops[candidate].band
            guard band.active(at: now, calendar: calendar) else { continue }
            index = candidate
            changeAt = now.addingTimeInterval(Double(band.minutes) * 60)
            let changed = previous != candidate || waiting
            waiting = false
            return changed
        }
        let changed = !waiting
        waiting = true
        changeAt = nil
        index = nil
        return changed
    }
}

struct PatrolCoverage: Identifiable, Codable, Sendable {
    let id: UUID
    let range: SpectrumRange
    let dial: UInt32
    var visits = 0
    var seconds = 0.0
    var busy = 0.0
    var label: String {
        "\(range.label) · \(visits) visits · \(OvernightSession.duration(seconds)) received · \(OvernightSession.duration(busy)) active"
    }
}

@MainActor final class DiscoveryPatrol {
    let original: UInt32
    let originalMode: ReceiverMode
    let savedProfile: SpectrumProfile
    private var expectedMode: ReceiverMode
    let savedRange: SpectrumRange?
    let mode: ReceiverMode
    let engine: ObjectIdentifier
    private(set) var expected: UInt32
    private(set) var clock: PatrolClock
    private(set) var tuningSince: Date?
    private(set) var visitStart: Date?
    private var previous: UInt32
    private var previousMode: ReceiverMode
    var active: PatrolStop? { clock.index.map { clock.stops[$0] } }
    var coverage: [PatrolCoverage] {
        clock.stops.map { PatrolCoverage(id: $0.band.id, range: $0.range, dial: $0.dial) }
    }

    init(bands: [PatrolBand], hunt: SignalHunt, session: RadioSession, at now: Date, deadline: Date) throws {
        guard !bands.isEmpty, bands.count <= 24 else { throw RadioError.message("Choose 1 to 24 patrol ranges.") }
        guard let device = hunt.device, let radio = hunt.source(in: session), hunt.recording == nil else {
            throw RadioError.message("Select a live SDR and finish any dial recording before starting patrol.")
        }
        let snapshot = hunt.snapshot(session)
        let requested = radio.settings()
        guard snapshot.receiving, !snapshot.replaying, snapshot.mode == requested.mode,
              requested.frequency == snapshot.tunedFrequency, requested.running else {
            throw RadioError.message("Wait for stable live reception in Receiver Desk.")
        }
        let target: ReceiverMode = hunt.options.usesShortwavePatrol ? .shortwaveAM : snapshot.mode
        let antenna = snapshot.receiverAntenna ?? session.deskSession(for: device)?.antenna ?? session.selectedAntenna
        let hardware = device.family == .sdrplay && antenna == .highZ ? 1_000...30_000_000 : device.family.frequencyRange
        var stops = [PatrolStop]()
        for (i, band) in bands.enumerated() {
            guard let range = band.range, (1...1440).contains(band.minutes), band.validTime else {
                throw RadioError.message("Check row \(i+1). Enter MHz limits, 1–1440 minutes and distinct local times in HH:mm.")
            }
            if target == .shortwaveAM && (!ReceiverMode.shortwaveRange.contains(range.lower) ||
                                                  !ReceiverMode.shortwaveRange.contains(range.upper)) {
                throw RadioError.message("Row \(i+1) is outside Shortwave AM.")
            }
            guard let dial = range.centeredDial(mode: target, hardware: hardware) else {
                throw RadioError.message("Row \(i+1) must fit one SDR capture in the current mode and antenna range.")
            }
            var frequency = dial.frequency
            if let text = band.listen, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let requested = SignalDial.parseMHz(text, within: range.hz) else {
                    throw RadioError.message("Row \(i+1) · Choose a dial within the range or leave it blank.")
                }
                var proposed = snapshot
                proposed.mode = target
                proposed.tunerOffset = target.tunerOffset
                proposed.inputRate = target.radioRate
                proposed.tunedFrequency = requested
                guard range.fits(proposed) else {
                    throw RadioError.message("Row \(i+1) · The dial must capture the whole range. Try the midpoint.")
                }
                frequency = requested
            }
            if let reason = session.receptionIssue(frequency, mode: target, receiver: device, antenna: antenna) {
                throw RadioError.message("Row \(i+1) · " + reason)
            }
            stops.append(PatrolStop(band: band, range: range, dial: frequency))
        }
        guard deadline > now, deadline.timeIntervalSince(now) <= 86400 else {
            throw RadioError.message("Choose a patrol end time within the next 24 hours.")
        }
        let firstMinute = Calendar.current.dateInterval(of: .minute, for: now)?.start ?? now
        guard stride(from: firstMinute.timeIntervalSince1970, to: deadline.timeIntervalSince1970, by: 60).contains(where: { seconds in
            bands.contains { $0.active(at: Date(timeIntervalSince1970: seconds)) }
        }) else { throw RadioError.message("No patrol window is active before the end of this session.") }
        clock = PatrolClock(stops)
        original = snapshot.tunedFrequency
        originalMode = snapshot.mode
        expectedMode = snapshot.mode
        previousMode = snapshot.mode
        savedProfile = hunt.profile
        savedRange = hunt.range
        expected = original
        previous = original
        mode = target
        engine = ObjectIdentifier(radio as AnyObject)
    }

    func owns(_ radio: any ScanRadio) -> Bool {
        let settings = radio.settings()
        return ObjectIdentifier(radio as AnyObject) == engine && settings.running &&
            settings.mode == expectedMode && settings.frequency == expected
    }

    /// Use the physical receiver's existing engine, never select or start a receiver.
    func advance(hunt: SignalHunt, session: RadioSession, now: Date) throws -> Bool {
        guard let radio = hunt.source(in: session), owns(radio) else {
            throw RadioError.message("Receiver ownership or dial changed")
        }
        let state = hunt.snapshot(session)
        guard state.running, state.streamFailure == nil, !state.replaying else {
            throw RadioError.message("Receiver stopped, unavailable or replaying")
        }
        if let tuningSince {
            if now.timeIntervalSince(tuningSince) >= 30 && (state.tunedFrequency != expected || state.mode != expectedMode || !state.receiving) {
                throw RadioError.message("Patrol tune timed out")
            }
            if state.tunedFrequency == previous && state.mode == previousMode &&
                (state.tunedFrequency != expected || state.mode != expectedMode) { return false }
            if state.tunedFrequency == expected && state.receiving { self.tuningSince = nil }
        }
        guard state.tunedFrequency == expected, state.mode == expectedMode else { throw RadioError.message("Dial or mode changed outside patrol") }
        guard clock.advance(at: now) else { return false }
        visitStart = active == nil ? nil : now
        hunt.pause()
        hunt.stream.reset()
        guard let stop = active else { return true }
        hunt.range = stop.range
        if stop.dial != expected || expectedMode != mode {
            previous = expected
            previousMode = expectedMode
            expectedMode = mode
            expected = stop.dial
            tuningSince = now
            radio.tune(expected, mode: mode)
            if hunt.isSelected(session) { session.tuneRequest = ReceiverTuneRequest(frequency: expected, mode: mode) }
        }
        return true
    }

    func finish(hunt: SignalHunt, session: RadioSession?) {
        hunt.range = savedRange
        hunt.profile = savedProfile
        guard let session, let radio = hunt.source(in: session), owns(radio),
              expected != original || expectedMode != originalMode,
              !radio.snapshot().replaying, radio.snapshot().streamFailure == nil else { return }
        radio.tune(original, mode: originalMode)
        if hunt.isSelected(session) { session.tuneRequest = ReceiverTuneRequest(frequency: original, mode: originalMode) }
    }
}


struct DiscoveryHighlight: Identifiable, Codable, Sendable {
    let frequency: UInt32
    let reason: String
    var id: UInt32 { frequency }
    var label: String { SignalReference.hz(Double(frequency)) + " · " + reason }

    static func select(run: OvernightSession, windows: [DiscoveryWindow], source: DiscoverySource) -> [Self] {
        let history = windows.filter { $0.band.source == source && $0.band.mode == run.mode &&
            $0.start < run.start && $0.band.session != run.id && $0.samples >= 10 }
        var seen = [UInt32: Set<Int>]()
        var peaks = [UInt32: Double]()
        var coverage = [ClosedRange<UInt32>: Set<Int>]()
        for w in history {
            coverage[w.band.span, default: []].insert(w.day)
            for (hz, item) in w.signals where item.visible >= 3 {
                seen[hz, default: []].insert(w.day)
                if let peak = item.visiblePeak ?? (item.visible == item.count ? item.peak : nil) {
                    peaks[hz] = max(peaks[hz] ?? 0, peak)
                }
            }
        }
        let ranked = run.ranked.filter { $0.duration >= 5 }
        var result = [Self]()
        enum Category { case first, rare, strong }
        var used = Set<Category>()
        for signal in ranked {
            let hz = signal.frequency
            var reasons = [String]()
            var categories = Set<Category>()
            let days = seen[hz]?.count ?? 0
            if days <= 1 {
                var observed = Set<Int>()
                for (band, dates) in coverage where band.contains(hz) { observed.formUnion(dates) }
                if !observed.isEmpty && days == 0 { categories.insert(.first); reasons.append("New on this setup") }
                else if days == 1 && observed.count >= 3 { categories.insert(.rare); reasons.append("Rare · 1 of \(observed.count) previous UTC days") }
            }
            if let peak = peaks[hz], Double(signal.peak) >= peak + 6 {
                categories.insert(.strong)
                reasons.append(String(format: "Strong · %.1f dB above prior peak", Double(signal.peak) - peak))
            }
            guard categories.contains(where: { !used.contains($0) }) else { continue }
            used.formUnion(categories)
            result.append(Self(frequency: hz, reason: reasons.joined(separator: " · ")))
            if used.count == 3 { break }
        }
        if let strongest = ranked.max(by: { $0.peak < $1.peak }), !result.contains(where: { $0.frequency == strongest.frequency }) {
            result.append(Self(frequency: strongest.frequency, reason: String(format: "Strongest peak on a track lasting 5 s or more · %+.1f dB", strongest.peak)))
        }
        return result
    }
}
