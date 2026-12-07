import Foundation

@main @MainActor struct APRSISArchiveChecks {
    static func main() async throws {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(value(), message) }
        let suite = "APRSISArchiveQA.\(UUID())", preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        var clock = Date(timeIntervalSince1970: 1_800_000_000)
        let internet = APRSReceiveSource(kind: .aprsIS), rf = APRSReceiveSource(kind: .kenwoodUSB)
        let longPath = ["WIDE1-1*", "qAI", "IGATE"] + (1...13).map { "SERVER\($0)" }
        func packet(path: [String] = [], via: APRSReceiveSource? = nil, source: String = "N0PEER", at: Date? = nil) -> APRSPacket {
            var value = APRSPacket(source: source, destination: "APRS", path: path,
                body: "!3400.00N/08400.00W>Mixed case payload", time: at ?? clock)!
            value.receivedVia = via; return value
        }
        func archive(_ packet: APRSPacket) -> APRSDirectArchive {
            var history = APRSStationHistory(); history.receive(packet)
            return .init(version: 1, history: history, packetCount: 1)
        }
        let networkPacket = packet(path: longPath, via: internet)
        check(longPath.count == 16 && APRSReceptionHeader(packet: networkPacket).valid,
            "The Internet fixture has a bounded q/trace header beyond the RF digipeater limit")
        let networkArchive = archive(networkPacket)
        check(networkArchive.valid, "Actual APRS-IS input permits up to sixteen retained Internet routing entries")
        let decoded = try JSONDecoder().decode(APRSDirectArchive.self, from: JSONEncoder().encode(networkArchive))
        check(decoded.valid && decoded.history.recent.first?.path == longPath
            && decoded.history.recent.first?.receivedVia == internet
            && decoded.history.recent.first?.body == networkPacket.body,
            "Long Internet paths, payload and actual input survive archive round-trip unchanged")
        check(decoded.history.stations[networkPacket.station]?.lastRFHeardAt == nil
            && decoded.history.stations[networkPacket.station]?.lastInternetHeardAt == clock,
            "Internet history cannot establish local RF reception")
        check(!archive(packet(path: longPath + ["EXTRA"], via: internet)).valid,
            "The extended Internet path bound remains finite")
        for via in [rf, nil] as [APRSReceiveSource?] {
            check(archive(packet(path: Array(longPath.prefix(8)), via: via)).valid,
                "The existing eight-entry RF/unknown archive bound remains accepted")
            check(!archive(packet(path: Array(longPath.prefix(9)), via: via)).valid,
                "RF/unknown inputs cannot widen the archive bound using q or TCPIP path text")
        }
        check(!archive(packet(path: [String(repeating: "X", count: 41)], via: internet)).valid,
            "Internet input does not relax the individual routing-token bound")

        var alerts: [APRSWatchAlert] = [], permissions = 0
        let watch = APRSWatchlist(preferences: preferences, now: { clock }, notify: { alerts.append($0) },
            requestPermission: { permissions += 1; return true }, preferenceKey: "watch")
        try watch.add("N0PEER"); await watch.setEnabled(true)
        let inbox = APRSMessageInbox(historyURL: nil, preferences: preferences, preferenceKey: "internet.messages")
        let store = APRSLocalToolsStore(origin: .aprsIS, inbox: inbox, preferences: preferences,
            observesLifecycle: false, now: { clock }, notify: { _, _ in preconditionFailure("Internet tools notified without opt-in") },
            requestNotifications: { preconditionFailure("Receive-only Internet tools requested notification permission") },
            watchlist: watch, storageNamespace: "aprsIS-integration")
        check(!store.messageNotifications && permissions == 1 && !store.isReceiving,
            "Opening Internet tools does not start reception or grant notification/transport permission")
        store.beginSession(); store.receive(networkPacket)
        let second = packet(path: ["TCPIP*", "qAC", "OTHER"], via: internet, at: clock.addingTimeInterval(1))
        store.receive(second); store.flushHistory()
        check(store.history.recent.count == 2 && store.sessionPacketCount == 2
            && store.history.recent[0].id != store.history.recent[1].id,
            "Every actual network reception remains in bounded raw history and live counters")
        let groups = APRSPacketGroup.grouped(store.history.recent)
        check(groups.count == 1 && groups[0].copies == 2 && store.history.tnc2Export.contains("qAI")
            && store.history.tnc2Export.contains("qAC"),
            "Display grouping preserves both original Internet routes and raw exports")
        check(store.storageError == nil && preferences.data(forKey: "localAPRS.aprsIS-integration.history") != nil,
            "An extended q path can be saved through the production archive store")
        check(alerts.isEmpty && watch.lastHeard.isEmpty && watch.recent.isEmpty,
            "Even an enabled watchlist gets no local-RF alert or freshness from Internet tools")
        let restored = APRSLocalToolsStore(origin: .aprsIS,
            inbox: APRSMessageInbox(historyURL: nil, preferences: preferences, preferenceKey: "internet.messages"),
            preferences: preferences, observesLifecycle: false, now: { clock }, watchlist: watch,
            storageNamespace: "aprsIS-integration")
        check(restored.history.recent.count == 2 && !restored.isReceiving
            && restored.sessionPacketCount == 0 && restored.lastLivePacketAt == nil,
            "Restored Internet history cannot masquerade as a current connection or fresh reception")

