import Foundation

enum ReceiverMode: String, CaseIterable, Identifiable, Sendable, Codable {
    case broadcastFM = "Broadcast FM"
    case publicSafetyWideFM = "Public Safety FM (wide)"
    case publicSafetyFM = "Public Safety FM"
    case railroadFM = "Railroad FM"
    case marineFM = "Marine VHF FM"
    case gmrsFM = "GMRS FM"
    case frsFM = "FRS FM"
    case mursFM = "MURS FM"
    case cbAM = "CB AM"
    case broadcastAM = "Broadcast AM"
    case aviationAM = "Aviation AM"
    case amateurFM = "Amateur FM"
    case amateurUSB = "Amateur USB"
    case hdRadio = "HD Radio / IBOC"
    case weather = "NOAA Weather (NFM)"
    case adsb = "Aircraft ADS-B"
    case ais = "Marine AIS"
    var id: String { rawValue }
    var tunerOffset: UInt32 { (self == .broadcastAM || self == .cbAM || self == .amateurUSB || isPersonalFM) ? 128_000 : 0 }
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
    var isAM: Bool { self == .aviationAM || self == .broadcastAM || self == .cbAM }
    var radioRate: UInt32 {
        switch self {
        case .hdRadio: 1_488_375
        case .adsb: 2_000_000
        case .ais: 230_400
        default: 2_048_000
        }
    }
    var audioRate: Double { self == .hdRadio ? 44_100 : 48_000 }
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
