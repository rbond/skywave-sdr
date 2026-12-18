import Foundation

struct ReceiverGainSettings: Codable, Equatable, Sendable {
    var rtlManualGain: Int? // Tenths of a dB; nil selects automatic tuner gain.
    var rspLNA: Int?
    var rspAutomaticIF = true
    var rspIFReduction = 40

    var valid: Bool {
        (rtlManualGain.map { (-100...1_000).contains($0) } ?? true)
        && (rspLNA.map { (0...8).contains($0) } ?? true)
        && (20...59).contains(rspIFReduction)
    }
}

struct RemoteReceiverGain: Codable, Equatable, Sendable {
    var settings: ReceiverGainSettings
    var maximumLNA: Int
    var rtlTunerGains: [Int]
    var error: String?
    var overload: Bool?

    var valid: Bool {
        settings.valid && (0...8).contains(maximumLNA)
        && rtlTunerGains.count <= 128 && Set(rtlTunerGains).count == rtlTunerGains.count
        && rtlTunerGains.allSatisfy { (-100...1_000).contains($0) }
        && (error?.utf8.count ?? 0) <= 2048
    }
}

/// Listening controls travel with the physical receiver, including shared phone sessions.
struct ReceiverSignalSettings: Codable, Equatable, Sendable {
    var audio = ListeningFilterSettings()
    var hardware = ReceiverHardwareFilters()

    var valid: Bool { audio.valid && hardware.valid }
}

/// Stored separately for each receiver and analog listening mode.
struct ReceiverSquelchSettings: Codable, Equatable, Sendable {
    enum Mode: String, Codable, CaseIterable, Sendable {
        case off, manual, adaptive
    }

    static let thresholdRange = 1...35
    static let marginRange = 1...20

    var mode: Mode = .off
    var threshold = 12 // dB above nearby noise
    var margin = 6 // dB above the adaptive baseline

    var valid: Bool {
        Self.thresholdRange.contains(threshold) && Self.marginRange.contains(margin)
    }
}

struct ListeningFilterSettings: Codable, Equatable, Sendable {
    enum NoiseReduction: Int, Codable, CaseIterable, Sendable {
        case off, low, medium, high
        var label: String { ["Off", "Low", "Medium", "High"][rawValue] }
        var attenuation: Int32 { [0, -8, -15, -24][rawValue] }
    }
    var noiseReduction = NoiseReduction.off
    var blanker = false
    var blankerThreshold = 12.0
    var blankerMicroseconds = 100
    var autoNotch = false
    var autoNotchDepth = 20.0
    var manualNotch = false
    var notchFrequency = 1_000.0
    var notchWidth = 80.0
    var highPass = 0.0
    var lowPass = 0.0

    var valid: Bool {
        blankerThreshold.isFinite && (6...30).contains(blankerThreshold)
        && (10...500).contains(blankerMicroseconds)
        && autoNotchDepth.isFinite && (6...30).contains(autoNotchDepth)
        && notchFrequency.isFinite && (100...10_000).contains(notchFrequency)
        && notchWidth.isFinite && (10...500).contains(notchWidth)
        && highPass.isFinite && (highPass == 0 || (50...1_000).contains(highPass))
        && lowPass.isFinite && (lowPass == 0 || (1_500...15_000).contains(lowPass))
        && (highPass == 0 || lowPass == 0 || highPass < lowPass)
    }
}

struct ReceiverHardwareFilters: Codable, Equatable, Sendable {
    var broadcastNotch = false
    /// Zero follows Skywave's capture profile. This is distinct from software channel width.
    var bandwidth = 0
    var dcCorrection = true
    var iqCorrection = true
    static let rspBandwidths = [200_000, 300_000, 600_000, 1_536_000]
    static let rtlBandwidths = [300_000, 600_000, 1_000_000, 1_500_000, 2_000_000]
    var valid: Bool { bandwidth == 0 || (Self.rspBandwidths + Self.rtlBandwidths).contains(bandwidth) }
}

struct RemoteSignalControls: Codable, Equatable, Sendable {
    var receiverID: String
    var mode: String
    var frequency: UInt32
    var settings: ReceiverSignalSettings
    var channelBandwidth: Int?
    var channelMinimum: Int?
    var channelMaximum: Int?
    var channelDefault: Int?
    var hardwareBandwidths: [Int]
    var hardwareBandwidthSupported: Bool
    var sdrplay: Bool
    var highZ: Bool
    var voice: Bool
    var blankerSupported: Bool
    var error: String?
    // Optional so build-34 clients/servers continue their existing filter workflow.
    var gain: RemoteReceiverGain? = nil
    // Absent in status when unsupported, or in a command to leave squelch alone.
    var squelch: ReceiverSquelchSettings? = nil

    var valid: Bool {
        receiverID.utf8.count <= 512 && mode.utf8.count <= 80 && settings.valid
        && hardwareBandwidths.count <= 8
        && Set(hardwareBandwidths).count == hardwareBandwidths.count
        && hardwareBandwidths.allSatisfy { (ReceiverHardwareFilters.rspBandwidths + ReceiverHardwareFilters.rtlBandwidths).contains($0) }
        && [channelBandwidth, channelMinimum, channelMaximum, channelDefault].allSatisfy { $0.map { (100...500_000).contains($0) } ?? true }
        && validChannelRange
        && (gain?.valid ?? true)
        && (squelch?.valid ?? true)
        && (error?.utf8.count ?? 0) <= 2048
    }

    private var validChannelRange: Bool {
        guard let minimum = channelMinimum, let maximum = channelMaximum, let fallback = channelDefault else {
            return channelMinimum == nil && channelMaximum == nil && channelDefault == nil && channelBandwidth == nil
        }
        return minimum <= maximum && (minimum...maximum).contains(fallback)
            && (channelBandwidth.map { (minimum...maximum).contains($0) } ?? true)
    }
}
