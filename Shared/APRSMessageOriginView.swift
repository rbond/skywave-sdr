import SwiftUI

/// Message ingress is separate from the frozen sending route. A network-marked
/// path never substitutes for the input recorded by the receiving connection.
struct APRSMessageOriginView: View {
    let record: APRSMessageRecord

    var body: some View {
        if record.direction == .received {
            Text(record.receivedVia.map { "\(record.copies > 1 ? "Latest copy" : "Received") via \($0.label)" }
                 ?? "Reception input not recorded")
                .font(.caption).foregroundStyle(.secondary)
        } else if record.delivery == .acknowledged || record.delivery == .rejected {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                let response = record.delivery == .rejected ? "Rejection" : "ACK"
                Text(record.deliveryReceivedVia.map { "\(response) received via \($0.label)" }
                     ?? "\(response) input not recorded")
                if let time = record.deliveryReceivedAt { Text(time, style: .time) }
            }
            .font(.caption).foregroundStyle(.secondary)
            .accessibilityElement(children: .combine)
        }
    }
}
