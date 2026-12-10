import Combine
import Foundation

/// Only configuration persists. A saved draft is never permission to send.
struct APRSISAutomaticBeaconDraft: Codable, Equatable, Sendable {
    enum Source: String, Codable, CaseIterable, Identifiable, Sendable {
        case fixed, device
        var id: Self { self }
        var label: String { self == .fixed ? "Entered fixed position" : "This device’s GPS" }
    }
    enum Timing: String, Codable, CaseIterable, Identifiable, Sendable {
        case interval, movement
        var id: Self { self }
        var label: String { self == .interval ? "Fixed interval" : "Movement-aware" }
    }
    var source = Source.fixed
    var timing = Timing.interval
    var latitude = ""
    var longitude = ""
    var symbol = "/>"
    var comment = ""
    var intervalMinutes = 5
    var sessionMinutes = 60

    var bounded: Bool {
        latitude.utf8.count <= 64 && longitude.utf8.count <= 64 && symbol.utf8.count <= 8
            && comment.utf8.count <= 512 && (-10_000...10_000).contains(intervalMinutes)
            && (-10_000...10_000).contains(sessionMinutes)
    }
    var problem: String? {
        guard (1...60).contains(intervalMinutes) else { return "Choose an interval from 1 to 60 minutes." }
        guard [15, 30, 60, 120].contains(sessionMinutes) else { return "Choose a 15, 30, 60 or 120 minute session." }
        guard source == .device || timing == .interval else { return "Movement-aware timing needs live device GPS." }
        guard APRSPacket.validSymbol(symbol) else { return "Choose a complete APRS beacon symbol." }
        guard comment.utf8.count <= 43, comment.utf8.allSatisfy({ (32...126).contains($0) }) else {
            return "Use at most 43 printable ASCII characters for the beacon comment."
        }
        return nil
    }
    var timingSummary: String {
        timing == .interval ? "Every \(intervalMinutes) minute\(intervalMinutes == 1 ? "" : "s")"
            : "Movement-aware · 2–30 min, turns after 100 m · at least 60 s apart"
    }
}

/// A reviewed, bounded Internet-only session. It cannot obtain or call an RF writer.
@MainActor final class APRSISAutomaticBeaconing: ObservableObject {
    struct Review: Identifiable, Equatable, Sendable {
        let id = UUID()
        let draft: APRSISAutomaticBeaconDraft
        let context: APRSISSendContext
        let sample: APRSPositionFix
        let packet: APRSISOutboundPacket
        let sourceRevision: UUID
        let createdAt: Date
        let expiresAt: Date
        let deadline: ContinuousClock.Instant
    }
    typealias Send = @MainActor (APRSISOutboundPacket, APRSPositionFix, APRSISSendContext, ContinuousClock.Instant) async throws -> Void

    @Published var draft: APRSISAutomaticBeaconDraft {
        didSet {
            guard draft != oldValue else { return }
            let sourceChanged = draft.source != oldValue.source
            disarm("Automatic beacon settings changed. Review a new session before sending.")
            if sourceChanged { stopPositionUpdates() }
            persistDraft()
        }
    }
    @Published private(set) var armed = false
    @Published private(set) var sending = false
    @Published private(set) var tracking = false
    @Published private(set) var fix: APRSPositionFix?
    @Published private(set) var preview: Review?
    @Published private(set) var submitted = 0
    @Published private(set) var nextBeaconAt: Date?
    @Published private(set) var sessionEndsAt: Date?
    @Published private(set) var lastReason: String?
    @Published private(set) var status = "Automatic APRS-IS beaconing is off."
    @Published private(set) var storageError: String?

    private let preferences: UserDefaults
    private let preferenceKey: String
    private let context: @MainActor () throws -> APRSISSendContext
    private let problem: @MainActor () -> String?
    private let send: Send
    private let providerFactory: @MainActor () -> any APRSDevicePositionTracking
    private let now: @MainActor () -> Date
    private let clock: @MainActor () -> ContinuousClock.Instant
    private let timers: Bool
    private var provider: (any APRSDevicePositionTracking)?
    private var sourceRevision = UUID()
    private var receipt: ContinuousClock.Instant?
    private var previousFix: APRSPositionFix?
    private var active: Review?
    private var sessionDeadline: ContinuousClock.Instant?
    private var nextDeadline: ContinuousClock.Instant?
    private var lastAttempt: ContinuousClock.Instant?
    private var lastSent: APRSPositionFix?
    private var lastSentAt: Date?
    private var lastCourse: Double?
    private var timer: Task<Void, Never>?
    private var submission: Task<Void, Never>?
    private var submissionDeadline: ContinuousClock.Instant?
    private var generation = UUID()

