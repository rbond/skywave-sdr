import Foundation

@MainActor private final class Clock {
    var date = Date(timeIntervalSince1970: 100_000)
    func advance(_ seconds: TimeInterval) { date = date.addingTimeInterval(seconds) }
}

@MainActor private final class Transport: APRSISTransport {
    var onEvent: ((APRSISTransportEvent) -> Void)?
    var starts: [(String, UInt16)] = []
    var logins: [String] = []
    var filters: [String] = []
    var cancels = 0
    var loginError: String?
    var automaticFilterCompletion = true
    var filterCompletions: [@MainActor @Sendable (String?) -> Void] = []
    func start(host: String, port: UInt16) { starts.append((host, port)) }
    func login(configuration: APRSISConfiguration, version: String,
               completion: @escaping @MainActor @Sendable (String?) -> Void) {
        do { logins.append(try configuration.loginLine(version: version)); completion(loginError) }
        catch { completion(error.localizedDescription) }
    }
    func updateSubscription(_ subscription: APRSISSubscription,
                            completion: @escaping @MainActor @Sendable (String?) -> Void) {
        do {
            filters.append(try subscription.controlLine())
            if automaticFilterCompletion { completion(nil) } else { filterCompletions.append(completion) }
        } catch { completion(error.localizedDescription) }
    }
    func cancel() { cancels += 1 }
    func emit(_ event: APRSISTransportEvent) { onEvent?(event) }
    func line(_ line: String) { emit(.bytes(Data((line + "\r\n").utf8))) }
}

@MainActor private final class Fixture {
    let clock = Clock()
    var transports: [Transport] = []
    var packets: [APRSPacket] = []
    lazy var session: APRSISSession = {
        let session = APRSISSession(transportFactory: { [unowned self] in
            let transport = Transport(); self.transports.append(transport); return transport
        }, now: { [unowned self] in self.clock.date }, automaticMonitoring: false)
        session.onPacket = { [unowned self] in self.packets.append($0) }
        return session
    }()
    var current: Transport { transports.last! }
    func start(_ subscription: APRSISSubscription = .init(range: .init(center: .init(latitude: 39.74, longitude: -104.99), radiusKM: 50))) throws {
        try session.start(configuration: .init(callsign: "N0LOCAL-7", subscription: subscription), version: "0.6.0")
    }
    func identify() { current.emit(.ready); current.line("# aprsc 2.1.0") }
    func accept(_ verification: String = "unverified") { current.line("# logresp N0LOCAL-7 \(verification), server T2TEST") }
    func connected() throws { try start(); identify(); accept() }
}

