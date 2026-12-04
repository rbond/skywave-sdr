import Combine
import Foundation

@MainActor protocol APRSDevicePositionTracking: AnyObject {
    func start(_ update: @escaping @MainActor (Result<APRSPositionFix, Error>) -> Void)
    func stop()
}

struct APRSMovementReview: Identifiable {
    let id = UUID()
    let sourceRevision: UUID
    let source: APRSPositionSource
    let provider: String
    let context: String
    let template: APRSBeaconTemplate
    let radioLabel: String
    let policy: APRSMovementPolicy
    let position: APRSPositionFix
    let expiresAt: Date
    let deadline: ContinuousClock.Instant
}

/// One owner per packet service. A reviewed arm is session-only, never persisted
/// or restored by reconnect. GPS loss pauses; a changed source/connection/opt-in
/// invalidates the arm. The transport adapter retains its own final checks.
@MainActor final class APRSBeaconNavigation: ObservableObject {
    @Published private(set) var source = APRSPositionSource.manual
    @Published private(set) var fix: APRSPositionFix?
    @Published private(set) var tracking = false
    @Published private(set) var armed = false
    @Published private(set) var sending = false
    @Published private(set) var preview: APRSMovementReview?
    @Published private(set) var status = "Manual / saved position · GPS freshness is not known."
    @Published private(set) var submitted = 0
    @Published private(set) var lastReason: String?
    @Published private(set) var sessionEndsAt: Date?
    @Published var policy = APRSMovementPolicy() { didSet { if policy != oldValue { disarm("Movement settings changed; review again.") } } }
    var deviceProvider: (any APRSDevicePositionTracking)?
    var radioProvider: (@MainActor () async throws -> APRSPositionFix?)?
    var radioUnavailable = "Radio GPS is not available on this packet connection. KISS does not carry a live GPS fix."
    private let now: () -> Date
    private let timers: Bool
    private let clock: () -> ContinuousClock.Instant
    private var sourceRevision = UUID()
    private var trackingTask: Task<Void,Never>?
    private var timer: Task<Void,Never>?
    private var submission: Task<Void,Never>?
    private var receipt: ContinuousClock.Instant?
    private var previousFix: APRSPositionFix?
    private var generation = UUID()
    private var active: APRSMovementReview?
    private var context: (@MainActor () -> String?)?
    private var busy: (@MainActor () -> String?)?
    private var send: (@MainActor (APRSOutboundPacket, APRSPositionFix) async throws -> Void)?
    private var deadline: ContinuousClock.Instant?
    private var last: APRSPositionFix?
    private var lastTime: Date?
    private var lastCourse: Double?
    private var lastAttempt: ContinuousClock.Instant?
    private var submissionDeadline: ContinuousClock.Instant?

