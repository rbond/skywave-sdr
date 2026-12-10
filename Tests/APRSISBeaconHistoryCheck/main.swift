import Foundation

private struct HistoryArchive: Codable {
    let version: Int
    let records: [APRSISBeaconRecord]
}

@main @MainActor struct APRSISBeaconHistoryCheck {
    static var checks = 0
    static func check(_ condition: @autoclosure () -> Bool, _ text: String) {
        precondition(condition(), text); checks += 1
    }
    static func rejects(_ text: String, _ action: () throws -> Void) {
        do { try action(); preconditionFailure(text) } catch { checks += 1 }
    }
    static func main() throws {
        let suite = "APRSISBeaconHistoryQA." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        var date = Date(timeIntervalSince1970: 1_800_000_000)
        let namespace = "history-qa"
        preferences.set("N0RF-7", forKey: "aprsStationCallsign")
        preferences.set(Data("received history must remain unchanged".utf8), forKey: "localAPRS.aprsIS.history")
        let packet = try APRSISOutboundPacket.beacon(from: "N0QA-IS", latitude: 40.1234567,
            longitude: -75.1234567, symbol: "A#", comment: "=1+2")
        let store = APRSISBeaconHistoryStore(preferences: preferences, namespace: namespace, now: { date })
        check(store.records.isEmpty && store.storageError == nil && store.canClear, "A new sent archive is empty and does not create a sender")
        let id = try store.begin(packet: packet, origin: .manual, positionSource: .device)
        let first = store.records[0]
        check(first.valid && first.status == .submitting && first.id == id, "A real typed outgoing beacon creates one pending attempt")
        check(first.position == APRSPacket(tnc2: packet.tnc2)!.position && first.position.latitude != 40.1234567,
              "History stores the encoded public coordinates, including APRS rounding")
        check(first.tnc2 == packet.tnc2 && first.symbol == "A#" && first.comment == "=1+2" && first.positionSource == .device,
              "The complete public packet, symbol, comment and original position source are frozen")
        rejects("Clearing must not lose an in-flight attempt") { try store.clear() }
        date += 1
        store.finish(id, status: .submitted)
        check(store.records[0].status == .submitted && store.records[0].updatedAt == date && store.canClear,
              "Successful completion records a submission time without asserting peer reception")
        store.finish(id, status: .failed)
        check(store.records[0].status == .submitted, "A late callback cannot overwrite a terminal attempt")
        date += 31
        let cancelled = try store.begin(packet: packet, origin: .automatic)
        store.fail(cancelled, error: APRSISTransmitError.cancelledBeforeSubmission)
        check(store.records.first?.status == .cancelled && store.records.first?.origin == .automatic,
              "A proven pre-write cancellation is distinguished from automatic submission")
        date += 31
        let failed = try store.begin(packet: packet, origin: .manual)
        store.fail(failed, error: APRSISTransmitError.notAuthorized)
        check(store.records.first?.status == .failed, "A rejected authorization is not recorded as a submission")
        date += 31
        let uncertain = try store.begin(packet: packet, origin: .automatic)
        store.fail(uncertain, error: APRSISTransmitError.submissionUncertain)
        check(store.records.first?.status == .uncertain, "An uncertain network write is never labeled failed or successful")
        date += 31
        let interrupted = try store.begin(packet: packet, origin: .automatic)
        let restored = APRSISBeaconHistoryStore(preferences: preferences, namespace: namespace, now: { date })
        check(restored.records.count == 5 && restored.records.first?.id == interrupted && restored.records.first?.status == .uncertain,
              "Relaunch retains every attempt and marks an interrupted write uncertain, with no replay")
        check(!restored.records.contains { $0.status == .submitting } && restored.canClear,
              "Restored history never represents an active automatic session")
        check(restored.filtered(callsign: "N0QA-IS").count == 5 && restored.filtered(callsign: "N0QA-IP").isEmpty,
              "History filtering uses exact station identities including SSID")
        let csv = APRSISBeaconHistoryStore.csv(restored.records)
        check(csv.contains("\"'=1+2\"") && csv.contains("\"-75.1235\"") && !csv.contains("\"'-75.1235\""),
              "CSV protects spreadsheet comments while keeping signed coordinates numeric")
        check(csv.contains("Submission uncertain") && csv.contains("Cancelled before submission"),
              "CSV includes attempt outcomes instead of exporting only apparent successes")
        check(APRSISBeaconHistoryStore.tnc2(restored.records) == packet.tnc2 + "\n",
              "TNC2 export includes exactly the successfully submitted packet, excluding failed/uncertain/cancelled attempts")
        let gpx = APRSISBeaconHistoryStore.gpx(restored.records)
        check(XMLParser(data: Data(gpx.utf8)).parse() && gpx.components(separatedBy: "<trkpt ").count - 1 == 1,
              "GPX is well-formed XML and includes only successfully submitted positions")
        check(APRSISBeaconHistoryStore.trailSegments(restored.records).flatMap { $0 }.count == 1,
              "A failed or interrupted attempt cannot add an apparent trail point")

        let legacyMarker = APRSSubmittedBeacon(source: "N0OLD-IS", position: .init(latitude: 35, longitude: -80),
            symbol: "/-", submittedAt: date.addingTimeInterval(-600))
        let legacy = APRSISBeaconHistoryStore(preferences: preferences, namespace: "legacy", now: { date })
        legacy.migrateLegacy([legacyMarker]); legacy.migrateLegacy([legacyMarker])
        check(legacy.records.count == 1 && legacy.records[0].valid && legacy.records[0].origin == .legacy,
              "Earlier latest-position markers migrate once into separate outgoing history")
        check(legacy.records[0].tnc2 == nil && legacy.records[0].comment == nil
              && APRSISBeaconHistoryStore.tnc2(legacy.records).isEmpty,
              "Legacy migration never fabricates a packet or comment that was not retained")
        check(APRSISBeaconHistoryStore.gpx(legacy.records).contains("Complete packet was not retained."),
              "Exported legacy coordinates retain an honest incomplete-data description")
        var clears = 0; legacy.onClear = { clears += 1 }
        try legacy.clear()
        legacy.migrateLegacy([legacyMarker])
        let legacyAgain = APRSISBeaconHistoryStore(preferences: preferences, namespace: "legacy", now: { date })
        legacyAgain.migrateLegacy([legacyMarker])
        check(clears == 1 && legacy.records.isEmpty && legacyAgain.records.isEmpty,
              "Confirmed clear invokes marker cleanup and cannot resurrect the legacy archive on relaunch")

        let brokenKey = "broken.sentBeaconHistory.v1", broken = Data("unreadable sent history".utf8)
        preferences.set(broken, forKey: brokenKey)
        let damaged = APRSISBeaconHistoryStore(preferences: preferences, namespace: "broken", now: { date })
        check(damaged.needsReset && damaged.storageError != nil && preferences.data(forKey: brokenKey) == broken,
              "Unreadable history is preserved and surfaced instead of overwritten")
        let temporary = try damaged.begin(packet: packet, origin: .manual)
        check(damaged.records.count == 1 && preferences.data(forKey: brokenKey) == broken,
              "New attempts remain temporarily visible while corrupted bytes stay untouched")
        rejects("A pending attempt cannot be lost through corrupted-history replacement") { try damaged.replaceUnreadableHistory() }
        damaged.finish(temporary, status: .uncertain, detail: "Quoted \"trace\", next\nrow")
        try damaged.replaceUnreadableHistory()
        check(!damaged.needsReset && damaged.storageError == nil && damaged.records.count == 1
              && preferences.data(forKey: brokenKey) != broken,
              "Explicit replacement preserves observations made after opening the unreadable archive")
        check(APRSISBeaconHistoryStore.csv(damaged.records).contains("\"Quoted \"\"trace\"\", next\nrow\""),
              "CSV escapes quotes, commas and line breaks in a submission detail")

        let specialPacket = try APRSISOutboundPacket.beacon(from: "N0QA-IP", latitude: 1, longitude: -2,
            symbol: "/>", comment: "<Q>&\"APRS\"")
        let specialID = try damaged.begin(packet: specialPacket, origin: .manual)
        damaged.finish(specialID, status: .submitted)
        let escapedGPX = APRSISBeaconHistoryStore.gpx(damaged.records)
        check(XMLParser(data: Data(escapedGPX.utf8)).parse() && escapedGPX.contains("&lt;Q&gt;&amp;&quot;APRS&quot;"),
              "GPX safely escapes every user-supplied XML special character")

        func record(_ packet: APRSISOutboundPacket, _ time: Date) -> APRSISBeaconRecord {
            let decoded = APRSPacket(tnc2: packet.tnc2, time: time)!
            return .init(id: UUID(), source: packet.source, position: decoded.position!, symbol: decoded.symbol!,
                comment: String(packet.body.dropFirst(20)), tnc2: packet.tnc2, createdAt: time, updatedAt: time,
                origin: .manual, positionSource: .manual, status: .submitted, detail: nil)
        }
        let trip = [record(packet, date), record(packet, date.addingTimeInterval(20)),
            record(packet, date.addingTimeInterval(3_700)), record(specialPacket, date.addingTimeInterval(30))]
        let segments = APRSISBeaconHistoryStore.trailSegments(trip)
        check(segments.count == 3 && segments.allSatisfy { Set($0.map(\.source)).count == 1 },
              "Trails split different SSIDs and long gaps instead of connecting unrelated trips")
        let boundRecords = (0..<500).map { record(packet, date.addingTimeInterval(Double($0))) }
        preferences.set(try JSONEncoder().encode(HistoryArchive(version: 1, records: boundRecords)), forKey: "bounded.sentBeaconHistory.v1")
        let bounded = APRSISBeaconHistoryStore(preferences: preferences, namespace: "bounded", now: { date.addingTimeInterval(1_000) })
        _ = try bounded.begin(packet: packet, origin: .automatic)
        check(bounded.records.count == 500 && !bounded.records.contains { $0.id == boundRecords[0].id },
              "The bounded archive evicts the oldest attempt and retains the new one")
        preferences.set(try JSONEncoder().encode(HistoryArchive(version: 1, records: boundRecords + [record(packet, date)])),
            forKey: "oversized.sentBeaconHistory.v1")
        check(APRSISBeaconHistoryStore(preferences: preferences, namespace: "oversized").needsReset,
              "An over-count archive is rejected without unbounded loading")
        preferences.set(Data(repeating: 65, count: 2_000_001), forKey: "overbytes.sentBeaconHistory.v1")
        check(APRSISBeaconHistoryStore(preferences: preferences, namespace: "overbytes").needsReset,
              "The byte limit rejects oversized preferences before decoding")
        let message = try APRSISOutboundPacket.message(from: "N0QA-IS", to: "N0OTHER", text: "not a beacon", identifier: "01")
        rejects("Messages cannot enter beacon history") { _ = try store.begin(packet: message, origin: .manual) }
        check(preferences.string(forKey: "aprsStationCallsign") == "N0RF-7"
              && preferences.data(forKey: "localAPRS.aprsIS.history") == Data("received history must remain unchanged".utf8),
              "Sent history and its exports never alter radio identity or the received archive")
        check(APRSISBeaconHistoryStore.maximumRecords == 500 && APRSISBeaconHistoryStore.maximumArchiveBytes == 2_000_000,
              "Production retention stays explicitly bounded")
        print("PASS: \(checks) APRS-IS sent-beacon history assertions; encoded positions, terminal outcomes, crash uncertainty/no replay, legacy import/clear, corrupt preservation/reset, bounded archives, exact successful TNC2, safe CSV/GPX and separated trails. No network, receiver, location or transmit route used.")
    }
}
