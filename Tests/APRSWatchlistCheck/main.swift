import Foundation

@main @MainActor struct WatchlistChecks {
    static func main() async throws {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(condition(), message) }
        func rejects(_ action: () throws -> Void, _ message: String) {
            do { try action(); preconditionFailure(message) } catch { checks += 1 }
        }
        let suite = "APRSWatchQA.\(UUID())", prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        var date = Date(timeIntervalSince1970: 1_000_000), alerts: [APRSWatchAlert] = [], permissions = 0
        let watch = APRSWatchlist(preferences: prefs, now: { date }, notify: { alerts.append($0) }, requestPermission: { permissions += 1; return true })
        func packet(_ call: String = "N0PEER-7", body: String = ">watch QA", path: String = "") -> APRSPacket {
            APRSPacket(tnc2: "\(call)>APRS\(path.isEmpty ? "" : "," + path):\(body)", time: .distantPast)!
        }
        check(!watch.settings.enabled && watch.settings.callsigns.isEmpty && permissions == 0, "Watchlist defaults empty/off with no permission request")
        check(prefs.object(forKey: APRSWatchlist.storageKey) == nil, "Reading empty settings does not write")
        try watch.add(" n0peer-07 "); try watch.add("N0PEER-7")
        try watch.add("N0PEER-0"); try watch.add("N0PEER-9")
        check(watch.settings.callsigns == ["N0PEER", "N0PEER-7", "N0PEER-9"], "Normalize, deduplicate and preserve exact nonzero SSIDs")
        for invalid in ["", "N0PEER-16", "N0PEER*", "ALL", "BLN1", "A B", "📻"] {
            rejects({ try watch.add(invalid) }, "Invalid/group source accepted")
        }
        watch.receive(packet(), origin: .bluetooth)
        check(alerts.isEmpty && watch.lastHeard.isEmpty, "Disabled watchlist ignores traffic")
        await watch.setEnabled(true)
        check(watch.settings.enabled && permissions == 1 && alerts.isEmpty, "Enabling only requests permission and saves; no replay")
        watch.receive(packet("N0PEER-8", path: "N0PEER-7*"), origin: .usb)
        watch.receive(packet("GATE", body: "}N0PEER-7>APRS:>wrapped"), origin: .sdr)
        watch.receive(packet("OTHER", body: ";N0PEER-7 *111111z4000.00N/07500.00W>object"), origin: .sdr)
        check(alerts.isEmpty, "Different SSIDs, path entries, object names and wrapped origins never match")
        watch.receive(packet(path: "N0DIGI*"), origin: .usb)
        check(alerts.count == 1 && alerts[0].callsign == "N0PEER-7" && !alerts[0].returning && alerts[0].receivedAt == date && alerts[0].origin == .usb,
            "First live outer-source packet alerts using arrival clock, including relayed reception")
        watch.receive(packet(), origin: .sdr); watch.receive(packet(body: ">different body"), origin: .bluetooth)
        check(alerts.count == 1, "Same-device input copies and changed payloads do not produce repeated alerts")
        date += 1_799; watch.receive(packet(), origin: .sdr)
        date += 1; watch.receive(packet(), origin: .bluetooth)
        check(alerts.count == 1, "Every live packet extends quiet baseline, rather than rate-limiting alerts alone")
        date += 1_800; watch.receive(packet(), origin: .sdr)
        check(alerts.count == 2 && alerts.last?.returning == true && alerts.last?.origin == .sdr, "Exact quiet threshold alerts on actual next reception")
        let heard = watch.lastHeard["N0PEER-7"]!
        date -= 10_000; watch.receive(packet(), origin: .sdr)
        check(watch.lastHeard["N0PEER-7"] == heard && alerts.count == 2, "Clock rollback does not move baseline backwards or alert")
        date = heard.addingTimeInterval(1); watch.receive(packet(), origin: .usb)
        check(alerts.count == 2, "Recovering from backwards clock creates no false quiet return")
        try watch.setQuietMinutes(5)
        check(alerts.count == 2, "Changing interval does not synthesize an alert")
        rejects({ try watch.setQuietMinutes(0) }, "Unsupported interval accepted")
        date += 300; watch.receive(packet(), origin: .bluetooth)
        check(alerts.count == 3, "Configured five-minute interval works")
        let saved = prefs.data(forKey: APRSWatchlist.storageKey)!
        let reopened = APRSWatchlist(preferences: prefs, now: { date }, notify: { alerts.append($0) }, requestPermission: { true })
        check(reopened.settings.enabled && reopened.settings.quietMinutes == 5 && reopened.settings.callsigns == watch.settings.callsigns,
            "Settings persist independently of source")
        check(reopened.lastHeard.isEmpty && reopened.recent.isEmpty && alerts.count == 3, "App restart restores no live sightings or synthetic alerts")
        reopened.receive(packet(), origin: .usb)
        check(alerts.count == 4 && !alerts.last!.returning, "First packet after restart explicitly alerts again")
        try watch.remove("n0peer-007")
        check(!watch.contains("N0PEER-7") && watch.lastHeard["N0PEER-7"] == nil, "Remove uses canonical SSID and forgets evidence")
        try watch.add("N0PEER-7"); watch.receive(packet(), origin: .usb)
        check(alerts.count == 5 && !alerts.last!.returning, "Re-added station waits for first new live packet")
        await watch.setEnabled(false); date += 3_600; watch.receive(packet(), origin: .usb)
        check(!watch.settings.enabled && watch.lastHeard.isEmpty && alerts.count == 5, "Disable blocks traffic and resets transient evidence")
        let denied = APRSWatchlist(preferences: prefs, notify: { _ in preconditionFailure("Denied alerts fired") }, requestPermission: { false })
        await denied.setEnabled(true)
        check(!denied.settings.enabled && denied.notificationNotice != nil, "Notification denial leaves alerts off with guidance")

