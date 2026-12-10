import Foundation

private struct Archive: Codable { let version: Int; let records: [APRSSentBeaconRecord] }

@main @MainActor struct APRSSentBeaconHistoryCheck {
    static var checks = 0
    static func check(_ value: @autoclosure () -> Bool, _ label: String) { precondition(value(), label); checks += 1 }
    static func rejects(_ label: String, _ work: () throws -> Void) {
        do { try work(); preconditionFailure(label) } catch { checks += 1 }
    }
    static func main() throws {
        let domain = "APRSSentBeaconHistoryQA." + UUID().uuidString
        let preferences = UserDefaults(suiteName: domain)!
        defer { preferences.removePersistentDomain(forName: domain) }
        var date = Date(timeIntervalSince1970: 1_800_000_000)
        let owner = "rf.kenwood.bluetooth.TEST01", key = owner + ".rfSentBeaconHistory.v1"
        preferences.set(Data("received".utf8), forKey: "directAPRSHistory")
        preferences.set(Data("messages".utf8), forKey: "radio.messages")
        preferences.set(Data("internet".utf8), forKey: "localAPRS.aprsIS.sentBeaconHistory.v1")
        let route = APRSTransmitRoute(via: .init(kind: .kenwoodBluetooth), callsign: "N0QA-7", path: "WIDE1-1", connection: UUID())
        let packet = try APRSOutboundPacket.beacon(from: "N0QA-7", path: "WIDE1-1", latitude: 40.1234567,
            longitude: -75.1234567, symbol: ">", comment: "=1+2")
        let store = APRSSentBeaconHistoryStore(preferences: preferences, namespace: owner, now: { date })
        check(store.records.isEmpty && store.canClear && !store.needsReset, "New RF history has no fabricated receptions")
        let id = try store.begin(packet: packet, origin: .manual, positionSource: .device, routeLabel: "Kenwood Bluetooth", route: route)
        let first = store.records[0]
        check(first.valid && first.status == .submitting && first.sourceOwnerKey == owner && first.route == route,
              "Frozen physical/source owner and typed route are retained")
        check(first.tnc2 == packet.tnc2 && first.path == ["WIDE1-1"] && first.comment == "=1+2" && first.symbol == "/>",
              "History retains exact encoded frame, path, symbol and comment")
        check(first.position == APRSPacket(tnc2: packet.tnc2)!.position && first.position.latitude != 40.1234567 && first.positionSource == .device,
              "Public rounded coordinates are recorded instead of raw GPS precision")
        rejects("In-flight history cannot be cleared") { try store.clear() }
        date += 1; store.finish(id, status: .submitted)
        check(store.records[0].status == .submitted && store.records[0].updatedAt == date,
              "Successful host completion means handed to TNC, never peer delivery")
        store.finish(id, status: .uncertain)
        check(store.records[0].status == .submitted, "Terminal completion is idempotent")
        let cancelled = try store.begin(packet: packet, origin: .fixed, routeLabel: "Kenwood USB")
        store.finish(cancelled, status: .cancelled)
        let failed = try store.begin(packet: packet, origin: .manual, routeLabel: "Kenwood USB")
        store.finish(failed, status: .failed)
        let pending = try store.begin(packet: packet, origin: .movement, routeLabel: "Kenwood Bluetooth")
        store.interruptPending("Unknown after disconnect")
        store.finish(pending, status: .submitted)
        check(store.records.first?.status == .uncertain, "A late callback cannot overwrite an interrupted uncertain write")
        let crash = try store.begin(packet: packet, origin: .movement, routeLabel: "Kenwood Bluetooth")
        let restored = APRSSentBeaconHistoryStore(preferences: preferences, namespace: owner, now: { date })
        check(restored.records.first?.id == crash && restored.records.first?.status == .uncertain && restored.canClear,
              "Interrupted writes restore uncertain without arming or replaying any sender")
        check(restored.filtered(callsign: "N0QA-7").count == 5 && restored.filtered(callsign: "N0QA").isEmpty,
              "Callsign filters include exact SSID")
        let csv = APRSSentBeaconHistoryStore.csv(restored.records)
        check(csv.contains("\"'=1+2\"") && csv.contains("\"-75.1235\"") && !csv.contains("\"'-75.1235\""),
              "CSV protects formulas without changing signed numeric coordinates")
        check(csv.contains(owner) && csv.contains("Cancelled before submission") && csv.contains("Submission uncertain"),
              "CSV retains source ownership and all attempt outcomes")
        check(APRSSentBeaconHistoryStore.tnc2(restored.records) == packet.tnc2 + "\n",
              "TNC2 contains only complete frames with successful host handoff")
        let gpx = APRSSentBeaconHistoryStore.gpx(restored.records)
        check(XMLParser(data: Data(gpx.utf8)).parse() && gpx.components(separatedBy: "<trkpt ").count - 1 == 1 && gpx.contains("RF transmission and reception unconfirmed"),
              "GPX exports valid successful handoff positions with honest RF uncertainty")
        let message = try APRSOutboundPacket.message(from: "N0QA-7", to: "N0OTHR", path: "", text: "hello", identifier: "01")
        rejects("Messages are not beacon history") { _ = try store.begin(packet: message, origin: .manual, routeLabel: "USB") }
        let wrong = APRSTransmitRoute(via: .init(kind: .radtelUSB), callsign: "N0OTHR", path: "WIDE1-1")
        rejects("Mismatched route cannot enter history") { _ = try store.begin(packet: packet, origin: .manual, routeLabel: "USB", route: wrong) }
        let other = APRSSentBeaconHistoryStore(preferences: preferences, namespace: "rf.other", now: { date })
        check(other.records.isEmpty, "Another physical/source namespace never displays the prior radio log")
        try restored.clear()
        check(APRSSentBeaconHistoryStore(preferences: preferences, namespace: owner).records.isEmpty,
              "Clear persists an empty log without reimport or replay")
        check(preferences.data(forKey: "directAPRSHistory") == Data("received".utf8)
              && preferences.data(forKey: "radio.messages") == Data("messages".utf8)
              && preferences.data(forKey: "localAPRS.aprsIS.sentBeaconHistory.v1") == Data("internet".utf8),
              "RF clear never changes received, message or APRS-IS archives")

        let corruptKey = "rf.broken.rfSentBeaconHistory.v1", bytes = Data("unreadable".utf8)
        preferences.set(bytes, forKey: corruptKey)
        let broken = APRSSentBeaconHistoryStore(preferences: preferences, namespace: "rf.broken", now: { date })
        let temporary = try broken.begin(packet: packet, origin: .manual, routeLabel: "Radtel USB")
        check(broken.needsReset && preferences.data(forKey: corruptKey) == bytes && broken.records.count == 1,
              "Unreadable saved bytes are preserved while new attempts stay temporary")
        rejects("Replacement cannot lose in-flight completion") { try broken.replaceUnreadableHistory() }
        broken.finish(temporary, status: .uncertain, detail: "Quoted \"trace\", next\nrow")
        try broken.replaceUnreadableHistory()
        check(!broken.needsReset && broken.storageError == nil && broken.records.count == 1 && preferences.data(forKey: corruptKey) != bytes,
              "Explicit replacement preserves temporary attempts and restores persistence")
        check(APRSSentBeaconHistoryStore.csv(broken.records).contains("\"Quoted \"\"trace\"\", next\nrow\""), "CSV escapes quotes and line endings")
        let special = try APRSOutboundPacket.beacon(from: "N0QA-8", path: "", latitude: 1, longitude: -2, symbol: "-", comment: "<Q>&\"APRS\"")
        let specialID = try broken.begin(packet: special, origin: .manual, routeLabel: "Radio & cable\0")
        broken.finish(specialID, status: .submitted)
        check(XMLParser(data: Data(APRSSentBeaconHistoryStore.gpx(broken.records).utf8)).parse(), "GPX escapes XML in comments and transport labels")
        let formulaPacket = try APRSOutboundPacket.beacon(from: "N0QA-8", path: "", latitude: 1, longitude: -2,
            symbol: "-", comment: "  +SUM(1,2)")
        let formulaID = try broken.begin(packet: formulaPacket, origin: .manual, routeLabel: "USB")
        broken.finish(formulaID, status: .submitted)
        check(APRSSentBeaconHistoryStore.csv(broken.records).contains("\"'  +SUM(1,2)\""),
              "Leading whitespace cannot bypass CSV spreadsheet-formula protection")
        func record(owner: String = "rf.bounded", time: Date, detail: String? = nil) -> APRSSentBeaconRecord {
            let decoded = APRSPacket(tnc2: packet.tnc2)!
            return .init(id: UUID(), source: packet.source.text, sourceOwnerKey: owner, route: route, routeLabel: "Kenwood USB",
                position: decoded.position!, path: decoded.path, symbol: decoded.symbol!, comment: "=1+2", tnc2: packet.tnc2,
                createdAt: time, updatedAt: time, origin: .manual, positionSource: .manual, status: .submitted, detail: detail)
        }
        let rows = (0..<500).map { record(time: date.addingTimeInterval(Double($0))) }
        preferences.set(try JSONEncoder().encode(Archive(version: 1, records: rows)), forKey: "rf.bounded.rfSentBeaconHistory.v1")
        let bounded = APRSSentBeaconHistoryStore(preferences: preferences, namespace: "rf.bounded", now: { date.addingTimeInterval(1_000) })
        let newest = try bounded.begin(packet: packet, origin: .fixed, routeLabel: "USB")
        check(bounded.records.count == 500 && bounded.records.contains { $0.id == newest } && !bounded.records.contains { $0.id == rows[0].id },
              "Count retention evicts completed oldest attempts and keeps the current writer ID")
        var byteRows = (0..<400).map { record(owner: "rf.bytes", time: date.addingTimeInterval(Double($0)), detail: String(repeating: "\0", count: 1_000)) }
        while try JSONEncoder().encode(Archive(version: 1, records: byteRows)).count > APRSSentBeaconHistoryStore.maximumArchiveBytes { byteRows.removeLast() }
        preferences.set(try JSONEncoder().encode(Archive(version: 1, records: byteRows)), forKey: "rf.bytes.rfSentBeaconHistory.v1")
        let byBytes = APRSSentBeaconHistoryStore(preferences: preferences, namespace: "rf.bytes", now: { date.addingTimeInterval(2_000) })
        let byteID = try byBytes.begin(packet: packet, origin: .manual, routeLabel: "USB")
        byBytes.finish(byteID, status: .uncertain, detail: String(repeating: "\0", count: 1_000))
        check(preferences.data(forKey: "rf.bytes.rfSentBeaconHistory.v1")!.count <= 2_000_000 && byBytes.storageError == nil && byBytes.records.contains { $0.id == byteID },
              "Byte retention includes JSON escaping and still persists the newest completion")
        let segments = APRSSentBeaconHistoryStore.trailSegments([record(owner: "A", time: date), record(owner: "A", time: date.addingTimeInterval(3_700)), record(owner: "B", time: date)])
        check(segments.count == 3, "Trails separate physical owners and hour-long gaps")
        preferences.set(Data(repeating: 65, count: 2_000_001), forKey: "rf.large.rfSentBeaconHistory.v1")
        check(APRSSentBeaconHistoryStore(preferences: preferences, namespace: "rf.large").needsReset,
              "Oversized archive bytes are rejected before decoding")
        preferences.set(try JSONEncoder().encode(Archive(version: 1, records: rows)), forKey: "rf.wrong-owner.rfSentBeaconHistory.v1")
        check(APRSSentBeaconHistoryStore(preferences: preferences, namespace: "rf.wrong-owner").needsReset,
              "An archive copied from another owner is preserved for recovery instead of silently relabelled")
        let memory = APRSSentBeaconHistoryStore(preferences: nil, namespace: "rf.memory", now: { date })
        let memoryID = try memory.begin(packet: packet, origin: .manual, routeLabel: "Unassigned test source")
        memory.finish(memoryID, status: .submitted)
        check(memory.records.count == 1 && preferences.data(forKey: "rf.memory.rfSentBeaconHistory.v1") == nil,
              "Unassigned in-memory history creates no persistent preference archive")
        check(!memory.isPersistent && broken.isPersistent, "Remote snapshots can distinguish temporary and persistable archives")
        check(preferences.data(forKey: key) != nil, "The successful empty archive remains an explicit stored state")
        print("PASS: \(checks) RF sent-beacon history assertions; exact public frames/routes/owners, handoff outcomes, interruption/no replay, bounded archives, corrupt preservation/reset, safe exports and independent trails. No radio, location, Keychain or network used.")
    }
}
