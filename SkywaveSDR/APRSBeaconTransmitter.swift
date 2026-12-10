import Combine
import Foundation

struct APRSUSBBeaconReview: Identifiable {
    let id = UUID()
    let packet: APRSOutboundPacket
    let position: APRSPositionFix?
    let connection: UUID
    let expiresAt: Date
    let deadline: ContinuousClock.Instant
    var route: APRSTransmitRoute? = nil
}

/// Owned by the shared APRS session; window lifecycle explicitly ends Mac schedules.
@MainActor
final class APRSBeaconTransmitter: ObservableObject {
    let navigation = APRSBeaconNavigation()
    @Published private(set) var sentBeaconHistory: APRSSentBeaconHistoryStore
    private var historyObservation: AnyCancellable?
    private var historyPreferences: UserDefaults?
    private var historyLabel: String
    private struct HistoryKey: Hashable { let namespace: String; let preferences: ObjectIdentifier? }
    private final class WeakHistory { weak var value: APRSSentBeaconHistoryStore?; init(_ value: APRSSentBeaconHistoryStore) { self.value = value } }
    private var historySources: [HistoryKey: WeakHistory] = [:]
    private var navigationObservation: AnyCancellable?
    @Published private(set) var isAutomatic = false
    @Published private(set) var isSending = false
    @Published private(set) var nextBeaconAt: Date?
    @Published private(set) var intervalMinutes: Int?
    @Published private(set) var sentCount = 0
    @Published private(set) var status = ""
    @Published private(set) var preview: APRSUSBBeaconReview?
    private var reviewedSender: APRSPacketSender?
    private var reviewedConnection: (@MainActor () -> UUID?)?
    private let now: () -> Date
    private let clock: () -> ContinuousClock.Instant
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private let minuteDuration: Duration
    private let latenessTolerance: Duration

    init(minuteDuration: Duration = .seconds(60), latenessTolerance: Duration = .seconds(30),
         now: @escaping () -> Date = Date.init, clock: @escaping () -> ContinuousClock.Instant = { .now },
         preferences: UserDefaults? = nil, historyNamespace: String = "rf.usb.unassigned", historyLabel: String = "USB KISS") {
        self.minuteDuration = minuteDuration
        self.latenessTolerance = latenessTolerance
        self.now = now; self.clock = clock
        self.historyPreferences = preferences; self.historyLabel = historyLabel
        sentBeaconHistory = APRSSentBeaconHistoryStore(preferences: preferences, namespace: historyNamespace, now: now)
        historySources[.init(namespace: historyNamespace, preferences: preferences.map(ObjectIdentifier.init))] = WeakHistory(sentBeaconHistory)
        observeHistory()
        navigation.radioUnavailable = "Kenwood USB radio GPS is a one-time import using Use Radio GPS below; it pauses KISS and cannot supply a continuous movement source. Device location can track without interrupting KISS."
        navigationObservation = navigation.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }

    deinit { task?.cancel() }

