import SwiftUI

/// Pass a fresh snapshot on each timeline tick; byte counters need not publish
/// a Map/Desk redraw for every incoming fragment.
@MainActor struct APRSConnectionHealthView: View {
    @Environment(\.studioMapDetail) private var studio
    let snapshot: () -> APRSConnectionHealth
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { timeline in
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(snapshot().rows(at: timeline.date).enumerated()), id: \.offset) { _, row in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.title).font(.caption).foregroundStyle(.secondary)
                        Label(row.value, systemImage: row.tone == .good ? "checkmark.circle.fill" : row.tone == .attention ? "exclamationmark.circle" : "circle.dashed")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(row.tone == .good ? Color.green : row.tone == .attention ? .orange : .secondary)
                        Text(row.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: studio ? .infinity : nil, alignment: .leading)
                    .studioDetailPanel(studio, padding: 8)
                }
                Text("Connection and delivery evidence, not RF signal strength. Status updates never send test packets.")
                    .font(.caption).foregroundStyle(.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
