import SwiftUI

struct StudioStation: View {
    @ObservedObject private var songs = SongIdentificationStore.shared
    private let receiving: Bool
    private let frequency: UInt32
    private let epoch: Int
    private let station: String
    private let detail: String
    let pinnedName: String?

    init(state: RadioSnapshot, name: String, pins: [PinnedStation], idleDial: PinnedStation? = nil) {
        receiving = state.receiving
        frequency = state.tunedFrequency
        epoch = state.tuneEpoch
        // Read actual tuning, including phone and waterfall changes. An unsubmitted
        // frequency field or the last tile clicked is not the playing station.
        pinnedName = state.running
            ? Self.match(pins, frequency: state.tunedFrequency, mode: state.mode)
            : idleDial.flatMap { Self.match(pins, frequency: $0.frequency, mode: $0.mode) }
        if !state.running {
            station = pinnedName == nil ? "Receiver stopped" : ""
            detail = pinnedName == nil ? "Tune to start listening" : "Receiver stopped"
        } else {
            let decoded: String
            switch state.mode {
            case .broadcastFM: decoded = state.rds.station
            case .hdRadio: decoded = state.hd.station
            default: decoded = ""
            }
            station = decoded.isEmpty ? (pinnedName == nil ? name : "") : decoded
            detail = state.replaying ? "Replay" : state.mode.rawValue
        }
    }

    private static func match(_ pins: [PinnedStation], frequency: UInt32, mode: ReceiverMode) -> String? {
        guard frequency > 0 else { return nil }
        var fallback: String?
        var ambiguous = false
        for pin in pins where pin.frequency == frequency {
            if pin.mode == mode { return pin.name }
            if let fallback, fallback != pin.name { ambiguous = true }
            fallback = pin.name
        }
        return ambiguous ? nil : fallback
    }

    private var match: SongMatch? {
        guard receiving, let result = songs.result, result.source == songs.source,
              result.source.frequency == frequency, result.source.tuneEpoch == epoch else { return nil }
        return result.match
    }

    var body: some View {
        let title = pinnedName ?? station
        let subtitle = pinnedName != nil && !station.isEmpty && station != pinnedName
            ? "\(station) · \(detail)" : detail
        let track = match.map { song in
            [song.title, song.artist].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " — ")
        }
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.headline)
            Text(subtitle).font(.callout).foregroundStyle(.secondary)
            if let track { Text(track).font(.caption).foregroundStyle(StudioDeskColors.highlight) }
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
        .help([title, subtitle, track].compactMap { $0 }.joined(separator: "\n"))
    }
}

struct StudioPinTile: View {
    let station: PinnedStation
    let selected: Bool
    let available: Bool
    let tune: () -> Void
    let edit: () -> Void
    let remove: () -> Void
    var body: some View {
        Button(action: tune) {
            VStack(alignment: .leading, spacing: 2) {
                Text(station.name).font(.callout.weight(.semibold))
                Text(station.frequencyLabel).font(.caption.monospacedDigit())
                    .foregroundStyle(selected ? StudioDeskColors.highlight : StudioDeskColors.secondary)
            }
            .lineLimit(1).frame(width: 107, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(selected ? StudioDeskColors.accent.opacity(0.12) : StudioDeskColors.surface,
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(selected ? StudioDeskColors.accent : StudioDeskColors.border))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!available)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help("\(station.name) · \(station.mode.rawValue) · \(station.frequencyLabel)")
        .contextMenu {
            Button("Tune", action: tune).disabled(!available)
            Button("Edit…", action: edit)
            Button("Remove Pin…", role: .destructive, action: remove)
        }
    }
}

struct StudioRadioTile {
    let title: String
    let detail: String
    let symbol: String
    let receiver: String?
    let active: Bool

    init(_ title: String, _ detail: String, _ symbol: String, _ receiver: String?, active: Bool = true) {
        self.title = title; self.detail = detail; self.symbol = symbol
        self.receiver = receiver; self.active = active
    }
}

struct StudioActivityButton: View {
    let tile: StudioRadioTile
    let selected: Bool
    let select: () -> Void
    let details: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: select) {
                HStack(spacing: 8) {
                    Image(systemName: tile.symbol).foregroundStyle(selected ? StudioDeskColors.highlight : .secondary)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        StudioStatus(label: tile.title, color: tile.active ? .green : .orange)
                        Text(tile.detail).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }.lineLimit(1)
                }
                .frame(width: 165, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help("\(tile.title) · \(tile.detail)")
            Button(action: details) {
                Image(systemName: "chevron.up.chevron.down").font(.caption)
                    .frame(width: 22, height: 34).contentShape(Rectangle())
            }
            .accessibilityLabel("Activity details for \(tile.title)").help("Activity details and available actions")
        }
        .buttonStyle(.plain)
        .padding(.leading, 9).padding(.trailing, 2).padding(.vertical, 5)
        .background(selected ? StudioDeskColors.accent.opacity(0.11) : StudioDeskColors.workArea,
                    in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(selected ? StudioDeskColors.accent : StudioDeskColors.border)
            .allowsHitTesting(false))
    }
}
