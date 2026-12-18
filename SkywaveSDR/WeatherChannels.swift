import Foundation

enum ReceiverSideband: Equatable, Sendable {
    case upper, lower

    func passband(width: Int) -> ClosedRange<Int> {
        let edge = 300
        switch self {
        case .upper: return edge...(edge + width)
        case .lower: return -(edge + width)...(-edge)
        }
    }
}

enum ReceiverMode: String, CaseIterable, Identifiable, Sendable, Codable {
    case broadcastFM = "Broadcast FM"
    case broadcastAM = "Broadcast AM"
    case shortwaveAM = "Shortwave AM"
    case hdRadio = "HD Radio / IBOC"
    case publicSafetyWideFM = "Public Safety FM (wide)"
    case publicSafetyFM = "Public Safety FM"
    case railroadFM = "Railroad FM"
    case marineFM = "Marine VHF FM"
    case gmrsFM = "GMRS FM"
    case frsFM = "FRS FM"
    case mursFM = "MURS FM"
    case cbAM = "CB AM"
    case aviationAM = "Aviation AM"
    case aviationHF = "HF Aviation USB"
    case amateurFM = "Amateur FM"
    case amateurUSB = "Amateur USB"
    case amateurLSB = "Amateur LSB"
    case amateurAM = "Amateur AM"
    case weather = "NOAA Weather (NFM)"
    case adsb = "Aircraft ADS-B"
    case ais = "Marine AIS"
    static let shortwaveRange: ClosedRange<UInt32> = 1_700_000...30_000_000
    var id: String { rawValue }
    var tunerOffset: UInt32 {
        ((isAM && self != .aviationAM) || sideband != nil || isPersonalFM) ? 128_000 : 0
    }
    var sideband: ReceiverSideband? {
        switch self {
        case .amateurUSB, .aviationHF: .upper
        case .amateurLSB: .lower
        default: nil
        }
    }
    var isPersonalFM: Bool {
        switch self {
        case .gmrsFM, .frsFM, .mursFM, .publicSafetyFM, .publicSafetyWideFM, .railroadFM, .marineFM, .amateurFM: true
        default: false
        }
    }
    func narrowVoice(at frequency: UInt32) -> Bool {
        if self == .frsFM || self == .publicSafetyFM || self == .railroadFM { return true }
        if self == .mursFM { return frequency < 154_000_000 }
        return self == .gmrsFM && frequency >= 467_562_500 && frequency <= 467_712_500 && (frequency-467_562_500)%25_000 == 0
    }
    var isAM: Bool { self == .aviationAM || self == .broadcastAM || self == .shortwaveAM || self == .cbAM || self == .amateurAM }

    func dialIssue(at frequency: UInt32) -> String? {
        if self == .shortwaveAM && !Self.shortwaveRange.contains(frequency) {
            return "Enter a frequency from 1.7 to 30 MHz for Shortwave AM."
        }
        return nil
    }
    /// Desk audio decoders accept a resampled channel. Packet decoders keep
    /// their own acquisition formats and clocks.
    var supportsWideCapture: Bool { self != .adsb && self != .ais }

    var radioRate: UInt32 {
        switch self {
        case .hdRadio: 1_488_375
        case .adsb: 2_000_000
        case .ais: 230_400
        default: 2_048_000
        }
    }
    var audioRate: Double { self == .hdRadio ? 44_100 : 48_000 }

    var deskFilterRange: ClosedRange<Int>? {
        if self == .broadcastFM { return 120_000...240_000 }
        if self == .shortwaveAM { return 4_000...12_000 }
        if sideband != nil { return 900...2_800 }
        if isAM || isPersonalFM || self == .weather { return 4_000...22_000 }
        return nil
    }

    func defaultDeskBandwidth(at frequency: UInt32) -> Int? {
        if self == .broadcastFM { return 200_000 }
        if sideband != nil { return 2_700 }
        if self == .amateurAM { return 6_000 }
        if self == .shortwaveAM { return 8_000 }
        if isPersonalFM { return narrowVoice(at: frequency) ? 10_000 : 20_000 }
        if isAM || self == .weather { return 16_000 }
        return nil
    }

    var defaultDeskStep: Int {
        switch self {
        case .broadcastFM, .hdRadio: 200_000
        case .broadcastAM, .cbAM: 10_000
        case .shortwaveAM: 5_000
        case .amateurUSB, .amateurLSB, .aviationHF: 100
        case .amateurAM: 1_000
        case .railroadFM, .aviationAM, .weather: 25_000
        default: 12_500
        }
    }
}
struct WeatherChannel: Identifiable {
    let id: Int
    let frequency: UInt32
    var name: String { "WX\(id)" }
    var frequencyLabel: String { String(format: "%.3f", Double(frequency)/1_000_000) }
    // Conventional marine/weather-radio numbering, not ascending frequency order.
    static let all: [WeatherChannel] = [
        .init(id: 1, frequency: 162_550_000), .init(id: 2, frequency: 162_400_000),
        .init(id: 3, frequency: 162_475_000), .init(id: 4, frequency: 162_425_000),
        .init(id: 5, frequency: 162_450_000), .init(id: 6, frequency: 162_500_000),
        .init(id: 7, frequency: 162_525_000)
    ]
}
