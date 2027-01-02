import SwiftUI

/// Opening a feature is navigation. Its existing receiver picker and Start
/// action retain control of receiver selection, reservations and reception.
struct SDRSetupFeaturesView: View {
    @Environment(\.studioMapDetail) private var studio
    let receiverName: String
    let kind: SDRSetupReceiverKind
    let features: [SDRSetupFeature]
    let open: (SDRSetupFeature) -> Void
    @State private var expandedGroups: Set<String> = []

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                Label("3. Features for this receiver", systemImage: "radio").font(.headline)
                Text("For live reception, choose \(receiverName) in the feature’s receiver selector or in Receiver Desk.")
                    .font(.callout).foregroundStyle(.secondary)

                ForEach(features.filter { $0.group == .essentials }) { feature in
                    featureRow(feature)
                }
                ForEach(SDRSetupFeatureGroup.allCases.filter { $0 != .essentials }) { group in
                    let rows = features.filter { $0.group == group }
                    if !rows.isEmpty {
                        DisclosureGroup(isExpanded: Binding(
                            get: { expandedGroups.contains(group.rawValue) },
                            set: { expanded in
                                if expanded { expandedGroups.insert(group.rawValue) }
                                else { expandedGroups.remove(group.rawValue) }
                            })) {
                            VStack(alignment: .leading, spacing: 14) {
                                ForEach(rows) { feature in featureRow(feature) }
                            }.padding(.top, 10)
                        } label: {
                            if studio {
                                StudioMapListHeader(title: group.title, count: rows.count, symbol: "square.grid.2x2")
                            } else { Text("\(group.title) (\(rows.count))").font(.callout.weight(.medium)) }
                        }
                    }
                }

                if kind == .sdrplay {
                    Text("Use Antenna A or B above 30 MHz. High-Z is for frequencies up to 30 MHz.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if kind == .rtlSDR {
                    Text("HF-only features appear for receivers with recognized HF support. RTL-SDR tuner coverage varies; choose bands supported by your hardware.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text("These features receive only. Decoder requirements and receiver availability are checked in each feature.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(5)
        }
    }

    private func featureRow(_ feature: SDRSetupFeature) -> some View {
        ReceiverSetupFeatureRow(title: feature.title, detail: feature.detail, window: feature.windowID) { open(feature) }
    }
}

struct ReceiverSetupFeatureRow: View {
    @Environment(\.studioMapDetail) private var studio
    let title: String
    let detail: String
    let window: String
    let open: () -> Void

    private var symbol: String {
        switch window {
        case "receiver": "radio"
        case "kenwood-aprs", "radtel-aprs", "aprs-map": "map"
        case "gps-lab": "location"
        case "dstar-listening": "headphones"
        case "dstar-data": "text.bubble"
        case "weather-sensors", "goes-weather", "noaa-wx": "cloud.sun"
        case "aircraft-map", "aviation-wx", "hf-aviation": "airplane"
        case "ais-map": "ferry"
        case "ft-activity", "wspr": "waveform"
        case "sstv-decode": "photo.on.rectangle"
        default: "antenna.radiowaves.left.and.right"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if studio {
                Image(systemName: symbol).foregroundStyle(StudioDeskColors.highlight)
                    .frame(width: 28, height: 28)
                    .background(StudioDeskColors.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.callout.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            Button("Open", action: open).accessibilityLabel("Open \(title)")
        }
    }
}
