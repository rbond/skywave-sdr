import Foundation

enum PersonalRadioService: String, CaseIterable, Identifiable {
    case gmrs="GMRS", frs="FRS", murs="MURS", railroad="Railroad", marine="Marine VHF"
    var id: String { rawValue }
    var mode: ReceiverMode {
        switch self {
        case .gmrs: .gmrsFM
        case .frs: .frsFM
        case .murs: .mursFM
        case .railroad: .railroadFM
        case .marine: .marineFM
        }
    }
    var channels: [PersonalRadioChannel] {
        switch self {
        case .gmrs, .frs: PersonalRadioChannel.shared
        case .murs: PersonalRadioChannel.murs
        case .railroad: PersonalRadioChannel.railroad
        case .marine: PersonalRadioChannel.marine
        }
    }
}
struct PersonalRadioChannel: Identifiable {
    let id: Int
    let frequency: UInt32
    let name: String?
    let usage: String?
    var title: String { name ?? "CH \(id)" }
    var label: String { String(format:"%.4f MHz",Double(frequency)/1_000_000) }

    init(id: Int, frequency: UInt32, name: String? = nil, usage: String? = nil) {
        self.id = id
        self.frequency = frequency
        self.name = name
        self.usage = usage
    }
    static let shared: [PersonalRadioChannel] = {
        let hz:[UInt32]=[462562500,462587500,462612500,462637500,462662500,462687500,462712500,467562500,467587500,467612500,467637500,467662500,467687500,467712500,462550000,462575000,462600000,462625000,462650000,462675000,462700000,462725000]
        return hz.enumerated().map { .init(id:$0.offset+1,frequency:$0.element) }
    }()
    static let railroad: [PersonalRadioChannel] = (7...97).map { .init(id:$0,frequency:160_110_000+UInt32($0)*15_000) }
    static let inputs: [PersonalRadioChannel] = shared.suffix(8).map { .init(id:$0.id,frequency:$0.frequency+5_000_000) }
    static let murs: [PersonalRadioChannel] = [151820000,151880000,151940000,154570000,154600000].enumerated().map { .init(id:$0.offset+1,frequency:UInt32($0.element)) }

