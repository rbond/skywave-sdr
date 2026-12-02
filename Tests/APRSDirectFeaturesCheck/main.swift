import Foundation

@MainActor final class FeatureRadio: BBLinkTransport {
    let usesAdapterStatus = false
    var onEvent: ((BBLinkTransportEvent) -> Void)?
    let radio = PacketRadio()
    let device = BBLinkDevice(id: UUID(), name: "TH-D74 Feature QA")
    var opens = 0
    var failOpen = false
    var holdClose = false
    var closeActions: [() -> Void] = []
    var address: [UInt8] = [1, 2, 3, 4, 5, 6]
    init() {
        radio.usesAdapterStatus = false
        radio.onEvent = { [weak self] in self?.onEvent?($0) }
    }
    func scan() { onEvent?(.devices([device])); onEvent?(.scanStopped("QA paired radio")) }
    func connect(_ id: UUID) {
        opens += 1
        onEvent?(failOpen ? .closed("QA open failure") : .radioOpened(name: device.name, address: address))
    }
    func disconnect(completion: @escaping () -> Void) {
        if holdClose { closeActions.append(completion) } else { completion() }
    }
    func finishClose() { let actions = closeActions; closeActions = []; actions.forEach { $0() } }
    func setForeground(_ value: Bool) {}
    func write(_ bytes: [UInt8], completion: @escaping (Result<Void, Error>) -> Void) { radio.write(bytes, completion: completion) }
    func receive(_ body: String, source: String = "N0RX-7", time: Date = .now) throws {
        let packet = APRSOutboundPacket(source: try APRSAddress(source), path: [], body: body)
        onEvent?(.bytes(KISSFrame.data(packet.ax25)))
    }
}

