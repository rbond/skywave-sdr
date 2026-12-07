import Foundation

@MainActor private final class PhoneInternetWire: APRSISTransport {
    var onEvent: ((APRSISTransportEvent) -> Void)?
    var starts: [(String, UInt16)] = []
    var controls: [String] = []
    var cancellations = 0
    private var loginCall = ""
    func start(host: String, port: UInt16) { starts.append((host, port)) }
    func login(configuration: APRSISConfiguration, version: String, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        loginCall = configuration.callsign
        controls.append(try! configuration.loginLine(version: version)); completion(nil)
    }
    func updateSubscription(_ subscription: APRSISSubscription, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        controls.append(try! subscription.controlLine()); completion(nil)
    }
    func cancel() { cancellations += 1 }
    func line(_ text: String) { onEvent?(.bytes(Data((text + "\r\n").utf8))) }
    func connect() {
        onEvent?(.ready); line("# javAPRSSrvr phone-QA")
        line("# logresp \(loginCall) unverified, server PHONE-QA")
    }
}

@main @MainActor struct PhoneInternetChecks {
    static func main() async throws {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(value(), message) }
        func rejects(_ message: String, _ action: () throws -> Void) {
            do { try action(); preconditionFailure(message) } catch { checks += 1 }
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        func encoded<T: Encodable>(_ value: T) -> Data { try! encoder.encode(value) }
        let suite = "PhoneAPRSISQA.\(UUID())", preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        var date = Date(), wires: [PhoneInternetWire] = [], alerts: [APRSWatchAlert] = []
        preferences.set("N0RAD-3", forKey: "bbLinkCallsign")
        preferences.set("WIDE2-1", forKey: "bbLinkPath")
        preferences.set("N0USB-9", forKey: "aprsStationCallsign")
        preferences.set("WIDE1-1", forKey: "aprsTransmitPath")
        preferences.set(true, forKey: "aprsAllowKISSTransmit")
        preferences.set(true, forKey: "aprsAcknowledgeMessages")
        preferences.set("saved-radio", forKey: "radtelAPRSRadioID")
        preferences.set(true, forKey: "localAPRS.phoneAPRSIS.messageNotifications")
        var macDraft = APRSISSettings(); macDraft.callsign = "N0MAC-IS"; macDraft.useArea = false; macDraft.callsigns = "N0PEER"
        let macSettings = encoded(macDraft)
        preferences.set(macSettings, forKey: "aprsIS.receiveOnly.settings")
        var otherHistory = APRSStationHistory()
        otherHistory.receive(APRSPacket(tnc2: "N0RDT>APRS:!3400.00N/08400.00W>Other radio")!.received(on: .init(kind: .radtelBluetooth)))
        let otherArchive = encoded(APRSDirectArchive(version: 1, history: otherHistory, packetCount: 1))
        preferences.set(otherArchive, forKey: "localAPRS.radtel.saved-radio.history")
        let protectedKeys = ["bbLinkCallsign", "bbLinkPath", "aprsStationCallsign", "aprsTransmitPath", "aprsAllowKISSTransmit", "aprsAcknowledgeMessages", "radtelAPRSRadioID"]
        let originalRadioPreferences = protectedKeys.map { preferences.object(forKey: $0).map { String(describing: $0) } }
        let watch = APRSWatchlist(preferences: preferences, now: { date }, notify: { alerts.append($0) }, requestPermission: { true }, preferenceKey: "RF-watch-QA")
        try watch.add("N0PEER"); await watch.setEnabled(true)
        let client = APRSISSession(transportFactory: { let wire = PhoneInternetWire(); wires.append(wire); return wire }, now: { date }, automaticMonitoring: false)
        let service = PhoneAPRSISService(client: client, preferences: preferences, watchlist: watch)
        check(!client.running && wires.isEmpty && !service.tools.isReceiving && service.inbox.records.isEmpty,
            "Creating the production phone service does not connect, replay reception or construct radio work")
        check(service.settings.callsign == "N0RAD-IP" && service.settings.callsign != macDraft.callsign
            && service.settings.server == "noam.aprs2.net:14580" && !service.settings.useCustomServer,
            "Phone first-use login gets its own IP suffix and default endpoint, independently of Mac and RF settings")
        check(service.inbox.onNewMessage == nil && service.tools.watchlist === watch,
            "Direct Internet messages have no notification callback, including with an older enabled preference")
        rejects("Invalid initial area must not open a feed") { try service.connect() }
        check(wires.isEmpty && preferences.data(forKey: PhoneAPRSISService.settingsKey) == nil,
            "Invalid initial settings neither connect nor save a draft as a side effect")
        service.settings.useArea = false; service.settings.callsigns = "N0PEER"
        service.settings.host = "ignored invalid host"; service.settings.port = "bad-port"
        let defaults = try service.settings.configuration
        check(defaults.host == "noam.aprs2.net" && defaults.port == 14580 && wires.isEmpty,
            "Disabled Advanced controls cannot override the default phone endpoint or open it")
        service.settings.useCustomServer = true; service.settings.host = " Example.Invalid "; service.settings.port = " 23456 "
        let configuration = try service.settings.configuration
        check(configuration.host == "example.invalid" && configuration.port == 23456
            && configuration.callsign == "N0RAD-IP" && wires.isEmpty,
            "Validated custom phone settings remain a saved draft until explicit Connect")
        do {
            let restoredClient = APRSISSession(transportFactory: { preconditionFailure("Restored phone draft opened a connection") }, automaticMonitoring: false)
            let restored = PhoneAPRSISService(client: restoredClient, preferences: preferences, initialForeground: false)
            check(restored.settings == service.settings && !restored.foreground && !restoredClient.running
                && restored.connectBlocker != nil, "Saved phone drafts restore without connecting, including while backgrounded")
            rejects("A background service must refuse an explicit Connect") { try restored.connect() }
            restored.setForeground(true)
            check(!restoredClient.running, "Returning a restored service to the foreground does not start a feed")
        }
        let fallbackSuite = suite + ".fallback", fallback = UserDefaults(suiteName: fallbackSuite)!
        defer { fallback.removePersistentDomain(forName: fallbackSuite) }
        fallback.set("invalid callsign", forKey: "bbLinkCallsign"); fallback.set("N0ALT-7", forKey: "aprsStationCallsign")
        let fallbackClient = APRSISSession(transportFactory: { preconditionFailure("Default suggestion opened a connection") }, automaticMonitoring: false)
        let fallbackService = PhoneAPRSISService(client: fallbackClient, preferences: fallback)
        check(fallbackService.settings.callsign == "N0ALT-IP" && fallback.string(forKey: "aprsStationCallsign") == "N0ALT-7"
            && !fallbackClient.running, "An invalid B.B. Link suggestion falls back to the saved RF base without changing it")

        let radio = PacketRadio()
        let link = BBLinkAPRSSession(transport: radio, preferences: preferences, startTimers: false, now: { date }, watchlist: watch)
        link.connect(.init(id: radio.id, name: "Fake B.B. Link"), allowTransmit: false)
        for _ in 0..<200 where !link.radioConnected { await Task.yield() }
        check(link.running && link.radioConnected, "The real phone radio engine is independently connected to its fake transport")
        let rfPosition = try APRSOutboundPacket.beacon(from: "N0PEER", path: "", latitude: 34, longitude: -84, symbol: ">", comment: "RF baseline")
        radio.onEvent?(.bytes(KISSFrame.data(rfPosition.ax25)))
        check(link.history.stations["N0PEER"]?.positionReceivedVia?.kind == .bbLink && alerts.count == 1,
            "A real radio receive callback establishes its own RF archive and watch baseline")
        var submissions = 0
        let pending = try link.inbox.sendMessage(from: link.callsign, to: "N0PEER", path: link.path, text: "Radio outbox sentinel",
            route: link.transmitRoute, send: { _ in submissions += 1 })
        for _ in 0..<200 {
            if submissions == 1 && link.inbox.records.first(where: { $0.id == pending })?.detail != nil { break }
            await Task.yield()
        }
        let rfHistory = encoded(link.history), rfInbox = encoded(link.inbox.records), rfWatch = watch.lastHeard
        let rfAlerts = alerts, radioCommands = radio.commands.count

        try service.connect()
        check(wires.count == 1 && !client.connected && !service.tools.isReceiving
            && wires[0].starts.first?.0 == "example.invalid" && wires[0].starts.first?.1 == 23456,
            "Only explicit Connect opens the selected phone endpoint; TCP startup is not packet reception")
        let first = wires[0]; first.connect()
        check(client.connected && service.tools.isReceiving && first.controls.count == 1
            && first.controls[0].contains("user N0RAD-IP pass -1 "),
            "The direct phone session logs in receive-only with its distinct Internet identity")
        let attempts = wires.count
        rejects("A repeated Connect cannot replace a running phone feed") { try service.connect() }
        check(wires.count == attempts && first.cancellations == 0, "Repeated Connect preserves the existing phone connection")
        date += 5; first.line("# keepalive from server")
        check(client.lastLineAt == date && client.lastPacketAt == nil && service.tools.sessionPacketCount == 0,
            "Server comments maintain liveness without inventing APRS packet evidence")
        let longPath = ["WIDE1-1*", "qAI", "IGATE"] + (1...13).map { "SERVER\($0)" }
        let position = "N0PEER>APRS," + longPath.joined(separator: ",") + ":!4000.00N/07500.00W>Phone Internet"
        first.line(position); date += 1
        first.line("N0PEER>APRS,TCPIP*,qAC,SERVER:!4000.00N/07500.00W>Phone Internet")
        check(service.tools.history.recent.count == 2 && service.tools.sessionPacketCount == 2
            && APRSPacketGroup.grouped(service.tools.history.recent).first?.copies == 2,
            "The phone retains both original receptions while display grouping identifies matching copies")
        check(service.tools.history.recent.allSatisfy { $0.receivedVia?.kind == .aprsIS }
            && service.tools.history.stations["N0PEER"]?.lastRFHeardAt == nil
            && service.tools.history.stations["N0PEER"]?.lastInternetHeardAt == date,
            "Direct phone ingress records actual Internet provenance and cannot establish local RF freshness")
        first.line("N0PEER>APRS::N0RAD-IP :Received directly{A1")
        check(service.inbox.records.first?.addressee == "N0RAD-IP" && service.inbox.records.first?.receivedVia?.kind == .aprsIS
            && service.inbox.records.first?.direction == .received && first.controls.count == 1 && radio.dataPackets == 0,
            "Messages to the alphanumeric phone SSID stay in its receive-only inbox without automatic ACKs")
        let rfRecord = link.inbox.records.first { $0.id == pending }!
        let ack = try APRSOutboundPacket.acknowledgement(from: "N0PEER", to: link.callsign, path: "", identifier: rfRecord.identifier!)
        first.line(ack.tnc2)
        check(encoded(link.inbox.records) == rfInbox && link.inbox.records.first { $0.id == pending }?.delivery == .waiting
            && submissions == 1, "An Internet ACK matching radio endpoints/ID cannot finish or cancel the independent RF outbox")
        let defensive = APRSPacket(tnc2: "N0NET>APRS,WIDE1-1*:!4100.00N/07600.00W>Boundary input")!.received(on: .init(kind: .bbLink))
        client.onPacket?(defensive)
        check(service.tools.history.stations["N0NET"]?.packet.receivedVia?.kind == .aprsIS
            && service.tools.history.stations["N0NET"]?.lastRFHeardAt == nil,
            "The phone service defensively stamps actual Internet input before all receive-side tools")
        try client.updateSubscription(.init(callsigns: ["N0PEER", "N0NET"]))
        check(first.controls.count == 2 && first.controls.last?.hasPrefix("#filter ") == true
            && first.controls.allSatisfy { ($0.hasPrefix("user ") && $0.contains(" pass -1 ")) || $0.hasPrefix("#filter ") },
            "All direct-phone outbound operations are typed receive-only login or subscription controls")
        check(encoded(link.history) == rfHistory && encoded(link.inbox.records) == rfInbox && watch.lastHeard == rfWatch
            && alerts == rfAlerts && link.running && link.radioConnected && radio.commands.count == radioCommands && radio.dataPackets == 0,
            "Internet reception leaves the live radio, archives, inbox, watch baselines and packet writer untouched")

        let staleSocket = first.onEvent, staleManager = client.onPacket
        let retained = service.tools.packetCount
        service.setForeground(false)
        check(!service.foreground && !client.running && !service.tools.isReceiving && client.nextRetryAt == nil
            && first.cancellations == 1, "Backgrounding closes the direct phone socket and clears its reconnect deadline")
        check(preferences.data(forKey: "localAPRS.phoneAPRSIS.history") != nil && service.tools.storageError == nil,
            "Backgrounding synchronously flushes the independent Internet archive, including long q paths")
        staleSocket?(.ready); staleSocket?(.bytes(Data((position + "\r\n").utf8)))
        staleManager?(defensive)
        date += 3_600; client.checkTimeouts()
        check(wires.count == 1 && service.tools.packetCount == retained && !client.running,
            "Late socket/manager callbacks and old deadlines cannot revive a backgrounded feed or add observations")
        rejects("Background Connect must not open a socket") { try service.connect() }
        service.setForeground(true)
        check(service.foreground && !client.running && wires.count == 1,
            "Foreground return permits Connect but never automatically resumes the direct feed")
        try service.connect(); wires[1].connect()
        check(client.connected && service.tools.isReceiving && service.tools.sessionPacketCount == 0
            && service.tools.lastLivePacketAt == nil && client.lastPacketAt == nil && service.tools.packetCount == retained,
            "Explicit foreground reconnect retains history while resetting current packet evidence")
        staleSocket?(.bytes(Data((position + "\r\n").utf8)))
        check(service.tools.packetCount == retained, "A prior socket's callbacks remain invalid after a new explicit session starts")
        wires[1].onEvent?(.closed("fake network loss"))
        check(client.phase == .reconnecting && client.nextRetryAt != nil && !service.tools.isReceiving,
            "A foreground network loss uses the shared bounded recovery state")
        service.setForeground(false); date += 3_600; client.checkTimeouts()
        check(!client.running && client.nextRetryAt == nil && wires.count == 2,
            "Backgrounding during backoff cancels retry before another phone connection opens")
        service.setForeground(true)
        check(wires.count == 2 && !client.running, "Foreground return does not resume a cancelled backoff")
        try service.connect(); wires[2].connect(); service.stop()
        date += 3_600; client.checkTimeouts()
        check(!client.running && !service.tools.isReceiving && wires.count == 3 && client.nextRetryAt == nil,
            "Explicit Disconnect ends only the phone Internet feed and does not schedule a restart")
        let restoredClient = APRSISSession(transportFactory: { preconditionFailure("History restoration opened an Internet connection") }, automaticMonitoring: false)
        let restored = PhoneAPRSISService(client: restoredClient, preferences: preferences, watchlist: watch)
        check(restored.tools.packetCount == retained && restored.tools.history.recent.count == service.tools.history.recent.count
            && restored.inbox.records.count == service.inbox.records.count && !restoredClient.running
            && !restored.tools.isReceiving && restored.tools.sessionPacketCount == 0 && restored.tools.lastLivePacketAt == nil,
            "A fresh phone service restores its own history/messages without replay, current-session evidence or automatic Connect")
        check(preferences.data(forKey: "aprsIS.receiveOnly.settings") == macSettings
            && preferences.data(forKey: "localAPRS.radtel.saved-radio.history") == otherArchive
            && protectedKeys.map { preferences.object(forKey: $0).map { String(describing: $0) } } == originalRadioPreferences,
            "Direct phone draft/history/lifecycle changes preserve Mac Internet data and saved radio identities, routes and permissions")
        check(encoded(link.history) == rfHistory && encoded(link.inbox.records) == rfInbox && link.running && link.radioConnected
            && watch.lastHeard == rfWatch && alerts == rfAlerts && submissions == 1 && radio.dataPackets == 0,
            "The phone service's foreground/background/Stop operations have no side effects on an independently owned radio session")
        link.stop()
        print("PASS: \(checks) direct iPhone APRS-IS production-service checks; exact phone service compiled on macOS with fake transport/lifecycle, isolated preferences, no OS notifications, APRS server or physical RF.")
    }
}