    init(preferences: UserDefaults, namespace: String,
         context: @escaping @MainActor () throws -> APRSISSendContext,
         problem: @escaping @MainActor () -> String?, send: @escaping Send,
         providerFactory: @escaping @MainActor () -> any APRSDevicePositionTracking,
         now: @escaping @MainActor () -> Date = Date.init,
         clock: @escaping @MainActor () -> ContinuousClock.Instant = { .now }, timers: Bool = true) {
        self.preferences = preferences; preferenceKey = namespace + ".automaticBeaconDraft.v1"
        self.context = context; self.problem = problem; self.send = send
        self.providerFactory = providerFactory; self.now = now; self.clock = clock; self.timers = timers
        if let data = preferences.data(forKey: preferenceKey) {
            if data.count <= 8_192, let saved = try? JSONDecoder().decode(APRSISAutomaticBeaconDraft.self, from: data), saved.bounded {
                draft = saved
            } else {
                draft = .init()
                storageError = "The saved automatic beacon draft could not be read. Enter settings and review a new session."
            }
        } else {
            var initial = APRSISAutomaticBeaconDraft()
            let prefix = namespace + ".beaconDraft."
            initial.latitude = preferences.string(forKey: prefix + "latitude") ?? ""
            initial.longitude = preferences.string(forKey: prefix + "longitude") ?? ""
            initial.symbol = preferences.string(forKey: prefix + "symbol") ?? "/>"
            initial.comment = preferences.string(forKey: prefix + "comment") ?? ""
            draft = initial.bounded ? initial : .init()
        }
    }
    deinit { timer?.cancel(); submission?.cancel() }

    var readyProblem: String? { problem() }
    var canStartPositionUpdates: Bool { (try? context()) != nil }
    var stationSummary: String { "Send via APRS-IS · \((try? context().callsign) ?? "station not connected")" }
    var positionProblem: String? {
        do { _ = try currentPosition(); return nil } catch { return error.localizedDescription }
    }
    var reviewProblem: String? {
        if armed { return "Stop automatic beaconing before reviewing another session." }
        if let issue = draft.problem { return issue }
        if let issue = readyProblem { return issue }
        return positionProblem
    }

    /// GPS permission/update requests happen only after this explicit action.
    func startPositionUpdates() {
        guard draft.source == .device else { return }
        stop("Position updates restarted. Review a session before sending.")
        guard (try? context()) != nil else { status = readyProblem ?? "Connect with Transmit Ready before requesting automatic beacon positions."; return }
        if provider == nil { provider = providerFactory() }
        sourceRevision = UUID(); let token = sourceRevision
        tracking = true; status = "Waiting for a fresh device GPS fix…"
        provider?.start { [weak self] result in
            guard let self, self.tracking, self.sourceRevision == token else { return }
            self.receive(result)
        }
    }
    func stopPositionUpdates() {
        sourceRevision = UUID(); tracking = false; fix = nil; receipt = nil; previousFix = nil
        provider?.stop()
    }
    private func receive(_ result: Result<APRSPositionFix, Error>) {
        switch result {
        case .failure(let error):
            if error is APRSPositionAccessError { stop("Location permission ended. Start updates and review again after restoring access.") }
            else { fix = nil; receipt = nil; status = armed ? "Automatic beaconing paused: GPS is unavailable." : "GPS is unavailable. Waiting for a fresh fix." }
        case .success(let value):
            guard value.source == .device, value.timeProblem(at: now(), maximumAge: 30) == nil,
                  let accuracy = value.accuracy, accuracy <= 100 else {
                fix = nil; receipt = nil; status = "Automatic beaconing paused: wait for a recent GPS fix with accuracy within 100 m."; return
            }
            if let previousFix {
                guard value.provider == previousFix.provider, value.timestamp >= previousFix.timestamp else { return }
                if value.timestamp == previousFix.timestamp {
                    // A repeated location cannot refresh its monotonic age.
                    return
                }
                let seconds = value.timestamp.timeIntervalSince(previousFix.timestamp)
                let allowance = max(50, (previousFix.accuracy ?? 0) + accuracy)
                guard seconds > 0, previousFix.distance(to: value) <= seconds * 100 + allowance else {
                    fix = nil; receipt = nil; status = "GPS jump rejected. Waiting for a stable position."; return
                }
            }
            previousFix = value; fix = value; receipt = clock()
            if !armed { status = "Device GPS is ready. Review a session before sending." }
        }
    }

