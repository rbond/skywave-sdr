import Foundation

struct ReceiverGainSettings: Codable, Equatable, Sendable {
    var rtlManualGain: Int?  // Tenths of a dB. Nil selects automatic tuner gain.
    var rspLNA: Int?
    var rspAutomaticIF = true
    var rspIFReduction = 40

    static func rspMaximumLNA(at frequency: UInt32, antenna: ReceiverAntenna) -> Int {
        if antenna == .highZ { return 4 }
        return frequency >= 420_000_000 ? 5 : 8
    }
}

struct ReceiverDeskSettings: Codable, Sendable {
    var gainByReceiver: [String: ReceiverGainSettings] = [:]
    var bandwidthByMode: [String: Int] = [:]
    var stepByMode: [String: Int] = [:]

    static let steps = [100, 500, 1_000, 2_500, 5_000, 6_250, 8_330, 9_000, 10_000, 12_500, 25_000, 50_000, 100_000, 200_000]
}
