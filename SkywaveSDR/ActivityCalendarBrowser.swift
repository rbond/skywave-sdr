import Foundation

/// A frequency and its listening mode identify the row. Each receiver and
/// measurement method gets its own chart, even for simultaneous observations.
struct ActivityCalendarBrowser {
    enum Scope: String, CaseIterable {
        case all = "All Observed", pinned = "Pinned", discovered = "Discovered", recent = "Recently Active"
        case desk = "Receiver Desk", monitor = "Monitor Band", scan = "Scan My Pins"
        case background = "Background Monitor"
    }

    enum Band: String, CaseIterable {
        case all = "All bands", amateur = "Amateur", aviation = "Aviation", broadcast = "Broadcast"
        case cb = "CB", frs = "FRS", gmrs = "GMRS", marine = "Marine", murs = "MURS"
        case railroad = "Railroad", weather = "Weather", shortwave = "Shortwave", safety = "Public Safety"
        case hf = "HF", vhf = "VHF", uhf = "UHF", twoMeters = "2 meters", seventyCM = "70 cm"

        func includes(_ id: PinnedStation.ID) -> Bool {
            switch self {
            case .all: true
            case .amateur: [.amateurAM, .amateurFM, .amateurLSB, .amateurUSB].contains(id.mode)
            case .aviation: [.aviationAM, .aviationHF, .adsb].contains(id.mode)
            case .broadcast: [.broadcastAM, .broadcastFM, .hdRadio].contains(id.mode)
            case .cb: id.mode == .cbAM
            case .frs: id.mode == .frsFM
            case .gmrs: id.mode == .gmrsFM
            case .marine: id.mode == .marineFM || id.mode == .ais
            case .murs: id.mode == .mursFM
            case .railroad: id.mode == .railroadFM
            case .weather: id.mode == .weather
            case .shortwave: id.mode == .shortwaveAM
            case .safety: id.mode == .publicSafetyFM || id.mode == .publicSafetyWideFM
            case .hf: (3_000_000..<30_000_000).contains(id.frequency)
            case .vhf: (30_000_000..<300_000_000).contains(id.frequency)
            case .uhf: (300_000_000..<3_000_000_000).contains(id.frequency)
            case .twoMeters: (144_000_000...148_000_000).contains(id.frequency)
            case .seventyCM: (420_000_000...450_000_000).contains(id.frequency)
            }
        }
    }

    struct Filter: Equatable {
        var scope = Scope.all
        var band = Band.all
        var receiver: String?
        var query = ""

        var frequency: UInt32? {
            let value = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let number = value.prefix { $0.isNumber || $0 == "." }
            guard let decimal = Double(number), decimal.isFinite, decimal > 0 else { return nil }
            let multiplier: Double
            switch value.dropFirst(number.count).trimmingCharacters(in: .whitespaces) {
            case "mhz": multiplier = 1_000_000
            case "khz": multiplier = 1_000
            case "hz": multiplier = 1
            case "": multiplier = decimal >= 1_000_000 ? 1 : 1_000_000
            default: return nil
            }
            return UInt32(exactly: (decimal * multiplier).rounded())
        }
    }

    struct Row: Identifiable {
        let station: PinnedStation
        let pinned: Bool
        let entries: [ActivityHistoryEntry]
        var id: PinnedStation.ID { station.id }
        var lastChecked: Date? { entries.first?.lastChecked }
        var lastActive: Date? { entries.compactMap(\.lastActive).max() }
    }

    struct Receiver: Identifiable {
        struct Profile: Identifiable {
            let id: String
            let label: String
        }
        let id: String
        let name: String
        let profiles: [Profile]
    }

    let rows: [Row]
    let receivers: [Receiver]
    let liveDesk: [ActivityHistoryChannel]

    func hasReceiverFilter(_ id: String) -> Bool {
        receivers.contains { $0.id == id || $0.profiles.contains { $0.id == id } }
    }

    private static let presets: [PinnedStation.ID: String] = {
        var names = [PinnedStation.ID: String]()
        for service in [ActivityService.cb, .frs, .gmrs, .murs, .marine] {
            for channel in service.bands.flatMap(\.channels) {
                names[.init(frequency: channel.frequency, mode: service.mode)] = "\(service.rawValue) · \(channel.title)"
            }
        }
        for channel in PersonalRadioChannel.railroad {
            names[.init(frequency: channel.frequency, mode: .railroadFM)] = "AAR \(channel.id)"
        }
        for channel in WeatherChannel.all {
            names[.init(frequency: channel.frequency, mode: .weather)] = channel.name
        }
        return names
    }()

