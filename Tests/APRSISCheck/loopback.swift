import Foundation
import Network

@MainActor private final class LoopbackServer {
    let listener: NWListener
    private var connection: NWConnection?
    private var pending = Data()
    private(set) var ready = false
    private(set) var peerReady = false
    private(set) var wire = Data()
    private(set) var lines: [Data] = []
    private(set) var failure: String?
    private(set) var sendErrors: [String] = []
    private var stopped = false

    init() throws {
        let parameters = NWParameters.tcp
        // Bind only the loopback interface. No public/LAN server or Bonjour.
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters, on: .any)
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: Task { @MainActor in self?.ready = true }
            case .failed(let error):
                let reason = error.localizedDescription
                Task { @MainActor in self?.failure = reason }
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.accept(connection) }
        }
        listener.start(queue: .main)
    }

    private func accept(_ connection: NWConnection) {
        guard !stopped, self.connection == nil else { connection.cancel(); return }
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            if case .ready = state {
                Task { @MainActor in self?.peerReady = true; self?.receive() }
            }
        }
        connection.start(queue: .main)
    }

    private func receive() {
        guard let connection, !stopped else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 2_048) { [weak self] data, _, complete, error in
            let reason = error?.localizedDescription
            Task { @MainActor in
                guard let self, !self.stopped else { return }
                if let data, !data.isEmpty {
                    self.wire.append(data); self.pending.append(data)
                    guard self.wire.count <= 4_096 else {
                        self.failure = "Unexpectedly large client output"; self.stop(); return
                    }
                    // Independent capture: retain actual CRLF bytes rather than
                    // using the production APRS-IS framer to decode its own output.
                    while let range = self.pending.range(of: Data([13, 10])) {
                        self.lines.append(Data(self.pending[..<range.upperBound]))
                        self.pending.removeSubrange(..<range.upperBound)
                    }
                }
                if !complete && reason == nil { self.receive() }
            }
        }
    }

    @discardableResult func send(_ text: String) -> Bool {
        guard let connection, peerReady, !stopped else { return false }
        connection.send(content: Data(text.utf8), completion: .contentProcessed { [weak self] error in
            guard let error else { return }
            let reason = error.localizedDescription
            Task { @MainActor in self?.sendErrors.append(reason) }
        })
        return true
    }

    func stop() {
        stopped = true; connection?.stateUpdateHandler = nil
        connection?.cancel(); connection = nil
        listener.stateUpdateHandler = nil; listener.newConnectionHandler = nil; listener.cancel()
    }
}

@main @MainActor struct APRSISLoopbackChecks {
    static func main() async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        var checks = 0
        func check(_ value: Bool, _ message: String) {
            checks += 1; precondition(value, message)
        }
        func wait(_ label: String, until predicate: () -> Bool) async throws {
            while !predicate() {
                guard ContinuousClock.now < deadline else {
                    throw NSError(domain: "APRSISLoopback", code: 1, userInfo: [NSLocalizedDescriptionKey: "Ten-second timeout: " + label])
                }
                try await Task.sleep(for: .milliseconds(10))
            }
        }

