import Foundation

extension RemoteAPRSSentBeaconRecord {
    init(_ record: APRSSentBeaconRecord) {
        self.init(id: record.id, sourceOwnerKey: record.sourceOwnerKey, tnc2: record.tnc2,
            createdAt: record.createdAt, updatedAt: record.updatedAt, origin: record.origin.rawValue,
            positionSource: record.positionSource.rawValue, status: record.status.rawValue,
            detail: record.detail, routeLabel: record.routeLabel, route: record.route)
    }
    var historyRecord: APRSSentBeaconRecord? {
        guard valid, let packet, let position = packet.position, let symbol = packet.symbol,
              let origin = APRSSentBeaconRecord.Origin(rawValue: origin),
              let source = APRSSentBeaconRecord.PositionSource(rawValue: positionSource),
              let status = APRSSentBeaconRecord.Status(rawValue: status) else { return nil }
        let record = APRSSentBeaconRecord(id: id, source: packet.source, sourceOwnerKey: sourceOwnerKey,
            route: route, routeLabel: routeLabel, position: position, path: packet.path, symbol: symbol,
            comment: String(packet.body.dropFirst(20)), tnc2: tnc2, createdAt: createdAt,
            updatedAt: updatedAt, origin: origin, positionSource: source, status: status, detail: detail)
        return record.valid ? record : nil
    }
}

extension RemoteAPRSSentBeaconHistory {
    @MainActor init?(store: APRSSentBeaconHistoryStore, sourceLabel: String, origin: String, at date: Date = .now) {
        guard store.namespace != "rf.usb.unassigned",
              !store.namespace.hasPrefix("rf.kenwood.bluetooth.unassigned"),
              !store.namespace.hasPrefix("usb:unselected:") else { return nil }
        self.init(sourceID: store.namespace, sourceLabel: sourceLabel, sourceOrigin: origin,
            capturedAt: date, records: store.records.prefix(30).map(RemoteAPRSSentBeaconRecord.init),
            totalRecords: store.records.count, persistent: store.isPersistent)
        if !valid { return nil }
    }
    var historyRecords: [APRSSentBeaconRecord] { records.compactMap(\.historyRecord) }
    var guidance: String {
        var text = "Read-only capture from the Mac at \(capturedAt.formatted(date: .abbreviated, time: .shortened)). "
        text += records.count < totalRecords
            ? "Includes the newest \(records.count) of \(totalRecords) saved attempts; export on the Mac for its complete retained history. "
            : "Includes \(records.count) retained attempts for this source. "
        if !persistent { text += "The Mac reported temporary or unsaved history; check its storage warning. " }
        return text + "Clear or replace history on the Mac. A TNC handoff does not confirm RF transmission or reception."
    }
}
