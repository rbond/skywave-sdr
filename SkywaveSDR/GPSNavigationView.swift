import SwiftUI

struct GPSNavigationView: View {
    @Environment(\.studioMapDetail) private var studio
    let data: GPSNavigationData
    @State private var expanded = false
    @State private var tab = Tab.almanac
    @State private var satellite: String?
    @State private var subframeID: Int?

    private enum Tab: String, CaseIterable, Identifiable {
        case almanac = "Almanac"
        case ephemeris = "Ephemeris"
        case raw = "Raw Subframes"

        var id: Self { self }
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 9) {
                if studio {
                    StudioToolTabs("Navigation data", selection: $tab, items: Tab.allCases,
                                   title: { $0.rawValue },
                                   symbol: { $0 == .almanac ? "book" : $0 == .ephemeris ? "globe.americas" : "text.alignleft" })
                } else {
                    Picker("Navigation data", selection: $tab) {
                        ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(maxWidth: 410)
                }

                switch tab {
                case .almanac:
                    orbitTable(data.almanac, note: "Coarse orbits and broadcast health. A full GPS L1 C/A cycle takes 12½ minutes of continuous reception.")
                case .ephemeris:
                    orbitTable(data.ephemeris, note: "Precise orbit and clock parameters decoded for individual satellites.")
                case .raw:
                    rawTable
                }
            }
            .padding(.top, 9)
        } label: {
            HStack {
                Label("Navigation Data", systemImage: "waveform.path").font(.headline)
                Spacer()
                Text("\(data.almanac.count) almanac · \(data.ephemeris.count) ephemeris · \(data.subframes.count) recent subframes")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .studioInsetBackground(studio, opacity: 0.17)
    }

    private func orbitTable(_ entries: [String: GPSNavigationData.Orbit], note: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(note).font(.caption).foregroundStyle(.secondary)
            if entries.isEmpty {
                Text("Waiting for decoded \(tab.rawValue.lowercased()) records.")
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 8)
            } else {
                Table(entries.values.sorted { $0.id < $1.id }, selection: $satellite) {
                    TableColumn("Satellite", value: \.id).width(80)
                    TableColumn("Broadcast health") { orbit in
                        Text(orbit.health == 0 ? "Healthy (0)" : orbit.health.formatted(.number.grouping(.never)))
                    }
                    TableColumn("Axis (km)") { Text(($0.semiMajorAxis / 1_000).formatted(.number.precision(.fractionLength(1)))) }
                    TableColumn("Inclination (°)") { Text($0.inclinationDegrees.formatted(.number.precision(.fractionLength(2)))) }
                    TableColumn("Reference (s of week)") { Text($0.referenceTime.formatted(.number.grouping(.never))) }
                }
                .frame(height: 180)
                if let satellite, let orbit = entries[satellite] {
                    orbitDetails(orbit)
                } else {
                    Text("Select a satellite to see its orbit and clock fields.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func orbitDetails(_ orbit: GPSNavigationData.Orbit) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 185), alignment: .leading)], alignment: .leading, spacing: 8) {
            ForEach(orbit.kind.fields.indices, id: \.self) { index in
                VStack(alignment: .leading, spacing: 2) {
                    Text(orbit.kind.fields[index]).font(.caption).foregroundStyle(.secondary)
                    Text(String(format: "%.15g", orbit.values[index])).monospacedDigit()
                }
            }
        }
        .font(.callout)
        .textSelection(.enabled)
    }

    private var rawTable: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Latest \(GPSNavigationData.subframeLimit) GPS L1 C/A subframes · 240 data bits each after parity removal")
                .font(.caption).foregroundStyle(.secondary)
            if data.subframes.isEmpty {
                Text("Waiting for decoded navigation subframes.")
                    .font(.callout).foregroundStyle(.secondary).padding(.vertical, 8)
            } else {
                Table(Array(data.subframes.reversed()), selection: $subframeID) {
                    TableColumn("Satellite", value: \.satellite)
                    TableColumn("Subframe") { Text("\($0.number)") }
                    TableColumn("Decoder time (s)") { Text($0.receiverTime.formatted(.number.precision(.fractionLength(3)))) }
                }
                .frame(height: 180)
                if let frame = data.subframes.first(where: { $0.id == subframeID }) ?? data.subframes.last {
                    Text("\(frame.satellite) · Subframe \(frame.number) · Hex")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(frame.hex).font(.callout.monospaced()).textSelection(.enabled)
                }
            }
        }
    }
}
