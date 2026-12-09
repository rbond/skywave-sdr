import SwiftUI

/// Keep unapplied edits visible even when Connection & feed is collapsed.
struct APRSISFeedStatusView: View {
    let configuration: APRSISConfiguration?
    let hasChanges: Bool
    let problem: String?
    var busy = false
    var editedSubscription: APRSISSubscription? = nil
    let apply: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let feed = configuration?.subscription {
                Text("Current requested feed").font(.caption).foregroundStyle(.secondary)
                Text(feed.range.map { "\($0.radiusKM) km radius" } ?? "Followed callsigns only")
                    .font(.callout.weight(.medium))
                if !feed.callsigns.isEmpty { Text("Following \(feed.callsigns.joined(separator: ", "))").font(.caption) }
            }
            if hasChanges {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { pending; applyButton }
                    VStack(alignment: .leading, spacing: 8) { pending; applyButton }
                }
                if let changed = editedSubscription {
                    if let range = changed.range, range != configuration?.subscription.range {
                        Text("New area: \(range.radiusKM) km radius · \(range.center.latitude.formatted(.number.precision(.fractionLength(3)))), \(range.center.longitude.formatted(.number.precision(.fractionLength(3))))")
                            .font(.caption)
                    } else if changed.range == nil, configuration?.subscription.range != nil {
                        Text("Nearby area will be turned off.").font(.caption)
                    }
                    if changed.callsigns != configuration?.subscription.callsigns {
                        Text("New followed callsigns: \(changed.callsigns.isEmpty ? "None" : changed.callsigns.joined(separator: ", "))").font(.caption)
                    }
                }
                Text("You are still receiving the current feed until Apply Feed.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var pending: some View {
        Label("Changes not applied", systemImage: "exclamationmark.circle")
            .font(.callout.weight(.medium)).foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }
    private var applyButton: some View {
        Button("Apply Feed", systemImage: "checkmark", action: apply)
            .buttonStyle(.borderedProminent).disabled(busy || problem != nil)
    }
}

struct APRSISMapAreaActions: View {
    let running: Bool
    let available: Bool
    let blocker: String?
    let selected: Bool
    let notice: String?
    let error: String?
    let connectProblem: String?
    let choose: () -> Void
    let connect: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(running ? "Receive This Map Area" : "Use This Map Area", systemImage: "viewfinder", action: choose)
                .buttonStyle(.borderedProminent)
                .disabled(!available || (running && blocker != nil))
            if let notice { Label(notice, systemImage: "checkmark.circle").font(.caption).fixedSize(horizontal: false, vertical: true) }
            if let error { Text(error).font(.caption).foregroundStyle(.orange) }
            if running, let blocker { Text(blocker).font(.caption).foregroundStyle(.secondary) }
            if !running, selected {
                Text("Connect to start receiving this area.").font(.caption).foregroundStyle(.secondary)
                Button("Connect APRS-IS", systemImage: "network", action: connect)
                    .buttonStyle(.borderedProminent).disabled(connectProblem != nil || !available)
                if let connectProblem { Text(connectProblem).font(.caption).foregroundStyle(.secondary) }
            }
        }
    }
}
