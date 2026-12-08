import Foundation

@main @MainActor struct InternetWatchlistChecks {
    static func main() async throws {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) {
            precondition(value(), message); checks += 1
        }
        func rejects(_ action: () throws -> Void, _ message: String) {
            do { try action(); preconditionFailure(message) } catch { checks += 1 }
        }
        let suite = "APRSISWatchQA." + UUID().uuidString
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let key = "internet.watchlist", radioKey = "radio.watchlist"
        var date = Date(timeIntervalSince1970: 1_000_000)
        var alerts: [APRSWatchAlert] = [], permissions = 0
        let watch = APRSISWatchlist(preferences: preferences, preferenceKey: key, now: { date },
            notify: { alerts.append($0) }, requestPermission: { permissions += 1; return true })
        func packet(_ source: String = "N0PEER-IS", body: String = ">live watch QA", path: String = "", internet: Bool = true) -> APRSPacket {
            let packet = APRSPacket(tnc2: "\(source)>APRS\(path.isEmpty ? "" : "," + path):\(body)", time: .distantPast)!
            return packet.received(on: .init(kind: internet ? .aprsIS : .sdr))
        }
        check(watch.settings.callsigns.isEmpty && !watch.settings.enabled && permissions == 0,
              "New Internet watchlist opens empty/off without requesting notification access")
        check(preferences.object(forKey: key) == nil, "Opening an empty list writes no preferences")
        try watch.add(" n0peer-is "); try watch.add("N0PEER-IS")
        try watch.add("N0PEER-0"); try watch.add("N0PEER-IP"); try watch.add("N0PEER-7")
        check(watch.settings.callsigns == ["N0PEER", "N0PEER-7", "N0PEER-IP", "N0PEER-IS"],
              "Internet suffixes normalize/deduplicate and remain distinct; -0 is canonical base")
        check(watch.contains("n0peer-is") && !watch.contains("N0PEER-8"), "Contains matches the exact normalized source")
        for invalid in ["", "A", "N0PEER-007", "N0PEER*", "N0PEER-", "AB CD", "📻", "N0PEER\nfilter"] {
            rejects({ try watch.add(invalid) }, "Unsafe or invalid source entered Internet watchlist")
        }
        watch.receive(packet())
        check(alerts.isEmpty && watch.lastSeen["N0PEER-IS"] == date,
              "Live observations update with alerts off without attempting delivery")
        let observed = watch.lastSeen
        watch.receive(packet("N0PEER-8", path: "N0PEER-IS*"))
        watch.receive(packet("GATE", body: "}N0PEER-IS>APRS:>wrapped"))
        watch.receive(packet("OTHER", body: ";N0PEER-IS*111111z4000.00N/07500.00W>object"))
        watch.receive(packet(internet: false))
        let untagged = APRSPacket(tnc2: "N0PEER-IS>APRS:>untagged", time: date)!
        watch.receive(untagged)
        check(watch.lastSeen == observed && alerts.isEmpty,
              "Other SSIDs, paths, objects, wrapped origins, RF and unknown-input packets create no Internet evidence")
        await watch.setEnabled(true)
        check(watch.settings.enabled && permissions == 1 && alerts.isEmpty && watch.lastSeen == observed,
              "Explicit enable requests permission without replaying or erasing last seen")
        watch.receive(packet(path: "TCPIP*,qAC,SERVER"))
        check(alerts.count == 1 && alerts[0].origin == .aprsIS && alerts[0].receivedAt == date && !alerts[0].returning,
              "First accepted live Internet arrival alerts using observation clock, not old packet timestamp")
        watch.receive(packet()); watch.receive(packet(body: ">changed body"))
        check(alerts.count == 1, "Repeated and changed-payload copies do not repeat activity alerts")
        date += 1_799; watch.receive(packet())
        date += 1; watch.receive(packet())
        check(alerts.count == 1, "Every packet refreshes the quiet baseline")
        date += 1_800; watch.receive(packet())
        check(alerts.count == 2 && alerts.last?.returning == true, "Next actual reception at the exact quiet threshold alerts")
        let forwardDate = date
        date -= 10_000; watch.receive(packet())
        check(watch.lastSeen["N0PEER-IS"] == forwardDate && alerts.count == 2,
              "Clock rollback never moves evidence backwards or creates a return alert")
        date = forwardDate.addingTimeInterval(1)
        try watch.setQuietMinutes(5)
        watch.receive(packet())
        check(alerts.count == 2, "An interval edit alone creates no alert")
        rejects({ try watch.setQuietMinutes(0) }, "Unsupported quiet interval accepted")
        date += 300; watch.receive(packet())
        check(alerts.count == 3, "Five-minute quiet period remains supported")
        let savedData = preferences.data(forKey: key)!
        let reopened = APRSISWatchlist(preferences: preferences, preferenceKey: key,
            now: { date }, notify: { alerts.append($0) }, requestPermission: { true })
        check(reopened.settings == watch.settings, "Canonical Internet list, opt-in and quiet preferences persist")
        check(reopened.lastSeen.isEmpty && reopened.recent.isEmpty && alerts.count == 3,
              "Reloading preferences does not restore sightings or replay alerts")
        reopened.receive(packet())
        check(alerts.count == 4 && !alerts.last!.returning, "First new packet after reopening begins a new live alert window")
        try watch.remove("n0peer-is")
        check(!watch.contains("N0PEER-IS") && watch.lastSeen["N0PEER-IS"] == nil,
              "Removing a watched source removes only its transient observation")
        try watch.add("N0PEER-IS"); watch.receive(packet())
        check(alerts.count == 5 && !alerts.last!.returning, "Re-added source waits for a new first sighting")
        await watch.setEnabled(false); date += 3_600; watch.receive(packet())
        check(!watch.settings.enabled && watch.lastSeen["N0PEER-IS"] == date && alerts.count == 5,
              "Disabling alerts retains live last-seen updates without notifications")
        await watch.setEnabled(true)
        check(alerts.count == 5, "Re-enable does not replay an observation recorded while alerts were off")
        watch.receive(packet())
        check(alerts.count == 6 && !alerts.last!.returning, "First packet after re-enable alerts independently of earlier display observation")