        var continuation: CheckedContinuation<Bool, Never>?
        let pending = APRSWatchlist(preferences: prefs, requestPermission: { await withCheckedContinuation { continuation = $0 } })
        let enabling = Task { await pending.setEnabled(true) }
        while continuation == nil { await Task.yield() }
        await pending.setEnabled(false); continuation!.resume(returning: true); await enabling.value
        check(!pending.settings.enabled && !pending.requestingPermission, "Late permission approval cannot re-enable after disable")

        let content = APRSWatchNotifications.content(alerts[0])
        check(content.categoryIdentifier == APRSWatchNotifications.category && content.userInfo["aprsOrigin"] as? String == "usb"
              && content.userInfo["aprsSource"] as? String == "N0PEER-7", "Notification routing retains receiving source and exact station")
        check(content.body.contains("relays") && !content.body.contains("watch QA") && !content.body.contains("4000") && content.userInfo.count == 2,
            "Notification includes no packet payload/position or unsupported direct-reception claim")
        APRSMessageRoute.shared.open("n0peer-7", origin: .sdr, destination: .stations)
        check(APRSMessageRoute.shared.source == "N0PEER-7" && APRSMessageRoute.shared.origin == .sdr && APRSMessageRoute.shared.destination == .stations,
            "Watchlist notification selects station view on correct input")
        APRSMessageRoute.shared.open("N0PEER", origin: .usb)
        check(APRSMessageRoute.shared.destination == .messages, "Existing message notification routing remains compatible")
        APRSMessageRoute.shared.clear()

        var future = APRSWatchlistArchive(); future.version = 2
        var duplicate = APRSWatchlistArchive(); duplicate.callsigns = ["N0PEER", "N0PEER"]
        var noncanonical = APRSWatchlistArchive(); noncanonical.callsigns = ["n0peer-0"]
        for value: Any in [Data("broken".utf8), Data(repeating: 0, count: 16_385), "wrong type", try JSONEncoder().encode(future), try JSONEncoder().encode(duplicate), try JSONEncoder().encode(noncanonical)] {
            prefs.set(value, forKey: APRSWatchlist.storageKey)
            let original = String(describing: prefs.object(forKey: APRSWatchlist.storageKey))
            let bad = APRSWatchlist(preferences: prefs, requestPermission: { preconditionFailure("Unreadable data requested permission") })
            check(!bad.writable && !bad.settings.enabled, "Malformed/unknown data fails closed")
            rejects({ try bad.add("N0NEW") }, "Unreadable archive overwritten")
            await bad.setEnabled(true)
            check(String(describing: prefs.object(forKey: APRSWatchlist.storageKey)) == original, "Invalid archive preserved exactly until explicit reset")
            try bad.resetUnreadable()
            check(bad.writable && !bad.settings.enabled && bad.settings.callsigns.isEmpty, "Explicit reset replaces only watchlist with alerts off")
        }
        prefs.removeObject(forKey: APRSWatchlist.storageKey)
        var cappedAlerts = 0
        let capped = APRSWatchlist(preferences: prefs, now: { date }, notify: { _ in cappedAlerts += 1 }, requestPermission: { true })
        for n in 0..<100 { try capped.add("W\(n)") }
        rejects({ try capped.add("EXTRA") }, "Station cap exceeded")
        await capped.setEnabled(true)
        for n in 0..<100 { capped.receive(packet("W\(n)"), origin: .sdr) }
        check(capped.settings.callsigns.count == 100 && capped.recent.count == 50 && capped.lastHeard.count == 100 && cappedAlerts == 100,
            "Station/evidence and recent-attempt collections stay bounded")

