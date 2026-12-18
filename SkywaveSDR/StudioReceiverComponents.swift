import SwiftUI

struct StudioStation: View {
    @ObservedObject private var songs = SongIdentificationStore.shared
    @Environment(\.openWindow) private var openWindow
    private let receiving: Bool
    private let frequency: UInt32
    private let epoch: Int
    private let station: String
    private let detail: String

    init(state: RadioSnapshot, name: String) {
        receiving = state.receiving
        frequency = state.tunedFrequency
        epoch = state.tuneEpoch
        if !state.running {
            station = "Receiver stopped"
            detail = "Tune to start listening"
        } else {
            if state.mode == .broadcastFM && !state.rds.station.isEmpty { station = state.rds.station }
            else if state.mode == .hdRadio && !state.hd.station.isEmpty { station = state.hd.station }
            else { station = name }
            detail = state.replaying ? "Replay" : state.mode.rawValue
        }
    }

    private var match: SongMatch? {
        guard receiving, let result = songs.result, result.source == songs.source,
              result.source.frequency == frequency, result.source.tuneEpoch == epoch else { return nil }
        return result.match
    }
    private var title: String { match?.title ?? station }
    private var subtitle: String { match?.artist ?? detail }

    var body: some View {
        Button {
            openWindow(id: "song-identification")
        } label: {
            HStack(spacing: 9) {
                Image(systemName: match == nil ? "waveform" : "music.note")
                    .font(.title2.weight(.medium)).foregroundStyle(StudioDeskColors.highlight)
                    .frame(width: 40, height: 40)
                    .background(StudioDeskColors.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                }
                .lineLimit(1)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).help("\(title) · \(subtitle)\nOpen Song Identification")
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
