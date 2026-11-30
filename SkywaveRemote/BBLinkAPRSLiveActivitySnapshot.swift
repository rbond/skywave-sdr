import Foundation

extension BBLinkAPRSSession {
    var activitySnapshot: APRSActivityState? {
        guard running, adapterConnected, let startedAt else { return nil }
        return APRSActivityState(adapter: adapterName, packets: packetCount, stations: history.stations.count,
            lastSource: lastSource, lastPacketAt: lastPacketAt, startedAt: startedAt, radioCheckedAt: lastRadioReply,
            phase: configuringRadio ? .configuring : radioConnected && !checkingRadio ? .monitoring : .checking,
            background: !foreground, tuning: configuringRadio ? nil : packetSettings.map { .init(band: $0.band,
                frequency: $0.selected.frequency, bitsPerSecond: $0.bitsPerSecond, verifiedAt: $0.readAt) })
    }

}
