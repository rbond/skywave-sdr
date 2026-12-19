import SwiftUI

/// Uses Receiver Desk's location profiles and station pins for HD weather reception.
struct HDWeatherStationControls: View {
    @Environment(\.studioMapDetail) private var studio
    @ObservedObject var session: RadioSession
    let frequency: UInt32
    let stationName: String
    var canTune = true
    let tune: (UInt32) -> Void

    private var currentStation: PinnedStation? {
        guard (87_500_000...108_000_000).contains(frequency) else { return nil }
        let name = stationName.trimmingCharacters(in: .whitespacesAndNewlines)
        return PinnedStation(frequency: frequency, mode: .hdRadio,
                             name: name.isEmpty ? "HD Weather/Traffic" : name)
    }

    private var hdPins: [PinnedStation] {
        session.pinnedStations.filter {
            $0.mode == .hdRadio && (87_500_000...108_000_000).contains($0.frequency)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if studio {
                StudioSectionHeader(title: "Location and station pins", symbol: "mappin.and.ellipse")
            }
            LocationProfileControls(session: session)
            HStack(spacing: 12) {
                if let station = currentStation {
                    let pinned = session.isPinned(station)
                    Button {
                        session.togglePin(station)
                    } label: {
                        Label(pinned ? "Remove HD Station Pin" : "Pin Current HD Station",
                              systemImage: pinned ? "pin.slash" : "pin")
                    }
                    .disabled(session.activeProfile == nil)
                    .help("\(station.name) · \(station.frequencyLabel). Shared with Receiver Desk in the selected location.")
                } else {
                    Button("Pin Current HD Station", systemImage: "pin") {}
                        .disabled(true)
                        .help("Tune an HD station before pinning it to this location.")
                }

                Menu {
                    ForEach(hdPins) { station in
                        Button("\(station.name) · \(station.frequencyLabel)") {
                            tune(station.frequency)
                        }
                    }
                } label: {
                    Label("Pinned HD Stations (\(hdPins.count))", systemImage: "pin.fill")
                }
                .disabled(hdPins.isEmpty || !canTune)
                .help("Tune an HD station saved in this location. These pins are shared with Receiver Desk.")
                Spacer()
            }
            .controlSize(.small)

            if let error = session.pinError {
                Text(error).font(.caption).foregroundStyle(.orange)
            }
            Text(hdPins.isEmpty
                 ? "Pin a station carrying HERE weather or traffic data for this location. Locations and pins are shared with Receiver Desk."
                 : "Locations and HD station pins are shared with Receiver Desk. Weather and traffic images require a station carrying HERE data.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .studioToolPanel(studio)
    }
}
