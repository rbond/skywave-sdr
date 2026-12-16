import Foundation

enum SpectrumProfile: String, CaseIterable, Codable, Sendable {
    case automatic = "Automatic"
    case general = "General spectrum"
    case shortwave = "Shortwave hunting"
    case amateur = "Amateur radio"
    case aviation = "Aviation"
    case marine = "Marine"
    case railroad = "Railroad"
    case broadcast = "Broadcast FM"

    func resolved(_ mode: ReceiverMode, hunting: Bool) -> Self {
        if self != .automatic { return self }
        switch mode {
        case .shortwaveAM: return hunting ? .shortwave : .general
        case .amateurAM, .amateurFM, .amateurLSB, .amateurUSB: return .amateur
        case .aviationAM, .aviationHF: return .aviation
        case .marineFM: return .marine
        case .railroadFM: return .railroad
        case .broadcastFM, .hdRadio: return .broadcast
        default: return .general
        }
    }

    var detail: String {
        switch self {
        case .automatic: return "Follows the Receiver Desk mode."
        case .general: return "Watch local peaks, signal width and recurrence. Compare against the local Signal ID library."
        case .shortwave: return "Track weak carriers on Shortwave AM. Match active HFCC listings by frequency, path and power."
        case .amateur: return "Compare digital dial presets, calling channels and nearby cached FM repeaters. Mode hints are not decodes."
        case .aviation: return "Match HF aviation channels and local FAA airport weather listings. Set a location for nearby airports."
        case .marine: return "Show marine channel names and uses from the local channel plan."
        case .railroad: return "Show AAR channels from the railroad directory."
        case .broadcast: return "Check the current RDS station name, FM scan results and pinned stations."
        }
    }
}

/// Absolute RF boundaries. Visual zoom never changes acquisition or report coverage.
struct SpectrumRange: Codable, Equatable, Sendable {
    let lower: UInt32
    let upper: UInt32
    var hz: ClosedRange<Double> { Double(lower)...Double(upper) }
    var label: String { String(format: "%.6f – %.6f MHz", Double(lower)/1e6, Double(upper)/1e6) }

    init?(_ low: String, _ high: String) {
        guard let a = SignalDial.parseMHz(low, within: 1_000...2e9),
              let b = SignalDial.parseMHz(high, within: 1_000...2e9), a < b else { return nil }
        lower = a
        upper = b
    }

    static func capture(_ s: RadioSnapshot) -> ClosedRange<Double> {
        let center = Double(s.tunedFrequency) + Double(s.tunerOffset)
        return (center - Double(s.inputRate)/2)...(center + Double(s.inputRate)/2)
    }

    func fits(_ s: RadioSnapshot) -> Bool {
        let span = Self.capture(s)
        return span.contains(Double(lower)) && span.contains(Double(upper))
    }

    func issue(_ s: RadioSnapshot) -> String? {
        let count = s.activitySpectrum.isEmpty ? s.spectrum.count : s.activitySpectrum.count
        if s.running && !s.receiving && !s.replaying && s.mode != .adsb && s.mode != .ais {
            return "Waiting for the first live spectrum frame…"
        }
        guard s.receiving, !s.replaying, count > 0, s.mode != .adsb, s.mode != .ais else {
            return "Start live SDR listening in Receiver Desk."
        }
        guard upper - lower <= s.inputRate else { return "Choose a narrower range. A session monitors one SDR capture." }
        guard fits(s) else { return "Range outside the current capture. Tune the receiver or change the range." }
        let step = Double(s.inputRate) / Double(count)
        if Double(upper - lower) < step {
            return String(format: "Choose at least %.0f Hz for this waterfall.", step.rounded(.up))
        }
        return nil
    }

    func centeredDial(mode: ReceiverMode, hardware: ClosedRange<UInt32>) -> SignalDial? {
        let resolution = mode.radioRate / (mode == .broadcastFM ? 256 : 8192)
        guard hardware.contains(lower), hardware.contains(upper), upper - lower <= mode.radioRate,
              upper - lower >= resolution,
              mode != .adsb, mode != .ais, mode != .hdRadio else { return nil }
        let offset = Int(mode.tunerOffset), half = Int(mode.radioRate)/2
        let lo = max(Int(hardware.lowerBound), Int(upper) - half - offset)
        let hi = min(Int(hardware.upperBound) - offset, Int(lower) + half - offset)
        let low = mode == .shortwaveAM ? max(lo, Int(ReceiverMode.shortwaveRange.lowerBound)) : lo
        let high = mode == .shortwaveAM ? min(hi, Int(ReceiverMode.shortwaveRange.upperBound)) : hi
        guard low <= high else { return nil }
        let dial = min(high, max(low, (Int(lower) + Int(upper))/2))
        return SignalDial(frequency: UInt32(dial), mode: mode)
    }
}

struct SpectrumLocation: Codable, Sendable, Equatable {
    let latitude: Double
    let longitude: Double

    func distance(to other: Self) -> Double {
        let r = Double.pi / 180
        let a = pow(sin((latitude - other.latitude)*r/2), 2) +
            cos(latitude*r) * cos(other.latitude*r) * pow(sin((longitude - other.longitude)*r/2), 2)
        return 12742 * asin(sqrt(min(1, max(0, a))))
    }

