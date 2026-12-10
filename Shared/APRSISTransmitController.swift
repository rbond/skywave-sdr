import Combine
import Foundation

/// Internet outbox entries deliberately have no AX.25/KISS transmit route.
struct APRSISOutgoingMessage: Identifiable, Codable, Sendable {
    enum Delivery: String, Codable, Sendable {
        case pending, awaitingAcknowledgement, acknowledged, rejected, timedOut, cancelled, failed
        var isPending: Bool { self == .pending || self == .awaitingAcknowledgement }
        var label: String {
            switch self {
            case .pending: "Submitting to APRS-IS"
            case .awaitingAcknowledgement: "Awaiting acknowledgement"
            case .acknowledged: "Acknowledged by recipient"
            case .rejected: "Rejected by recipient"
            case .timedOut: "No acknowledgement"
            case .cancelled: "Further retries cancelled"
            case .failed: "Send failed"
            }
        }
    }
    let id: UUID
    let from: String
    let to: String
    let text: String
    let identifier: String
    let createdAt: Date
    var updatedAt: Date
    var attempts: Int
    var delivery: Delivery
    var detail: String?
    var routeSummary: String { "APRS-IS · \(from)" }
}

@MainActor private final class APRSISUnavailablePositionTracking: APRSDevicePositionTracking {
    func start(_ update: @escaping @MainActor (Result<APRSPositionFix, Error>) -> Void) {
        update(.failure(APRSOperationError.invalid("Device location is unavailable for this sender.")))
    }
    func stop() {}
}

private struct APRSISOutboxArchive: Codable {
    let version: Int
    let records: [APRSISOutgoingMessage]
}

/// One Internet sender beside, rather than inside, a radio's message inbox.
/// Reviews and pending writes belong to one verified socket generation. Only
/// outgoing history persists; a new process never restarts a queued attempt.
@MainActor final class APRSISTransmitController: ObservableObject {
    struct BeaconReview: Identifiable, Equatable, Sendable {
        let id: UUID
        let packet: APRSISOutboundPacket
        let position: APRSPositionFix
        let symbol: String
        let comment: String
        let context: APRSISSendContext
        let createdAt: Date
        let expiresAt: Date
        let deadline: ContinuousClock.Instant
    }
    struct MessageReview: Identifiable, Equatable, Sendable {
        let id: UUID
        let packet: APRSISOutboundPacket
        let context: APRSISSendContext
        let to: String
        let text: String
        let identifier: String
        let createdAt: Date
        let expiresAt: Date
        let deadline: ContinuousClock.Instant
    }

    static let maximumRecords = 500
    static let maximumPending = 5
    static let maximumArchiveBytes = 2_000_000
    @Published private(set) var records: [APRSISOutgoingMessage] = []
    @Published private(set) var storageError: String?
    @Published private(set) var historyNeedsReset = false
    @Published private(set) var status: String?
    @Published private(set) var acknowledgementStatus: String?
    @Published private(set) var beaconSending = false
    @Published private(set) var lastBeaconSubmittedAt: Date?
    @Published private(set) var submittedBeaconCount = 0
    @Published private(set) var submittedBeacons: [APRSSubmittedBeacon] = []
    @Published private(set) var submittedBeaconStorageError: String?
    @Published var automaticAcknowledgements = false {
        didSet {
            if automaticAcknowledgements && !ready {
                automaticAcknowledgements = false
            }
            if !automaticAcknowledgements {
                for task in acknowledgements.values { task.cancel() }
                acknowledgements.removeAll()
            }
        }
    }

    private let session: APRSISSession
    private let preferences: UserDefaults
    private let namespace: String
    private let automaticPositionProvider: @MainActor () -> any APRSDevicePositionTracking
    private let automaticTimers: Bool
    private var automaticStorage: APRSISAutomaticBeaconing?
    let beaconHistory: APRSISBeaconHistoryStore
    let conversations: APRSISConversationStore
    var conversationCallsign: String? { session.configuration?.callsign }
    var beaconDraftPreferences: UserDefaults { preferences }