        let server = try LoopbackServer()
        let session = APRSISSession(automaticMonitoring: false)
        defer { session.stop(); server.stop() }
        try await wait("loopback listener ready") { server.ready || server.failure != nil }
        guard server.failure == nil, let port = server.listener.port else {
            throw NSError(domain: "APRSISLoopback", code: 2, userInfo: [NSLocalizedDescriptionKey: "Local listener unavailable: " + (server.failure ?? "no port")])
        }
        let configuration = APRSISConfiguration(callsign: "N0LOCAL-7", host: "127.0.0.1", port: port.rawValue,
            subscription: .init(range: .init(center: .init(latitude: 39.74, longitude: -104.99), radiusKM: 50), callsigns: ["N0PEER-9"]))
        var packets: [APRSPacket] = []
        session.onPacket = { packets.append($0) }
        try session.start(configuration: configuration, version: "loopback-1")
        try await wait("native TCP open") { server.peerReady && session.phase == .awaitingBanner }
        check(server.wire.isEmpty && packets.isEmpty, "Actual TCP client sends nothing before the server banner")
        check(server.send("# aprsc loop"), "Loopback server can submit banner bytes")
        check(server.send("back\r\n"), "A split CRLF-terminated banner is submitted")
        try await wait("receive-only login on wire") { server.lines.count == 1 }
        let expectedLogin = try configuration.loginLine(version: "loopback-1")
        check(server.lines == [Data(expectedLogin.utf8)] && server.wire == Data(expectedLogin.utf8), "Native transport writes exactly the bounded pass -1 login and nothing else")
        check(expectedLogin.contains(" pass -1 ") && expectedLogin.hasSuffix("\r\n") && session.phase == .loggingIn, "Native socket does not claim accepted login from a successful write")
        let packet = "N0PEER-9>APRS,TCPIP*,qAR,GATE:!3944.40N/10459.40W>Loopback reception"
        check(server.send("# logresp N0LOCAL-7 unverified, server LOOPBACK\r\n" + packet + "\r\n"), "Server submits matching login and a real TCP APRS packet")
        try await wait("accepted login and packet") { session.connected && packets.count == 1 }
        check(session.serverIdentity == "LOOPBACK" && session.loginStatus.contains("unverified"), "Actual native login response establishes receive-only service")
        check(packets[0].receivedVia?.kind == .aprsIS && packets[0].receivedVia?.isRF == false
              && packets[0].source == "N0PEER-9" && packets[0].path == ["TCPIP*", "qAR", "GATE"], "Native received packet preserves its header and acquires Internet provenance before callback")
        check(session.packetCount == 1 && session.totalPacketCount == 1, "Only the received APRS packet increments native connection/run counts")
        let packetDate = session.lastPacketAt, previousLine = session.lastLineAt
        // Ensure this comment has a later receipt time than the packet callback.
        try await Task.sleep(for: .milliseconds(20))
        check(server.send("# loopback keepalive\r\n"), "Server submits an ordinary keepalive")
        try await wait("keepalive receipt") { session.lastLineAt != previousLine }
        check(session.lastPacketAt == packetDate && session.packetCount == 1 && session.lastCommentAt == session.lastLineAt,
              "Native comment refreshes line liveness without inventing a new packet or its freshness")
        let subscription = APRSISSubscription(callsigns: ["N0NEXT-1"])
        try session.updateSubscription(subscription)
        try await wait("typed filter on wire") { server.lines.count == 2 }
        let expectedFilter = "#filter b/N0LOCAL/N0LOCAL-*/N0NEXT-1\r\n"
        check(server.lines[1] == Data(expectedFilter.utf8)
              && server.wire == Data((expectedLogin + expectedFilter).utf8), "Actual client output is exactly one login plus one typed #filter comment")
        check(server.sendErrors.isEmpty && server.failure == nil, "Native loopback exchange completes without socket or submission errors")
        // Queue late server bytes immediately before and after Stop. The native
        // read callback may already be queued; its generation must be invalid.
        server.send("N0LATE>APRS:>Queued at Stop\r\n")
        session.stop(reason: "Loopback test Stop")
        server.send("N0LATE>APRS:>After Stop\r\n# late comment\r\n")
        try await Task.sleep(for: .milliseconds(100))
        session.checkTimeouts(at: Date().addingTimeInterval(10_000))
        check(session.phase == .stopped && !session.connected && packets.count == 1 && session.lastPacketAt == packetDate,
              "Stop prevents queued/late native bytes and future timeout ticks from delivering packets or reconnecting")
        check(server.wire == Data((expectedLogin + expectedFilter).utf8) && server.lines.count == 2,
              "Stop sends no APRS data, ACK, beacon, logout packet or extra filter")
        print("PASS: \(checks) native APRS-IS loopback assertions using real Network.framework TCP at 127.0.0.1 only; banner/login, packet/provenance, comment freshness, typed filter wire and Stop. No external server or RF.")
    }
}
