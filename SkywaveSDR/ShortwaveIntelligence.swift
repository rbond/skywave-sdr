import Foundation

extension DiscoveryPreferences {
    func acceptsArrival(_ station: ShortwaveBroadcast) -> Bool {
        onlySelectedArrivals != true || arrivalStations?.contains(station.broadcaster) == true
    }
}

/// Same UTC solar approximation for path ranking and the map. No location
/// request or network forecast is involved.
struct ShortwaveSun: Sendable {
    private let tilt, rotation: Double
    private let r = Double.pi / 180

    init(_ at: Date) {
        let days = at.timeIntervalSince1970 / 86400
        let day = ShortwaveSchedule.utc.ordinality(of: .day, in: .year, for: at) ?? 1
        tilt = -23.44 * r * cos(2 * .pi * (Double(day) + 10) / 365.25)
        rotation = 360 * (days - floor(days) - 0.5)
    }

    func elevation(_ point: SpectrumLocation) -> Double {
        let lat = point.latitude * r
        let value = sin(lat) * sin(tilt) + cos(lat) * cos(tilt) * cos((rotation + point.longitude) * r)
        return asin(max(-1, min(1, value))) / r
    }

    var nightPole: Double { tilt > 0 ? -90 : 90 }

    func boundary(at longitude: Double) -> Double {
        atan(-cos((rotation + longitude) * r) / tan(tilt)) / r
    }

    func twilight(_ point: SpectrumLocation) -> Bool { abs(elevation(point)) <= 6 }
}

struct ShortwaveHistory: Sendable {
    struct Bin: Identifiable, Sendable {
        let id: String
        var samples = 0
        var sum = 0.0
        var days = Set<Int>()
        var mean: Double { sum / Double(max(1, samples)) }

        mutating func add(_ sample: FrequencySample, day: Int) {
            samples += sample.visible
            sum += sample.visibleSum
            days.insert(day)
        }
    }

    var hours = [Bin]()
    var bands = [Bin]()
    private(set) var priorDays = [UInt32: Set<Int>]()

    init(_ windows: [DiscoveryWindow], source: DiscoverySource, at now: Date) {
        var byHour = [String: Bin]()
        var byBand = [String: Bin]()
        let current = Int(now.timeIntervalSince1970 / 3600)
        for window in windows where window.band.source == source && window.band.mode == .shortwaveAM
            && window.start <= now && now.timeIntervalSince(window.start) <= 35 * 86400 {
            let hour = window.slot / 2 % 24
            let clock = String(format: "%02d:00 UTC", hour)
            for (hz, sample) in window.signals where sample.visible >= 3 {
                let band = "\(hz / 1_000_000)–\(hz / 1_000_000 + 1) MHz"
                byHour[clock, default: Bin(id: clock)].add(sample, day: window.day)
                byBand[band, default: Bin(id: band)].add(sample, day: window.day)
                if current % 24 == hour, window.day < current / 24 {
                    priorDays[hz, default: []].insert(window.day)
                }
            }
        }
        func strongest(_ a: Bin, _ b: Bin) -> Bool {
            if a.mean != b.mean { return a.mean > b.mean }
            return a.id < b.id
        }
        hours = byHour.values.sorted(by: strongest)
        bands = byBand.values.sorted(by: strongest)
    }
}

struct ShortwavePick: Identifiable, Sendable {
    let station: ShortwaveBroadcast
    let path: String
    let twilight: Bool
    let score: Double
    let days: Int
    let alternatives: Int
    var id: Int { station.id }
    var khz: String { "\(station.frequency / 1000) kHz" }

    static func rank(_ broadcasts: [ShortwaveBroadcast], at now: Date, listener: SpectrumLocation?,
                     history: ShortwaveHistory) -> [Self] {
        let sun = ShortwaveSun(now)
        let active = broadcasts.filter { $0.isOnAir(at: now) }
        let counts = Dictionary(grouping: active, by: \.frequency)
        return active.map { station in
            let path = station.pathRank(listener, at: now)
            let twilight = listener.map(sun.twilight) == true && station.transmitter.map(sun.twilight) == true
            let days = history.priorDays[station.frequency]?.count ?? 0
            let score = path.score + Double(min(5, days)) + (twilight ? 1 : 0)
            return Self(station: station, path: path.detail, twilight: twilight, score: score, days: days,
                        alternatives: (counts[station.frequency]?.count ?? 1) - 1)
        }.sorted { a, b in
            if a.score != b.score { return a.score > b.score }
            if a.station.frequency != b.station.frequency { return a.station.frequency < b.station.frequency }
            return a.id < b.id
        }
    }

    // Reorder only the live subset as the detector ticks. The more expensive
    // schedule/solar pass runs once per UTC minute or when the setup changes.
    static func ordered(_ picks: [Self], live: [Int: LiveSignalRow], liveOnly: Bool) -> [Self] {
        var detected = [Self]()
        var recent = [Self]()
        var other = [Self]()
        for pick in picks {
            if let row = live[pick.id] {
                if row.isLive { detected.append(pick) } else { recent.append(pick) }
            }
            else if !liveOnly { other.append(pick) }
        }
        return detected.sorted { a, b in
            let x = live[a.id]?.signal.margin ?? 0, y = live[b.id]?.signal.margin ?? 0
            return x == y ? a.score > b.score : x > y
        } + recent + other
    }
}

struct DXReport: Codable, Sendable {
    var country = ""
    var site = ""
    var quality = 3
    var label: String { [country, site, "Readability \(quality)/5"].filter { !$0.isEmpty }.joined(separator: " · ") }
}

extension SignalDiscovery {
    var confirmedDX: DXReport? { status == .confirmed ? dx : nil }
    // Revisit a dial recording using its original timestamp. Preserve custom
    // titles and leave ambiguous station and transmitter fields to the listener.
    func dxDraft(using broadcasts: [ShortwaveBroadcast]) -> Self {
        var draft = self
        draft.dx = DXReport()
        guard let date = observation.scheduleTime else { return draft }
        let matches = broadcasts.filter { abs(Double($0.frequency) - frequency) <= 1_000 && $0.isOnAir(at: date) }
        if matches.count == 1, let match = matches.first {
            if title.hasPrefix("Dial recording · ") || title == "HFCC · " + match.broadcaster {
                draft.title = match.broadcaster
            }
            draft.dx = DXReport(country: match.country ?? "", site: match.site)
        }
        return draft
    }

    var dxEligible: Bool {
        mode == .shortwaveAM || dx != nil || (2_000_000...30_000_000).contains(frequency)
    }
}
