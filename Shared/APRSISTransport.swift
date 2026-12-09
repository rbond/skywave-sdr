import Foundation
import Network

enum APRSISTransportEvent: Sendable {
    case ready
    case bytes(Data)
    case closed(String?)
}

/// Outbound APRS data is typed client-originated content. The session owns
/// verification and station authorization; this transport owns byte ordering.
@MainActor protocol APRSISTransport: AnyObject {
    var onEvent: ((APRSISTransportEvent) -> Void)? { get set }
    func start(host: String, port: UInt16)
    func login(configuration: APRSISConfiguration, version: String,
               completion: @escaping @MainActor @Sendable (String?) -> Void)
    func login(configuration: APRSISConfiguration, version: String, passcode: APRSISPasscode?,
               completion: @escaping @MainActor @Sendable (String?) -> Void)
    func updateSubscription(_ subscription: APRSISSubscription,
                            completion: @escaping @MainActor @Sendable (String?) -> Void)
    func send(_ packet: APRSISOutboundPacket, requestID: UUID, deadline: ContinuousClock.Instant?,
              completion: @escaping @MainActor @Sendable (Result<Void, APRSISTransmitError>) -> Void)
    func cancelSend(_ requestID: UUID)
    func cancel()
}

extension APRSISTransport {
    /// Existing receive-only fake transports remain source compatible, but
    /// cannot silently accept credentials or APRS data without implementation.
    func login(configuration: APRSISConfiguration, version: String, passcode: APRSISPasscode?,
               completion: @escaping @MainActor @Sendable (String?) -> Void) {
        guard configuration.accessMode == .receiveOnly else {
            completion("This APRS-IS transport does not support verified transmit login."); return
        }
        login(configuration: configuration, version: version, completion: completion)
    }
    func send(_ packet: APRSISOutboundPacket, requestID: UUID, deadline: ContinuousClock.Instant?,
              completion: @escaping @MainActor @Sendable (Result<Void, APRSISTransmitError>) -> Void) {
        completion(.failure(.unsupported))
    }
    func cancelSend(_ requestID: UUID) {}
}

@MainActor final class APRSISNativeTransport: APRSISTransport {
    private struct PendingWrite: Sendable {
        let id: UUID
        let packetID: UUID?
        let data: Data
        let deadline: ContinuousClock.Instant?
        var completion: (@MainActor @Sendable (Result<Void, APRSISTransmitError>) -> Void)?
    }
    static let maximumPendingWrites = 32
    var onEvent: ((APRSISTransportEvent) -> Void)?
    private var connection: NWConnection?
    private var generation = UUID()
    private var ready = false
    private var writes: [PendingWrite] = []
    private var activeWrite: UUID?
    private var packetWake: Task<Void, Never>?
    private var deadlineTasks: [UUID: Task<Void, Never>] = [:]
    private var lastPacketWriteAt: ContinuousClock.Instant?
    private let minimumPacketInterval: Duration
    private let deliverWriteCompletion: @MainActor @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void
    private let queue = DispatchQueue(label: "skywave.aprs-is.transport", qos: .utility)

    /// The completion-delivery seam lets localhost checks hold native callbacks
    /// without replacing the actual TCP bytes or production write pipeline.
    init(minimumPacketInterval: Duration = .seconds(1),
         deliverWriteCompletion: @escaping @MainActor @Sendable (@escaping @MainActor @Sendable () -> Void) -> Void = { $0() }) {
        self.minimumPacketInterval = max(.zero, minimumPacketInterval)
        self.deliverWriteCompletion = deliverWriteCompletion
    }

