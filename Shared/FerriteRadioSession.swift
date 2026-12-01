import Combine
import Foundation

enum RadioByteEvent { case opened, bytes([UInt8]), closed }

/// Transport concerns only. The Ferrite session above this boundary owns the
/// request whitelist, identity checks and interpretation of live state.
@MainActor protocol RadioByteTransport: AnyObject {
    var onEvent: ((RadioByteEvent) -> Void)? { get set }
    func connect()
    func write(_ bytes: [UInt8], completion: @escaping (Bool) -> Void)
    func disconnect(completion: @escaping () -> Void)
}

@MainActor final class FerriteRadioSession: ObservableObject {
    enum Phase: String { case connecting = "Connecting", identifying = "Identifying", pin = "PIN required", live = "Live state", stopping = "Stopping", stopped = "Stopped", failed = "Needs attention" }
    let id = UUID()
    let endpoint: RadioEndpoint
    @Published private(set) var phase = Phase.stopped
    @Published private(set) var identity: FerriteIdentity?
    @Published private(set) var state: FerriteLiveState?
    @Published private(set) var failure: FerriteError?
    @Published private(set) var hello: FerriteHello?
    @Published private(set) var rejectedFrames = 0
    var onChange: (() -> Void)?
    var onIdentity: ((FerriteIdentity) throws -> Void)?
    lazy var tuning = FerriteTuningModel(session: self)
    var tuningRadioID: (() -> UUID?)?
    var acquireTuningControl: ((UUID) throws -> UUID)?
    var releaseTuningControl: ((UUID) -> Void)?
    private var controlLease: UUID?
    private var reply: ((Result<[UInt8], FerriteError>) -> Void)?
    private var operationActive = false
    private var tuningContext = UUID()
    private var reviewGrant: UUID?
    private let transport: any RadioByteTransport
    private let requestTimeout: Duration
    private let pollInterval: Duration
    private let reviewLifetime: TimeInterval
    private var decoder = FerriteStreamDecoder()
    private var sequence: UInt8 = 0
    private var pending: (FerriteReadRequest, UInt8)?
    private var deadline: Task<Void, Never>?
    private var polling: Task<Void, Never>?
    private var generation = UUID()
    var active: Bool { ![.stopped, .failed].contains(phase) }
    var connected: Bool { [.identifying, .pin, .live].contains(phase) }
    var status: String { failure?.localizedDescription ?? phase.rawValue }

    init(endpoint: RadioEndpoint, transport: any RadioByteTransport, requestTimeout: Duration = .seconds(8), pollInterval: Duration? = nil, reviewLifetime: TimeInterval = 60) {
        self.endpoint = endpoint; self.transport = transport; self.requestTimeout = requestTimeout
        self.pollInterval = pollInterval ?? .seconds(endpoint.kind == .bluetoothLE ? 3 : 2)
        self.reviewLifetime = reviewLifetime
    }

    func start() {
        guard !active else { return }
        generation = UUID(); failure = nil; state = nil; identity = nil; hello = nil
        decoder = .init(); rejectedFrames = 0; phase = .connecting
        let token = generation
        transport.onEvent = { [weak self] event in
            guard let self, self.generation == token, self.phase != .stopping else { return }
            switch event {
            case .opened:
                guard self.phase == .connecting else { return }
                self.phase = .identifying
                self.send(.hello, payload: [1, 0, 0] + Array("Skywave".utf8), prefix: true)
            case .bytes(let bytes): self.receive(bytes)
            case .closed: self.fail(.transport)
            }
            self.onChange?()
        }
        armDeadline()
        onChange?(); transport.connect()
    }

    func authenticate(_ pin: String) {
        guard phase == .pin, pending == nil, (4...6).contains(pin.count), pin.utf8.allSatisfy({ (48...57).contains($0) }) else { return }
        failure = nil
        send(.authenticate, payload: Array(pin.utf8))
    }

    /// Stop invalidates every outstanding request before asking the transport to
    /// close. Ownership remains active until the underlying close completes.
    func stop() { close(error: nil) }
    private func fail(_ error: FerriteError) { close(error: error) }
    private func close(error: FerriteError?) {
        guard phase != .stopping else { return }
        generation = UUID(); deadline?.cancel(); polling?.cancel(); deadline = nil; polling = nil; pending = nil
        failure = error; phase = .stopping; transport.onEvent = nil
        invalidateTuning(); tuning.connectionEnded()
        let waiting = reply; reply = nil; waiting?(.failure(error ?? .disconnected))
        let token = generation
        onChange?()
        transport.disconnect { [weak self] in
            guard let self, self.generation == token else { return }
            if let lease = self.controlLease { self.releaseTuningControl?(lease); self.controlLease = nil }
            self.phase = error == nil ? .stopped : .failed
            self.onChange?()
        }
    }

