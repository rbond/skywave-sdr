import Foundation

@main @MainActor struct HealthChecks {
    static func main() async throws {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(value(), message) }
        func wait(_ value: () -> Bool) async {
            for _ in 0..<400 { if value() { return }; try? await Task.sleep(for: .milliseconds(5)) }
            preconditionFailure("Health evidence timeout")
        }
        let date = Date.now
        var health = APRSConnectionHealth(transport: "Mac → USB radio", phase: .connected)
        check(health.valid && health.rows(at: date).filter { $0.tone == .good }.count == 1,
              "Only transport is confirmed by opening a connection")
        health.lastBytesAt = date
        check(health.rows(at: date)[1].tone == .neutral && health.rows(at: date)[1].value == "Not yet confirmed",
              "Transport bytes without decoded APRS do not confirm RF reception")
        health.packetCount = 1; health.lastPacketAt = date
        check(health.rows(at: date)[1].tone == .good && health.rows(at: date)[2].tone == .neutral,
              "A received beacon confirms reception, not outbound delivery")
        check(health.rows(at: date.addingTimeInterval(121))[1].tone == .good,
              "Reception remains recent beyond the previous two-minute window")
        check(health.rows(at: date.addingTimeInterval(600))[1].tone == .good,
              "A packet exactly ten minutes old is still within the recent window")
        check(health.rows(at: date.addingTimeInterval(600.001))[1].tone == .neutral,
              "Quiet channels age out of recent reception without a failure alarm")
        let stopped = APRSConnectionHealth(transport: "Mac → USB radio", phase: .stopped, packetCount: 1, lastPacketAt: date)
        check(stopped.rows(at: date).allSatisfy { $0.tone == .neutral }, "Stopped connections cannot look live")
        let future = APRSConnectionHealth(transport: "Mac → USB radio", phase: .connected, packetCount: 1, lastPacketAt: date.addingTimeInterval(10))
        check(future.rows(at: date)[1].tone == .neutral, "Clock changes cannot turn future timestamps into fresh evidence")
        let adapter = APRSConnectionHealth(transport: "iPhone → B.B. Link", phase: .connected,
            adapterRadioConnected: true, adapterRadioReportedAt: date)
        check(adapter.rows(at: date).count == 4 && adapter.rows(at: date)[1].tone == .good,
              "Adapter and radio Bluetooth hops remain separate")
        check(adapter.rows(at: date.addingTimeInterval(7))[1].tone == .neutral,
              "Old adapter telemetry does not claim its paired radio is still connected")

        let suite = "APRSHealthQA.\(UUID())", prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let inbox = APRSMessageInbox(historyURL: nil, preferences: prefs, retryDelays: [.seconds(60)])
        defer { inbox.cancelPending() }
        var frames = 0
        func send() async throws -> APRSMessageRecord {
            let id = try inbox.sendMessage(from: "N0USER-9", to: "N0PEER-7", path: "", text: "Synthetic health check") { _ in frames += 1 }
            await wait { inbox.records.first { $0.id == id }?.attempts == 1 }
            return inbox.records.first { $0.id == id }!
        }
        func reply(_ record: APRSMessageRecord, from: String = "N0PEER-7", to: String = "N0USER-9", id: String? = nil,
                   rejected: Bool = false, at time: Date = .now) throws {
            let ack = try APRSOutboundPacket.acknowledgement(from: from, to: to, path: "", identifier: id ?? record.identifier!)
            let body = rejected ? ack.body.replacingOccurrences(of: ":ack", with: ":rej") : ack.body
            let packet = APRSPacket(source: from, destination: "APRS", path: [], body: body, time: time)!
            inbox.receive(packet, localCallsign: "N0USER-9", path: "", acknowledge: false, send: nil)
        }
        let message = try await send()
        check(frames == 1 && inbox.peerReceipt == nil, "A successful transport write cannot confirm delivery")
        try reply(message, from: "N0BAD"); try reply(message, to: "N0USER-8"); try reply(message, id: "WRONG")
        check(inbox.peerReceipt == nil, "Wrong peer, local SSID or message ID cannot establish delivery")
        try reply(message, at: date)
        check(inbox.peerReceipt?.peer == "N0PEER-7" && inbox.peerReceipt?.localStation == "N0USER-9"
              && inbox.peerReceipt?.identifier == message.identifier && inbox.peerReceipt?.receivedAt == date,
              "Matched ACK records the exact peer, station, ID and arrival time")
        let original = inbox.peerReceipt
        try reply(message, at: date.addingTimeInterval(20))
        check(inbox.peerReceipt == original, "A duplicate ACK cannot refresh link evidence")
        health.peerReceipt = original
        check(health.rows(at: date).last?.tone == .good && health.rows(at: date.addingTimeInterval(301)).last?.tone == .neutral,
              "Peer confirmation ages to historical evidence")
        health.waitingMessages = 1
        check(health.rows(at: date).last?.detail.contains("still await") == true,
              "An earlier acknowledgement cannot hide a pending new message")
        let pending = try await send()
        inbox.beginConnection()
        try reply(pending)
        check(inbox.peerReceipt == nil && inbox.records.first { $0.id == pending.id }?.delivery == .acknowledged,
              "A late ACK can resolve delivery history without confirming a new connection")
        let restored = APRSMessageInbox(historyURL: nil, preferences: prefs)
        check(restored.peerReceipt == nil && restored.records.contains { $0.delivery == .acknowledged },
              "Restored delivery history never restores connection evidence")
        let rejected = try await send()
        try reply(rejected, rejected: true)
        check(inbox.peerReceipt?.rejected == true, "A matched rejection is distinguished from successful delivery")
        health.peerReceipt = inbox.peerReceipt
        check(health.rows(at: .now).last?.tone == .attention, "Peer rejection is displayed explicitly")
        var invalid = health; invalid.packetCount = -1
        check(!invalid.valid, "Malformed remote counters are rejected")
        invalid = health; invalid.waitingMessages = 6
        check(!invalid.valid, "Remote pending counts remain bounded")
        invalid = health; invalid.peerReceipt = .init(peer: String(repeating: " ", count: 10_000) + "N0PEER-7",
            localStation: "N0USER-9", identifier: "123", receivedAt: date, rejected: false)
        check(!invalid.valid, "Receipt callsigns are bounded before parsing remote metadata")
        let decoded = try JSONDecoder().decode(APRSConnectionHealth.self, from: JSONEncoder().encode(health))
        check(decoded == health && decoded.valid, "Optional remote health metadata round-trips without losing evidence")
        print("PASS: \(checks) connection health checks; synthetic inbox/clock events only, no hardware, probes or RF.")
    }
}
