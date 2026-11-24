import Foundation

/// Display-only data. No pairing keys, Mac addresses, APRS messages or location.
struct RadioActivityState: Codable, Hashable, Sendable {
    let receiver: String
    let frequency: UInt32
    let mode: String
    let mac: String
    let receiving: Bool
    let dstarAudio: Bool?

    init(receiver: String, frequency: UInt32, mode: String, mac: String, receiving: Bool, dstarAudio: Bool = false) {
        self.receiver = String(receiver.prefix(80))
        self.frequency = frequency
        self.mode = String(mode.prefix(40))
        self.mac = String(mac.prefix(80))
        self.receiving = receiving
        self.dstarAudio = dstarAudio ? true : nil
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