    func prepareReview() throws -> Review {
        preview = nil
        if let issue = reviewProblem { throw APRSOperationError.invalid(issue) }
        let position = try currentPosition(), identity = try context(), date = now()
        let packet = try APRSISOutboundPacket.beacon(from: identity.callsign, latitude: position.latitude,
            longitude: position.longitude, symbol: draft.symbol, comment: draft.comment)
        let remaining = position.source == .manual ? 30 : min(30, 30 - max(date.timeIntervalSince(position.timestamp), date.timeIntervalSince(position.receivedAt)))
        guard remaining > 0 else { throw APRSOperationError.invalid("Wait for a fresh GPS position and review again.") }
        let review = Review(draft: draft, context: identity, sample: position, packet: packet,
            sourceRevision: sourceRevision, createdAt: date, expiresAt: date.addingTimeInterval(remaining),
            deadline: clock().advanced(by: .seconds(remaining)))
        preview = review
        return review
    }
    func reviewProblem(_ review: Review) -> String? {
        guard preview == review, review.draft == draft, review.sourceRevision == sourceRevision else { return "The automatic beacon review changed or was cancelled. Review again." }
        guard (try? context()) == review.context else { return "The APRS-IS connection or station changed. Review again." }
        let date = now()
        guard date.timeIntervalSince1970.isFinite, date >= review.createdAt.addingTimeInterval(-3),
              date < review.expiresAt, clock() < review.deadline else { return "This automatic beacon review expired. Review again." }
        if let problem = readyProblem { return problem }
        return positionProblem
    }
    func start(_ review: Review, confirmed: Bool) throws {
        guard confirmed else { throw APRSOperationError.invalid("Confirm this public automatic beacon session before starting.") }
        if let issue = reviewProblem(review) { throw APRSOperationError.invalid(issue) }
        preview = nil; active = review; generation = UUID()
        sessionDeadline = clock().advanced(by: .seconds(Double(review.draft.sessionMinutes * 60)))
        sessionEndsAt = now().addingTimeInterval(Double(review.draft.sessionMinutes * 60))
        armed = true; submitted = 0; lastSent = nil; lastSentAt = nil; lastCourse = nil
        nextDeadline = clock(); nextBeaconAt = now(); status = "Automatic APRS-IS session started."
        if timers {
            timer = Task { [weak self] in
                while !Task.isCancelled, let self, self.armed {
                    self.tick()
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                }
            }
        }
        tick()
    }
    func cancelPreview() { preview = nil }