    private func armDeadline() {
        deadline?.cancel()
        let token = generation
        deadline = Task { [weak self] in
            try? await Task.sleep(for: self?.requestTimeout ?? .seconds(8))
            guard !Task.isCancelled, let self, self.generation == token else { return }
            self.fail(.timeout)
        }
    }

    private func send(_ request: FerriteReadRequest, payload: [UInt8] = [], prefix: Bool = false) {
        // The general request path cannot perform a SLOT write.
        guard request != .slot || (payload.count == 1 && payload[0] < 3) else { fail(.malformed); return }
        sendFrame(request, payload: payload, prefix: prefix)
    }

    private func sendFrame(_ request: FerriteReadRequest, payload: [UInt8], prefix: Bool = false, avoidKISS: Bool = true) {
        guard pending == nil, phase != .stopping, phase != .stopped, phase != .failed else { return }
        // Discovery/read frames avoid KISS delimiters on unverified candidates.
        // An explicitly reviewed tuning payload may contain 0xC0 as frequency
        // data; it is permitted only after fresh verified Link identity/state.
        var wire: [UInt8] = []
        for _ in 0..<255 {
            sequence &+= 1
            guard let encoded = try? FerriteWire.encode(.init(type: request.rawValue, sequence: sequence, payload: payload)) else { fail(.malformed); return }
            wire = encoded
            if !avoidKISS || !encoded.contains(0xC0) { break }
        }
        guard !avoidKISS || !wire.contains(0xC0) else { fail(.malformed); return }
        pending = (request, sequence); armDeadline()
        let token = generation
        transport.write((prefix ? [0] : []) + wire) { [weak self] success in
            guard let self, self.generation == token else { return }
            if !success { self.fail(.transport) }
        }
    }

    private func receive(_ bytes: [UInt8]) {
        let frames = decoder.append(bytes)
        rejectedFrames = decoder.rejected
        for frame in frames {
            guard let (request, seq) = pending, frame.sequence == seq, frame.type == request.rawValue | 0x80 else { continue }
            pending = nil; deadline?.cancel(); deadline = nil
            guard let status = frame.payload.first else { fail(.malformed); return }
            if let callback = reply {
                reply = nil
                callback(status == 0 ? .success(Array(frame.payload.dropFirst())) : .failure(status == 7 ? .busy : .refused))
                continue
            }
            guard status == 0 else {
                // Never retry PINs automatically; each attempt is explicit.
                if request == .authenticate {
                    failure = status == 7 ? .locked : .authentication; phase = .pin; onChange?(); return
                }
                fail(status == 7 ? .busy : .refused); return
            }
            let payload = Array(frame.payload.dropFirst())
            do {
                switch request {
                case .hello:
                    let hello = try FerriteHello(payload); self.hello = hello
                    if hello.authorised { send(.info) } else { phase = .pin }
                case .authenticate: failure = nil; phase = .identifying; send(.info)
                case .info:
                    let info = try FerriteIdentity(payload)
                    guard info.firmware == hello?.firmware else { throw FerriteError.incompatible }
                    if let identity {
                        guard identity.hardwareIdentity == info.hardwareIdentity else { throw FerriteError.identity }
                    } else { try onIdentity?(info); identity = info }
                    send(.state)
                case .state:
                    publish(try FerriteLiveState(payload)); phase = .live
                    schedulePoll()
                case .slot: throw FerriteError.malformed
                }
            } catch { fail(error as? FerriteError ?? .malformed); return }
        }
        onChange?()
    }

