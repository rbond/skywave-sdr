import SwiftUI

/// Observes shared snapshots only. Opening or expanding this view sends no queries.
struct KenwoodBandStatusView: View {
    @Environment(\.studioMapDetail) private var studio
    let portID: String
    var expanded = false
    @ObservedObject private var monitor = KenwoodBandMonitor.shared

    var body: some View {
        if expanded {
            rows
        } else {
            DisclosureGroup {
                rows.padding(.top, 5)
            } label: {
                if studio {
                    Label("Band A / B · Last-read settings", systemImage: "radio")
                        .foregroundStyle(StudioDeskColors.highlight).fontWeight(.semibold)
                } else {
                    Text("Band A / B · Last-read settings")
                }
            }
            .font(.caption)
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let bands = monitor.remoteStatus(for: portID) {
                ForEach(bands) { band in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(band.title).font(.caption.weight(.semibold))
                            .foregroundStyle(studio ? StudioDeskColors.highlight : Color.primary)
                        Text(band.detail).font(.caption).textSelection(.enabled)
                        Text("Last read \(band.readAt.formatted(date: .abbreviated, time: .standard))")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("Band A / B settings unknown. Read Settings in Receiver Setup when the radio is free.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let status = monitor.configurationStatus(for: portID) { Text(status).font(.caption).foregroundStyle(.secondary) }
            RadioConfigurationShortcut(portID: portID).font(.caption)
            Text("Cached settings may differ from the handheld. Configured power is a level, not measured RF output.")
                .font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .studioToolPanel(studio, padding: 8)
    }
}

struct APRSPacketConnectionView: View {
    let connection: KenwoodPacketConnection
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(connection.summary).font(.caption.weight(.semibold))
            Text(connection.verification).font(.caption2).foregroundStyle(.secondary)
            Text("Stop → Configure/Apply → Start to change the packet band. Start sends no packets.")
                .font(.caption2).foregroundStyle(.secondary)
        }
    }
}

struct KenwoodPacketReadbackView: View {
    let activity: APRSSerialActivity
    @ObservedObject private var monitor = KenwoodBandMonitor.shared
    var body: some View {
        let reading = activity.kenwoodPortID.flatMap { monitor.readings[$0] }
        let band = reading?.dataBand
        let settings = band.flatMap { reading?.bands[$0] }
        VStack(alignment: .trailing, spacing: 2) {
            if let connection = activity.packetConnection {
                Text("\(KenwoodSetupDraft.mhz(connection.frequency)) MHz").monospacedDigit()
                Text("\(connection.band.label) · \(connection.speed.label) · TX \(connection.power?.label ?? "unknown")")
                Text("Verified at Start").font(.caption2).foregroundStyle(.secondary)
            } else {
                if let frequency = settings?.frequency ?? activity.lastReadFrequency?.hertz {
                    Text("\(KenwoodSetupDraft.mhz(frequency)) MHz").monospacedDigit()
                } else { Text("Frequency unknown") }
                if let band { Text("\(band.label) · TX \(settings?.power?.label ?? "unknown")") }
                else if let label = activity.lastReadFrequency?.bandLabel { Text(label) }
                Text("Last read").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .font(.caption).fixedSize()
        .help(activity.packetConnection?.verification ?? (reading?.readAt ?? activity.lastReadFrequency?.readAt).map {
            "Settings read \($0.formatted(date: .abbreviated, time: .standard)). Not monitored during packet reception."
        } ?? "Read Settings when the Kenwood is free. Packet reception does not query tuning or power.")
    }
}