        var radioAlerts = 0
        let radioWatch = APRSWatchlist(preferences: preferences, now: { date }, notify: { _ in radioAlerts += 1 },
            requestPermission: { true }, preferenceKey: radioKey)
        try radioWatch.add("N0PEER-7"); await radioWatch.setEnabled(true)
        radioWatch.receive(packet("N0PEER-7"), origin: .aprsIS)
        check(radioAlerts == 0 && radioWatch.lastHeard.isEmpty, "Existing RF guard still rejects Internet sightings")
        let internetBefore = watch.lastSeen
        radioWatch.receive(packet("N0PEER-7", internet: false), origin: .sdr)
        watch.receive(packet("N0PEER-7", internet: false))
        check(radioAlerts == 1 && watch.lastSeen == internetBefore, "RF evidence never enters the Internet watchlist")
        check(preferences.data(forKey: radioKey) != preferences.data(forKey: key), "Radio and Internet lists use independent preference keys")

        let denied = APRSISWatchlist(preferences: preferences, preferenceKey: "denied",
            notify: { _ in preconditionFailure("Denied alert fired") }, requestPermission: { false })
        try denied.add("N0PEER-IS"); await denied.setEnabled(true)
        denied.receive(packet())
        check(!denied.settings.enabled && denied.notificationNotice != nil && denied.lastSeen.count == 1,
              "Denied notification access leaves alerts off while live observation remains available")
        var continuation: CheckedContinuation<Bool, Never>?
        let pending = APRSISWatchlist(preferences: preferences, preferenceKey: "pending",
            requestPermission: { await withCheckedContinuation { continuation = $0 } })
        let enabling = Task { await pending.setEnabled(true) }
        while continuation == nil { await Task.yield() }
        await pending.setEnabled(false); continuation!.resume(returning: true); await enabling.value
        check(!pending.settings.enabled && !pending.requestingPermission, "Late permission approval cannot undo explicit disable")

        let content = APRSISWatchNotifications.content(alerts[0])
        check(content.categoryIdentifier == APRSISWatchNotifications.category
              && content.userInfo["aprsOrigin"] as? String == "aprsIS"
              && content.userInfo["aprsSource"] as? String == "N0PEER-IS", "Notification routing identifies the exact Internet source")
        check(content.title.hasPrefix("APRS-IS watchlist") && content.body.contains("First seen on APRS-IS")
              && !content.body.contains("live watch QA") && !content.body.contains("4000") && content.userInfo.count == 2,
              "Internet notification text carries no payload or coordinates")
        check(APRSISWatchNotifications.summary(alerts[1]).contains("again on APRS-IS after quiet"),
              "Return wording describes Internet receipt rather than radio reach")

        var future = APRSISWatchlistArchive(); future.version = 2
        var duplicate = APRSISWatchlistArchive(); duplicate.callsigns = ["N0PEER", "N0PEER"]
        var noncanonical = APRSISWatchlistArchive(); noncanonical.callsigns = ["n0peer-0"]
        for value: Any in [Data("broken".utf8), Data(repeating: 0, count: 16_385), "wrong type",
                           try JSONEncoder().encode(future), try JSONEncoder().encode(duplicate), try JSONEncoder().encode(noncanonical)] {
            let badKey = "bad." + UUID().uuidString
            preferences.set(value, forKey: badKey)
            let original = String(describing: preferences.object(forKey: badKey))
            let bad = APRSISWatchlist(preferences: preferences, preferenceKey: badKey,
                requestPermission: { preconditionFailure("Unreadable archive requested permission") })
            check(!bad.writable && !bad.settings.enabled, "Unreadable data fails closed")
            rejects({ try bad.add("N0NEW") }, "Unreadable data was overwritten by add")
            await bad.setEnabled(true)
            check(String(describing: preferences.object(forKey: badKey)) == original, "Unreadable data is preserved until explicit reset")
            try bad.resetUnreadable()
            check(bad.writable && !bad.settings.enabled && bad.settings.callsigns.isEmpty,
                  "Explicit reset restores only this Internet list with alerts off")
        }
        let bounded = APRSISWatchlist(preferences: preferences, preferenceKey: "bounded", now: { date },
            notify: { _ in }, requestPermission: { true })
        for index in 0..<100 { try bounded.add("W\(index)Z") }
        rejects({ try bounded.add("N0EXTRA") }, "More than100 Internet stations accepted")
        await bounded.setEnabled(true)
        for index in 0..<100 { bounded.receive(packet("W\(index)Z")) }
        check(bounded.settings.callsigns.count == 100 && bounded.lastSeen.count == 100 && bounded.recent.count == 50,
              "Saved stations, live observations and recent alert attempts remain bounded")
        let beforeInvalidClock = bounded.lastSeen
        date = Date(timeIntervalSince1970: .nan); bounded.receive(packet("W0Z"))
        check(bounded.lastSeen == beforeInvalidClock, "Nonfinite observation times are ignored")
        check(savedData.count < 16_384, "Normal persisted data is bounded")
        print("PASS: \(checks) APRS-IS watchlist assertions; exact Internet sources, independent RF evidence, live last seen, opt-in quiet alerts, permission races, persistence/corruption and bounded notifications. Fake clock/preferences; no OS notifications, radio or APRS server.")
    }
}