        let rfInbox = APRSMessageInbox(historyURL: nil, preferences: preferences, preferenceKey: "radio.messages")
        let rfStore = APRSLocalToolsStore(origin: .usb, inbox: rfInbox, preferences: preferences,
            observesLifecycle: false, now: { clock }, watchlist: watch, storageNamespace: "radio-integration")
        rfStore.beginSession(); rfStore.receive(packet(via: rf)); rfStore.flushHistory()
        let radioData = preferences.data(forKey: "localAPRS.radio-integration.history")
        let rfHeard = watch.lastHeard["N0PEER"]
        check(alerts.count == 1 && rfHeard == clock, "A genuine RF copy still produces its existing watchlist evidence")
        clock += 3_600
        store.receive(packet(path: ["N0LOC*", "RFONLY", "qAR", "IGATE"], via: internet))
        store.flushHistory()
        check(alerts.count == 1 && watch.lastHeard["N0PEER"] == rfHeard
            && rfStore.sessionPacketCount == 1 && preferences.data(forKey: "localAPRS.radio-integration.history") == radioData,
            "Network reception cannot refresh RF quiet time, alter radio session counters or rewrite its independent archive")

        let message = try APRSOutboundPacket.message(from: "N0PEER", to: "N0LOC", path: "", text: "Internet safety", identifier: "A1")
        let incoming = APRSPacket(tnc2: message.tnc2, time: clock)!.received(on: internet)
        var writes = 0
        inbox.receive(incoming, localCallsign: "N0LOC", path: "WIDE2-1", acknowledge: true, send: { _ in writes += 1 })
        for _ in 0..<100 { await Task.yield() }
        check(writes == 0 && inbox.records.first?.receivedVia == internet && rfInbox.records.isEmpty,
            "An Internet message cannot cause a radio ACK even with an incorrectly supplied sender/ACK opt-in, and does not enter the RF inbox")
        inbox.receive(incoming.received(on: rf), localCallsign: "N0LOC", path: "WIDE2-1", acknowledge: true, send: { _ in writes += 1 })
        for _ in 0..<100 where writes == 0 { await Task.yield() }
        check(writes == 1 && inbox.records.first?.copies == 2,
            "An actual RF copy retains the existing explicit ACK policy independently of Internet copy grouping")

        for index in 0..<520 { store.receive(packet(path: longPath, via: internet, source: "N\(index)")) }
        store.flushHistory()
        check(store.history.recent.count == 400 && store.history.stations.count == 500 && store.history.validArchive
            && store.storageError == nil,
            "The extended Internet route bound does not relax packet/station retention limits")
        store.endSession()
        let stoppedCount = store.packetCount
        store.receive(networkPacket)
        check(!store.isReceiving && store.packetCount == stoppedCount,
            "A stopped Internet tools session ignores late receptions")
        print("PASS: \(checks) APRS-IS archive/store safety checks; fake packet inputs and senders, isolated preferences, no network, OS notifications or physical RF.")
    }
}
