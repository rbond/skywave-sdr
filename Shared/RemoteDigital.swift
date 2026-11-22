import Foundation

enum RemoteDigitalMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case ft8 = "FT8", ft4 = "FT4", wspr = "WSPR"
    var id: Self { self }
    var period: Double { self == .ft8 ? 15 : self == .ft4 ? 7.5 : 120 }
    var presets: [RemoteDigitalPreset] {
        let frequencies: [UInt32]
        switch self {
        case .ft8: frequencies = [1_840_000,3_573_000,7_074_000,10_136_000,14_074_000,18_100_000,21_074_000,24_915_000,28_074_000,50_313_000,144_174_000]
        case .ft4: frequencies = [3_575_000,7_047_500,10_140_000,14_080_000,18_104_000,21_140_000,24_919_000,28_180_000,50_318_000,144_170_000]
        case .wspr: frequencies = [136_000,474_200,1_836_600,3_568_600,7_038_600,10_138_700,14_095_600,18_104_600,21_094_600,24_924_600,28_124_600,50_293_000,144_489_000]
        }
        return frequencies.map { hz in
            let band = hz < 300_000 ? "2200 m" : hz < 1_000_000 ? "630 m" : hz < 3_000_000 ? "160 m"
                : hz < 5_000_000 ? "80 m" : hz < 9_000_000 ? "40 m" : hz < 12_000_000 ? "30 m"
                : hz < 17_000_000 ? "20 m" : hz < 20_000_000 ? "17 m" : hz < 24_000_000 ? "15 m"
                : hz < 27_000_000 ? "12 m" : hz < 40_000_000 ? "10 m" : hz < 70_000_000 ? "6 m" : "2 m"
            return RemoteDigitalPreset(frequency: hz, band: band)
        }
    }
    var defaultFrequency: UInt32 { presets.first { $0.band == "20 m" }!.frequency }
}

struct RemoteDigitalPreset: Identifiable, Sendable {
    let frequency: UInt32
    let band: String
    var id: UInt32 { frequency }
}

struct RemoteDigitalRequest: Codable, Sendable {
    let id: UUID
    let receiverID: String? // nil chooses a free, compatible SDR
    let mode: RemoteDigitalMode
    let frequency: UInt32
    var valid: Bool { (receiverID?.utf8.count ?? 0) <= 512 && mode.presets.contains { $0.frequency == frequency } }
}

struct RemoteDigitalResult: Codable, Sendable {
    let id: UUID
    let success: Bool
    let message: String
}

struct RemoteDigitalDecode: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let time: Date
    let mode: String
    let frequency: UInt32
    let snr: Int
    let audioOffset: Int
    let timingOffset: Double?
    let message: String
    let station: String?
    let grid: String?
    let latitude: Double?
    let longitude: Double?
    var valid: Bool {
        id.utf8.count <= 1024 && time.timeIntervalSince1970.isFinite && abs(time.timeIntervalSince1970) < 4_000_000_000 && mode.utf8.count <= 40
        && (1_000...2_000_000_000).contains(frequency) && (-100...100).contains(snr)
        && (-10_000...10_000).contains(audioOffset) && (timingOffset?.isFinite ?? true)
        && message.utf8.count <= 640 && (station?.utf8.count ?? 0) <= 80 && (grid?.utf8.count ?? 0) <= 16
        && (latitude.map { $0.isFinite && (-90...90).contains($0) } ?? true)
        && (longitude.map { $0.isFinite && (-180...180).contains($0) } ?? true)
        && ((latitude == nil) == (longitude == nil))
    }
}

struct RemoteDigitalReceiver: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let available: Bool
    let detail: String
    let minimum: UInt32
    let maximum: UInt32
}

struct RemoteDigitalState: Codable, Equatable, Sendable {
    let sessionID: UUID?
    let running: Bool
    let receiving: Bool
    let decoding: Bool
    let canControl: Bool
    let mode: String
    let frequency: UInt32
    let receiverID: String?
    let receiver: String
    let detail: String
    let availableModes: [RemoteDigitalMode]
    let receivers: [RemoteDigitalReceiver]
    let decodes: [RemoteDigitalDecode]
    var valid: Bool {
        (1_000...2_000_000_000).contains(frequency) && (!running || sessionID != nil)
        && mode.utf8.count <= 40 && receiver.utf8.count <= 320 && detail.utf8.count <= 2048
        && (receiverID?.utf8.count ?? 0) <= 512 && availableModes.count <= 3
        && receivers.count <= 40 && Set(receivers.map(\.id)).count == receivers.count
        && receivers.allSatisfy { $0.id.utf8.count <= 512 && $0.name.utf8.count <= 320 && $0.detail.utf8.count <= 1024 && $0.minimum <= $0.maximum }
        && decodes.count <= 200 && Set(decodes.map(\.id)).count == decodes.count && decodes.allSatisfy(\.valid)
    }
}

struct RemoteDigitalSpectrum: Codable, Sendable {
    let sessionID: UUID
    let end: Date
    let levels: Data // -128 dBFS + value * 0.5
    let waterfall: Data // adaptive relative intensity
    var valid: Bool { end.timeIntervalSince1970.isFinite && abs(end.timeIntervalSince1970) < 4_000_000_000 && levels.count == 321 && waterfall.count == 321 }
}
