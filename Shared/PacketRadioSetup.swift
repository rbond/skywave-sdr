import Foundation

struct PacketRadioBandState: Codable, Equatable, Sendable {
    let band: Int
    let frequency: UInt32
    let mode: Int
    let source: Int
    let vfoFrequency: UInt32?
    let vfoMode: Int?
    let memoryChannel: Int?

    init(band: Int, frequency: UInt32, mode: Int, source: Int,
         vfoFrequency: UInt32? = nil, vfoMode: Int? = nil, memoryChannel: Int? = nil) {
        self.band = band; self.frequency = frequency; self.mode = mode; self.source = source
        self.vfoFrequency = vfoFrequency; self.vfoMode = vfoMode; self.memoryChannel = memoryChannel
    }
    var valid: Bool {
        (0...1).contains(band) && (100_000...524_000_000).contains(frequency) && (0...9).contains(mode) && (0...3).contains(source)
            && vfoFrequency.map { (100_000...524_000_000).contains($0) } != false
            && vfoMode.map { (0...9).contains($0) } != false
            && memoryChannel.map { (0...999).contains($0) } != false
    }
    var sourceDescription: String {
        switch source {
        case 0: "VFO"
        case 1: memoryChannel.map { String(format: "Memory %03d", $0) } ?? "Memory"
        case 2: "Call"
        default: "Unsupported source"
        }
    }
    var canSwitchToVFO: Bool {
        [1, 2].contains(source) && vfoFrequency != nil && vfoMode != nil && (source != 1 || memoryChannel != nil)
    }
}

/// Focused operating settings, never a Mac configuration-library snapshot.
struct PacketRadioSettings: Codable, Equatable, Sendable {
    let model: String
    let firmware: String
    let radioAddress: [UInt8]
    let band: Int
    let bitsPerSecond: Int
    let activeBand: Int
    let singleBand: Bool
    let bands: [PacketRadioBandState]
    let readAt: Date
    var selected: PacketRadioBandState { bands.first { $0.band == band }! }
    var valid: Bool {
        ["TH-D74", "TH-D74A", "TH-D74E"].contains(model) && !firmware.isEmpty && firmware.utf8.count <= 80
            && radioAddress.count == 6 && radioAddress.contains { $0 != 0 } && (0...1).contains(band)
            && [1200, 9600].contains(bitsPerSecond) && (0...1).contains(activeBand)
            && bands.count == 2 && Set(bands.map(\.band)) == Set([0, 1]) && bands.allSatisfy(\.valid)
            && readAt.timeIntervalSince1970.isFinite
    }
    func sameOperatingSettings(as other: Self) -> Bool {
        model == other.model && firmware == other.firmware && radioAddress == other.radioAddress
            && band == other.band && bitsPerSecond == other.bitsPerSecond && activeBand == other.activeBand
            && singleBand == other.singleBand && bands.sorted { $0.band < $1.band } == other.bands.sorted { $0.band < $1.band }
    }
    static func mhz(_ frequency: UInt32) -> String { String(format: "%u.%06u", frequency / 1_000_000, frequency % 1_000_000) }
    static func frequency(_ text: String) throws -> UInt32 {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), !parts[0].isEmpty,
              parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              parts.count == 1 || (1...6).contains(parts[1].count), let whole = UInt32(parts[0]), whole <= 524 else {
            throw APRSOperationError.invalid("Enter MHz with up to six decimal places.")
        }
        let decimal = parts.count == 2 ? String(parts[1]).padding(toLength: 6, withPad: "0", startingAt: 0) : "000000"
        guard let fraction = UInt32(decimal), (100_000...524_000_000).contains(whole * 1_000_000 + fraction) else {
            throw APRSOperationError.invalid("Use a frequency from 0.100000 to 524.000000 MHz supported by the handheld.")
        }
        return whole * 1_000_000 + fraction
    }
}

struct PacketRadioPreset: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var band: Int
    var frequency: UInt32
    var bitsPerSecond: Int
    var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.utf8.count <= 80
            && !name.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
            && (0...1).contains(band) && (100_000...524_000_000).contains(frequency) && [1200, 9600].contains(bitsPerSecond)
    }
    var summary: String { "Band \(band == 0 ? "A" : "B") · \(PacketRadioSettings.mhz(frequency)) MHz · FM · \(bitsPerSecond) bps" }
    func changes(from settings: PacketRadioSettings) throws -> [String] {
        guard valid, settings.valid else { throw APRSOperationError.invalid("Read a supported radio and use valid packet settings first.") }
        guard let target = settings.bands.first(where: { $0.band == band }), target.source == 0 || target.canSwitchToVFO else {
            throw APRSOperationError.invalid("The starting Call/memory selection and underlying VFO could not be read for recovery. Select VFO on Band \(band == 0 ? "A" : "B") on the handheld or read again before reviewing changes.")
        }
        var result: [String] = []
        if target.source != 0 {
            result.append("Switch Band \(band == 0 ? "A" : "B"): \(target.sourceDescription) → VFO (saved channel unchanged)")
            let oldFrequency = target.vfoFrequency == frequency ? "" : PacketRadioSettings.mhz(target.vfoFrequency!) + " → "
            result.append("Band \(band == 0 ? "A" : "B") VFO: \(oldFrequency)\(PacketRadioSettings.mhz(frequency)) MHz · FM")
        }
        if band != settings.band { result.append("Packet data band: \(settings.band == 0 ? "A" : "B") → \(band == 0 ? "A" : "B")") }
        if settings.singleBand, settings.activeBand != band { result.append("Active band: \(settings.activeBand == 0 ? "A" : "B") → \(band == 0 ? "A" : "B") · keep single-band display") }
        if target.source == 0, target.frequency != frequency { result.append("Band \(band == 0 ? "A" : "B"): \(PacketRadioSettings.mhz(target.frequency)) → \(PacketRadioSettings.mhz(frequency)) MHz") }
        if target.source == 0, target.mode != 0 { result.append("Band \(band == 0 ? "A" : "B") modulation: \(target.mode) → FM") }
        if bitsPerSecond != settings.bitsPerSecond { result.append("Packet speed: \(settings.bitsPerSecond) → \(bitsPerSecond) bps") }
        return result
    }
}

struct PacketRadioSetupPreview: Identifiable {
    let id = UUID()
    let connection: UUID
    let baseline: PacketRadioSettings
    let preset: PacketRadioPreset
    let changes: [String]
    let expiresAt: Date
}

struct PacketRadioRecovery: Codable {
    let settings: PacketRadioSettings
    let preset: PacketRadioPreset
    let savedAt: Date
}