    private func publish(_ value: FerriteLiveState) {
        state = value; tuning.observed(value); onChange?()
    }
    private func schedulePoll() {
        polling?.cancel()
        guard !operationActive, phase == .live else { return }
        let token = generation
        polling = Task { [weak self] in
            try? await Task.sleep(for: self?.pollInterval ?? .seconds(3))
            guard !Task.isCancelled, let self, self.generation == token, self.phase == .live, !self.operationActive else { return }
            self.send(.info)
        }
    }
    func invalidateTuning() { tuningContext = UUID(); reviewGrant = nil }
    private func beginOperation() async throws {
        guard phase == .live, !operationActive, state?.isFresh() == true, tuningRadioID?() != nil else { throw FerriteTuningError.unavailable }
        operationActive = true; polling?.cancel()
        do {
            // Finish an already-started observation cycle before using its wire.
            while pending != nil {
                try Task.checkCancellation()
                guard phase == .live else { throw FerriteTuningError.unavailable }
                try await Task.sleep(for: .milliseconds(10))
            }
            try Task.checkCancellation()
            guard phase == .live else { throw FerriteTuningError.unavailable }
        } catch { finishOperation(); throw error }
    }
    private func finishOperation() {
        operationActive = false
        // An uncertain transport write retains ownership through actual close.
        if phase != .stopping, let lease = controlLease { releaseTuningControl?(lease); controlLease = nil }
        schedulePoll()
    }
    private func exchange(_ request: FerriteReadRequest, payload: [UInt8] = [], write: FerriteTuneInput? = nil) async throws -> [UInt8] {
        guard phase == .live, operationActive, pending == nil, reply == nil else { throw FerriteTuningError.unavailable }
        return try await withCheckedThrowingContinuation { continuation in
            reply = { continuation.resume(with: $0) }
            if let write {
                // The only mutating wire entry point. No arbitrary masks/commands.
                sendFrame(.slot, payload: write.slotPayload, avoidKISS: false)
            } else { send(request, payload: payload) }
        }
    }
    private func freshSlot(_ input: FerriteTuneInput, expectedIdentity: String) async throws -> (FerriteLiveState, FerriteSlotReadback) {
        let info = try FerriteIdentity(try await exchange(.info))
        guard info.hardwareIdentity == expectedIdentity, info.firmware == hello?.firmware else {
            fail(.identity); throw FerriteTuningError.changed
        }
        let live = try FerriteLiveState(try await exchange(.state))
        publish(live)
        let slot = try FerriteSlotReadback(try await exchange(.slot, payload: [UInt8(input.slot)]))
        let observed = live.slots[input.slot]
        guard slot.slot == input.slot, slot.active == (live.activeSlot == input.slot),
            slot.channel == (observed.channel == 65535 ? nil : observed.channel),
            UInt64(slot.frequency10Hz) * 10 == observed.frequencyHz, slot.mode == observed.mode,
            slot.power == observed.power, (slot.flags & 2 != 0) == (observed.flags & 16 != 0),
            (slot.flags & 4 != 0) == (observed.flags & 2 != 0) else { throw FerriteTuningError.changed }
        return (live, slot)
    }
    private func checkTunable(_ live: FerriteLiveState, slot: FerriteSlotReadback) throws {
        guard live.flags & 1 == 0, !live.slots.contains(where: { $0.flags & 8 != 0 }) else { throw FerriteTuningError.blocked("Wait until the radio stops transmitting, then review again.") }
        guard live.flags & 4 == 0 else { throw FerriteTuningError.blocked("Unlock the radio keypad before reviewing tuning.") }
        let flags = live.slots[slot.slot].flags
        guard flags & 16 == 0, slot.flags & 2 == 0 else { throw FerriteTuningError.blocked("This slot is held by APRS, KISS or the tracker. Release it on the radio before tuning it.") }
        guard flags & 2 == 0, slot.flags & 4 == 0 else { throw FerriteTuningError.blocked("Stop scanning on this slot before reviewing tuning.") }
        guard flags & 128 == 0 else { throw FerriteTuningError.blocked("Turn this slot on at the radio before tuning it.") }
        guard flags & 32 == 0, slot.mode != 6 else { throw FerriteTuningError.blocked("Broadcast WFM uses the radio’s shared broadcast tuner. This first tuner supports FM, NFM and AM slots.") }
    }
    func prepareTuning(_ input: FerriteTuneInput) async throws -> FerriteTuningReview {
        let context = tuningContext
        reviewGrant = nil
        try await beginOperation()
        defer { finishOperation() }
        guard let hardware = identity?.hardwareIdentity, let radioID = tuningRadioID?() else { throw FerriteTuningError.unavailable }
        let (live, slot) = try await freshSlot(input, expectedIdentity: hardware)
        try checkTunable(live, slot: slot); try Task.checkCancellation()
        guard context == tuningContext, phase == .live, tuningRadioID?() == radioID else { throw FerriteTuningError.changed }
        let review = FerriteTuningReview(sessionID: id, context: context, radioID: radioID, hardwareIdentity: hardware,
            endpointID: endpoint.id, input: input, before: slot, fingerprint: .init(live), expiresAt: .now.addingTimeInterval(reviewLifetime))
        reviewGrant = review.id
        return review
    }
    func applyTuning(_ review: FerriteTuningReview) async throws {
        guard reviewGrant == review.id else { throw FerriteTuningError.changed }
        reviewGrant = nil // Consumed even if preflight fails. Never retry a write.
        try validate(review)
        try await beginOperation()
        defer { finishOperation() }
        guard let acquireTuningControl else { throw FerriteTuningError.unavailable }
        controlLease = try acquireTuningControl(review.radioID)
        let (live, slot) = try await freshSlot(review.input, expectedIdentity: review.hardwareIdentity)
        try checkTunable(live, slot: slot)
        guard FerriteTuningFingerprint(live) == review.fingerprint, slot == review.before else { throw FerriteTuningError.changed }
        try Task.checkCancellation(); try validate(review)
        let ack: FerriteSlotReadback
        do {
            ack = try FerriteSlotReadback(try await exchange(.slot, write: review.input))
        } catch FerriteError.refused { throw FerriteTuningError.refused }
        catch { throw FerriteTuningError.unverified }
        do {
            try verify(ack, review: review)
            let (after, readback) = try await freshSlot(review.input, expectedIdentity: review.hardwareIdentity)
            try verify(readback, review: review)
            let fingerprint = FerriteTuningFingerprint(after)
            guard fingerprint.activeSlot == review.fingerprint.activeSlot else { throw FerriteTuningError.unverified }
            for index in 0..<3 where index != review.input.slot {
                guard fingerprint.slots[index] == review.fingerprint.slots[index] else { throw FerriteTuningError.unverified }
            }
        } catch { throw FerriteTuningError.unverified }
    }
    private func validate(_ review: FerriteTuningReview) throws {
        guard Date.now < review.expiresAt else { throw FerriteTuningError.expired }
        guard review.sessionID == id, review.context == tuningContext, review.endpointID == endpoint.id,
            review.hardwareIdentity == identity?.hardwareIdentity, tuningRadioID?() == review.radioID,
            phase == .live else { throw FerriteTuningError.changed }
    }
    private func verify(_ slot: FerriteSlotReadback, review: FerriteTuningReview) throws {
        guard slot.slot == review.input.slot, slot.frequency10Hz == review.input.frequency10Hz,
            slot.mode == review.input.mode.rawValue, slot.channel == nil, slot.flags & 6 == 0,
            slot.active == (review.fingerprint.activeSlot == review.input.slot) else { throw FerriteTuningError.unverified }
    }
}

