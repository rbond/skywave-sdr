import SwiftUI

/// Keep the displayed coordinate's age and input separate from later packets.
struct APRSMapPositionSummary: View {
    let positionAt: Date?
    let lastPacketAt: Date
    let receivedVia: APRSReceiveSource?
    var at: Date = .now

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Position input: \(receivedVia?.label ?? "Unavailable")")
            if let positionAt {
                Text("Position received \(APRSConnectionHealth.age(positionAt, at: at))")
            } else {
                Text("Position reception time unavailable")
            }
            Text("Last packet \(APRSConnectionHealth.age(lastPacketAt, at: at))")
        }
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}
