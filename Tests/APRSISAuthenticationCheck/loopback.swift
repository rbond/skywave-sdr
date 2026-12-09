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

@main @MainActor struct APRSISAuthenticationLoopbackChecks {
    static func main() async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        var checks = 0
        func check(_ value: Bool, _ message: String) { precondition(value, message); checks += 1 }
        func wait(_ label: String, until predicate: () -> Bool) async throws {
            while !predicate() {
                guard ContinuousClock.now < deadline else {
                    throw NSError(domain: "APRSISAuthenticationLoopback", code: 1,
                        userInfo: [NSLocalizedDescriptionKey: "Ten-second timeout: " + label])
                }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        let passcode = try APRSISPasscode("12345")
        for (mode, verification) in [(APRSISAccessMode.receiveOnly, "verified"), (.transmit, "verified"), (.transmit, "unverified")] {
            let server = try LoopbackServer(), session = APRSISSession(automaticMonitoring: false)
            defer { session.stop(); server.stop() }
            try await wait("localhost ready") { server.ready || server.failure != nil }
            guard server.failure == nil, let port = server.listener.port else {
                throw NSError(domain: "APRSISAuthenticationLoopback", code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "Local listener unavailable"])
            }
            let configuration = APRSISConfiguration(callsign: "N0QA-IS", host: "127.0.0.1", port: port.rawValue,
                subscription: .init(callsigns: ["N0PEER"]), accessMode: mode)
            try session.start(configuration: configuration, version: "auth-loopback", passcode: passcode)
            try await wait("native client ready") { server.peerReady && session.phase == .awaitingBanner }
            check(server.wire.isEmpty && !session.transmitReady, "TCP readiness sends no credential before banner and grants no permission")
            check(server.send("# aprsc authentication-QA\r\n"), "Local server submits identification")
            try await wait("actual login bytes") { server.lines.count == 1 }
            let expected = "user N0QA-IS pass \(mode == .receiveOnly ? "-1" : "12345") vers SkywaveSDR auth-loopback filter b/N0PEER/N0QA/N0QA-*\r\n"
            check(server.wire == Data(expected.utf8) && server.lines == [Data(expected.utf8)], "Native transport sends exactly the chosen login mode and credential")
            check(!session.transmitReady && session.phase == .loggingIn, "A completed native socket write cannot grant readiness")
            check(server.send("# logresp N0QA-IS \(verification), server AUTH-LOOPBACK\r\n"), "Local server submits matching verification result")
            try await wait("native login response") { session.connected }
            let ready = mode == .transmit && verification == "verified"
            let status: APRSISAuthenticationStatus = mode == .receiveOnly ? .receiveOnly : ready ? .transmitReady : .passcodeRejected
            check(session.transmitReady == ready && session.authenticationStatus == status, "Native server response and explicit access selection jointly determine readiness")
            try session.updateSubscription(.init(callsigns: ["N0NEXT"]))
            try await wait("native filter bytes") { server.lines.count == 2 }
            let filter = "#filter b/N0NEXT/N0QA/N0QA-*\r\n"
            check(server.wire == Data((expected + filter).utf8) && session.authenticationStatus == status,
                "Same native socket sends only the new filter and preserves authentication state")
            check(server.sendErrors.isEmpty && server.failure == nil, "Loopback exchange has no socket errors")
            session.stop()
            try await Task.sleep(for: .milliseconds(30))
            check(!session.transmitReady && session.authenticationStatus == .receiveOnly && server.lines.count == 2,
                "Stop revokes readiness and writes no APRS data packets")
            server.stop()
        }
        print("PASS: \(checks) native APRS-IS authentication loopback assertions using real Network.framework TCP at 127.0.0.1 only; receive-only/verified/rejected logins, exact credential wire, filter preservation and Stop. No external server, RF or APRS data packets.")
    }
}