    var automatic: APRSISAutomaticBeaconing {
        if let automaticStorage { return automaticStorage }
        let engine = APRSISAutomaticBeaconing(preferences: preferences, namespace: namespace,
            context: { [weak self] in
                guard let self, self.allowed() else { throw APRSISTransmitError.notAuthorized }
                return try self.session.transmitContext()
            }, problem: { [weak self] in
                guard let self else { return "This APRS-IS sender is unavailable." }
                return self.commonBeaconProblem
            }, send: { [weak self] packet, position, context, deadline in
                guard let self, self.automaticStorage?.armed == true else { throw APRSISTransmitError.notAuthorized }
                try await self.performBeaconSubmission(packet: packet, position: position,
                    context: context, deadline: deadline, origin: .automatic)
            }, providerFactory: automaticPositionProvider,
            now: { [weak self] in self?.now() ?? Date() },
            clock: { [weak self] in self?.clock() ?? ContinuousClock.now }, timers: automaticTimers)
        engine.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &observers)
        automaticStorage = engine
        return engine
    }
    let beaconDraftPreferencePrefix: String
    private let preferenceKey: String
    private let submittedBeaconKey: String
    private let allowed: @MainActor () -> Bool
    private let now: () -> Date
    private let clock: () -> ContinuousClock.Instant
    private let sleep: @Sendable (Duration) async throws -> Void
    private let retryDelays: [Duration]
    private var observers: Set<AnyCancellable> = []
    private var beaconReview: BeaconReview?
    private var messageReview: MessageReview?
    private var beaconTask: Task<Void, Error>?
    private var beaconOperation: UUID?
    private var lastBeaconAttempt: ContinuousClock.Instant?
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var deadlines: [UUID: Task<Void, Never>] = [:]
    private var contexts: [UUID: APRSISSendContext] = [:]
    private var acknowledgements: [String: Task<Void, Never>] = [:]
    private var lastAcknowledged: [String: ContinuousClock.Instant] = [:]
    // Two-character IDs fit the existing APRS reply-ACK extension alongside
    // the peer's ID. Retaining at most 500 records leaves free IDs in this pool.
    private var nextIdentifier = UInt32.random(in: 0..<1_296)

    init(session: APRSISSession, preferences: UserDefaults, namespace: String,
         automaticPositionProvider: (@MainActor () -> any APRSDevicePositionTracking)? = nil,
         automaticTimers: Bool = true,
         allowed: @escaping @MainActor () -> Bool,
         now: @escaping () -> Date = Date.init,
         clock: @escaping () -> ContinuousClock.Instant = { .now },
         retryDelays: [Duration] = [.seconds(30), .seconds(60), .seconds(120), .seconds(120)],
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.session = session; self.preferences = preferences; self.namespace = namespace
        self.automaticPositionProvider = automaticPositionProvider ?? { APRSISUnavailablePositionTracking() }
        self.automaticTimers = automaticTimers
        beaconHistory = APRSISBeaconHistoryStore(preferences: preferences, namespace: namespace, now: now)
        conversations = APRSISConversationStore(preferences: preferences, key: namespace + ".conversationRead.v1")
        preferenceKey = namespace + ".internetOutbox.v1"
        beaconDraftPreferencePrefix = namespace + ".beaconDraft."
        submittedBeaconKey = namespace + ".submittedBeacons.v1"
        self.allowed = allowed; self.now = now; self.clock = clock; self.sleep = sleep
        self.retryDelays = retryDelays.isEmpty ? [.seconds(30)] : Array(retryDelays.prefix(4))
        restoreHistory()
        restoreSubmittedBeacons()
        beaconHistory.migrateLegacy(submittedBeacons)
        beaconHistory.onClear = { [weak self] in
            guard let self else { return }
            self.submittedBeacons = []
            self.preferences.removeObject(forKey: self.submittedBeaconKey)
            self.lastBeaconSubmittedAt = nil
        }
        beaconHistory.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &observers)
        conversations.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &observers)
        session.$phase.sink { [weak self] phase in
            guard let self else { return }
            if phase != .connected { self.cancelAll(reason: "The APRS-IS connection ended; pending transmissions were cancelled.") }
            self.objectWillChange.send()
        }.store(in: &observers)
        session.$authenticationStatus.sink { [weak self] authentication in
            guard let self else { return }
            if authentication != .transmitReady { self.cancelAll(reason: "APRS-IS transmit access ended; pending transmissions were cancelled.") }
            self.objectWillChange.send()
        }.store(in: &observers)
    }

    deinit {
        beaconTask?.cancel()
        for task in tasks.values { task.cancel() }
        for task in deadlines.values { task.cancel() }
        for task in acknowledgements.values { task.cancel() }
    }

    var ready: Bool { allowed() && session.transmitReady }
    var stationSummary: String { "Send via APRS-IS · \(session.configuration?.callsign ?? "station not connected")" }
    var transmitProblem: String? {
        guard allowed() else { return "Open Skywave in the foreground before transmitting to APRS-IS." }
        if session.authenticationStatus == .passcodeRejected { return "The server rejected the passcode. Disconnect and update station settings." }
        if session.authenticationStatus == .verifying { return "Wait for the APRS-IS server to verify this station’s passcode." }
        guard session.connected else { return "Connect APRS-IS with transmit access before sending." }
        guard session.transmitReady else { return "This APRS-IS connection is Receive Only. Disconnect and enable transmit access in station settings." }
        return nil
    }
    var beaconProblem: String? {
        if automaticStorage?.armed == true { return "Stop the automatic beacon session before reviewing a separate beacon." }
        return commonBeaconProblem
    }
    private var commonBeaconProblem: String? {
        if let transmitProblem { return transmitProblem }
        if beaconSending { return "A beacon is already being submitted." }
        if let lastBeaconAttempt, clock() < lastBeaconAttempt.advanced(by: .seconds(30)) {
            return "Wait 30 seconds between APRS-IS beacon attempts."
        }
        return nil
    }
    var hasPending: Bool { records.contains { $0.delivery.isPending } }

    func prepareBeacon(position: APRSPositionFix, symbol: String, comment: String) throws -> BeaconReview {
        beaconReview = nil
        if let beaconProblem { throw APRSOperationError.invalid(beaconProblem) }
        let date = try validDate()
        if let problem = position.problem(at: date) { throw APRSOperationError.invalid(problem) }
        let context = try session.transmitContext()
        let packet = try APRSISOutboundPacket.beacon(from: context.callsign,
            latitude: position.latitude, longitude: position.longitude, symbol: symbol,
            comment: comment, messagingCapable: true)
        let remaining: TimeInterval
        if position.source == .manual { remaining = 30 }
        else {
            remaining = min(30, 120 - max(0, max(date.timeIntervalSince(position.timestamp), date.timeIntervalSince(position.receivedAt))))
        }
        guard remaining > 0 else { throw APRSOperationError.invalid("Wait for a fresh position before reviewing a beacon.") }
        let review = BeaconReview(id: UUID(), packet: packet, position: position, symbol: symbol, comment: comment, context: context,
            createdAt: date, expiresAt: date.addingTimeInterval(remaining), deadline: clock().advanced(by: .seconds(remaining)))
        beaconReview = review
        return review
    }

    func reviewProblem(_ review: BeaconReview) -> String? {
        guard beaconReview == review else { return "This beacon review was cancelled or already used. Review again." }
        if automaticStorage?.armed == true { return "Stop the automatic beacon session before sending a separate beacon." }
        if let transmitProblem { return transmitProblem }
        guard (try? session.transmitContext()) == review.context else { return "The APRS-IS station or connection changed. Review again." }
        if let problem = expiryProblem(createdAt: review.createdAt, expiresAt: review.expiresAt, deadline: review.deadline) { return problem }
        return review.position.problem(at: now())
    }

    func submitBeacon(_ review: BeaconReview) async throws {
        if let problem = reviewProblem(review) { throw APRSOperationError.invalid(problem) }
        if let beaconProblem { throw APRSOperationError.invalid(beaconProblem) }
        guard let frozen = beaconReview else { throw APRSOperationError.invalid("Review the beacon again.") }
        beaconReview = nil
        try await performBeaconSubmission(packet: frozen.packet, position: frozen.position,
            context: frozen.context, deadline: frozen.deadline, origin: .manual)
    }

    /// Manual and explicitly armed automatic beacons use the same bounded Internet writer.
    private func performBeaconSubmission(packet: APRSISOutboundPacket, position: APRSPositionFix,
        context: APRSISSendContext, deadline: ContinuousClock.Instant, origin: APRSISBeaconRecord.Origin) async throws {
        if let problem = commonBeaconProblem { throw APRSOperationError.invalid(problem) }
        guard (try? session.transmitContext()) == context, packet.source == context.callsign else {
            throw APRSISTransmitError.staleConnection
        }
        if let problem = position.problem(at: now(), maximumAge: origin == .automatic ? 30 : 120,
            movement: origin == .automatic && position.source != .manual) { throw APRSOperationError.invalid(problem) }
        guard clock() < deadline else { throw APRSISTransmitError.expiredBeforeSubmission }
        let historyID = try beaconHistory.begin(packet: packet, origin: origin, positionSource: position.source)
        let operation = UUID(); beaconOperation = operation
        beaconSending = true; lastBeaconAttempt = clock()
        let session = session
        let submission = Task { try await session.send(packet, context: context, deadline: deadline) }
        beaconTask = submission
        defer {
            if beaconOperation == operation { beaconTask = nil; beaconOperation = nil; beaconSending = false }
        }
        do {
            try await withTaskCancellationHandler {
                try await submission.value
            } onCancel: { submission.cancel() }
            guard !Task.isCancelled, ready, (try? session.transmitContext()) == context else {
                throw APRSISTransmitError.submissionUncertain
            }
            let submittedAt = now()
            beaconHistory.finish(historyID, status: .submitted)
            lastBeaconSubmittedAt = submittedAt; submittedBeaconCount += 1
            if let encoded = APRSPacket(tnc2: packet.tnc2, time: submittedAt),
               let position = encoded.position, let symbol = encoded.symbol {
                let record = APRSSubmittedBeacon(source: context.callsign, position: position,
                    symbol: symbol, submittedAt: submittedAt)
                if record.valid {
                    submittedBeacons.removeAll { $0.source == record.source }
                    submittedBeacons.insert(record, at: 0)
                    submittedBeacons = Array(submittedBeacons.prefix(32))
                    persistSubmittedBeacons()
                }
            }
            status = "Beacon submitted to APRS-IS. Publication by other services is not confirmed."
        } catch {
            beaconHistory.fail(historyID, error: error)
            if beaconOperation == operation { status = "Beacon submission failed: \(error.localizedDescription)" }
            throw error
        }
    }

    /// A different station identity never inherits another station's local marker.
    func submittedBeacon(for callsign: String?) -> APRSSubmittedBeacon? {
        guard let callsign = callsign?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() else { return nil }
        return submittedBeacons.first { $0.source == callsign }
    }

    private func restoreSubmittedBeacons() {
        guard let data = preferences.data(forKey: submittedBeaconKey) else { return }
        guard data.count <= 32_768,
              let records = try? JSONDecoder().decode([APRSSubmittedBeacon].self, from: data),
              records.count <= 32, records.allSatisfy(\.valid),
              Set(records.map(\.source)).count == records.count else {
            submittedBeaconStorageError = "Saved submitted beacon positions could not be read. No received history was changed."
            return
        }
        submittedBeacons = records.sorted { $0.submittedAt > $1.submittedAt }
    }

    private func persistSubmittedBeacons() {
        do {
            let data = try JSONEncoder().encode(submittedBeacons)
            guard data.count <= 32_768 else { throw APRSOperationError.invalid("Submitted beacon history exceeded its storage bound.") }
            preferences.set(data, forKey: submittedBeaconKey)
            submittedBeaconStorageError = nil
        } catch { submittedBeaconStorageError = "Submitted beacon positions could not be saved: \(error.localizedDescription)" }
    }

    func prepareMessage(to: String, text: String) throws -> MessageReview {
        messageReview = nil
        guard !historyNeedsReset else { throw APRSOperationError.invalid(storageError ?? "Reset the unreadable saved APRS-IS outbox before sending messages.") }
        if let transmitProblem { throw APRSOperationError.invalid(transmitProblem) }
        guard records.filter({ $0.delivery.isPending }).count < Self.maximumPending else {
            throw APRSOperationError.invalid("Wait for or cancel a pending message; at most five APRS-IS messages may await acknowledgement.")
        }
        let context = try session.transmitContext()
        let recipient = try APRSISCallsign.normalized(to)
        guard recipient != context.callsign,
              !["ALL", "CQ", "QST", "BEACON", "ID"].contains(recipient), !recipient.hasPrefix("BLN"),
              !text.hasPrefix("?") else {
            throw APRSOperationError.invalid("Choose another station for a personal APRS-IS message. Group messages and queries are not supported.")
        }
        let identifier = allocateIdentifier(from: context.callsign, to: recipient)
        let packet = try APRSISOutboundPacket.message(from: context.callsign, to: recipient, text: text, identifier: identifier)
        let date = try validDate()
        let review = MessageReview(id: UUID(), packet: packet, context: context, to: recipient, text: text,
            identifier: identifier, createdAt: date, expiresAt: date.addingTimeInterval(30), deadline: clock().advanced(by: .seconds(30)))
        messageReview = review
        return review
    }

    func reviewProblem(_ review: MessageReview) -> String? {
        guard messageReview == review else { return "This message review was cancelled or already used. Review again." }
        if let transmitProblem { return transmitProblem }
        guard (try? session.transmitContext()) == review.context else { return "The APRS-IS station or connection changed. Review again." }
        return expiryProblem(createdAt: review.createdAt, expiresAt: review.expiresAt, deadline: review.deadline)
    }

    @discardableResult func confirmSend(_ review: MessageReview) throws -> UUID {
        guard !historyNeedsReset else { throw APRSOperationError.invalid(storageError ?? "Reset the unreadable saved APRS-IS outbox before sending messages.") }
        if let problem = reviewProblem(review) { throw APRSOperationError.invalid(problem) }
        guard let frozen = messageReview else { throw APRSOperationError.invalid("Review the message again.") }
        messageReview = nil
        guard records.filter({ $0.delivery.isPending }).count < Self.maximumPending else {
            throw APRSOperationError.invalid("At most five APRS-IS messages may await acknowledgement.")
        }
        let id = UUID(), date = try validDate()
        records.insert(.init(id: id, from: frozen.context.callsign, to: frozen.to, text: frozen.text,
            identifier: frozen.identifier, createdAt: date, updatedAt: date, attempts: 0, delivery: .pending,
            detail: "Reviewed for APRS-IS. Waiting for the first submission."), at: 0)
        contexts[id] = frozen.context
        persistHistory()
        let delays = retryDelays, total = delays.reduce(Duration.zero, +), deadline = clock().advanced(by: delays.reduce(Duration.zero, +))
        let sleep = sleep
        tasks[id] = Task { [weak self] in
            defer { self?.tasks[id] = nil }
            for delay in delays {
                guard !Task.isCancelled, let self, self.isPending(id) else { return }
                guard self.ready, (try? self.session.transmitContext()) == frozen.context else {
                    self.cancelMessage(id: id); return
                }
                guard self.clock() < deadline else { self.finishTimeout(id); return }
                self.update(id) { $0.attempts += 1 }
                do {
                    try await self.session.send(frozen.packet, context: frozen.context, deadline: deadline)
                    guard !Task.isCancelled, self.isPending(id) else { return }
                    self.update(id) {
                        $0.delivery = .awaitingAcknowledgement
                        $0.detail = "Submitted to APRS-IS; delivery awaits the recipient’s acknowledgement."
                    }
                    try await sleep(delay)
                } catch {
                    guard !Task.isCancelled, self.isPending(id) else { return }
                    self.update(id) { $0.delivery = .failed; $0.detail = "APRS-IS submission failed: \(error.localizedDescription)" }
                    self.deadlines.removeValue(forKey: id)?.cancel()
                    return
                }
            }
            self?.finishTimeout(id)
        }
        deadlines[id] = Task { [weak self] in
            do { try await sleep(total) } catch { return }
            guard !Task.isCancelled, let self, self.isPending(id) else { return }
            self.tasks.removeValue(forKey: id)?.cancel()
            self.finishTimeout(id)
        }
        status = "Message queued for APRS-IS. Delivery requires a recipient acknowledgement."
        return id
    }

    func cancelMessage(id: UUID) {
        tasks.removeValue(forKey: id)?.cancel()
        deadlines.removeValue(forKey: id)?.cancel()
        if isPending(id) {
            update(id) {
                $0.delivery = .cancelled
                $0.detail = "Further retries cancelled. Already-submitted packets cannot be recalled."
            }
        }
    }

    func cancelReviews() { beaconReview = nil; messageReview = nil }

    func cancelReview(_ review: BeaconReview) {
        if beaconReview?.id == review.id { beaconReview = nil }
    }
    func cancelReview(_ review: MessageReview) {
        if messageReview?.id == review.id { messageReview = nil }
    }

    /// Explicit recovery never touches received messages or any radio history.
    /// Merely opening a damaged archive must not overwrite the original bytes.
    func resetOutgoingHistory() throws {
        guard !hasPending else { throw APRSOperationError.invalid("Cancel or finish pending APRS-IS messages before resetting outgoing history.") }
        messageReview = nil; contexts.removeAll(); records.removeAll()
        historyNeedsReset = false; storageError = nil
        persistHistory()
    }

    func cancelAll(reason: String = "APRS-IS transmission stopped. Further retries were cancelled.") {
        let hadWork = hasPending || beaconReview != nil || messageReview != nil || beaconSending || automaticAcknowledgements || !acknowledgements.isEmpty || automaticStorage?.armed == true
        automaticStorage?.stop(reason)
        cancelReviews()
        beaconTask?.cancel(); beaconTask = nil; beaconOperation = nil; beaconSending = false
        lastBeaconAttempt = nil
        automaticAcknowledgements = false
        for task in acknowledgements.values { task.cancel() }
        acknowledgements.removeAll(); lastAcknowledged.removeAll()
        for task in tasks.values { task.cancel() }
        for task in deadlines.values { task.cancel() }
        tasks.removeAll(); deadlines.removeAll(); contexts.removeAll()
        var changed = false
        for index in records.indices where records[index].delivery.isPending {
            records[index].delivery = .cancelled; records[index].updatedAt = now()
            records[index].detail = "\(reason) Already-submitted packets cannot be recalled."
            changed = true
        }
        if changed { persistHistory() }
        if hadWork { status = reason }
    }

    /// Services call this only for newly received packets from their active
    /// Internet session. Header text alone cannot authorize an ACK or delivery.
    func receive(_ packet: APRSPacket) {
        guard ready, packet.receivedVia?.kind == .aprsIS,
              (-3...120).contains(now().timeIntervalSince(packet.time)),
              let context = try? session.transmitContext(), let message = APRSMessage.parse(packet),
              let from = try? APRSISCallsign.normalized(message.source),
              let to = try? APRSISCallsign.normalized(message.addressee), to == context.callsign,
              from != context.callsign else { return }
        if message.kind == .acknowledgement || message.kind == .rejection, let identifier = message.identifier {
            finish(identifier: APRSMessage.parts(identifier).number, from: from, to: to,
                delivery: message.kind == .acknowledgement ? .acknowledged : .rejected, context: context)
            return
        }
        if message.kind == .text, let reply = message.replyAcknowledgement {
            finish(identifier: reply, from: from, to: to, delivery: .acknowledged, context: context)
        }
        guard automaticAcknowledgements, message.kind == .text, !message.text.hasPrefix("?"),
              let identifier = message.identifier else { return }
        let number = APRSMessage.parts(identifier).number
        guard let acknowledgement = try? APRSISOutboundPacket.acknowledgement(from: to, to: from, identifier: number) else { return }
        let key = from + "|" + to + "|" + number, instant = clock()
        lastAcknowledged = lastAcknowledged.filter { instant < $0.value.advanced(by: .seconds(30)) }
        guard lastAcknowledged[key] == nil, acknowledgements[key] == nil, acknowledgements.count < 16 else { return }
        if lastAcknowledged.count >= 256, let oldest = lastAcknowledged.min(by: { $0.value < $1.value }) { lastAcknowledged[oldest.key] = nil }
        lastAcknowledged[key] = instant
        acknowledgements[key] = Task { [weak self] in
            defer { self?.acknowledgements[key] = nil }
            guard let self, !Task.isCancelled, self.automaticAcknowledgements, self.ready,
                  (try? self.session.transmitContext()) == context else { return }
            do {
                try await self.session.send(acknowledgement, context: context, deadline: instant.advanced(by: .seconds(30)))
                guard !Task.isCancelled else { return }
                self.acknowledgementStatus = "Acknowledgement submitted to APRS-IS."
            } catch {
                guard !Task.isCancelled else { return }
                self.acknowledgementStatus = "APRS-IS acknowledgement failed: \(error.localizedDescription)"
            }
        }
    }

    private func finish(identifier: String, from: String, to: String, delivery: APRSISOutgoingMessage.Delivery, context: APRSISSendContext) {
        guard let record = records.first(where: {
            $0.from == to && $0.to == from && $0.identifier == identifier && $0.attempts > 0
                && $0.delivery != .acknowledged && $0.delivery != .rejected && contexts[$0.id] == context
        }) else { return }
        tasks.removeValue(forKey: record.id)?.cancel(); deadlines.removeValue(forKey: record.id)?.cancel()
        contexts[record.id] = nil
        update(record.id) {
            $0.delivery = delivery
            $0.detail = delivery == .acknowledged ? "The recipient acknowledged this message via APRS-IS." : "The recipient rejected this message via APRS-IS."
        }
    }

    private func isPending(_ id: UUID) -> Bool { records.first { $0.id == id }?.delivery.isPending == true }
    private func finishTimeout(_ id: UUID) {
        guard isPending(id) else { return }
        deadlines.removeValue(forKey: id)?.cancel()
        update(id) { $0.delivery = .timedOut; $0.detail = "The APRS-IS retry window expired without a recipient acknowledgement." }
    }
    private func update(_ id: UUID, _ change: (inout APRSISOutgoingMessage) -> Void) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        change(&records[index]); records[index].updatedAt = now(); persistHistory()
    }
    private func allocateIdentifier(from: String, to: String) -> String {
        while true {
            let value = String(nextIdentifier, radix: 36).uppercased()
            nextIdentifier = (nextIdentifier + 1) % 1_296
            if !records.contains(where: { $0.from == from && $0.to == to && $0.identifier == value }) { return value }
        }
    }
    private func validDate() throws -> Date {
        let date = now()
        guard date.timeIntervalSince1970.isFinite else { throw APRSOperationError.invalid("The device clock is unavailable. Review again.") }
        return date
    }
    private func expiryProblem(createdAt: Date, expiresAt: Date, deadline: ContinuousClock.Instant) -> String? {
        let date = now()
        guard date.timeIntervalSince1970.isFinite, date >= createdAt.addingTimeInterval(-3), date < expiresAt, clock() < deadline else {
            return "This review expired or the clock changed. Review again."
        }
        return nil
    }
    private func restoreHistory() {
        guard let data = preferences.data(forKey: preferenceKey) else { return }
        guard data.count <= Self.maximumArchiveBytes,
              let archive = try? JSONDecoder().decode(APRSISOutboxArchive.self, from: data), archive.version == 1,
              archive.records.count <= Self.maximumRecords else {
            historyNeedsReset = true
            storageError = "The saved APRS-IS outbox could not be read. Its original data is preserved. Reset saved outgoing history explicitly before sending messages."; return
        }
        var identifiers: Set<UUID> = []
        let valid = archive.records.allSatisfy { record in
            record.createdAt.timeIntervalSince1970.isFinite && record.updatedAt.timeIntervalSince1970.isFinite
                && (0...4).contains(record.attempts) && (record.detail?.utf8.count ?? 0) <= 2_000
                && identifiers.insert(record.id).inserted
                && (try? APRSISOutboundPacket.message(from: record.from, to: record.to, text: record.text, identifier: record.identifier)) != nil
        }
        guard valid else {
            historyNeedsReset = true
            storageError = "The saved APRS-IS outbox contains invalid records. Its original data is preserved. Reset saved outgoing history explicitly before sending messages."
            return
        }
        records = archive.records
        for index in records.indices where records[index].delivery.isPending {
            records[index].delivery = .cancelled
            records[index].detail = "The previous app session ended. No message attempts were restarted."
        }
        persistHistory()
    }
    private func persistHistory() {
        guard !historyNeedsReset else { return }
        if records.count > Self.maximumRecords {
            let pending = Set(records.filter { $0.delivery.isPending }.map(\.id))
            var completed = Self.maximumRecords - pending.count
            records = records.filter {
                if pending.contains($0.id) { return true }
                guard completed > 0 else { return false }
                completed -= 1; return true
            }
        }
        let retained = Set(records.map(\.id))
        contexts = contexts.filter { retained.contains($0.key) }
        do {
            let data = try JSONEncoder().encode(APRSISOutboxArchive(version: 1, records: records))
            guard data.count <= Self.maximumArchiveBytes else { throw APRSOperationError.invalid("The APRS-IS outbox exceeded its storage limit.") }
            preferences.set(data, forKey: preferenceKey); storageError = nil
        } catch { storageError = "APRS-IS outgoing history could not be saved: \(error.localizedDescription)" }
    }
}
