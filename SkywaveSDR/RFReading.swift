import Foundation

struct RFReading: Sendable {
    let signal: Float
    let noise: Float
    var margin: Float { signal - noise }

    static func measure(_ bins: [Float], rate: UInt32, offset: UInt32, wide: Bool,
                        sideband: ReceiverSideband? = nil) -> RFReading? {
        guard !bins.isEmpty, rate > 0 else { return nil }
        let binWidth = Double(rate) / Double(bins.count)
        let center = bins.count / 2 - Int((Double(offset) / binWidth).rounded())
        let width = max(1, Int((wide ? 75_000 : 3_000) / binWidth))
        let start = Int((wide ? 275_000 : 20_000) / binWidth)
        let end = Int((wide ? 450_000 : 35_000) / binWidth)
        guard center - end >= 0, center + end < bins.count else { return nil }
        let noiseBins = (start...end).flatMap { [bins[center - $0], bins[center + $0]] }.sorted()
        let sidebandOffsets = sideband?.passband(width: 2_700)
        let low = sidebandOffsets.map { center + Int(ceil(Double($0.lowerBound) / binWidth)) } ?? center - width
        let high = sidebandOffsets.map { center + Int(floor(Double($0.upperBound) / binWidth)) } ?? center + width
        guard low <= high else { return nil }
        let channel = bins[low...high]
        let noise = noiseBins[noiseBins.count / 2]
        if wide {
            let sorted = channel.sorted()
            return RFReading(signal: sorted[sorted.count / 2], noise: noise)
        }
        let power = channel.reduce(Float(0)) { $0 + powf(10, ($1 - noise) / 10) } / Float(channel.count)
        return RFReading(signal: noise + 10 * log10f(power), noise: noise)
    }
}

struct AntennaTarget: Identifiable {
    let name: String
    let frequency: UInt32
    let mode: ReceiverMode
    var id: PinnedStation.ID { .init(frequency: frequency, mode: mode) }
}

enum AntennaPlan: String, CaseIterable, Identifiable {
    case fm = "Broadcast FM", weather = "NOAA Weather", railroad = "Railroad", pins = "Pinned Stations"
    var id: Self { self }

    func targets(pins: [PinnedStation]) -> [AntennaTarget] {
        switch self {
        case .fm:
            FMScanSignal.frequencies.map { .init(name: String(format: "%.1f FM", Double($0) / 1e6), frequency: $0, mode: .broadcastFM) }
        case .weather:
            WeatherChannel.all.map { .init(name: $0.name, frequency: $0.frequency, mode: .weather) }
        case .railroad:
            PersonalRadioChannel.railroad.map { .init(name: "AAR \($0.id)", frequency: $0.frequency, mode: .railroadFM) }
        case .pins:
            pins.map { .init(name: $0.name, frequency: $0.frequency, mode: $0.mode) }
        }
    }
}
