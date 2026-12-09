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

@MainActor private final class SendState {
    var result: Result<Void, any Error>?
    var completedAt: ContinuousClock.Instant?
}
@MainActor private final class NativeResults {
    var values: [UUID: Result<Void, APRSISTransmitError>] = [:]
    var counts: [UUID: Int] = [:]
    func record(_ id: UUID, _ value: Result<Void, APRSISTransmitError>) {
        values[id] = value; counts[id, default: 0] += 1
    }
    func error(_ id: UUID) -> APRSISTransmitError? {
        if case .failure(let error) = values[id] { return error }; return nil
    }
}

@MainActor private final class CompletionGate {
    var hold = true
    var pending: [@MainActor @Sendable () -> Void] = []
    func deliver(_ completion: @escaping @MainActor @Sendable () -> Void) {
        if hold { pending.append(completion) } else { completion() }
    }
    func releaseFirst() { pending.removeFirst()() }
    func releaseAll() {
        let callbacks = pending; pending.removeAll()
        for completion in callbacks { completion() }
    }
}

@main @MainActor struct APRSISTransmitLoopbackChecks {
    static func main() async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        var checks = 0
        func check(_ value: Bool, _ message: String) { precondition(value, message); checks += 1 }
        func wait(_ label: String, until predicate: () -> Bool) async throws {
            while !predicate() {
                precondition(ContinuousClock.now < deadline, "Ten-second native transmit timeout: " + label)
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        let server = try LoopbackServer(), native = APRSISNativeTransport()
        let session = APRSISSession(transportFactory: { native }, automaticMonitoring: false, minimumPacketInterval: .zero)
        defer { session.stop(); server.stop() }
        try await wait("listener ready") { server.ready || server.failure != nil }
        guard server.failure == nil, let port = server.listener.port else {
            throw NSError(domain: "APRSISTransmitLoopback", code: 1, userInfo: [NSLocalizedDescriptionKey: "Loopback listener unavailable"])
        }
        let configuration = APRSISConfiguration(callsign: "N0QA-IS", host: "127.0.0.1", port: port.rawValue,
            subscription: .init(callsigns: ["N0PEER"]), accessMode: .transmit)
        try session.start(configuration: configuration, version: "transmit-loopback", passcode: APRSISPasscode("12345"))
        try await wait("TCP awaiting banner") { server.peerReady && session.phase == .awaitingBanner }
        check(server.wire.isEmpty, "Native connection sends no packet or credential before server identification")
        server.send("# aprsc native-transmit-QA\r\n")
        try await wait("login captured") { server.lines.count == 1 }
        let login = "user N0QA-IS pass 12345 vers SkywaveSDR transmit-loopback filter b/N0PEER/N0QA/N0QA-*\r\n"
        check(server.lines[0] == Data(login.utf8) && !session.transmitReady, "Native credentialed login has exact CRLF and grants no readiness by itself")
        server.send("# logresp N0QA-IS verified, server TX-LOOPBACK\r\n")
        try await wait("verified native session") { session.transmitReady }
        let context = try session.transmitContext()
        let beacon = try APRSISOutboundPacket.beacon(from: "N0QA-IS", latitude: 33.75, longitude: -84.4, symbol: "A&", comment: "Local fixture")
        let message = try APRSISOutboundPacket.message(from: "N0QA-IS", to: "N0PEER-IS", text: "Local fixture", identifier: "Q1")
        let ack = try APRSISOutboundPacket.acknowledgement(from: "N0QA-IS", to: "N0PEER-IS", identifier: "Q2")
        let beforeData = ContinuousClock.now
        try await session.send(beacon, context: context)
        let messageState = SendState()
        let messageTask = Task { @MainActor in
            do { try await session.send(message, context: context); messageState.result = .success(()) }
            catch { messageState.result = .failure(error) }
            messageState.completedAt = .now
        }
        await Task.yield()
        try session.updateSubscription(.init(callsigns: ["N0NEXT"]))
        let ackState = SendState()
        let ackTask = Task { @MainActor in
            do { try await session.send(ack, context: context); ackState.result = .success(()) }
            catch { ackState.result = .failure(error) }
        }
        try await wait("message and ACK native completion") { messageState.result != nil && ackState.result != nil }
        await messageTask.value; await ackTask.value
        if case .failure(let error) = messageState.result { throw error }
        if case .failure(let error) = ackState.result { throw error }
        check(beforeData.duration(to: messageState.completedAt!) >= .milliseconds(950), "Native global pacing separates actual packet submission even when session test pacing is disabled")
        try await wait("all native lines captured") { server.lines.count == 5 }
        let filter = "#filter b/N0NEXT/N0QA/N0QA-*\r\n"
        check(server.lines == [login, beacon.line, message.line, filter, ack.line].map { Data($0.utf8) },
            "Native wire serializes login, typed beacon/message, pending filter and ACK without byte interleaving")
        check(server.wire == Data((login + beacon.line + message.line + filter + ack.line).utf8), "Actual TCP capture contains only the intended bounded lines")
        check(APRSPacket(tnc2: beacon.tnc2)?.symbol == "A&" && message.tnc2.contains("TCPIP*") && !message.tnc2.contains("WIDE"),
            "Native typed content retains full symbol and Internet route")

        let expiring = SendState()
        let expiryTask = Task { @MainActor in
            do { try await session.send(beacon, context: context, deadline: .now.advanced(by: .milliseconds(20))); expiring.result = .success(()) }
            catch { expiring.result = .failure(error) }
        }
        try await wait("native paced deadline expiry") { expiring.result != nil }
        await expiryTask.value
        if case .failure(let error) = expiring.result {
            check(error as? APRSISTransmitError == .expiredBeforeSubmission, "A deadline expiring in the native paced queue settles before submission")
        } else { preconditionFailure("Expired native request unexpectedly succeeded") }
        check(server.lines.count == 5, "Expired native request writes no bytes")
        try await session.send(message, context: context)
        try await wait("queue fixture fresh packet") { server.lines.count == 6 }
        let results = NativeResults(), cancelledID = UUID()
        native.send(beacon, requestID: cancelledID, deadline: nil) { results.record(cancelledID, $0) }
        native.cancelSend(cancelledID)
        check(results.error(cancelledID) == .cancelledBeforeSubmission && results.counts[cancelledID] == 1,
            "Native queue cancellation settles once before the paced packet is submitted")
        let ids = (0...APRSISNativeTransport.maximumPendingWrites).map { _ in UUID() }
        for id in ids { native.send(beacon, requestID: id, deadline: nil) { results.record(id, $0) } }
        check(ids.filter { results.error($0) == .queueFull }.count == 1, "Native serial write queue rejects exactly one overflow")
        for id in ids { native.cancelSend(id) }
        check(ids.filter { results.error($0) == .cancelledBeforeSubmission }.count == APRSISNativeTransport.maximumPendingWrites,
            "Cancelling a full native queue settles every unsubmitted request")
        check(ids.allSatisfy { results.counts[$0] == 1 }, "Each native queue result settles exactly once")
        try await Task.sleep(for: .milliseconds(30))
        check(server.lines.count == 6 && session.transmitReady, "Queued cancellation does not publish packets or disconnect reception")

        // Make the next write immediately eligible. Calling cancelSend before
        // yielding guarantees its contentProcessed callback has not run yet.
        try await Task.sleep(for: .seconds(1))
        let activeID = UUID(), queuedID = UUID()
        native.send(beacon, requestID: activeID, deadline: nil) { results.record(activeID, $0) }
        native.send(message, requestID: queuedID, deadline: nil) { results.record(queuedID, $0) }
        native.cancelSend(activeID); native.cancel()
        check(results.error(activeID) == .submissionUncertain && results.error(queuedID) == .cancelledBeforeSubmission,
            "Native cancellation distinguishes a started write from queued data")
        session.stop()
        try await Task.sleep(for: .milliseconds(100))
        check(results.counts[activeID] == 1 && results.counts[queuedID] == 1 && !session.transmitReady,
            "Late native contentProcessed callbacks cannot settle twice or restore readiness")
        check(server.sendErrors.isEmpty && server.failure == nil, "Localhost exchange has no server-side socket error")

        // Hold delivery of actual Network.framework contentProcessed callbacks.
        // Bytes still traverse a real localhost socket; only callback timing is
        // controlled so a blocked control/data slot is deterministic.
        let backlogServer = try LoopbackServer(), gate = CompletionGate()
        let backlogNative = APRSISNativeTransport(minimumPacketInterval: .zero, deliverWriteCompletion: { gate.deliver($0) })
        let backlogSession = APRSISSession(transportFactory: { backlogNative }, automaticMonitoring: false, minimumPacketInterval: .zero)
        defer { backlogSession.stop(); backlogServer.stop() }
        try await wait("backlog listener ready") { backlogServer.ready || backlogServer.failure != nil }
        guard backlogServer.failure == nil, let backlogPort = backlogServer.listener.port else {
            throw NSError(domain: "APRSISTransmitLoopback", code: 2, userInfo: [NSLocalizedDescriptionKey: "Backlog listener unavailable"])
        }
        var backlogConfiguration = configuration; backlogConfiguration.port = backlogPort.rawValue
        try backlogSession.start(configuration: backlogConfiguration, version: "backlog-QA", passcode: APRSISPasscode("12345"))
        try await wait("backlog native client ready") { backlogServer.peerReady && backlogSession.phase == .awaitingBanner }
        backlogServer.send("# aprsc backlog-QA\r\n")
        try await wait("held actual login completion") { backlogServer.lines.count == 1 && gate.pending.count == 1 }
        backlogServer.send("# logresp N0QA-IS verified, server BACKLOG-QA\r\n")
        try await wait("backlog verified response") { backlogSession.transmitReady }
        let backlogResults = NativeResults(), blockedID = UUID()
        backlogNative.send(beacon, requestID: blockedID, deadline: .now.advanced(by: .milliseconds(100))) { backlogResults.record(blockedID, $0) }
        try await wait("queued expiry behind held login callback") { backlogResults.values[blockedID] != nil }
        check(backlogResults.error(blockedID) == .expiredBeforeSubmission && gate.pending.count == 1 && backlogServer.lines.count == 1,
            "Native deadline independently settles queued data behind a stalled control callback without writing it")
        gate.releaseFirst()
        let activeExpiryID = UUID()
        backlogNative.send(beacon, requestID: activeExpiryID, deadline: .now.advanced(by: .milliseconds(100))) { backlogResults.record(activeExpiryID, $0) }
        try await wait("held actual packet callback") { backlogServer.lines.count == 2 && gate.pending.count == 1 }
        try await wait("active deadline settlement") { backlogResults.values[activeExpiryID] != nil }
        check(backlogResults.error(activeExpiryID) == .submissionUncertain && backlogResults.counts[activeExpiryID] == 1,
            "A deadline on a started native write settles uncertainty while its callback remains held")
        let followingID = UUID()
        backlogNative.send(ack, requestID: followingID, deadline: .now.advanced(by: .seconds(1))) { backlogResults.record(followingID, $0) }
        try await Task.sleep(for: .milliseconds(30))
        check(backlogServer.lines.count == 2 && gate.pending.count == 1 && backlogResults.values[followingID] == nil,
            "An expired active request keeps its occupied serial slot until its actual callback")
        gate.releaseFirst()
        try await wait("following packet after held slot releases") { backlogServer.lines.count == 3 && gate.pending.count == 1 }
        gate.releaseFirst()
        check(backlogResults.counts[activeExpiryID] == 1 && backlogResults.counts[followingID] == 1 && backlogResults.error(followingID) == nil,
            "A late callback releases the slot without completing the expired operation twice")

        let awaited = SendState(), backlogContext = try backlogSession.transmitContext()
        let awaitedTask = Task { @MainActor in
            do {
                try await backlogSession.send(beacon, context: backlogContext, deadline: .now.advanced(by: .milliseconds(100)))
                awaited.result = .success(())
            } catch { awaited.result = .failure(error) }
        }
        try await wait("awaited packet callback is held") { backlogServer.lines.count == 4 && gate.pending.count == 1 }
        try await wait("awaited active expiry cannot hang") { awaited.result != nil }
        await awaitedTask.value
        if case .failure(let error) = awaited.result {
            check(error as? APRSISTransmitError == .submissionUncertain && !backlogSession.transmitReady,
                "Native active deadline settles the session await and revokes an uncertain write connection")
        } else { preconditionFailure("Expired active session write unexpectedly succeeded") }
        gate.releaseAll()
        check(backlogSession.phase == .reconnecting && !backlogSession.transmitReady && backlogServer.lines.count == 4,
            "Late held callbacks after deadline cannot replay packets or restore verification")
        backlogSession.stop()
        print("PASS: \(checks) native APRS-IS transmit loopback assertions; exact login/filter/beacon/message/ACK TCP bytes, actual packet pacing, deadline refusal, bounded queue, cancellation classification and exactly-once completion. 127.0.0.1 only; no public APRS server or RF.")
    }
}
