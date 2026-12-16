import Foundation

/// A read-only join. The original report keeps the candidates that were available on air.
struct ReceptionReview: Sendable {
    struct Visit: Identifiable, Sendable {
        let id: Date
        let lower: UInt32
        let upper: UInt32
        var samples = 0
        var visible = [UInt32: Int]()
        func includes(_ hz: UInt32) -> Bool { lower <= hz && hz <= upper }
    }

    struct Candidate: Sendable {
        let name: String
        let detail: String
        let first: Date
    }

    let visits: [Visit]
    let season: String?
    let samples: [UInt32: [SignalDiscovery]]
    let candidates: [UInt32: [Candidate]]
    let timed: Set<UInt32>
    let legacyTimes: Bool

    init(run: OvernightSession, windows: [DiscoveryWindow], training: [TrainingSample],
         guide: ShortwaveSchedule?) {
        var times = [UInt32: Set<Date>]()
        var history = [Visit]()
        var legacy = false
        let blocks = windows.filter { window in
            window.band.session == run.id && window.band.mode == run.mode &&
                (run.receiverKey == nil || window.band.source.key == run.receiverKey) &&
                window.start >= run.start && window.start <= run.through && window.samples > 0
        }.sorted { $0.start < $1.start }
        for block in blocks {
            let band = block.band
            // Legacy patrols split a visit at the UTC half hour. Rejoin only adjacent
            // blocks of the same range. New visits carry the patrol's start timestamp.
            let previous = history.last
            let sameRange = previous?.lower == band.lower && previous?.upper == band.upper
            let continues = block.patrolVisit.map { $0 == previous?.id } ?? (run.patrol != nil && sameRange)
            if !sameRange || !continues {
                history.append(Visit(id: block.patrolVisit ?? block.start, lower: band.lower, upper: band.upper))
            }
            let i = history.count - 1
            history[i].samples += block.samples
            for (hz, signal) in block.signals where signal.visible > 0 && run.signals[hz] != nil {
                history[i].visible[hz, default: 0] += signal.visible
                if let mask = signal.visibleMinutes {
                    for minute in 0..<30 where mask & (1 << minute) != 0 {
                        let stamp = Date(timeIntervalSince1970: Double(block.slot * 1800 + minute * 60))
                        if stamp <= run.through { times[hz, default: []].insert(max(stamp, block.start)) }
                    }
                } else if signal.count == signal.visible, signal.first >= block.start, signal.first <= run.through {
                    legacy = true
                    times[hz, default: []].insert(signal.first)
                }
            }
        }
        visits = history
        legacyTimes = legacy
        var captures = [UInt32: [SignalDiscovery]]()
        for sample in training where sample.runID == run.id {
            let entry = sample.entry
            guard let hz = entry.bookmark?.group,
                  entry.date >= run.start, entry.date <= run.through else { continue }
            // Training and the session timer sample independently. Count all saved
            // captures in the band even when a brief group missed the timer tick.
            captures[hz, default: []].append(entry)
            if run.signals[hz] != nil { times[hz, default: []].insert(entry.date) }
        }
        samples = captures.mapValues { $0.sorted { $0.date < $1.date } }
        for signal in run.signals.values {
            if let last = signal.lastDetection, last >= run.start, last <= run.through {
                times[signal.frequency, default: []].insert(last)
            }
        }
        timed = Set(times.keys)
        season = guide?.season
        var matches = [UInt32: [Candidate]]()
        let stations = Dictionary(grouping: guide?.broadcasts ?? [], by: \.frequency)
        for (hz, stamps) in times where ReceiverMode.shortwaveRange.contains(hz) {
            guard let options = stations[hz] else { continue }
            let sorted = stamps.sorted()
            var seen = Set<String>()
            for station in options {
                guard let first = sorted.first(where: station.isOnAir(at:)) else { continue }
                let detail = [station.site, station.country ?? "", station.languages.joined(separator: ", "),
                              station.timeLabel].filter { !$0.isEmpty }.joined(separator: " · ")
                guard seen.insert(station.broadcaster + " · " + detail).inserted else { continue }
                matches[hz, default: []].append(Candidate(name: station.broadcaster, detail: detail, first: first))
            }
        }
        candidates = matches
    }
}