@main @MainActor struct FeatureChecks {
    static func main() async throws {
        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(condition(), message) }
        func wait(_ predicate: () -> Bool) async {
            for _ in 0..<400 { if predicate() { return }; try? await Task.sleep(for: .milliseconds(5)) }
            preconditionFailure("Feature lifecycle timed out")
        }
        let suite = "APRSFeatures.\(UUID())", prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        var date = Date()
        let radio = FeatureRadio()
        let link = BBLinkAPRSSession(transport: radio, preferences: prefs, startTimers: false, setupSettle: .zero,
            setupTimeout: .milliseconds(100), reconnectDelay: .milliseconds(5), now: { date })
        link.callsign = "N0CALL-1"; link.path = ""
        check(!link.autoReconnect && !link.automaticAcknowledgements && !link.messageNotifications, "Recovery, automatic RF replies and notifications default off")
        link.connect(radio.device, allowTransmit: false)
        do { try link.sendMessage(to: "N0RX-7", text: "blocked"); preconditionFailure("Receive-only sent") } catch {}
        check(radio.radio.dataPackets == 0, "Receive-only message access cannot submit RF")
        try radio.receive("!4000.00N/07500.00W>first")
        date += 30
        try radio.receive("!4000.12N/07500.00W>moved")
        try radio.receive(">status retains position")
        let station = link.history.stations["N0RX-7"]!
        let packetIDs = link.history.recent.map(\.id)
        check(station.trail.count == 2 && station.position == station.trail.last?.position && station.positionAt != nil,
              "Status packets preserve position and timestamps without adding fake trail points")
        check(station.moving(at: date) && !station.moving(at: date.addingTimeInterval(901)), "Moving filter uses fresh changes in reported positions")
        link.toggleFavorite(station.id)
        check(link.stations(filter: .favorites, at: date).count == 1 && link.stations(filter: .moving, at: date).count == 1,
              "Favorites and motion filter select the real station")
        check(link.stations(filter: .today, search: "n0rx", at: date).count == 1 && link.stations(filter: .today, at: date.addingTimeInterval(86_400)).isEmpty,
              "Search is case-insensitive and Today follows the selected day")
        check(link.packetsPerMinute(at: date) == 3 && link.packetsPerMinute(at: date.addingTimeInterval(61)) == 0,
              "Packet rate counts current-connection packets within a minute")
        let summaryCommands = radio.radio.commands.count
        let unknownSetup = link.packetSetupSummary
        check(unknownSetup.frequencyHz == nil && unknownSetup.modem == nil && unknownSetup.power == nil && unknownSetup.readAt == nil,
              "Received packets cannot invent a radio-settings verification")
        check(radio.radio.commands.count == summaryCommands && radio.radio.dataPackets == 0,
              "Opening the packet setup summary sends no commands or packets")
        let origin = APRSPosition(latitude: 40, longitude: -75)
        check(origin.distance(to: .init(latitude: 41, longitude: -75)) > 111_000 && abs(origin.bearing(to: .init(latitude: 41, longitude: -75))) < 0.01,
              "Distance and north-bearing use geographic coordinates")
        check(link.history.tnc2Export.contains("N0RX-7>APRS:>status"), "Packet export includes actual TNC2 packets")
        check(link.history.stationCSV.contains("Station,Last heard UTC") && link.history.stationCSV.contains("N0RX-7"), "CSV includes stations and coordinate fields")
        check(link.history.stationCSV.contains("\"-75.0\"") && !link.history.stationCSV.contains("\"'-75.0\""), "CSV keeps validated negative coordinates numeric")
        check(!APRSDirectArchive(version: 1, history: link.history, packetCount: Int.max).valid, "Reject corrupt archived counters before the next packet can overflow")
        link.flushHistory(); link.stop()
        let restored = BBLinkAPRSSession(transport: FeatureRadio(), preferences: prefs, startTimers: false)
        check(restored.history.recent.map(\.id) == packetIDs && restored.packetCount == 3 && restored.favorites.contains(station.id),
              "Relaunch restores packet identities, counts, favorites and retained trails")
        link.connect(radio.device, allowTransmit: false)
        check(link.history.recent.count == 3 && link.sessionPacketCount == 0 && link.packetSettings == nil,
              "Reconnect retains history while current reception health and verification restart")
        await link.packetSetup.read(); link.setBeaconAccess(true)
        let setup = link.packetSetupSummary
        check(setup.frequencyHz == 144_390_000 && setup.modem == "1200 bps" && setup.readAt == link.packetSettings?.readAt,
              "Summary shows the verified Bluetooth data-band frequency, speed and read time")
        check(setup.stationText == "N0CALL-1" && setup.pathText == "Direct RF · no digipeaters" && setup.power == nil,
              "Outgoing app identity is explicit and unreported Bluetooth TX power stays unknown")
        check(link.beaconBlocker == nil, "Native message sending uses the same verified packet-connection gate as beacons")
        var newMessages = 0
        link.inbox.onNewMessage = { _ in newMessages += 1 }
        let incoming = try APRSOutboundPacket.message(from: "N0RX-7", to: link.callsign, path: "", text: "hello", identifier: "A1")
        radio.onEvent?(.bytes(KISSFrame.data(incoming.ax25)))
        radio.onEvent?(.bytes(KISSFrame.data(incoming.ax25)))
        check(newMessages == 1 && link.inbox.records.first?.copies == 2 && radio.radio.dataPackets == 0,
              "Duplicate incoming messages update the conversation without duplicate notification callbacks or default ACKs")
        try link.sendMessage(to: "N0RX-7", text: "reply")
        await wait { link.inbox.records.first(where: { $0.direction == .sent })?.attempts == 1 && !link.sending }
        let outbound = link.inbox.records.first { $0.direction == .sent }!
        check(radio.radio.dataPackets == 1 && outbound.delivery == .waiting, "Message submits once and waits for a real recipient ACK")
        let falseACK = try APRSOutboundPacket.acknowledgement(from: "N0BAD", to: link.callsign, path: "", identifier: outbound.identifier!)
        radio.onEvent?(.bytes(KISSFrame.data(falseACK.ax25)))
        check(link.inbox.records.first { $0.id == outbound.id }?.delivery == .waiting, "An unrelated station cannot acknowledge the message")
        check(link.connectionHealth.peerReceipt == nil, "Unrelated ACKs do not confirm Kenwood link health")
        let ack = try APRSOutboundPacket.acknowledgement(from: "N0RX-7", to: link.callsign, path: "", identifier: outbound.identifier!)
        radio.onEvent?(.bytes(KISSFrame.data(ack.ax25)))
        check(link.inbox.records.first { $0.id == outbound.id }?.delivery == .acknowledged, "ACK matches recipient, local callsign and message ID")
        check(link.connectionHealth.peerReceipt?.identifier == outbound.identifier && link.connectionHealth.lastPacketAt != nil,
              "Kenwood health carries current-session reception and matched peer evidence separately")
        link.setAutomaticAcknowledgements(true)
        let addressed = try APRSOutboundPacket.message(from: "N0RX-7", to: link.callsign, path: "", text: "numbered", identifier: "A2")
        radio.onEvent?(.bytes(KISSFrame.data(addressed.ax25)))
        await wait { radio.radio.dataPackets == 2 && !link.sending }
        radio.onEvent?(.bytes(KISSFrame.data(addressed.ax25)))
        try? await Task.sleep(for: .milliseconds(20))
        check(radio.radio.dataPackets == 2, "Explicitly enabled ACK replies are rate-limited for duplicate IDs")
        try radio.receive(":BLN0     :bulletin{B1")
        try? await Task.sleep(for: .milliseconds(10))
        check(radio.radio.dataPackets == 2, "Bulletins and group messages never get automatic ACKs")
        try link.sendMessage(to: "N0RX-7", text: "foreground only")
        await wait { radio.radio.dataPackets == 3 && !link.sending }
        link.setForeground(false)
        check(link.radioConnected && !link.inbox.hasPending, "Background preserves reception and cancels outstanding message attempts")
        let backgroundMessage = try APRSOutboundPacket.message(from: "N0RX-7", to: link.callsign, path: "", text: "background", identifier: "A3")
        radio.onEvent?(.bytes(KISSFrame.data(backgroundMessage.ax25)))
        await wait { radio.radio.dataPackets == 4 && !link.sending }
        check(link.automaticAcknowledgements && link.radioConnected, "User-enabled ACKs can answer received Bluetooth events in the background")
        link.setForeground(true)
        link.setAutoReconnect(true)
        let rf = radio.radio.dataPackets, saved = link.packetCount
        radio.holdClose = true
        radio.onEvent?(.closed("QA temporary loss"))
        check(link.reconnecting && link.stopping && !link.transmitEnabled && !link.automaticAcknowledgements && !link.inbox.hasPending,
              "Loss cancels approvals, outgoing work and ACK access before scheduling receive-only recovery")
        try? await Task.sleep(for: .milliseconds(15))
        check(radio.opens == 2, "Recovery waits until the physical disconnect completes")
        radio.holdClose = false; radio.finishClose()
        await wait { link.radioConnected }
        check(!link.reconnecting && !link.transmitEnabled && link.packetSettings == nil && link.packetCount == saved && radio.radio.dataPackets == rf,
              "Recovery opens receive-only, retains history, clears verification and never replays transmissions")
        check(link.connectionHealth.packetCount == 0 && link.connectionHealth.lastPacketAt == nil && link.connectionHealth.peerReceipt == nil,
              "Recovered Kenwood connection does not reuse saved packets or earlier ACKs as live health")
        check(link.packetSetupSummary.frequencyHz == nil && link.packetSetupSummary.readAt == nil,
              "Receive-only recovery does not reuse a previous connection's verified settings")
        radio.onEvent?(.closed("QA another loss")); link.stop()
        let stoppedOpens = radio.opens
        try? await Task.sleep(for: .milliseconds(30))
        check(!link.reconnecting && !link.running && radio.opens == stoppedOpens, "Intentional Stop cancels queued recovery")
        link.connect(radio.device, allowTransmit: false)
        radio.address = [6, 5, 4, 3, 2, 1]
        radio.onEvent?(.closed("QA changed radio"))
        await wait { !link.reconnecting && !link.running }
        check(link.status.contains("identity changed"), "Receive-only recovery refuses a different paired radio identity")
        radio.address = [1, 2, 3, 4, 5, 6]; radio.failOpen = true
        let beforeFailures = radio.opens
        link.connect(radio.device, allowTransmit: false)
        await wait { !link.reconnecting && !link.running }
        check(radio.opens == beforeFailures + 6 && radio.radio.dataPackets == rf, "Recovery is bounded to five attempts with no RF replay")
        let reloaded = BBLinkAPRSSession(transport: FeatureRadio(), preferences: prefs, startTimers: false)
        check(!reloaded.inbox.hasPending && reloaded.inbox.records.contains { $0.delivery == .acknowledged },
              "Conversations and ACK status persist without resuming outgoing work after restart")
        reloaded.clearSavedHistory()
        check(reloaded.history.recent.isEmpty && reloaded.favorites.contains(station.id) && !reloaded.inbox.records.isEmpty,
              "Explicit history clearing preserves favorites and message conversations")
        let bridgeSuite = suite + ".bridge", bridgePrefs = UserDefaults(suiteName: bridgeSuite)!
        defer { bridgePrefs.removePersistentDomain(forName: bridgeSuite) }
        let bridge = PacketRadio()
        let phone = BBLinkAPRSSession(transport: bridge, preferences: bridgePrefs, startTimers: false, reconnectDelay: .milliseconds(5))
        phone.setAutoReconnect(true); phone.connect(.init(id: bridge.id, name: "B.B. Link QA"), allowTransmit: false)
        phone.setForeground(false)
        bridge.onEvent?(.closed("QA link loss while locked"))
        await wait { phone.radioConnected }
        check(!phone.foreground && !phone.reconnecting && !phone.transmitEnabled && bridge.dataPackets == 0,
              "Background BLE reconnect performs one non-RF identity check and restores receive-only readiness")
        let bgPacket = try APRSOutboundPacket.beacon(from: "N0RX-7", path: "", latitude: 40, longitude: -75, symbol: "[", comment: "BG recovery")
        bridge.onEvent?(.bytes(KISSFrame.data(bgPacket.ax25)))
        check(phone.packetCount == 1 && phone.history.stations.count == 1 && bridge.dataPackets == 0,
              "A restored background iPhone connection actually collects packets without any RF submission")
        phone.stop()
        print("PASS: \(checks) APRS feature assertions: persistence/trails, filters/export, health, messages/ACK identity, background, bounded receive-only recovery and intentional Stop. No physical Bluetooth, notifications or RF.")
    }
}
