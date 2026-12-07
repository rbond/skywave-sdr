import Foundation

@main @MainActor struct MessageParsingChecks {
    static func main() async throws {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(value(), message) }
        let date = Date.now
        func packet(_ text: String, delta: TimeInterval = 0) -> APRSPacket {
            APRSPacket(source: "KM4YSC-2", destination: "APK004", path: ["WIDE1-1", "WIDE2-1"],
                body: ":KM4YSC-5 :" + text, time: date.addingTimeInterval(delta))!
        }
        let radioInput = APRSReceiveSource(kind: .radtelBluetooth, radioID: UUID())
        let actual = packet("ack4YZT7\r", delta: 20).received(on: radioInput)
        check(APRSMessage.parse(actual)?.kind == .acknowledgement && APRSMessage.parse(actual)?.identifier == "4YZT7",
              "Actual Kenwood CR-terminated ACK is recognized")
        check(actual.body == ":KM4YSC-5 :ack4YZT7\r", "Raw packet body retains its received carriage return")
        let typed = packet("ack{1\r", delta: 30), text = packet("c{2\r", delta: 40)
        check(APRSMessage.parse(typed)?.kind == .text && APRSMessage.parse(typed)?.text == "ack"
              && APRSMessage.parse(typed)?.identifier == "1", "Typed ack text stays a normal message, not a delivery ACK")
        check(APRSMessage.parse(text)?.text == "c" && APRSMessage.parse(text)?.identifier == "2",
              "Actual one-character Kenwood response appears as message text")
        for ending in ["", "\r", "\n", "\r\n"] {
            check(APRSMessage.parse(packet("rej4YZT7" + ending))?.kind == .rejection, "Recognize rejection with terminal line ending")
            check(APRSMessage.parse(packet(" hello  {2" + ending))?.text == " hello  ", "Preserve real text spaces")
            check(APRSMessage.parse(packet(String(repeating: "x", count: 67) + "{2" + ending))?.text.count == 67, "Message length excludes terminal line endings and identifier")
            check(APRSMessage.parse(packet(String(repeating: "x", count: 68) + "{2" + ending)) == nil, "Overlong text stays rejected")
        }
        for body in ["he\rllo{2", "he\nllo{2", "ack4Y\rZT7", "hello\u{0}", "hello\t"] {
            check(APRSMessage.parse(packet(body)) == nil, "Only terminal CR/LF are tolerated; other controls remain invalid")
        }
        let wrapped = APRSPacket(tnc2: "IGATE>APRS:}KM4YSC-2>APK004::KM4YSC-5 :ack4YZT7\r")!
        check(APRSMessage.parse(wrapped)?.source == "KM4YSC-2" && APRSMessage.parse(wrapped)?.identifier == "4YZT7",
              "Wrapped Kenwood replies preserve inner station and ACK identity")
        let address = try APRSAddress("KM4YSC-5")
        let ax25 = try APRSAddress("APK004").bytes(last: false) + APRSAddress("KM4YSC-2").bytes(last: true)
            + [0x03, 0xF0] + Array(actual.body.utf8)
        let framed = KISSFrame.data(ax25)
        for cut in 0...framed.count {
            var parser = APRSPacketInput(source: .radtel)
            let decoded = parser.append(Array(framed.prefix(cut)), at: date) + parser.append(Array(framed.dropFirst(cut)), at: date)
            check(decoded.count == 1 && decoded.first?.body == actual.body
                  && decoded.first.flatMap { APRSMessage.parse($0) }?.kind == .acknowledgement,
                  "Fragmented Radtel KISS retains raw bytes and recognizes the Kenwood reply")
        }