@MainActor final class FerriteRadioHub: ObservableObject {
    static let shared = FerriteRadioHub()
    let registry: RadioRegistry
    var inventory: PhysicalRadioInventory { registry.inventory }
    var radios: [PhysicalRadio] { inventory.radios.filter { $0.driver == PhysicalRadioDriver.ferrite.rawValue } }
    @Published private(set) var candidates: [RadioEndpoint] = []
    @Published private(set) var sessions: [String: FerriteRadioSession] = [:]
    @Published private(set) var revision = 0
    var inventoryProblem: Bool { registry.storageProblem }
    let bluetooth = FerriteBluetoothDiscovery()
    var makeUSB: ((RadioEndpoint) -> (any RadioByteTransport)?)?
    var makeBluetooth: (RadioEndpoint) -> any RadioByteTransport = { FerriteBLETransport(identifier: String($0.id.dropFirst("ble:".count))) }
    private var registryObservation: AnyCancellable?
    private var leases: [String: UUID] = [:]

    init(defaults: UserDefaults = .standard, registry: RadioRegistry? = nil) {
        self.registry = registry ?? RadioRegistry.using(defaults)
        registryObservation = NotificationCenter.default.publisher(for: RadioRegistry.changed, object: self.registry)
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.changed() }
        bluetooth.onDevices = { [weak self] devices in self?.updateCandidates(devices, kind: .bluetoothLE) }
        bluetooth.onChange = { [weak self] in self?.changed() }
    }
    func updateCandidates(_ endpoints: [RadioEndpoint], kind: RadioEndpointKind) {
        candidates.removeAll { $0.kind == kind }
        candidates += Array(endpoints.prefix(64))
        changed()
    }
    func scanBluetooth() { bluetooth.scan() }
    func connect(_ endpoint: RadioEndpoint) {
        guard sessions[endpoint.id]?.active != true, candidates.contains(where: { $0.id == endpoint.id }), !inventoryProblem else { return }
        if sessions.count >= 128 {
            sessions = sessions.filter { entry in entry.value.active || candidates.contains(where: { $0.id == entry.key }) }
            guard sessions.count < 128 || sessions[endpoint.id] != nil else { return }
        }
        let transport: (any RadioByteTransport)? = endpoint.kind == .bluetoothLE ? makeBluetooth(endpoint) : makeUSB?(endpoint)
        guard let transport else { candidates.removeAll { $0.id == endpoint.id }; changed(); return }
        let session = FerriteRadioSession(endpoint: endpoint, transport: transport)
        do { leases[endpoint.id] = try registry.acquire(endpointID: endpoint.id, driver: .ferrite, access: .observation) }
        catch { return }
        session.tuningRadioID = { [weak self, weak session] in
            guard let self, let session, self.sessions[endpoint.id] === session,
                let radio = self.registry.radio(for: endpoint.id), radio.hardwareIdentity == session.identity?.hardwareIdentity else { return nil }
            return radio.id
        }
        session.acquireTuningControl = { [weak self] radioID in
            guard let self, let parent = self.leases[endpoint.id] else { throw FerriteTuningError.unavailable }
            return try self.registry.acquireFerriteControl(parentID: parent, expectedRadioID: radioID)
        }
        session.releaseTuningControl = { [weak self] in self?.registry.release($0) }
        let connection: DiagnosticConnection = endpoint.kind == .usbSerial ? .ferriteUSB : .ferriteBluetooth
        RadioDiagnosticEvents.shared.record(.connectRequested, for: connection)
        session.onIdentity = { [weak self, weak session] info in
            guard let self, self.sessions[endpoint.id] === session, !self.inventoryProblem else { throw FerriteError.inventory }
            guard let identity = info.hardwareIdentity else { throw FerriteError.identity }
            var verifiedEndpoint = endpoint; verifiedEndpoint.capabilities = [.liveState, .control]
            _ = try self.registry.identify(endpoint: verifiedEndpoint, driver: .ferrite, identity: identity,
                name: "Radtel RT-950 Pro", firmware: info.firmware, evidence: .reportedHardware, leaseID: self.leases[endpoint.id])
            RadioDiagnosticEvents.shared.record(.radioConfirmed, for: connection)
        }
        var lastPhase = FerriteRadioSession.Phase.stopped
        session.onChange = { [weak self, weak session] in
            if let session, session.phase != lastPhase {
                lastPhase = session.phase
                switch session.phase {
                case .live: RadioDiagnosticEvents.shared.record(.firstData, for: connection)
                case .failed:
                    RadioDiagnosticEvents.shared.record(.connectionLost, for: connection)
                    if let self { self.registry.release(self.leases.removeValue(forKey: endpoint.id)) }
                case .stopped:
                    RadioDiagnosticEvents.shared.record(.stopped, for: connection)
                    if let self { self.registry.release(self.leases.removeValue(forKey: endpoint.id)) }
                default: break
                }
            }
            self?.changed()
        }
        sessions[endpoint.id] = session; session.start()
    }
    func stop(_ endpointID: String) { sessions[endpointID]?.stop() }
    func stopAll() { for session in sessions.values where session.active { session.stop() }; bluetooth.stop() }
    func cancelTuningReviews() {
        for session in sessions.values { session.invalidateTuning(); session.tuning.cancelReview() }
    }
    func closeForTermination() async -> Bool {
        stopAll()
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while sessions.values.contains(where: \.active), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        return !sessions.values.contains(where: \.active)
    }
    func prefer(_ endpoint: RadioEndpoint, radioID: UUID) { registry.prefer(endpoint.id, radioID: radioID); changed() }
    func radio(for endpointID: String) -> PhysicalRadio? { registry.radio(for: endpointID) }
    private func changed() { revision &+= 1 }
}