    // Approximate solar elevation from UTC day and longitude. This is only a
    // day/night preference, never a measured propagation forecast.
    func isDark(_ at: Date) -> Bool {
        ShortwaveSun(at).elevation(self) < 0
    }
}

extension ShortwaveBroadcast {
    func pathRank(_ listener: SpectrumLocation?, at time: Date) -> (score: Double, detail: String) {
        var parts = [site]
        var score = 0.0
        if let kw = powerKW, kw > 0 {
            parts.append("\(kw) kW")
            score += log10(Double(kw) / 100) * 2
        }
        if let listener, let transmitter {
            let km = transmitter.distance(to: listener)
            parts.append("\(Int(km.rounded())) km")
            // A small preference for shorter paths. Skip distance can make
            // even the nearest transmitter inaudible.
            score += 6 / (1 + km/3000)
            let dark = [listener, transmitter].filter { $0.isDark(time) }.count
            if frequency < 10_000_000 || frequency > 15_000_000 {
                let favorable = frequency < 10_000_000 ? dark : 2 - dark
                score += Double(favorable)
                parts.append(dark == 2 ? "both ends dark" : dark == 0 ? "both ends daylight" : "mixed daylight")
            }
        }
        return (score, parts.filter { !$0.isEmpty }.joined(separator: " · "))
    }
}

struct SpectrumDirectory: Sendable {
    var aviation = [UInt32: [String]]()
    var amateur = [UInt32: [String]]()
    var location: SpectrumLocation?
    var airports = 0
    var repeaters = 0

    static func load(near location: SpectrumLocation?) async -> Self {
        await Task.detached(priority: .utility) {
            var data = Self(location: location)
            if let hf = try? HFAviationDirectory.load() {
                for group in hf.groups {
                    for kHz in group.frequenciesKHz {
                        let channel = HFAviationChannel(group: group, frequency: kHz * 1000)
                        data.aviation[channel.frequency, default: []].append(channel.title)
                    }
                }
            }
            guard let location else { return data }
            let fix = RadioLocation(latitude: location.latitude, longitude: location.longitude, label: "Explorer")
            let bundle = Bundle.main.url(forResource: "AviationAirports", withExtension: "json")
            let faa = [try? AviationAirportSnapshot.load(from: AviationAirportSnapshot.cache),
                       bundle.flatMap { try? AviationAirportSnapshot.load(from: $0) }]
                .compactMap { $0 }.max { $0.effectiveDate < $1.effectiveDate }
            for nearby in faa?.nearby(latitude: fix.latitude, longitude: fix.longitude, radius: 100, weatherOnly: true) ?? [] {
                data.airports += 1
                for item in nearby.airport.broadcasts {
                    data.aviation[item.frequency, default: []].append("\(nearby.airport.code) \(item.label) · \(Int(nearby.miles)) mi")
                }
            }
            if let cache = try? AmateurRepeaterSnapshot.cached(),
               let rows = try? cache.nearby(fix, radius: 100, fmOnly: true) {
                for row in rows where row.repeater.operational != 0 {
                    data.repeaters += 1
                    data.amateur[row.repeater.frequency, default: []].append("\(row.repeater.callsign) · \(Int(row.miles)) mi")
                }
            }
            return data
        }.value
    }

    static let digital = FTDigitalMode.allCases.flatMap { mode in
        mode.presets.map { (mode.rawValue, Double($0.frequency)) }
    }

    func match(_ profile: SpectrumProfile, hz: Double) -> (UInt32?, String)? {
        switch profile {
        case .railroad, .marine:
            let list = profile == .railroad ? PersonalRadioChannel.railroad : PersonalRadioChannel.marine
            guard let ch = list.min(by: { abs(Double($0.frequency)-hz) < abs(Double($1.frequency)-hz) }),
                  abs(Double(ch.frequency)-hz) <= (profile == .railroad ? 6000 : 9000) else { return nil }
            if profile == .railroad { return (ch.frequency, String(format: "AAR %03d", ch.id)) }
            return (ch.frequency, [ch.title, ch.usage].compactMap { $0 }.joined(separator: " · "))
        case .amateur:
            let modes = Self.digital.filter { (0...3000).contains(hz - $0.1) }.map { $0.0 }
            if !modes.isEmpty { return (nil, FTFrequencyPreset(frequency: UInt32(hz)).band + " · Near " + modes.joined(separator: " / ") + " dial") }
            if let preset = AmateurPreset.allCases.first(where: { abs(Double($0.frequency) - hz) <= 2500 }) {
                return (preset.frequency, preset.title)
            }
        case .aviation: break
        default: return nil
        }
        let tolerance = profile == .aviation && hz > 30e6 ? 8000 : 4500
        let channels = profile == .aviation ? aviation : amateur
        let nearest = channels.keys.filter { key in
            abs(Double(key) - hz) <= Double(tolerance)
        }.min { abs(Double($0) - hz) < abs(Double($1) - hz) }
        guard let nearest, let names = channels[nearest] else { return nil }
        return (nearest, names.prefix(3).joined(separator: " / "))
    }
}
