import Foundation

extension RadtelAPRS {
    var activitySnapshot: APRSActivityState? {
        guard connected, let startedAt = tools.startedAt else { return nil }
        return .init(adapter: "Radtel · Bluetooth", packets: packetCount, stations: tools.history.stations.count,
            lastSource: tools.history.recent.first?.source, lastPacketAt: lastPacketAt, startedAt: startedAt,
            radioCheckedAt: nil, phase: .monitoring, background: !foreground)
    }
}