        let suite = "APRSMessageParsingQA.\(UUID())", prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let sent = APRSMessageRecord(id: UUID(), time: date, lastHeard: date, source: address.text,
            addressee: "KM4YSC-2", text: "1x0", identifier: "4YZT7", kind: .text, direction: .sent,
            delivery: .timedOut, attempts: 1, copies: 1)
        prefs.set(try JSONEncoder().encode([sent]), forKey: "recovery")
        let inbox = APRSMessageInbox(historyURL: nil, preferences: prefs, preferenceKey: "recovery")
        var notices = 0
        inbox.onNewMessage = { _ in notices += 1 }
        let latestACKInput = APRSReceiveSource(kind: .kenwoodUSB)
        let saved = [text, typed, actual, packet("ack4YZT7\r", delta: 21).received(on: latestACKInput)]
        inbox.recoverTerminatedMessages(from: saved)
        check(inbox.records.first { $0.id == sent.id }?.delivery == .acknowledged,
              "Saved real ACK repairs the original timed-out send")
        check(inbox.records.first { $0.id == sent.id }?.deliveryReceivedVia == radioInput
              && inbox.records.first { $0.id == sent.id }?.deliveryReceivedAt == actual.time,
              "Historical delivery repair records the actual input and time of the first matching saved ACK")
        check(inbox.records.first { $0.direction == .received && $0.kind == .acknowledgement }?.receivedVia == latestACKInput,
              "A recovered received ACK record describes its newest saved copy's actual input")
        check(inbox.records.first { $0.text == "c" }?.receivedVia == nil,
              "Historical recovery keeps old unrecorded reception inputs unknown")
        check(inbox.records.filter { $0.direction == .received }.count == 3 && inbox.records.contains { $0.text == "c" },
              "Missing saved ACK and ordinary replies appear in Messages")
        check(notices == 0 && inbox.peerReceipt == nil && !inbox.hasPending,
              "History repair cannot notify, send, rearm retries or establish live health")
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let once = try encoder.encode(inbox.records)
        inbox.recoverTerminatedMessages(from: saved)
        let twice = try encoder.encode(inbox.records)
        check(twice == once, "Repeated restoration preserves IDs, counts, dates and ordering")
        let restored = APRSMessageInbox(historyURL: nil, preferences: prefs, preferenceKey: "recovery")
        check(restored.records.contains { $0.id == sent.id && $0.delivery == .acknowledged } && restored.peerReceipt == nil,
              "Repaired delivery history persists without reviving live evidence")

        let live = APRSMessageInbox(historyURL: nil)
        defer { live.cancelPending() }
        var writes = 0
        let id = try live.sendMessage(from: address.text, to: "KM4YSC-2", path: "", text: "Synthetic") { _ in writes += 1 }
        for _ in 0..<400 {
            if live.records.first(where: { $0.id == id })?.attempts == 1 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let outbound = live.records.first { $0.id == id }!
        live.recoverTerminatedMessages(from: [packet("ack" + outbound.identifier! + "\r", delta: 1)])
        check(live.records.first { $0.id == id }?.delivery == .waiting && live.peerReceipt == nil,
              "Historical import is refused once a live outgoing session exists")
        let liveACK = packet("ack" + outbound.identifier! + "\r").received(on: radioInput)
        live.receive(liveACK, localCallsign: address.text, path: "", acknowledge: false, send: nil)
        check(live.records.first { $0.id == id }?.delivery == .acknowledged
              && live.peerReceipt?.identifier == outbound.identifier && writes == 1,
              "A live CR-terminated peer ACK completes delivery and health without any extra write")
        check(live.records.first { $0.id == id }?.deliveryReceivedVia == radioInput
              && live.records.first { $0.id == id }?.deliveryReceivedAt == liveACK.time,
              "Live CR-terminated ACK delivery retains its real receiving input and time")

        if let option = CommandLine.arguments.first(where: { $0.hasPrefix("--preferences=") }) {
            let path = URL(fileURLWithPath: String(option.dropFirst("--preferences=".count)))
            let raw = try Data(contentsOf: path)
            let source = try PropertyListSerialization.propertyList(from: raw, format: nil) as! [String: Any]
            var recovered = false
            for (key, value) in source where key.hasPrefix("localAPRS.radtel.") && key.hasSuffix(".history") {
                guard let data = value as? Data, let archive = try? JSONDecoder().decode(APRSDirectArchiveFixture.self, from: data) else { continue }
                let messageKey = String(key.dropFirst("localAPRS.".count).dropLast("history".count)) + "messages"
                guard let records = source[messageKey] as? Data else { continue }
                prefs.set(records, forKey: "owner-copy")
                let copy = APRSMessageInbox(historyURL: nil, preferences: prefs, preferenceKey: "owner-copy")
                copy.recoverTerminatedMessages(from: archive.history.recent)
                if copy.records.contains(where: { $0.direction == .sent && $0.identifier == "4YZT7" && $0.delivery == .acknowledged }) {
                    recovered = true
                    check(copy.records.contains { $0.source == "KM4YSC-2" && $0.text == "c" }, "Actual stored Kenwood text reply is recoverable")
                    check(copy.peerReceipt == nil, "Actual saved ACK recovery never claims current connection health")
                }
            }
            check(recovered, "Owner's actual timed-out message is recoverable from its stored ACK")
            let after = try Data(contentsOf: path)
            check(after == raw, "Owner preferences remain byte-for-byte unchanged")
        }
        print("PASS: \(checks) Kenwood CR/LF message/ACK parsing and safe recovery assertions; no physical radio or RF.")
    }
    private struct APRSDirectArchiveFixture: Decodable { let history: APRSStationHistory }
}