    /// Call after authorization/settings changes; it never restores a session.
    func invalidateContextIfNeeded() {
        if let active, (try? context()) != active.context { stop("APRS-IS connection or station changed. Automatic beaconing stopped."); return }
        if let preview, (try? context()) != preview.context { self.preview = nil }
        if tracking, (try? context()) == nil { stop("APRS-IS transmit access ended. Automatic beaconing stopped.") }
    }
    func tick() {
        guard armed, let active else { return }
        guard let sessionDeadline, clock() < sessionDeadline,
              let end = sessionEndsAt, now() < end, now() >= active.createdAt.addingTimeInterval(-3) else {
            stop("Automatic beacon session ended. Review a new session to continue."); return
        }
        guard (try? context()) == active.context else { stop("APRS-IS connection or station changed. Automatic beaconing stopped."); return }
        if sending {
            if let submissionDeadline, clock() >= submissionDeadline { stop("Beacon submission exceeded its deadline. Delivery is uncertain; review a new session before sending again.") }
            return
        }
        if let issue = readyProblem {
            status = "Automatic beaconing paused: \(issue)"; return
        }
        // Keep the minimum across Stop/Start and review changes in this process.
        if let lastAttempt {
            let eligible = lastAttempt.advanced(by: .seconds(60))
            if clock() < eligible {
                let wait = clock().duration(to: eligible).components
                let seconds = Double(wait.seconds) + Double(wait.attoseconds) / 1e18
                nextBeaconAt = now().addingTimeInterval(max(0, seconds))
                status = "Waiting for the 60-second automatic beacon minimum."
                return
            }
        }
        let position: APRSPositionFix
        do { position = try currentPosition() }
        catch { status = "Automatic beaconing paused: \(error.localizedDescription)"; return }
        let interval = Double(active.draft.intervalMinutes * 60)
        let reason: String
        if active.draft.timing == .movement {
            let policy = APRSMovementPolicy(sessionMinutes: active.draft.sessionMinutes)
            guard lastAttempt == nil || clock() >= lastAttempt!.advanced(by: .seconds(policy.minimumSeconds)),
                  let why = policy.reason(fix: position, last: lastSent, lastTime: lastSentAt, lastCourse: lastCourse, at: now()) else { return }
            reason = why
        } else {
            guard nextDeadline.map({ clock() >= $0 }) ?? true else { return }
            reason = submitted == 0 ? "Initial session beacon" : "Fixed interval"
        }
        do {
            let packet = try APRSISOutboundPacket.beacon(from: active.context.callsign, latitude: position.latitude,
                longitude: position.longitude, symbol: active.draft.symbol, comment: active.draft.comment)
            let maximum = position.source == .manual ? 30 : max(0, 30 - max(now().timeIntervalSince(position.timestamp), now().timeIntervalSince(position.receivedAt)))
            let deadline = min(sessionDeadline, clock().advanced(by: .seconds(maximum)))
            guard deadline > clock() else { status = "Automatic beaconing paused: wait for a fresh GPS fix."; return }
            let token = generation
            sending = true; lastAttempt = clock(); lastReason = reason; submissionDeadline = deadline
            status = "Submitting automatic beacon · \(reason)…"
            submission = Task { [weak self, send] in
                do {
                    try Task.checkCancellation()
                    try await send(packet, position, active.context, deadline)
                    try Task.checkCancellation()
                    guard let self, self.armed, self.generation == token else { return }
                    self.submitted += 1
                    self.lastCourse = position.course ?? self.lastSent.map { $0.bearing(to: position) }
                    self.lastSent = position; self.lastSentAt = self.now()
                    self.sending = false; self.submission = nil; self.submissionDeadline = nil
                    // Schedule from completion, never replay overdue intervals in a burst.
                    let next = active.draft.timing == .movement ? 60 : interval
                    self.nextDeadline = self.clock().advanced(by: .seconds(next))
                    self.nextBeaconAt = self.now().addingTimeInterval(next)
                    self.status = "\(self.submitted) automatic beacon(s) submitted to APRS-IS. Reception is unconfirmed."
                } catch {
                    guard let self, self.generation == token else { return }
                    self.stop("Automatic beacon submission failed or was uncertain. Session stopped; review again before sending.")
                }
            }
        } catch { stop(error.localizedDescription) }
    }
    func stop(_ reason: String = "Automatic APRS-IS beaconing stopped.") {
        disarm(reason); stopPositionUpdates()
    }
    private func disarm(_ reason: String) {
        generation = UUID(); armed = false; active = nil; preview = nil
        timer?.cancel(); timer = nil; submission?.cancel(); submission = nil
        sending = false; sessionDeadline = nil; submissionDeadline = nil; nextDeadline = nil
        nextBeaconAt = nil; sessionEndsAt = nil; status = reason
    }
    private func currentPosition() throws -> APRSPositionFix {
        if draft.source == .fixed {
            func number(_ value: String) -> Double? {
                Double(value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "−", with: "-"))
            }
            guard let latitude = number(draft.latitude), let longitude = number(draft.longitude) else {
                throw APRSOperationError.invalid("Enter fixed latitude and longitude in decimal degrees.")
            }
            return try APRSPositionFix(source: .manual, provider: "Entered fixed beacon position", latitude: latitude,
                longitude: longitude, timestamp: now(), receivedAt: now())
        }
        guard tracking, let fix, let receipt, clock() < receipt.advanced(by: .seconds(30)),
              let accuracy = fix.accuracy, accuracy <= 100 else {
            throw APRSOperationError.invalid("Wait for device GPS no older than 30 seconds and accurate within 100 m.")
        }
        if let issue = fix.problem(at: now(), maximumAge: 30, movement: true) { throw APRSOperationError.invalid(issue) }
        return fix
    }
    private func persistDraft() {
        do {
            guard draft.bounded else { throw APRSOperationError.invalid("Automatic beacon draft is too large.") }
            let data = try JSONEncoder().encode(draft)
            guard data.count <= 8_192 else { throw APRSOperationError.invalid("Automatic beacon draft is too large.") }
            preferences.set(data, forKey: preferenceKey); storageError = nil
        } catch { storageError = "Automatic beacon settings could not be saved: \(error.localizedDescription)" }
    }
}