@main @MainActor struct APRSISChecks {
    static func main() throws {
        var checks = 0
        func check(_ value: Bool, _ message: String) {
            checks += 1; precondition(value, message)
        }
        func rejects(_ message: String, _ operation: () throws -> Void) {
            do { try operation(); check(false, message) } catch { check(true, message) }
        }
        let range = APRSISSubscription.Range(center: .init(latitude: 39.74, longitude: -104.99), radiusKM: 50)
        let subscription = APRSISSubscription(range: range, callsigns: [" n0peer-9 ", "CW1234", "N0PEER-9"])
        let configuration = APRSISConfiguration(callsign: "n0local-7", subscription: subscription)
        let validated = try configuration.validated()
        check(validated.host == "noam.aprs2.net" && validated.port == 14580 && validated.callsign == "N0LOCAL-7", "Default endpoint and normalized login are deterministic")
        check(validated.subscription.callsigns == ["CW1234", "N0PEER-9"], "Exact source subscriptions normalize and deduplicate")
        check(subscription.filterText == "r/39.74000/-104.99000/50 b/CW1234/N0PEER-9", "Nearby and exact source filters form an additive OR subscription")
        let login = try validated.loginLine(version: "0.6.0")
        check(login == "user N0LOCAL-7 pass -1 vers SkywaveSDR 0.6.0 filter r/39.74000/-104.99000/50 b/CW1234/N0LOCAL/N0LOCAL-*/N0PEER-9\r\n", "Receive-only login has fixed -1 and one CRLF terminator")
        check(try subscription.controlLine() == "#filter r/39.74000/-104.99000/50 b/CW1234/N0PEER-9\r\n", "Live filter changes are comments, never APRS message packets")
        let effective = try validated.effectiveSubscription
        check(effective.filterText == "r/39.74000/-104.99000/50 b/CW1234/N0LOCAL/N0LOCAL-*/N0PEER-9",
              "Effective subscription adds the exact bare call and hyphen-delimited SSIDs, never a broader callsign prefix")
        check(effective.ownStationBase == "N0LOCAL" && effective.callsigns == validated.subscription.callsigns
              && validated.subscription.ownStationBase == nil && !effective.filterText.contains("N0LOCAL*"),
              "Own-family generation does not mutate the exact user sources or match unrelated longer callsigns")
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        check(try encoder.encode(effective) == encoder.encode(validated.subscription),
              "Derived own-family metadata never changes persisted subscription JSON or feed presets")
        let decoded = try JSONDecoder().decode(APRSISSubscription.self, from: encoder.encode(effective))
        check(decoded == validated.subscription && decoded.ownStationBase == nil,
              "Preset round-trip preserves exact user choices and regenerates the family from each device login")
        let foreignMetadata = Data("{\"callsigns\":[\"N0PEER\"],\"ownBase\":\"BAD*\"}".utf8)
        let untrusted = try JSONDecoder().decode(APRSISSubscription.self, from: foreignMetadata)
        check(untrusted.ownStationBase == nil && untrusted.filterText == "b/N0PEER",
              "Serialized input cannot inject an automatic family wildcard")
        var invalidFamily = configuration; invalidFamily.callsign = "N0LOCAL*"
        rejects("Effective subscriptions require a validated login, not a caller-supplied wildcard") { _ = try invalidFamily.effectiveSubscription }
        var bareFamily = configuration; bareFamily.callsign = "n0local"
        check(try bareFamily.effectiveSubscription.ownStationBase == "N0LOCAL",
              "Bare calls and callsign-SSIDs derive the same normalized own-station family")
        check(try APRSISCallsign.normalized("N0CALL-0") == "N0CALL", "SSID zero uses canonical bare-call login")
        check(try APRSISCallsign.normalized("AE5PL-TS") == "AE5PL-TS", "APRS-IS alphanumeric suffix is accepted without changing RF address rules")
        var custom = configuration; custom.host = " 127.0.0.1 "; custom.port = 12345
        check(try custom.validated().host == "127.0.0.1" && custom.validated().port == 12345, "Advanced custom TCP endpoint validates without opening it")
        custom.host = "::1"
        check(try custom.validated().host == "::1", "Custom IPv6 host remains available")
        for call in ["AB", "N0CALL-", "N0CALL-123", "N0CALL-A-1", "N0CALL*", "N0CALL\r\nuser BAD", "n0ß"] {
            rejects("Invalid or injected callsign is rejected: \(call)") { _ = try APRSISCallsign.normalized(call) }
        }
        for host in ["", "https://server.example", "server.example/path", "server example", "server\r\nuser BAD", String(repeating: "x", count: 254)] {
            custom.host = host
            rejects("Invalid endpoint does not become TCP protocol input") { _ = try custom.validated() }
        }
        custom.host = "example.test"; custom.port = 0
        rejects("Port zero is rejected") { _ = try custom.validated() }
        var reserved = configuration; reserved.callsign = "ABCD1234"
        rejects("Eight hexadecimal login characters are reserved for q-path IP representation") { _ = try reserved.validated() }
        check(try APRSISSubscription(callsigns: ["ABCD1234"]).validated().callsigns == ["ABCD1234"], "Reserved-login rule does not rewrite or reject received source subscriptions")
        rejects("No subscription cannot accidentally request a full feed") { _ = try APRSISSubscription().validated() }
        rejects("Wildcard source filters are outside exact-call subscriptions") { _ = try APRSISSubscription(callsigns: ["N0*"]).validated() }
        rejects("Source subscriptions are bounded") { _ = try APRSISSubscription(callsigns: Array(repeating: "N0PEER", count: 33)).validated() }
        for radius in [0, 1001] {
            rejects("Radius must stay in the configured 1...1000 km bound") {
                _ = try APRSISSubscription(range: .init(center: range.center, radiusKM: radius)).validated()
            }
        }
        rejects("Invalid geographic coordinates cannot enter a server command") {
            _ = try APRSISSubscription(range: .init(center: .init(latitude: 91, longitude: 0), radiusKM: 50)).validated()
        }
        rejects("Version strings cannot inject a second protocol line") { _ = try configuration.loginLine(version: "1.0\r\nBAD") }
        let longest = APRSISSubscription(range: .init(center: .init(latitude: -90, longitude: -180), radiusKM: 1000),
            callsigns: (0..<32).map { String(format: "CALL%05d", $0) })
        check(try APRSISConfiguration(callsign: "N0LOCAL-7", subscription: longest).loginLine(version: String(repeating: "v", count: 32)).utf8.count <= 512,
              "Maximum supported subscription fits the complete 512-byte login bound")
        let maximumEffective = try APRSISConfiguration(callsign: "N0LOCAL-7", subscription: longest).effectiveSubscription
        check(try maximumEffective.controlLine().utf8.count <= 512 && maximumEffective.callsigns.count == 32,
              "Own-family filter retains all 32 user sources within the 512-byte control-line limit")

        let framed = Data("N0PEER>APRS:>Every split\r\n".utf8)
        for split in 0...framed.count {
            var framer = APRSISLineFramer()
            let output = framer.append(framed.prefix(split)) + framer.append(framed.dropFirst(split))
            check(output == [.line(Data("N0PEER>APRS:>Every split".utf8))], "Every TCP split preserves one complete line")
        }
        var framer = APRSISLineFramer()
        check(framer.append(Data(repeating: 65, count: 510) + Data([13, 10])) == [.line(Data(repeating: 65, count: 510))], "512-byte line including CRLF is accepted")
        check(framer.append(Data(repeating: 65, count: 511) + Data([13, 10])) == [.rejected], "513-byte line including CRLF is rejected")
        check(framer.append(Data("Bare LF\nEmbedded\rCR\r\n\r\n".utf8)) == [.rejected, .rejected, .rejected], "Bare LF, embedded CR and empty lines cannot become packets")
        _ = framer.append(Data(repeating: 65, count: 100_000))
        check(framer.bufferedByteCount <= 511, "An unterminated oversized stream has bounded framing memory")
        check(framer.append(Data("\r\nN0PEER>APRS:>Recovered\r\n".utf8)) == [.rejected, .line(Data("N0PEER>APRS:>Recovered".utf8))], "Oversize discard consumes the whole line and recovers at the next boundary")
        let controls = Data([78, 48, 80, 69, 69, 82, 62, 65, 80, 82, 83, 58, 28, 29, 31, 32, 127])
        check(framer.append(controls + Data([13, 10])) == [.line(controls)], "ASCII Mic-E controls survive framing without trimming")

        let fixture = Fixture(); try fixture.start()
        check(fixture.session.phase == .connecting && !fixture.session.connected && fixture.current.logins.isEmpty, "TCP opening alone cannot claim login or send before server identification")
        fixture.current.emit(.bytes(Data("# aprsc 2.1.0\r\n".utf8)))
        check(fixture.current.logins.isEmpty && fixture.session.lastBytesAt == nil, "Pre-ready transport callbacks cannot alter session evidence")
        fixture.current.emit(.ready)
        check(fixture.session.socketOpen && !fixture.session.connected, "Open socket is separate from an accepted APRS-IS login")
        fixture.current.line("# aprsc 2.1.0")
        check(fixture.current.logins.count == 1 && fixture.session.phase == .loggingIn, "Server identification triggers exactly one typed receive-only login")
        fixture.current.line("# another server comment")
        check(fixture.current.logins.count == 1, "Additional comments cannot cause a second login")
        fixture.current.line("N0PEER>APRS:>Before logresp")
        check(fixture.packets.isEmpty && fixture.session.rejectedLineCount == 1, "Packet delivery waits for the matching login response")
        fixture.accept()
        check(fixture.session.connected && fixture.session.loginStatus.contains("unverified") && fixture.session.serverIdentity == "T2TEST", "Expected unverified login confirms receive-only service")
        check(fixture.session.packetCount == 0 && fixture.session.lastPacketAt == nil, "Banner/login comments cannot fabricate reception health")
        let raw = "N0PEER>APRS,TCPIP*,qAR,GATE:!3944.40N/10459.40W>Internet"
        fixture.current.line(raw)
        check(fixture.packets.count == 1 && fixture.packets[0].receivedVia?.kind == .aprsIS && fixture.packets[0].receivedVia?.isRF == false, "Actual Internet input is stamped before delivery")
        check(fixture.packets[0].source == "N0PEER" && fixture.packets[0].path == ["TCPIP*", "qAR", "GATE"] && fixture.packets[0].time == fixture.clock.date, "TNC2 header and reception timestamp are preserved")
        let lastPacket = fixture.session.lastPacketAt
        fixture.clock.advance(120); fixture.current.line("# keepalive")
        check(fixture.session.lastLineAt == fixture.clock.date && fixture.session.lastCommentAt == fixture.clock.date
              && fixture.session.lastPacketAt == lastPacket && fixture.session.packetCount == 1, "Keepalive refreshes transport liveness without refreshing packet health")
        let path16 = (0..<16).map { "GATE\($0)" }.joined(separator: ",")
        fixture.current.line("N0PEER>APRS,\(path16):>Sixteen path entries")
        check(fixture.packets.last?.path.count == 16, "Bounded APRS-IS q/trace paths beyond RF's eight digipeaters are accepted")
        let beforeInvalid = fixture.packets.count, rejectedBefore = fixture.session.rejectedLineCount
        for invalid in ["AB>APRS:>Short source", "N0PEER>:>No destination", "N0PEER>APRS,,qAR,GATE:>Empty path", "N0PEER>APRS,\(path16),GATE16:>Seventeen", "N0PEER>APRS,BAD PATH:>Space", "N0PEER>APRS:"] {
            fixture.current.line(invalid)
        }
        fixture.current.emit(.bytes(Data("N0PEER>APRS:>".utf8) + Data([255, 13, 10])))
        check(fixture.packets.count == beforeInvalid && fixture.session.rejectedLineCount == rejectedBefore + 7, "Malformed headers, empty bodies and non-UTF8 data are rejected explicitly")
        let micEBody = String(decoding: [28] + Array(#"`p<jl"xK\>"7n} Mobile^"#.utf8.dropFirst()), as: UTF8.self)
        fixture.current.line("KM4YSC-2>S3UW6U,WIDE1-1,WIDE2-1:" + micEBody)
        check(fixture.packets.last?.body == micEBody && fixture.packets.last?.position != nil, "Control-byte ASCII Mic-E payload is preserved and decoded")
        let numbered = "N0PEER>APRS::N0LOCAL-7:Test for local station{NET01"
        fixture.current.line(numbered)
        check(fixture.current.logins.count == 1 && fixture.current.filters.isEmpty, "Addressed and numbered incoming messages cannot produce an outgoing ACK or data write")
        let header = "N0PEER>APRS:"
        fixture.current.line(header + String(repeating: "x", count: 510 - header.utf8.count))
        check(fixture.packets.last?.body.utf8.count == 510 - header.utf8.count, "Maximum complete protocol line passes through packet decoding")
        fixture.clock.advance(179); fixture.session.checkTimeouts()
        check(fixture.session.connected, "A quiet feed remains connected inside the liveness window")
        fixture.current.emit(.bytes(Data("partial data without a terminator".utf8)))
        fixture.clock.advance(1); fixture.session.checkTimeouts()
        check(fixture.session.phase == .reconnecting && !fixture.session.connected, "Partial bytes cannot indefinitely extend complete-line liveness")
        check(fixture.session.reconnectAttempt == 1 && fixture.session.nextRetryAt == fixture.clock.date.addingTimeInterval(2), "First reconnect is delayed and bounded")
        fixture.clock.advance(2); fixture.session.checkTimeouts()
        check(fixture.transports.count == 2 && fixture.session.packetCount == 0 && fixture.session.lastPacketAt == nil
              && fixture.session.totalPacketCount == fixture.packets.count, "Reconnect resets connection evidence while preserving explicit-run totals")

        let stopped = Fixture(); try stopped.connected()
        let stale = stopped.current.onEvent!
        stopped.current.emit(.bytes(Data("N0PEER>APRS:>old unfinished".utf8)))
        stopped.session.stop(reason: "Mac sleeping; start again explicitly.")
        stale(.bytes(Data((raw + "\r\n").utf8))); stale(.closed("late close"))
        stopped.clock.advance(10_000); stopped.session.checkTimeouts()
        check(stopped.session.phase == .stopped && stopped.packets.isEmpty && stopped.transports.count == 1, "Stop/sleep invalidates stale bytes, closure callbacks and reconnect deadlines")
        try stopped.start(); stopped.identify(); stopped.accept(); stopped.current.emit(.bytes(Data([13, 10])))
        check(stopped.packets.isEmpty && stopped.session.rejectedLineCount == 1, "A new Start cannot finish a previous connection's partial packet")
        let dormant = APRSISSession(transportFactory: { Transport() }, now: { stopped.clock.date }, automaticMonitoring: false)
        check(!dormant.running && dormant.configuration == nil, "New app-owned session never autostarts or replays a prior login")

        let retries = Fixture(); try retries.start()
        for (index, delay) in APRSISSession.retryDelays.enumerated() {
            retries.current.emit(.closed("simulated network loss"))
            check(retries.session.phase == .reconnecting && retries.session.reconnectAttempt == index + 1, "Failures consume the current explicit run's reconnect budget")
            retries.clock.advance(delay - 0.01); retries.session.checkTimeouts()
            check(retries.transports.count == index + 1, "Reconnect never runs before its backoff deadline")
            retries.clock.advance(0.01); retries.session.checkTimeouts()
            check(retries.transports.count == index + 2, "Reconnect runs at the bounded deadline")
        }
        retries.current.emit(.closed("budget exhausted")); retries.clock.advance(10_000); retries.session.checkTimeouts()
        check(retries.session.phase == .attention && !retries.session.running && retries.transports.count == 6, "Five retries are the total session budget; failure requires another explicit Start")
        let handshake = Fixture(); try handshake.start(); handshake.clock.advance(20); handshake.session.checkTimeouts()
        check(handshake.session.phase == .reconnecting, "A TCP/banner/login handshake has a finite twenty-second deadline")
        handshake.session.stop(); handshake.clock.advance(100); handshake.session.checkTimeouts()
        check(handshake.transports.count == 1 && !handshake.session.running, "Stop cancels an already scheduled retry")

        let wrong = Fixture(); try wrong.start(); wrong.identify(); wrong.current.line("# logresp N0OTHER unverified, server T2TEST")
        check(wrong.session.phase == .attention && wrong.packets.isEmpty && wrong.session.nextRetryAt == nil, "A mismatched login identity cannot establish a session")
        let verified = Fixture(); try verified.start(); verified.identify(); verified.accept("verified"); verified.current.line(numbered)
        check(verified.session.connected && verified.current.logins.allSatisfy { $0.contains(" pass -1 ") }
              && verified.current.filters.isEmpty, "Unexpected verified server status cannot grant a packet writer or automatic ACK")

        let updates = Fixture()
        rejects("Live subscription changes require an explicit active session") { try updates.session.updateSubscription(.init(callsigns: ["N0PEER"])) }
        try updates.start(); updates.identify()
        let next = APRSISSubscription(callsigns: ["N0NEXT-1"])
        try updates.session.updateSubscription(next)
        check(updates.current.filters.isEmpty, "A subscription changed during login waits for login acceptance")
        updates.current.automaticFilterCompletion = false; updates.accept()
        check(updates.current.filters == ["#filter b/N0LOCAL/N0LOCAL-*/N0NEXT-1\r\n"], "Pending subscription is submitted as a typed comment after login")
        check(updates.session.configuration?.subscription == next && updates.session.configuration?.subscription.ownStationBase == nil,
              "Live configuration retains original user choices while the wire copy includes the login family")
        try updates.session.updateSubscription(.init(callsigns: ["N0SKIP"]))
        try updates.session.updateSubscription(.init(callsigns: ["N0FINAL"]))
        check(updates.current.filters.count == 1 && updates.session.filterText == "b/N0FINAL/N0LOCAL/N0LOCAL-*", "Overlapping changes coalesce while preserving the latest requested filter")
        updates.current.filterCompletions.removeFirst()(nil)
        check(updates.current.filters.last == "#filter b/N0FINAL/N0LOCAL/N0LOCAL-*\r\n" && updates.current.filters.count == 2, "Completion submits only the latest coalesced subscription")
        let lateCompletion = updates.current.filterCompletions.removeFirst()
        updates.session.stop(); lateCompletion("late failure")
        check(updates.session.phase == .stopped && updates.session.nextRetryAt == nil, "A stale filter completion cannot reconnect or write after Stop")

        let ownReconnect = Fixture(); try ownReconnect.connected()
        try ownReconnect.session.updateSubscription(next)
        ownReconnect.current.emit(.closed("offline fixture")); ownReconnect.clock.advance(2)
        ownReconnect.session.checkTimeouts(); ownReconnect.identify(); ownReconnect.accept()
        check(ownReconnect.current.logins.last?.hasSuffix("filter b/N0LOCAL/N0LOCAL-*/N0NEXT-1\r\n") == true
              && ownReconnect.current.filters.isEmpty && ownReconnect.session.configuration?.subscription == next,
              "Reconnect retains the last user feed and derives its own-station family again without extra controls")
        check(ownReconnect.packets.isEmpty && ownReconnect.session.packetCount == 0,
              "Subscribing to own stations never invents received packets or their freshness")

        let reentrant = Fixture(); try reentrant.connected()
        reentrant.session.onPacket = { [unowned reentrant] packet in
            reentrant.packets.append(packet); reentrant.session.stop()
        }
        reentrant.current.emit(.bytes(Data((raw + "\r\n" + raw + "\r\n").utf8)))
        check(reentrant.packets.count == 1 && reentrant.session.phase == .stopped, "Stopping from a packet consumer prevents later bytes in the same callback from being delivered")
        print("PASS: \(checks) APRS-IS core assertions; configuration/filter bounds, strict framing, pass -1 login, actual ingress, comments vs packets, timeouts, bounded retries and lifecycle cancellation. All transports are fake; no external network or RF.")
    }
}