        // Both bridge-style and native Bluetooth use the actual decoded packet
        // receive boundary. Rendering/restoring history cannot call this path.
        for adapter in [true, false] {
            prefs.set(saved, forKey: APRSWatchlist.storageKey)
            var received: [APRSWatchAlert] = []
            let observer = APRSWatchlist(preferences: prefs, now: { date }, notify: { received.append($0) }, requestPermission: { true })
            let radio = PacketRadio(); radio.usesAdapterStatus = adapter
            let link = BBLinkAPRSSession(transport: radio, preferences: prefs, startTimers: false, now: { date }, watchlist: observer)
            check(received.isEmpty, "Restoring a Bluetooth service's history does not alert")
            link.connect(.init(id: radio.id, name: "QA"), allowTransmit: false)
            let outbound = try APRSOutboundPacket.beacon(from: "N0PEER-7", path: "", latitude: 40, longitude: -75, symbol: ">", comment: "private")
            radio.onEvent?(.bytes(KISSFrame.data(outbound.ax25)))
            radio.onEvent?(.bytes(KISSFrame.data(outbound.ax25)))
            check(received.count == 1 && link.sessionPacketCount == 2 && radio.dataPackets == 0 && radio.exits == 0,
                "Live bridge/native decoding alerts once without RF or control changes")
            link.clearSavedHistory()
            check(received.count == 1 && observer.contains("N0PEER-7"), "Clearing history does not alert or remove watches")
            link.setForeground(false)
            let background = try APRSOutboundPacket.beacon(from: "N0PEER-9", path: "", latitude: 40, longitude: -75, symbol: ">", comment: "background")
            radio.onEvent?(.bytes(KISSFrame.data(background.ax25)))
            check(received.count == 2 && received.last?.callsign == "N0PEER-9" && radio.dataPackets == 0,
                "Packets delivered while backgrounded can notify without RF or foreground-only operations")
            link.stop(); date += 600
            radio.onEvent?(.bytes(KISSFrame.data(outbound.ax25)))
            check(received.count == 2, "Stopped Bluetooth ignores late bytes for alerts")
        }
        var ingressDate = date, ingressAlerts: [APRSWatchAlert] = []
        let ingressWatch = APRSWatchlist(preferences: prefs, now: { ingressDate }, notify: { ingressAlerts.append($0) },
            requestPermission: { true }, preferenceKey: "RFIngressQA")
        try ingressWatch.add("N0PEER-7"); await ingressWatch.setEnabled(true)
        ingressWatch.receive(packet().received(on: .init(kind: .kenwoodUSB)), origin: .usb)
        let lastRF = ingressWatch.lastHeard["N0PEER-7"]
        check(ingressAlerts.count == 1 && lastRF == ingressDate, "Actual radio ingress updates the RF watchlist")
        ingressDate += 60
        ingressWatch.receive(packet().received(on: .init(kind: .aprsIS)), origin: .usb)
        check(ingressAlerts.count == 1 && ingressWatch.lastHeard["N0PEER-7"] == lastRF,
              "Known Internet ingress cannot refresh local-RF watch freshness or generate an RF alert")
        ingressWatch.receive(packet().received(on: .init(kind: .radtelBluetooth)), origin: .radtel)
        check(ingressWatch.lastHeard["N0PEER-7"] == ingressDate && ingressAlerts.count == 1,
              "A later radio copy refreshes RF evidence without a duplicate quiet-window alert")
        print("PASS: \(checks) watchlist assertions; exact live-source matching, quiet windows, duplicates/cross-source copies, clocks, permissions/races, bounded persistence/corruption, safe notifications/routing and both Bluetooth receive hooks. No hardware, OS notifications or RF.")
    }
}