    // U.S. Coast Guard Navigation Center: https://navcen.uscg.gov/us-vhf-channel-information
    // Distinct receive presets for both sides of duplex channels. Channel 20's ship
    // frequency is shared with 1020 (20A). DSC 70 and AIS are data channels.
    static let marine: [PersonalRadioChannel] = {
        let simplex: [(Int, String, UInt32, String)] = [
            (16, "16", 156_800, "Distress, safety and calling"),
            (1001, "1001 (01A)", 156_050, "Port operations and traffic service · Lower Mississippi"),
            (1005, "1005 (05A)", 156_250, "Port operations and traffic service · selected ports"),
            (6, "06", 156_300, "Intership safety"),
            (1007, "1007 (07A)", 156_350, "Commercial"),
            (8, "08", 156_400, "Commercial intership"),
            (9, "09", 156_450, "Boater calling"),
            (10, "10", 156_500, "Commercial"),
            (11, "11", 156_550, "Commercial and vessel traffic service"),
            (12, "12", 156_600, "Port operations and vessel traffic service"),
            (13, "13", 156_650, "Bridge-to-bridge navigation safety"),
            (14, "14", 156_700, "Port operations and vessel traffic service"),
            (15, "15", 156_750, "Environmental · receive only"),
            (17, "17", 156_850, "State and local maritime control"),
            (1018, "1018 (18A)", 156_900, "Commercial"),
            (1019, "1019 (19A)", 156_950, "Commercial"),
            (1020, "1020 (20A)", 157_000, "Port operations · also ship side of duplex CH 20"),
            (1021, "1021 (21A)", 157_050, "U.S. Coast Guard"),
            (1022, "1022 (22A)", 157_100, "Coast Guard liaison and marine safety broadcasts"),
            (1023, "1023 (23A)", 157_150, "U.S. Coast Guard"),
            (1063, "1063 (63A)", 156_175, "Port operations and traffic service · Lower Mississippi"),
            (1065, "1065 (65A)", 156_275, "Port operations"),
            (1066, "1066 (66A)", 156_325, "Port operations"),
            (67, "67", 156_375, "Commercial intership · bridge-to-bridge on the Lower Mississippi"),
            (68, "68", 156_425, "Non-commercial"),
            (69, "69", 156_475, "Non-commercial"),
            (71, "71", 156_575, "Non-commercial"),
            (72, "72", 156_625, "Non-commercial intership"),
            (73, "73", 156_675, "Port operations"),
            (74, "74", 156_725, "Port operations"),
            (77, "77", 156_875, "Port operations intership"),
            (1078, "1078 (78A)", 156_925, "Non-commercial"),
            (1079, "1079 (79A)", 156_975, "Commercial · non-commercial on the Great Lakes"),
            (1080, "1080 (80A)", 157_025, "Commercial · non-commercial on the Great Lakes"),
            (1081, "1081 (81A)", 157_075, "U.S. Government environmental protection"),
            (1082, "1082 (82A)", 157_125, "U.S. Government"),
            (1083, "1083 (83A)", 157_175, "U.S. Coast Guard"),
            (87, "87", 157_375, "Public correspondence"),
            (88, "88", 157_425, "Commercial intership")
        ]
        let duplex: [(Int, UInt32, UInt32)] = [
            (20, 157_000, 161_600), (24, 157_200, 161_800), (25, 157_250, 161_850),
            (26, 157_300, 161_900), (27, 157_350, 161_950), (28, 157_400, 162_000),
            (84, 157_225, 161_825), (85, 157_275, 161_875), (86, 157_325, 161_925)
        ]
        return simplex.map { .init(id: $0.0, frequency: $0.2 * 1_000, name: "CH \($0.1)", usage: $0.3) }
            + duplex.filter { $0.0 != 20 }.map {
                .init(id: $0.0, frequency: $0.1 * 1_000, name: "CH \($0.0) Ship", usage: "Public correspondence · ship side")
            }
            + duplex.map {
                .init(id: 10_000 + $0.0, frequency: $0.2 * 1_000, name: "CH \($0.0) Coast",
                      usage: $0.0 == 20 ? "Port operations · coast side" : "Public correspondence · coast side")
            }
    }()
}
struct VoiceSignalMeter {
    static func margin(_ bins:[Float])->Float {
        guard bins.count==8192 else { return 0 }
        let center=3584
        let signal=bins[(center-16)...(center+16)].max()!
        let noise=(100...160).flatMap { [bins[center-$0],bins[center+$0]] }.sorted()[61]
        return max(0,signal-noise)
    }
}

struct ActivityChannel: Identifiable {
    let title: String
    let frequency: UInt32
    var usage: String? = nil
    var id: UInt32 { frequency }
}

struct ActivityBand: Identifiable {
    static let activeThreshold: Float = 12
    let title: String
    let channels: [ActivityChannel]
    var tuningFrequency: UInt32? = nil
    var id: String { title }
    private var highestFrequency: UInt32 { channels.map(\.frequency).max()! }
    // Normally the tuner adds 128 kHz to the highest channel to avoid the center spike.
    var tuneFrequency: UInt32 { tuningFrequency ?? highestFrequency }
    var range: String {
        let frequencies = channels.map(\.frequency)
        return String(format: "%.4f–%.4f MHz", Double(frequencies.min()!) / 1e6, Double(highestFrequency) / 1e6)
    }

    var waterfallFrequencies: ClosedRange<UInt32> {
        (channels.map(\.frequency).min()! - 5_000)...(highestFrequency + 5_000)
    }

    func waterfallRow(in snapshot: RadioSnapshot) -> [Float] {
        let bins = snapshot.activitySpectrum
        guard !bins.isEmpty, snapshot.inputRate > 0 else { return [] }
        let range = waterfallFrequencies
        let first = binIndex(range.lowerBound, in: snapshot)
        let last = binIndex(range.upperBound, in: snapshot)
        guard bins.indices.contains(first), bins.indices.contains(last), last > first else { return [] }
        let count = last - first + 1
        let columns = min(256, count)
        return (0..<columns).map { column in
            let start = first + column * count / columns
            let end = first + (column + 1) * count / columns
            return bins[start..<end].max()!
        }
    }

