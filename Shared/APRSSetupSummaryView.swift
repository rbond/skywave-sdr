import SwiftUI

@MainActor struct APRSSetupSummaryView: View {
    let snapshot: () -> APRSSetupSummary
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            let summary = snapshot()
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("Outgoing station / SSID", value: summary.stationText)
                LabeledContent("Digipeater path", value: summary.pathText)
                if let problem = summary.stationProblem { Text(problem).font(.caption).foregroundStyle(.orange) }
                Text("Outgoing station and path are set in Messages or Beacon.").font(.caption).foregroundStyle(.secondary)
                Divider()
                LabeledContent("Connection", value: summary.transport)
                LabeledContent("Packet link", value: summary.connected ? "Connected" : "Not connected")
                LabeledContent("App transmit access", value: summary.transmitAccess)
                LabeledContent("Radio packet mode", value: summary.packetMode ?? "Not verified")
                if let band = summary.band { LabeledContent("Packet band", value: band) }
                LabeledContent("Radio frequency", value: summary.frequencyText)
                LabeledContent("Radio modem / speed", value: summary.modem ?? "Not verified")
                LabeledContent("Radio TX power", value: summary.power ?? "Not reported")
                if let readAt = summary.readAt {
                    Text("Last read: \(readAt.formatted()) · \(APRSConnectionHealth.age(readAt, at: timeline.date))")
                        .font(.caption).monospacedDigit()
                    if let source = summary.settingsSource { Text(source).font(.caption).foregroundStyle(.secondary) }
                    Text("Settings are a snapshot from that read; they are not monitored live.").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("No verified radio-settings read is available.").font(.caption).foregroundStyle(.secondary)
                }
                Text(summary.note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.font(.callout).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