    /// A stable physical/endpoint identity, never a transient connection UUID.
    func setHistorySource(namespace: String, label: String, preferences: UserDefaults? = nil) {
        historyLabel = label
        if let preferences { historyPreferences = preferences }
        let selected = historyStore(namespace: namespace, preferences: historyPreferences)
        guard selected !== sentBeaconHistory else { return }
        stop(reason: "The radio source changed; beacon operation stopped. Review again on the selected source.")
        sentBeaconHistory = selected
        observeHistory()
    }
    /// Lookup for a particular window; it never changes the active writer.
    /// Nil preferences explicitly selects an in-memory, unassigned source.
    func historyStore(namespace: String, preferences: UserDefaults? = nil) -> APRSSentBeaconHistoryStore {
        let key = HistoryKey(namespace: namespace, preferences: preferences.map(ObjectIdentifier.init))
        if let existing = historySources[key]?.value { return existing }
        historySources = historySources.filter { $0.value.value != nil }
        let store = APRSSentBeaconHistoryStore(preferences: preferences, namespace: namespace, now: now)
        historySources[key] = WeakHistory(store)
        return store
    }
    private func observeHistory() {
        historyObservation = sentBeaconHistory.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    func reviewOnce(_ packet: APRSOutboundPacket, position: APRSPositionFix? = nil, route: APRSTransmitRoute? = nil,
                    connection: @escaping @MainActor () -> UUID?, send: @escaping APRSPacketSender) {
        cancelReview()
        guard !isAutomatic, !isSending, !navigation.armed, let identity = connection() else {
            status = "Start a transmit-enabled KISS connection and stop other beacon operations before reviewing."; return
        }
        if let problem = position?.problem(at: now()) { status = problem; return }
        if let route, !route.valid || route.connection != identity || (try? APRSAddress(route.callsign).text) != packet.source.text
            || (try? APRSOutboundPacket.route(route.path)) != packet.path {
            status = "The sending route or station changed. Review this beacon again."; return
        }
        navigation.stop("Position frozen for this one-shot review; restart updates for movement beaconing.")
        let lifetime = min(60, position.map { max(0, 120 - now().timeIntervalSince($0.timestamp)) } ?? 60)
        preview = .init(packet: packet, position: position, connection: identity,
            expiresAt: now().addingTimeInterval(lifetime), deadline: clock().advanced(by: .seconds(lifetime)), route: route)
        reviewedSender = send; reviewedConnection = connection
    }

    var reviewCanTransmit: Bool {
        guard let preview else { return false }
        return !isAutomatic && !isSending && !navigation.armed && preview.connection == reviewedConnection?()
            && now() < preview.expiresAt && clock() < preview.deadline && preview.position?.problem(at: now()) == nil
    }

    func transmitReviewed(_ id: UUID, confirmed: Bool) {
        guard let preview, preview.id == id else { return }
        let allowed = confirmed && reviewCanTransmit
        let send = reviewedSender
        cancelReview()
        guard allowed, let send else { status = "The beacon review was not confirmed, expired or its connection changed. Review again."; return }
        sendOnce(preview.packet, position: preview.position, route: preview.route, send: send)
    }

    func cancelReview() { preview = nil; reviewedSender = nil; reviewedConnection = nil }

    func sendOnce(_ packet: APRSOutboundPacket, position: APRSPositionFix? = nil, route: APRSTransmitRoute? = nil,
                  send: @escaping APRSPacketSender) {
        guard !isAutomatic, !isSending, !navigation.armed else { return }
        cancelReview()
        generation = UUID()
        let token = generation
        isSending = true
        task = Task { [weak self] in
            _ = await self?.transmit(packet, send: send, token: token, origin: .manual, position: position, route: route)
            if self?.generation == token { self?.task = nil }
        }
    }

    func start(_ packet: APRSOutboundPacket, every minutes: Int, route: APRSTransmitRoute? = nil, send: @escaping APRSPacketSender) throws {
        guard (1...1_440).contains(minutes) else {
            throw APRSOperationError.invalid("Choose an automatic beacon interval from 1 to 1440 whole minutes.")
        }
        guard !isAutomatic, !isSending, !navigation.armed, navigation.source == .manual else {
            throw APRSOperationError.invalid("Stop the current beacon operation before starting another schedule.")
        }
        cancelReview()
        generation = UUID()
        let token = generation
        let interval = minuteDuration * minutes
        let tolerance = latenessTolerance
        isAutomatic = true; isSending = true
        intervalMinutes = minutes; sentCount = 0; nextBeaconAt = nil
        status = "Automatic beaconing started; sending the reviewed position now…"
        SkywaveLog.event(.receiver, "APRS automatic beaconing started (every \(minutes) minutes).")
        // Keep only a weak reference across sleeps; destroying the owner cancels its schedule.
        task = Task { [weak self] in
            guard await self?.transmit(packet, send: send, token: token, origin: .fixed, route: route) == true else { return }
            while !Task.isCancelled, self?.generation == token, self?.isAutomatic == true {
                let due = ContinuousClock.now.advanced(by: interval)
                self?.nextBeaconAt = Date.now.addingTimeInterval(Double(minutes) * 60)
                do { try await Task.sleep(until: due, clock: .continuous) }
                catch { return }
                guard !Task.isCancelled, self?.generation == token, self?.isAutomatic == true else { return }
                // A long main-thread stall must not flush overdue beacons in a burst.
                if ContinuousClock.now > due.advanced(by: tolerance) { continue }
                guard await self?.transmit(packet, send: send, token: token, origin: .fixed, route: route) == true else { return }
            }
        }
    }

    func stop(reason: String = "Automatic beaconing stopped.") {
        cancelReview()
        navigation.stop(reason)
        sentBeaconHistory.interruptPending("The beacon operation stopped during a host write. TNC acceptance and RF transmission are unknown; no automatic retry.")
        guard isAutomatic || isSending || task != nil else { return }
        let automatic = isAutomatic
        generation = UUID()
        task?.cancel(); task = nil
        isAutomatic = false; isSending = false; nextBeaconAt = nil; intervalMinutes = nil
        status = reason
        if automatic { SkywaveLog.event(.receiver, "APRS automatic beaconing stopped.") }
    }

    func reviewMovement(template: APRSBeaconTemplate, label: String = "USB KISS", connection: @escaping @MainActor () -> String?, send: @escaping APRSPacketSender,
                        positionSend: APRSPositionPacketSender? = nil, route: APRSTransmitRoute? = nil) {
        cancelReview()
        let history = sentBeaconHistory, routeLabel = historyLabel
        navigation.configure(template: template, label: label, context: connection, busy: { [weak self] in
            guard let self else { return "Beacon service unavailable." }
            return self.isAutomatic || self.isSending ? "Another beacon operation is running." : nil
        }, send: { [weak self] packet, fix in
            guard let self, self.navigation.armed, self.navigation.sending,
                  self.navigation.positionProblem(movement: true) == nil, fix.problem(at: .now, maximumAge: 30, movement: true) == nil else { throw CancellationError() }
            try Task.checkCancellation()
            let historyID = try history.begin(packet: packet, origin: .movement, positionSource: fix.source, routeLabel: routeLabel, route: route)
            do {
                if let positionSend { try await positionSend(packet,fix,30) }
                else { try await send(packet.ax25) }
                try Task.checkCancellation()
                history.finish(historyID, status: .submitted)
            } catch {
                history.finish(historyID, status: .uncertain, detail: error.localizedDescription)
                throw error
            }
        })
    }

    private func transmit(_ packet: APRSOutboundPacket, send: APRSPacketSender, token: UUID,
                          origin: APRSSentBeaconRecord.Origin, position: APRSPositionFix? = nil, route: APRSTransmitRoute? = nil) async -> Bool {
        guard generation == token, !Task.isCancelled else { return false }
        isSending = true; nextBeaconAt = nil
        let history = sentBeaconHistory
        var historyID: UUID?
        var writerInvoked = false
        do {
            try Task.checkCancellation()
            historyID = try history.begin(packet: packet, origin: origin, positionSource: position?.source, routeLabel: historyLabel, route: route)
            try Task.checkCancellation()
            writerInvoked = true
            try await send(packet.ax25)
            try Task.checkCancellation()
            if let historyID { history.finish(historyID, status: .submitted) }
            guard generation == token else { return false }
            isSending = false; sentCount += 1
            status = "Beacon handed to the TNC at \(Date.now.formatted(date: .omitted, time: .standard))."
            return true
        } catch {
            if let historyID { history.finish(historyID, status: writerInvoked ? .uncertain : .cancelled, detail: error.localizedDescription) }
            guard generation == token else { return false }
            stop(reason: "Beacon not completed: \(error.localizedDescription)\(isAutomatic ? " Automatic beaconing stopped; start it again when ready." : "")")
            return false
        }
    }
}
