import Foundation

/// Display-only data. No pairing keys, Mac addresses, APRS messages or location.
struct RadioActivityState: Codable, Hashable, Sendable {
    let receiver: String
    let frequency: UInt32
    let mode: String
    let mac: String
    let receiving: Bool
    let dstarAudio: Bool?
    /// Actual receipt time of a valid Mac status, not a widget redraw time.
    var confirmedAt: Date? = nil

    init(receiver: String, frequency: UInt32, mode: String, mac: String, receiving: Bool, dstarAudio: Bool = false, confirmedAt: Date? = nil) {
        self.receiver = String(receiver.prefix(80))
        self.frequency = frequency
        self.mode = String(mode.prefix(40))
        self.mac = String(mac.prefix(80))
        self.receiving = receiving
        self.dstarAudio = dstarAudio ? true : nil
        self.confirmedAt = confirmedAt
    }
    func sameDisplay(as other: Self) -> Bool {
        var lhs = self, rhs = other
        lhs.confirmedAt = nil; rhs.confirmedAt = nil
        return lhs == rhs
    }
    var frequencyLabel: String {
        dstarAudio == true ? "D-STAR · USB audio" : String(format: "%.6f MHz", locale: Locale(identifier: "en_US_POSIX"), Double(frequency) / 1_000_000)
    }
    var compactFrequency: String {
        if dstarAudio == true { return "D-STAR" }
        let gigahertz = frequency >= 1_000_000_000
        var value = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), Double(frequency) / (gigahertz ? 1_000_000_000 : 1_000_000))
        while value.last == "0" { value.removeLast() }
        if value.last == "." { value.removeLast() }
        return value
    }
    var compactUnit: String { dstarAudio == true ? "audio" : frequency >= 1_000_000_000 ? "GHz" : "MHz" }
}

/// Widget freshness is distinct from the 12-second network heartbeat and the
/// APRS reception window. Only fresh Mac evidence can extend the display lease.
enum RadioActivityFreshness {
    static let refreshInterval: TimeInterval = 30
    static let displayLifetime: TimeInterval = 120
    static let maximumStatusAge: TimeInterval = 12
    static func recent(_ state: RadioActivityState, at date: Date) -> Bool {
        guard let confirmed = state.confirmedAt, confirmed.timeIntervalSince1970.isFinite else { return false }
        return (-2...maximumStatusAge).contains(date.timeIntervalSince(confirmed))
    }
    static func staleDate(for state: RadioActivityState) -> Date? {
        state.confirmedAt?.addingTimeInterval(displayLifetime)
    }
    static func shouldPublish(_ desired: RadioActivityState, after published: RadioActivityState?,
                              publishedAt: Date, now: Date, force: Bool = false) -> Bool {
        guard recent(desired, at: now) else { return false }
        guard let published else { return true }
        if !desired.sameDisplay(as: published) { return true }
        guard let proof = desired.confirmedAt, proof > (published.confirmedAt ?? .distantPast) else { return false }
        return force || now.timeIntervalSince(publishedAt) >= refreshInterval
    }
}
