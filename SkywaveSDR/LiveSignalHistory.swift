import Foundation

enum SignalPersistence: Int, CaseIterable {
    case off = 0, five = 5, ten = 10, fifteen = 15, thirty = 30, sixty = 60, twoMinutes = 120

    var label: String {
        switch self {
        case .off: "Off"
        case .sixty: "1 min"
        case .twoMinutes: "2 min"
        default: "\(rawValue) s"
        }
    }
}

/// A display row can span multiple detector tracks. Only the original tracks
/// contribute to recording, alerts, activity totals and overnight monitoring.
struct LiveSignalRow: Identifiable {
    enum Status: String {
        case live = "Live"
        case fading = "Fading"
        case intermittent = "Intermittent"
        case lost = "Recently lost"
    }

    let id: UUID
    var signal: WaterfallSignal
    var hint: HuntHint
    var strengths: [Float]
    var trail = DiscoveryTrail()
    fileprivate var returns = [Date]()
    fileprivate var age: TimeInterval = 0

    // On the first miss the row freezes the last valid waterfall crop.
    var isLive: Bool { !signal.ended }
    var status: Status {
        if isLive { return returns.count >= 2 ? .intermittent : .live }
        return age < 5 ? .fading : .lost
    }
    var lastSeen: String {
        if isLive { return "Now" }
        return age < 1 ? "<1 s ago" : "\(Int(age)) s ago"
    }
}

struct LiveSignalHistory {
    private(set) var rows = [LiveSignalRow]()

    mutating func exclude(_ ids: Set<UUID>) {
        rows.removeAll { ids.contains($0.signal.id) }
    }

    mutating func trim(to persistence: SignalPersistence) {
        rows.removeAll { !$0.isLive && $0.age >= Double(persistence.rawValue) }
        if persistence == .off {
            for i in rows.indices { rows[i].returns.removeAll() }
        }
    }

    mutating func update(_ signals: [WaterfallSignal], hints: [UUID: HuntHint], strengths: [UUID: [Float]],
                         previous: WaterfallDetector, current: WaterfallDetector, persistence: SignalPersistence, now: Date) {
        let limit = Double(persistence.rawValue)
        let ids = Set(signals.map(\.id))
        var remaining = rows.filter { ids.contains($0.signal.id) || now.timeIntervalSince($0.signal.last) < limit }
        var next = [LiveSignalRow]()
        for signal in signals {
            // Reserve continuing tracks first. After a fade only match a nearby
            // peak within one FFT bin, never the much wider watch tolerance.
            let index = remaining.firstIndex { $0.signal.id == signal.id } ?? remaining.indices.filter { i in
                let old = remaining[i].signal
                return !ids.contains(old.id) && abs(old.observedHz - signal.observedHz) <= signal.step
            }.min { a, b in
                abs(remaining[a].signal.observedHz - signal.observedHz) < abs(remaining[b].signal.observedHz - signal.observedHz)
            }
            let old = index.map { remaining.remove(at: $0) }
            var row = LiveSignalRow(id: old?.id ?? UUID(), signal: signal,
                                    hint: hints[signal.id] ?? HuntHint(), strengths: strengths[signal.id] ?? [])
            if let old {
                row.trail = old.trail
                row.returns = old.returns.filter { now.timeIntervalSince($0) < 30 }
                if !old.isLive {
                    if row.returns.count == 2 { row.returns.removeFirst() }
                    row.returns.append(now)
                }
            }
            row.trail.append(current.trailSlice(signal), margin: signal.margin, at: now)
            next.append(row)
        }
        // Limit memory on noisy bands. Keep every current detection, then
        // prioritize the most recent missing rows up to 96 total.
        for var row in remaining.sorted(by: { $0.signal.last > $1.signal.last }) {
            guard next.count < 96 else { break }
            if row.isLive { row.signal.saved = previous.measurement(for: row.signal) }
            row.trail.append([], margin: nil, at: now)
            row.age = max(0, now.timeIntervalSince(row.signal.last))
            next.append(row)
        }
        rows = next.sorted { $0.signal.observedHz < $1.signal.observedHz }
    }
}