    private func binIndex(_ frequency: UInt32, in snapshot: RadioSnapshot) -> Int {
        let center = Double(snapshot.tunedFrequency) + Double(snapshot.tunerOffset)
        let count = snapshot.activitySpectrum.count
        let binWidth = Double(snapshot.inputRate) / Double(count)
        return count / 2 + Int(((Double(frequency) - center) / binWidth).rounded())
    }

    func levels(in snapshot: RadioSnapshot) -> [UInt32: Float] {
        let bins = snapshot.activitySpectrum
        guard !bins.isEmpty, snapshot.inputRate > 0 else { return [:] }
        let binWidth = Double(snapshot.inputRate) / Double(bins.count)
        let width = Int(2_000 / binWidth)
        // The local median estimates the noise floor. Average channel power rejects isolated bin spikes.
        let centers = channels.map { binIndex($0.frequency, in: snapshot) }
        guard let first = centers.min(), let last = centers.max() else { return [:] }
        let low = max(0, first - Int(20_000 / binWidth))
        let high = min(bins.count - 1, last + Int(20_000 / binWidth))
        guard low <= high else { return [:] }
        let sorted = bins[low...high].sorted()
        let floor = sorted[sorted.count / 2]
        var result: [UInt32: Float] = [:]
        for channel in channels {
            let bin = binIndex(channel.frequency, in: snapshot)
            guard bin - width >= 0, bin + width < bins.count else { continue }
            let power = bins[(bin-width)...(bin+width)].reduce(Float(0)) {
                $0 + powf(10, ($1 - floor) / 10)
            } / Float(2 * width + 1)
            result[channel.frequency] = max(0, 10 * log10f(power))
        }
        return result
    }
}

enum ActivityService: String {
    case cb = "CB", murs = "MURS", frs = "FRS", gmrs = "GMRS", marine = "Marine VHF"

    var mode: ReceiverMode {
        switch self {
        case .cb: .cbAM
        case .murs: .mursFM
        case .frs: .frsFM
        case .gmrs: .gmrsFM
        case .marine: .marineFM
        }
    }

    var bands: [ActivityBand] {
        func group(_ title: String, _ channels: [PersonalRadioChannel], inputs: Bool = false) -> ActivityBand {
            ActivityBand(title: title, channels: channels.sorted { $0.frequency < $1.frequency }.map {
                ActivityChannel(title: inputs ? "R\($0.id) IN" : $0.title, frequency: $0.frequency, usage: $0.usage)
            })
        }
        switch self {
        case .cb:
            return [ActivityBand(title: "CB · 27 MHz", channels: CBChannel.all.map {
                ActivityChannel(title: "CH \($0.id)", frequency: $0.frequency)
            })]
        case .murs:
            return [group("MURS · 151 MHz", Array(PersonalRadioChannel.murs.prefix(3))),
                    group("MURS · 154 MHz", Array(PersonalRadioChannel.murs.suffix(2)))]
        case .marine:
            let channels = PersonalRadioChannel.marine
            var lower = group("Marine VHF · Simplex and ship side", channels.filter { $0.frequency < 160_000_000 })
            // The 128 kHz offset puts the capture at 156.7375 MHz, between channels 74 and 15.
            lower.tuningFrequency = 156_609_500
            return [lower, group("Marine VHF · Coast side", channels.filter { $0.frequency > 160_000_000 })]
        case .frs, .gmrs:
            let shared = PersonalRadioChannel.shared
            var bands = [
                group("\(rawValue) · 462 MHz", shared.filter { $0.frequency < 467_000_000 }),
                group("\(rawValue) · 467 MHz", shared.filter { $0.frequency > 467_000_000 })
            ]
            if self == .gmrs {
                bands.append(group("GMRS · 467 MHz repeater inputs", PersonalRadioChannel.inputs, inputs: true))
                // Both 467 MHz groups fit in the same receiver passband.
            }
            return bands
        }
    }
}
