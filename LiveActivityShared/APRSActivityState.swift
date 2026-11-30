import Foundation

/// Bounded display data only: no position, message body, digipeater path or
/// pairing credentials. Counts describe this connection, not a network total.
struct APRSActivityState: Codable, Hashable, Sendable {
    enum Phase: String, Codable, Sendable { case checking, monitoring, configuring }
    struct Tuning: Codable, Hashable, Sendable {
        let band: Int
        let frequency: UInt32
        let bitsPerSecond: Int
        let verifiedAt: Date
        var summary: String { "\(band == 0 ? "A" : "B") · \(compact) MHz · \(bitsPerSecond) bps" }
        var compact: String {
            var value = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), Double(frequency) / 1_000_000)
            while value.last == "0" { value.removeLast() }
            if value.last == "." { value.removeLast() }
            return value
        }
    }
    let adapter: String
    let packets: Int
    let stations: Int
    let lastSource: String?
    let lastPacketAt: Date?
    let startedAt: Date
    let radioCheckedAt: Date?
    let phase: Phase
    let background: Bool
    let tuning: Tuning?

    init(adapter: String, packets: Int, stations: Int, lastSource: String?, lastPacketAt: Date?,
         startedAt: Date, radioCheckedAt: Date?, phase: Phase, background: Bool, tuning: Tuning? = nil) {
        self.adapter = String(adapter.prefix(48))
        self.packets = min(max(0, packets), 999_999_999)
        self.stations = min(max(0, stations), 500)
        self.lastSource = lastSource.map { String($0.prefix(16)) }
        self.lastPacketAt = lastPacketAt
        self.startedAt = startedAt
        self.radioCheckedAt = radioCheckedAt
        self.phase = phase
        self.background = background
        if let tuning, (0...1).contains(tuning.band), (100_000...524_000_000).contains(tuning.frequency),
           [1200, 9600].contains(tuning.bitsPerSecond), tuning.verifiedAt.timeIntervalSince1970.isFinite { self.tuning = tuning }
        else { self.tuning = nil }
    }

    var stationLabel: String { stations >= 500 ? "500" : String(stations) }
    var compactPackets: String { packets > 999 ? "999+" : String(packets) }
}