    init(now: @escaping () -> Date = Date.init, clock: @escaping () -> ContinuousClock.Instant = { .now }, timers: Bool = true) { self.now = now; self.clock = clock; self.timers = timers }
    deinit { trackingTask?.cancel(); timer?.cancel(); submission?.cancel() }
    func select(_ value: APRSPositionSource) {
        guard source != value else { return }
        stop("Position source changed; review again."); source = value; fix = nil; receipt = nil
        status = value == .manual ? "Manual / saved position · GPS freshness is not known." : "Start the selected position source."
    }
    func startTracking() {
        stop("Position tracking restarted; review again.")
        sourceRevision = UUID(); let token = sourceRevision
        guard source != .manual else { return }
        tracking = true; fix = nil; previousFix = nil; receipt = nil; status = "Waiting for a fresh \(source.rawValue) fix…"
        if source == .device {
            guard let deviceProvider else { tracking = false; status = "Device location is unavailable."; return }
            deviceProvider.start { [weak self] result in
                guard let self, self.tracking, self.sourceRevision == token else { return }
                switch result {
                case .success(let value): self.receive(value)
                case .failure(let error):
                    self.fix = nil
                    if error is APRSPositionAccessError { self.stop("Location permission is unavailable; movement session stopped. Allow location access, then start updates and review again.") }
                    else { self.status = "Device location unavailable. Waiting for a fresh fix." }
                }
            }
        } else {
            guard let radioProvider else { tracking = false; status = radioUnavailable; return }
            trackingTask = Task { [weak self] in
                while !Task.isCancelled, let self, self.tracking, self.sourceRevision == token {
                    do {
                        let value = try await radioProvider()
                        guard !Task.isCancelled, self.sourceRevision == token else { return }
                        if let value { self.receive(value) } else { self.fix = nil; self.status = "Radio has no recent native GPS fix. Waiting…" }
                    } catch {
                        guard !Task.isCancelled, self.sourceRevision == token else { return }
                        self.fix = nil; self.status = "Verified radio Link unavailable or busy. Waiting for a fresh radio GPS read…"
                    }
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                }
            }
        }
    }
    func receive(_ value: APRSPositionFix) {
        guard tracking, value.source == source, value.timeProblem(at: now()) == nil,
              fix == nil || (value.provider == fix?.provider && value.timestamp >= fix!.timestamp) else { return }
        if let old = fix, old.timestamp == value.timestamp {
            // Repeating the same radio fix cannot renew its monotonic freshness.
            guard old.latitude == value.latitude, old.longitude == value.longitude else { return }
            return
        }
        if let previousFix {
            let elapsed = value.timestamp.timeIntervalSince(previousFix.timestamp)
            let allowance = max(50,(previousFix.accuracy ?? 0)+(value.accuracy ?? 0))
            guard elapsed > 0, previousFix.distance(to: value) <= 100 * elapsed + allowance else {
                fix = nil; status = "GPS position jump rejected. Waiting for a stable fix."; return
            }
        }
        previousFix = value; fix = value; receipt = clock(); if !armed { status = "Position source active." }
    }
    func importSnapshot(_ value: APRSPositionFix) {
        stop("One-time position imported; movement tracking is off.")
        source = value.source; fix = value; receipt = clock()
    }
    func positionProblem(movement: Bool = false) -> String? {
        guard source != .manual else { return movement ? "Choose a live device or radio GPS source for movement-aware beaconing." : nil }
        guard let fix else { return "No fix from the selected source. Wait for a fresh position." }
        let age: TimeInterval = movement ? 30 : 120
        guard let receipt, clock() < receipt.advanced(by: .seconds(age)) else { return "Position updates stopped. Wait for a fresh fix." }
        return fix.problem(at: now(), maximumAge: age, movement: movement)
    }
    func configure(template: APRSBeaconTemplate, label: String = "Current KISS connection", context: @escaping @MainActor () -> String?,
                   busy: @escaping @MainActor () -> String?, send: @escaping @MainActor (APRSOutboundPacket,APRSPositionFix) async throws -> Void) {
        disarm("Review movement-aware beaconing before arming.")
        guard tracking, policy.valid, let fix, let identity = context(), positionProblem(movement: true) == nil else {
            status = positionProblem(movement: true) ?? "Start a transmit-enabled packet connection and choose valid movement settings."; return
        }
        do { _ = try template.packet(at: fix) } catch { status = error.localizedDescription; return }
        self.context = context; self.busy = busy; self.send = send
        preview = .init(sourceRevision: sourceRevision, source: source, provider: fix.provider, context: identity,
                        template: template, radioLabel: String(label.prefix(200)), policy: policy, position: fix, expiresAt: now().addingTimeInterval(60), deadline: clock().advanced(by: .seconds(60)))
    }
    func arm(_ id: UUID, confirmed: Bool) {
        guard let value = preview, value.id == id else { return }; preview = nil
        guard confirmed, value.sourceRevision == sourceRevision, value.policy == policy, value.source == source,
              value.provider == fix?.provider, value.context == context?(), now() < value.expiresAt,
              clock() < value.deadline, tracking, positionProblem(movement: true) == nil else {
            disarm("The session, position or review changed/expired. Review again."); return
        }
        active = value; armed = true; submitted = 0; last = nil; lastTime = nil; lastCourse = nil; lastReason = nil
        if let minutes = policy.sessionMinutes {
            let duration = Double(minutes) * 60
            sessionEndsAt = now().addingTimeInterval(duration); deadline = clock().advanced(by: .seconds(duration))
        } else {
            sessionEndsAt = nil; deadline = nil
        }
        generation = UUID(); let token = generation
        status = "Movement session armed. Only fresh positions will be submitted."
        if timers {
            timer = Task { [weak self] in
                while !Task.isCancelled, self?.generation == token, self?.armed == true {
                    self?.tick()
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            }
        }
    }
    func tick() {
        guard armed, let value = active else { return }
        guard value.context == context?(), value.sourceRevision == sourceRevision, value.source == source,
              tracking else {
            disarm("Movement session ended or its connection changed. Review to arm again."); return
        }
        if value.policy.sessionMinutes != nil {
            guard let deadline, clock() < deadline, let end = sessionEndsAt, now() < end else {
                disarm("Movement session ended or its connection changed. Review to arm again."); return
            }
        }
        if sending {
            if let submissionDeadline, clock() >= submissionDeadline { disarm("Packet submission timed out or is uncertain. Session stopped; no retry.") }
            return
        }
        if let problem = positionProblem(movement: true) { status = "Paused · \(problem)"; return }
        guard let fix, fix.provider == value.provider else { disarm("Position provider changed. Review again."); return }
        if let problem = busy?() { status = "Waiting · \(problem)"; return }
        guard lastAttempt == nil || clock() >= lastAttempt!.advanced(by: .seconds(policy.minimumSeconds)),
              let reason = policy.reason(fix: fix, last: last, lastTime: lastTime, lastCourse: lastCourse, at: now()), let send else { return }
        let token = generation
        do {
            let packet = try value.template.packet(at: fix)
            lastAttempt = clock(); sending = true; submissionDeadline = clock().advanced(by: .seconds(10)); lastReason = reason; status = "Submitting current position · \(reason)…"
            submission = Task { [weak self] in
                do {
                    try Task.checkCancellation(); try await send(packet,fix); try Task.checkCancellation()
                    guard let self, self.generation == token else { return }
                    self.submitted += 1; self.lastCourse = fix.course ?? self.last.map { $0.bearing(to: fix) }
                    self.last = fix; self.lastTime = self.now(); self.sending = false; self.submission = nil; self.submissionDeadline = nil
                    self.status = "\(self.submitted) beacon(s) submitted to the TNC · RF delivery unconfirmed."
                } catch { if self?.generation == token { self?.disarm("Beacon submission failed or was uncertain. Session stopped; no automatic retry.") } }
            }
        } catch { disarm(error.localizedDescription) }
    }
    func disarm(_ reason: String = "Movement session stopped.") {
        generation = UUID(); armed = false; preview = nil; active = nil; deadline = nil; sessionEndsAt = nil
        timer?.cancel(); timer = nil; submission?.cancel(); submission = nil; sending = false; status = reason
        submissionDeadline = nil
    }
    func cancelPreview() { preview = nil }
    func stop(_ reason: String = "Position tracking and movement session stopped.") {
        disarm(reason); sourceRevision = UUID(); tracking = false
        deviceProvider?.stop(); trackingTask?.cancel(); trackingTask = nil
    }
}