    init(entries: [ActivityHistoryEntry] = [], pins: [PinnedStation] = [], filter: Filter = Filter(), now: Date = .now,
         live: Set<ActivityHistoryChannel> = []) {
        let names = Dictionary(pins.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        var available = [String: String]()
        var profiles = [String: [String: String]]()
        var grouped = [PinnedStation.ID: [ActivityHistoryEntry]]()
        var listening: [ActivityHistoryChannel] = []
        let recent = Calendar.current.dateInterval(of: .hour, for: now)!.start.addingTimeInterval(-23 * 3600)
        for entry in entries {
            let channel = entry.channel
            // The shortcut must stay reachable even from a different mode,
            // receiver or Discovery-only view, but only after the first save.
            if channel.source == .desk && live.contains(channel) { listening.append(channel) }
            let key = channel.deviceKey
            if available[key] == nil || !channel.source.countsChecks {
                available[key] = entry.deviceLabel ?? (channel.receiverName.isEmpty ? "Unknown receiver" : channel.receiverName)
            }
            if channel.receiverID != key, profiles[key]?[channel.receiverID] == nil, let setup = channel.setup {
                profiles[key, default: [:]][channel.receiverID] = setup.label
            }
            if let receiver = filter.receiver, receiver != key, receiver != channel.receiverID { continue }
            let id = PinnedStation.ID(frequency: channel.frequency, mode: channel.mode)
            guard filter.band.includes(id) else { continue }
            switch filter.scope {
            case .pinned: guard names[id] != nil else { continue }
            case .discovered: guard channel.source.countsChecks else { continue }
            case .recent: guard let active = entry.lastActive, active >= recent else { continue }
            case .desk: guard channel.source == .desk else { continue }
            case .monitor: guard channel.source == .band else { continue }
            case .scan: guard channel.source == .pins else { continue }
            case .background: guard channel.source == .background || channel.source == .backgroundBand else { continue }
            case .all: break
            }
            grouped[id, default: []].append(entry)
        }
        if filter.scope == .pinned && filter.receiver == nil {
            for id in names.keys where filter.band.includes(id) && grouped[id] == nil { grouped[id] = [] }
        }
        receivers = available.map { key, name in
            let options = (profiles[key] ?? [:]).map { Receiver.Profile(id: $0.key, label: $0.value) }
                .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
            return Receiver(id: key, name: name, profiles: options)
        }.sorted { $0.name < $1.name }
        liveDesk = listening.sorted { ($0.frequency, $0.receiverID) < ($1.frequency, $1.receiverID) }

        let text = filter.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let exact = filter.frequency
        let result: [Row] = grouped.compactMap { id, sources in
            let name = names[id] ?? Self.presets[id] ?? id.mode.rawValue
            let station = PinnedStation(frequency: id.frequency, mode: id.mode, name: name)
            guard text.isEmpty || exact == id.frequency || name.localizedStandardContains(text)
                || station.frequencyMHz.contains(text) || station.frequencyLabel.localizedStandardContains(text)
                || id.mode.rawValue.localizedStandardContains(text) else { return nil }
            let sorted = sources.sorted {
                if live.contains($0.channel) != live.contains($1.channel) { return live.contains($0.channel) }
                if $0.lastChecked != $1.lastChecked { return $0.lastChecked > $1.lastChecked }
                let a = $0.channel, b = $1.channel
                return (a.source.rawValue, a.receiverID) < (b.source.rawValue, b.receiverID)
            }
            return Row(station: station, pinned: names[id] != nil, entries: sorted)
        }
        rows = result.sorted {
            if ($0.id.frequency == exact) != ($1.id.frequency == exact) { return $0.id.frequency == exact }
            let lhsLive = $0.entries.first.map { live.contains($0.channel) } ?? false
            let rhsLive = $1.entries.first.map { live.contains($0.channel) } ?? false
            if lhsLive != rhsLive { return lhsLive }
            if filter.scope == .recent, $0.lastActive != $1.lastActive {
                return ($0.lastActive ?? .distantPast) > ($1.lastActive ?? .distantPast)
            }
            if $0.lastChecked != $1.lastChecked {
                return ($0.lastChecked ?? .distantPast) > ($1.lastChecked ?? .distantPast)
            }
            return ($0.id.frequency, $0.id.mode.rawValue) < ($1.id.frequency, $1.id.mode.rawValue)
        }
    }
}