    func start(host: String, port: UInt16) {
        cancel()
        guard let endpointPort = NWEndpoint.Port(rawValue: port) else {
            onEvent?(.closed("The APRS-IS server port is invalid.")); return
        }
        let token = UUID(); generation = token
        let options = NWProtocolTCP.Options(); options.noDelay = true
        let connection = NWConnection(host: NWEndpoint.Host(host), port: endpointPort,
            using: NWParameters(tls: nil, tcp: options))
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: Task { @MainActor in self?.didBecomeReady(token: token) }
            case .waiting(let error), .failed(let error):
                let reason = error.localizedDescription
                Task { @MainActor in self?.finish(reason, token: token) }
            case .cancelled: Task { @MainActor in self?.finish(nil, token: token) }
            default: break
            }
        }
        connection.start(queue: queue)
    }

    func login(configuration: APRSISConfiguration, version: String,
               completion: @escaping @MainActor @Sendable (String?) -> Void) {
        login(configuration: configuration, version: version, passcode: nil, completion: completion)
    }
    func login(configuration: APRSISConfiguration, version: String, passcode: APRSISPasscode?,
               completion: @escaping @MainActor @Sendable (String?) -> Void) {
        do { writeControl(try configuration.loginLine(version: version, passcode: passcode), completion: completion) }
        catch { completion(error.localizedDescription) }
    }
    func updateSubscription(_ subscription: APRSISSubscription,
                            completion: @escaping @MainActor @Sendable (String?) -> Void) {
        do { writeControl(try subscription.controlLine(), completion: completion) }
        catch { completion(error.localizedDescription) }
    }
    func send(_ packet: APRSISOutboundPacket, requestID: UUID, deadline: ContinuousClock.Instant?,
              completion: @escaping @MainActor @Sendable (Result<Void, APRSISTransmitError>) -> Void) {
        enqueue(.init(id: UUID(), packetID: requestID, data: packet.bytes, deadline: deadline, completion: completion))
    }
    func cancelSend(_ requestID: UUID) {
        guard let index = writes.firstIndex(where: { $0.packetID == requestID }) else { return }
        deadlineTasks.removeValue(forKey: writes[index].id)?.cancel()
        if writes[index].id == activeWrite {
            // Already submitted bytes cannot be recalled. Keep the occupied
            // write slot until its native callback, but settle its waiter now.
            let completion = writes[index].completion; writes[index].completion = nil
            completion?(.failure(.submissionUncertain))
        } else {
            let write = writes.remove(at: index)
            write.completion?(.failure(.cancelledBeforeSubmission))
            writeNext()
        }
    }

    private func writeControl(_ text: String, completion: @escaping @MainActor @Sendable (String?) -> Void) {
        enqueue(.init(id: UUID(), packetID: nil, data: Data(text.utf8), deadline: nil, completion: { result in
            switch result {
            case .success: completion(nil)
            case .failure(let error): completion(error.localizedDescription)
            }
        }))
    }
    private func enqueue(_ write: PendingWrite) {
        guard ready, connection != nil else { write.completion?(.failure(.cancelledBeforeSubmission)); return }
        guard writes.count < Self.maximumPendingWrites else { write.completion?(.failure(.queueFull)); return }
        guard write.packetID == nil || !writes.contains(where: { $0.packetID == write.packetID }) else {
            write.completion?(.failure(.invalidPacket("The APRS-IS send request is already queued."))); return
        }
        if let deadline = write.deadline, ContinuousClock.now >= deadline {
            write.completion?(.failure(.expiredBeforeSubmission)); return
        }
        writes.append(write)
        if let deadline = write.deadline {
            let token = generation, id = write.id
            deadlineTasks[id] = Task { [weak self] in
                do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
                self?.expireWrite(id, token: token)
            }
        }
        writeNext()
    }
    private func expireWrite(_ id: UUID, token: UUID) {
        guard generation == token, let index = writes.firstIndex(where: { $0.id == id }) else { return }
        deadlineTasks.removeValue(forKey: id)?.cancel()
        if activeWrite == id {
            // Expiry cannot recall bytes already submitted to the socket. Keep
            // the occupied slot until its callback, so later writes stay serial.
            let completion = writes[index].completion; writes[index].completion = nil
            completion?(.failure(.submissionUncertain))
        } else {
            let write = writes.remove(at: index)
            write.completion?(.failure(.expiredBeforeSubmission))
            writeNext()
        }
    }
    private func writeNext() {
        guard ready, let connection, activeWrite == nil, let write = writes.first else { return }
        packetWake?.cancel(); packetWake = nil
        if let deadline = write.deadline, ContinuousClock.now >= deadline {
            deadlineTasks.removeValue(forKey: write.id)?.cancel()
            writes.removeFirst(); write.completion?(.failure(.expiredBeforeSubmission)); writeNext(); return
        }
        if write.packetID != nil, let lastPacketWriteAt {
            let eligible = lastPacketWriteAt.advanced(by: minimumPacketInterval)
            if ContinuousClock.now < eligible {
                let token = generation
                packetWake = Task { [weak self] in
                    do { try await Task.sleep(until: eligible, clock: .continuous) } catch { return }
                    guard let self, self.generation == token else { return }
                    self.writeNext()
                }
                return
            }
        }
        activeWrite = write.id
        if write.packetID != nil { lastPacketWriteAt = .now }
        let token = generation
        connection.send(content: write.data, completion: .contentProcessed { [weak self] error in
            let reason = error?.localizedDescription
            Task { @MainActor in
                guard let self else { return }
                self.deliverWriteCompletion { [weak self] in self?.didWrite(write.id, error: reason, token: token) }
            }
        })
    }
    private func didWrite(_ id: UUID, error: String?, token: UUID) {
        guard generation == token, activeWrite == id,
              let index = writes.firstIndex(where: { $0.id == id }) else { return }
        deadlineTasks.removeValue(forKey: id)?.cancel()
        let write = writes.remove(at: index); activeWrite = nil
        if let error {
            finish(error, token: token)
            write.completion?(.failure(.submissionUncertain))
        } else {
            write.completion?(.success(()))
            if generation == token { writeNext() }
        }
    }

    func cancel() {
        generation = UUID(); ready = false
        packetWake?.cancel(); packetWake = nil; lastPacketWriteAt = nil
        for task in deadlineTasks.values { task.cancel() }
        deadlineTasks.removeAll()
        let previous = connection; connection = nil
        let cancelled = writes, submitted = activeWrite
        writes.removeAll(); activeWrite = nil
        previous?.stateUpdateHandler = nil; previous?.cancel()
        // Settle every pending operation exactly once; late native callbacks
        // see the changed generation and cannot complete a newer operation.
        for write in cancelled {
            write.completion?(.failure(write.id == submitted ? .submissionUncertain : .cancelledBeforeSubmission))
        }
    }
    private func didBecomeReady(token: UUID) {
        guard generation == token, connection != nil, !ready else { return }
        ready = true; onEvent?(.ready); receive(token: token)
    }
    private func receive(token: UUID) {
        guard let connection, ready else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { [weak self] data, _, complete, error in
            let reason = error?.localizedDescription
            Task { @MainActor in
                guard let self, self.generation == token else { return }
                if let data, !data.isEmpty { self.onEvent?(.bytes(data)) }
                guard self.generation == token else { return }
                if complete || reason != nil { self.finish(reason, token: token) }
                else { self.receive(token: token) }
            }
        }
    }
    private func finish(_ reason: String?, token: UUID) {
        guard generation == token, connection != nil else { return }
        cancel(); onEvent?(.closed(reason))
    }
}
