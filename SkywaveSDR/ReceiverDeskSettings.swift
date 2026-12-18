import Foundation

extension ReceiverGainSettings {
    static func rspMaximumLNA(at frequency: UInt32, antenna: ReceiverAntenna) -> Int {
        if antenna == .highZ { return 4 }
        return frequency >= 420_000_000 ? 5 : 8
    }
}

struct ReceiverDeskSettings: Codable, Sendable {
    var gainByReceiver: [String: ReceiverGainSettings] = [:]
    var bandwidthByMode: [String: Int] = [:]
    var signalByReceiver: [String: ReceiverSignalSettings] = [:]
    var squelchByReceiver: [String: [String: ReceiverSquelchSettings]] = [:]
    var stepByMode: [String: Int] = [:]

    private enum CodingKeys: String, CodingKey {
        case gainByReceiver, bandwidthByMode, stepByMode, signalByReceiver, squelchByReceiver
    }
    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        gainByReceiver = try c.decodeIfPresent([String: ReceiverGainSettings].self, forKey: .gainByReceiver) ?? [:]
        bandwidthByMode = try c.decodeIfPresent([String: Int].self, forKey: .bandwidthByMode) ?? [:]
        stepByMode = try c.decodeIfPresent([String: Int].self, forKey: .stepByMode) ?? [:]
        signalByReceiver = try c.decodeIfPresent([String: ReceiverSignalSettings].self, forKey: .signalByReceiver) ?? [:]
        signalByReceiver = signalByReceiver.filter { $0.value.valid }
        let saved = try c.decodeIfPresent([String: [String: ReceiverSquelchSettings]].self, forKey: .squelchByReceiver)
        squelchByReceiver = (saved ?? [:]).mapValues { modes in
            modes.filter { ReceiverMode(rawValue: $0.key)?.supportsListeningFilters == true && $0.value.valid }
        }
    }

    static let steps = [100, 500, 1_000, 2_500, 5_000, 6_250, 8_330, 9_000, 10_000, 12_500, 25_000, 50_000, 100_000, 200_000]
}


extension ReceiverMode {
    var deskSteps: [Int] { self == .shortwaveAM ? [1_000, 5_000] : ReceiverDeskSettings.steps }
    var supportsListeningFilters: Bool { self != .hdRadio && self != .adsb && self != .ais }
    var supportsVoiceCleanup: Bool { isAM || isPersonalFM || sideband != nil || self == .weather }
    func hardwareBandwidths(sdrplay: Bool, channelWidth: Int? = nil) -> [Int] {
        guard supportsListeningFilters else { return [] }
        let minimum = Int(tunerOffset) * 2 + (channelWidth ?? deskFilterRange?.upperBound ?? 240_000)
        return (sdrplay ? ReceiverHardwareFilters.rspBandwidths : ReceiverHardwareFilters.rtlBandwidths)
            .filter { $0 >= minimum && $0 <= Int(radioRate) }
    }
}

extension ReceiverSignalSettings {
    func effective(mode: ReceiverMode, frequency: UInt32, antenna: ReceiverAntenna, sdrplay: Bool) -> Self {
        var result = valid ? self : Self()
        if !mode.supportsListeningFilters { return Self() }
        if !mode.supportsVoiceCleanup { result.audio.noiseReduction = .off; result.audio.autoNotch = false }
        if !mode.hardwareBandwidths(sdrplay: sdrplay).contains(result.hardware.bandwidth) { result.hardware.bandwidth = 0 }
        if antenna == .highZ || (500_000...1_800_000).contains(frequency) || (80_000_000...110_000_000).contains(frequency) {
            result.hardware.broadcastNotch = false
        }
        return result
    }
}
