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
    func changeCableBaud(_ rate: Int, completion: @escaping (Bool) -> Void)
}
extension RadioByteTransport {
    func changeCableBaud(_ rate: Int, completion: @escaping (Bool) -> Void) { completion(false) }
}

/// Binary RADIO + STATE observations. The reported age dates a position, not
/// receiver UTC. STATE's satellite count supplies no per-satellite sky data.
struct FerriteGPSObservation {
    let position: APRSPositionFix?
    let kind: UInt8
    let gpsStatus: UInt8
    let satellites: Int
    let reportedAge: UInt16
    let readAt: Date

    var detail: String {
        if gpsStatus == 0 { return "Radio GPS is off. Enable GPS on the handheld." }
        if kind == 4 { return "The radio reports a phone-supplied position, not its native GPS." }
        if gpsStatus != 2 { return "Radio GPS is searching. Give the handheld a clear view of the sky." }
        if ![2, 3].contains(kind) { return "No native radio GPS position is available; a fixed position is not a live fix." }
        if reportedAge > 30 { return "The radio's GPS position is older than 30 seconds. Waiting for a fresh fix." }
        return kind == 3 ? "Native radio GPS · 3D fix" : "Native radio GPS · 2D fix"
    }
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
    @Published private(set) var cableAudioActive = false
    @Published private(set) var cableBaud = 115_200
    private(set) var cableAudioOwner: UUID?
    private var audioReceiver: ((FerriteAudioBlock) -> Void)?
    var onChange: (() -> Void)?
    var onIdentity: ((FerriteIdentity) throws -> Void)?
    lazy var tuning = FerriteTuningModel(session: self)
    lazy var squelch = FerriteSquelchModel(session: self)
    lazy var aprsSetup = FerriteAPRSSetupModel(session: self)
    var aprsSetupBlocker: (() -> String?)?
    var aprsTargetBlocker: ((FerriteAPRSHandoff) -> String?)?
    var onAPRSSettings: ((FerriteAPRSSnapshot) -> Void)?
    private var aprsContext = UUID()
    private var aprsReviewGrant: UUID?
    var tuningRadioID: (() -> UUID?)?
    var acquireTuningControl: ((UUID) throws -> UUID)?
    var acquireAPRSRouting: ((UUID) throws -> UUID)?
    var releaseTuningControl: ((UUID) -> Void)?
    private var controlLease: UUID?
    private var reply: ((Result<[UInt8], FerriteError>) -> Void)?
    private var operationActive = false
    private var tuningContext = UUID()
    private var reviewGrant: UUID?
    private var squelchGrant: UUID?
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
    var operationBusy: Bool { operationActive }

    init(endpoint: RadioEndpoint, transport: any RadioByteTransport, requestTimeout: Duration = .seconds(8), pollInterval: Duration? = nil, reviewLifetime: TimeInterval = 60) {
        self.endpoint = endpoint; self.transport = transport; self.requestTimeout = requestTimeout
        self.pollInterval = pollInterval ?? .seconds(endpoint.kind == .bluetoothLE ? 3 : 2)
        self.reviewLifetime = reviewLifetime
    }

    func start() {
        guard !active else { return }
        generation = UUID(); failure = nil; state = nil; identity = nil; hello = nil
        cableBaud = 115_200; cableAudioActive = false; cableAudioOwner = nil; audioReceiver = nil
        decoder = .init(); rejectedFrames = 0; phase = .connecting
        let token = generation
        transport.onEvent = { [weak self] event in
            guard let self, self.generation == token, self.phase != .stopping else { return }
            switch event {
            case .opened:
                guard self.phase == .connecting else { return }
                self.phase = .identifying
                self.send(.hello, payload: [1, 0, 0] + Array("Skywave".utf8), prefix: true)
            case .bytes(let bytes): self.receive(bytes); return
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
        cableAudioActive = false; cableAudioOwner = nil; audioReceiver = nil
        invalidateTuning(); tuning.connectionEnded()
        squelch.connectionEnded()
        invalidateAPRSSetup(); aprsSetup.connectionEnded()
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
        guard request != .cableAudio || (endpoint.kind == .usbSerial && (payload == [0] || payload == [1])),
              request != .cableBaud || (endpoint.kind == .usbSerial && (payload == [0,194,1,0] || payload == [0,132,3,0])) else { fail(.malformed); return }
        guard request != .squelchKey,
              request != .squelchUI || payload == [0],
              request != .squelchMore || payload.isEmpty,
              request != .aprsWrite, request != .aprsCommand,
              request != .aprsRead || (payload.count == 6 && payload[1] == 0 && payload[2] == 0 &&
                ((payload[0] == 5 && payload[5] <= 200) || (payload == [14,0,0,0,0,14]))) else { fail(.malformed); return }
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
        // Audio arrives roughly 63 times a second. Keep it on its dedicated
        // consumer instead of rebuilding every view observing the radio hub.
        let rejectedChanged = rejectedFrames != decoder.rejected
        if rejectedChanged { rejectedFrames = decoder.rejected }
        for frame in frames {
            if frame.type == 0x57 {
                guard cableAudioActive, endpoint.kind == .usbSerial else { continue }
                do { audioReceiver?(try FerriteAudioBlock(frame.payload)) }
                catch { fail(.malformed); return }
                continue
            }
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
                case .slot, .aprsRead, .aprsWrite, .aprsCommand, .cableBaud, .cableAudio, .squelchKey, .squelchUI, .squelchMore: throw FerriteError.malformed
                }
            } catch { fail(error as? FerriteError ?? .malformed); return }
        }
        if rejectedChanged || frames.contains(where: { $0.type != 0x57 }) { onChange?() }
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
    func invalidateTuning() { tuningContext = UUID(); reviewGrant = nil; squelchGrant = nil }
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
    private func exchange(_ request: FerriteReadRequest, payload: [UInt8] = [], write: FerriteTuneInput? = nil, selectSquelchSlot: Int? = nil) async throws -> [UInt8] {
        guard phase == .live, operationActive, pending == nil, reply == nil else { throw FerriteTuningError.unavailable }
        return try await withCheckedThrowingContinuation { continuation in
            reply = { continuation.resume(with: $0) }
            if let write {
                // The tuning write entry point. No arbitrary masks/commands.
                sendFrame(.slot, payload: write.slotPayload, avoidKISS: false)
            } else if let slot = selectSquelchSlot {
                guard request == .slot, (0..<3).contains(slot), controlLease != nil else {
                    reply = nil; continuation.resume(throwing: FerriteError.refused); return
                }
                // Only active-slot selection: no frequency/mode/VFO/memory edit.
                sendFrame(.slot, payload: [UInt8(slot),0x40], avoidKISS: false)
            } else if request == .squelchKey {
                // Only this private, reviewed UI operation may send keys. The
                // PTT, hold, active-slot and arbitrary keyboard paths are absent.
                guard controlLease != nil, FerriteSquelchKey.allows(payload) else {
                    reply = nil; continuation.resume(throwing: FerriteError.refused); return
                }
                sendFrame(request, payload: payload, avoidKISS: false)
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

    /// The descriptor and Link session stay the same across a bounded rate
    /// negotiation. Only standard receive audio is enabled; no terminal, RF or
    /// radio-menu command is used. Other Link observers share this operation.
    func startCableAudio(owner: UUID, receive: @escaping (FerriteAudioBlock) -> Void) async throws {
        guard endpoint.kind == .usbSerial, hello?.supportsCableAudio == true, cableAudioOwner == nil else { throw FerriteTuningError.blocked("Cable audio needs a free, verified USB Link advertising receive audio.") }
        try await beginOperation(); defer { finishOperation() }
        guard let expected = identity?.hardwareIdentity, let radioID = tuningRadioID?() else { throw FerriteError.identity }
        invalidateTuning(); tuning.cancelReview()
        cableAudioOwner = owner
        do {
            try await setCableRate(230_400, expected: expected, radioID: radioID)
            try Task.checkCancellation()
            let response = try await exchange(.cableAudio, payload: [1])
            guard response == [224,46,192,0], phase == .live, cableAudioOwner == owner,
                  tuningRadioID?() == radioID else { throw FerriteError.malformed }
            audioReceiver = receive; cableAudioActive = true
        } catch {
            audioReceiver = nil; cableAudioActive = false; cableAudioOwner = nil
            // An uncertain negotiated rate/audio state requires a closed Link.
            if phase == .live { fail(error as? FerriteError ?? .transport) }
            throw error
        }
    }
    func stopCableAudio(owner: UUID) async throws {
        guard cableAudioOwner == owner else { return }
        cableAudioActive = false; audioReceiver = nil
        let until = ContinuousClock.now.advanced(by: .seconds(8))
        while operationBusy, phase == .live, ContinuousClock.now < until {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard phase == .live else { return }
        do {
            try await beginOperation(); defer { finishOperation() }
            guard let expected = identity?.hardwareIdentity, let radioID = tuningRadioID?() else { throw FerriteError.identity }
            let response = try await exchange(.cableAudio, payload: [0])
            guard response == [224,46,192,0] else { throw FerriteError.malformed }
            try await setCableRate(115_200, expected: expected, radioID: radioID)
            cableAudioOwner = nil
        } catch {
            cableAudioOwner = nil
            if phase == .live { fail(.transport) }
            throw error
        }
    }
    private func setCableRate(_ rate: Int, expected: String, radioID: UUID) async throws {
        guard endpoint.kind == .usbSerial, [115_200,230_400].contains(rate) else { throw FerriteError.refused }
        if cableBaud != rate {
            let payload = (0..<4).map { UInt8(truncatingIfNeeded: UInt32(rate) >> ($0*8)) }
            guard try await exchange(.cableBaud, payload: payload).isEmpty else { throw FerriteError.malformed }
            let success = await withCheckedContinuation { continuation in
                transport.changeCableBaud(rate) { continuation.resume(returning: $0) }
            }
            guard success, phase == .live else { throw FerriteError.transport }
            cableBaud = rate
        }
        // HELLO proves the host switched in the firmware's three-second window;
        // it also explicitly ends the previous audio stream at either rate.
        let hello = try FerriteHello(try await exchange(.hello, payload: [1,0,0] + Array("Skywave".utf8)))
        guard hello.authorised, hello.supportsCableAudio, hello.firmware == self.hello?.firmware else { throw FerriteError.incompatible }
        let info = try FerriteIdentity(try await exchange(.info))
        guard info.hardwareIdentity == expected, info.firmware == hello.firmware, tuningRadioID?() == radioID else { throw FerriteError.identity }
        publish(try FerriteLiveState(try await exchange(.state)))
    }
    private func squelchUI(slot: Int) async throws -> FerriteSquelchPage {
        let until = ContinuousClock.now.advanced(by: .seconds(15))
        var response = try await exchange(.squelchUI, payload: [0]), bytes: [UInt8] = []
        for page in 0..<24 {
            guard let more = response.first, more <= 1, bytes.count + response.count <= 8_192 else { throw FerriteError.malformed }
            bytes += response.dropFirst()
            if more == 0 {
                guard let text = String(bytes: bytes, encoding: .utf8) else { throw FerriteError.malformed }
                return try FerriteSquelchPage(text, slot: slot)
            }
            guard page < 23, ContinuousClock.now < until else { throw FerriteError.malformed }
            response = try await exchange(.squelchMore)
        }
        throw FerriteError.malformed
    }
    private func squelchKey(_ bytes: [UInt8]) async throws {
        guard try await exchange(.squelchKey, payload: bytes).isEmpty else { throw FerriteError.malformed }
    }
    private func squelchSlot(_ slot: Int) async throws -> (FerriteTuneInput,FerriteLiveState,FerriteSlotReadback) {
        guard (0..<3).contains(slot), identity?.firmware == "v0.9.8", let hardware = identity?.hardwareIdentity,
              let value = state?.slots[slot], let mode = FerriteReceiveMode(rawValue: value.mode) else { throw FerriteSquelchError.blocked }
        let input = try FerriteTuneInput(slot: slot, mhz: String(format: "%.6f", Double(value.frequencyHz)/1_000_000), mode: mode)
        let (live, readback) = try await freshSlot(input, expectedIdentity: hardware)
        try checkTunable(live, slot: readback)
        guard readback.channel == nil else { throw FerriteSquelchError.blocked }
        return (input,live,readback)
    }
    private func selectSquelchBand(_ slot: Int, expected: FerriteTuningFingerprint, hardware: String) async throws {
        let ack = try FerriteSlotReadback(try await exchange(.slot, selectSquelchSlot: slot))
        guard ack.slot == slot, ack.active else { throw FerriteSquelchError.uncertain }
        let info = try FerriteIdentity(try await exchange(.info))
        guard info.hardwareIdentity == hardware, info.firmware == identity?.firmware else { throw FerriteSquelchError.uncertain }
        let live = try FerriteLiveState(try await exchange(.state)); publish(live)
        guard live.activeSlot == slot, FerriteTuningFingerprint(live).sameSettings(as: expected) else { throw FerriteSquelchError.uncertain }
    }
    private func restoreSquelchBand(slot: Int, original: FerriteTuningFingerprint, hardware: String) async throws {
        let (_,live,_) = try await squelchSlot(slot)
        guard FerriteTuningFingerprint(live).sameSettings(as: original) else { throw FerriteSquelchError.uncertain }
        if live.activeSlot == original.activeSlot { return }
        guard live.activeSlot == slot else { throw FerriteSquelchError.uncertain }
        let home = try await squelchUI(slot: slot)
        guard home.screen == "Home", home.monitoredSlots.isEmpty else { throw FerriteSquelchError.uncertain }
        try await selectSquelchBand(original.activeSlot, expected: original, hardware: hardware)
    }
    private func returnFromSquelch(slot: Int) async throws {
        // Never send Back to an unknown/intervening screen or change another
        // client's highlighted row. A known Quick/Squelch row closes to Home.
        let page = try await squelchUI(slot: slot)
        guard page.screen == "Quick" else { throw FerriteSquelchError.changed }
        try await squelchKey(FerriteSquelchKey.back)
        guard try await squelchUI(slot: slot).screen == "Home" else { throw FerriteSquelchError.changed }
    }
    func readSquelch(slot: Int) async throws -> FerriteSquelchReading {
        invalidateTuning(); tuning.cancelReview()
        let context = tuningContext
        try await beginOperation(); defer { finishOperation() }
        guard let hardware = identity?.hardwareIdentity, let radioID = tuningRadioID?(), let acquireTuningControl else { throw FerriteTuningError.unavailable }
        controlLease = try acquireTuningControl(radioID)
        let (input,live,before) = try await squelchSlot(slot)
        let home = try await squelchUI(slot: live.activeSlot)
        guard home.screen == "Home", home.monitoredSlots.isEmpty else { throw FerriteSquelchError.blocked }
        try Task.checkCancellation()
        guard context == tuningContext else { throw FerriteSquelchError.changed }
        var entered = false, restorationAttempted = false
        do {
            if live.activeSlot != slot { try await selectSquelchBand(slot, expected: .init(live), hardware: hardware) }
            // MENU on verified Home opens Quick, initially its Squelch row.
            entered = true; try await squelchKey(FerriteSquelchKey.menu)
            let page = try await squelchUI(slot: slot)
            guard page.screen == "Quick" else { throw FerriteSquelchError.changed }
            try await returnFromSquelch(slot: slot); entered = false
            restorationAttempted = true
            try await restoreSquelchBand(slot: slot, original: .init(live), hardware: hardware)
            let (_,after,readback) = try await squelchSlot(slot)
            guard before == readback, FerriteTuningFingerprint(live) == FerriteTuningFingerprint(after),
                  hardware == identity?.hardwareIdentity, radioID == tuningRadioID?(), context == tuningContext else { throw FerriteSquelchError.changed }
            try Task.checkCancellation()
            let reading = FerriteSquelchReading(sessionID: id, context: context, radioID: radioID, hardwareIdentity: hardware,
                endpointID: endpoint.id, input: input, before: before, fingerprint: .init(after), page: page,
                expiresAt: .now.addingTimeInterval(reviewLifetime))
            squelchGrant = reading.id
            return reading
        } catch {
            if entered, phase == .live { try? await returnFromSquelch(slot: slot) }
            if !restorationAttempted, phase == .live { try? await restoreSquelchBand(slot: slot, original: .init(live), hardware: hardware) }
            throw error
        }
    }
    func applySquelch(_ review: FerriteSquelchReview) async throws {
        let reading = review.reading, slot = review.reading.input.slot
        guard squelchGrant == reading.id else { throw FerriteSquelchError.changed }
        squelchGrant = nil // Single use, even if preflight refuses.
        func validate() throws {
            guard (0...9).contains(review.level), Date.now < reading.expiresAt, reading.sessionID == id,
                  reading.context == tuningContext, reading.radioID == tuningRadioID?(),
                  reading.hardwareIdentity == identity?.hardwareIdentity, reading.endpointID == endpoint.id,
                  phase == .live else { throw FerriteSquelchError.changed }
        }
        try validate()
        try await beginOperation(); defer { finishOperation() }
        guard let acquireTuningControl else { throw FerriteTuningError.unavailable }
        controlLease = try acquireTuningControl(reading.radioID)
        let (_,live,before) = try await squelchSlot(slot)
        let home = try await squelchUI(slot: live.activeSlot)
        guard before == reading.before, FerriteTuningFingerprint(live) == reading.fingerprint,
              home.screen == "Home", home.monitoredSlots.isEmpty else { throw FerriteSquelchError.changed }
        try Task.checkCancellation(); try validate()
        var entered = false, submitted = false, restorationAttempted = false
        do {
            if live.activeSlot != slot { try await selectSquelchBand(slot, expected: reading.fingerprint, hardware: reading.hardwareIdentity) }
            entered = true; try await squelchKey(FerriteSquelchKey.menu)
            let quick = try await squelchUI(slot: slot)
            guard quick == reading.page else { throw FerriteSquelchError.changed }
            // Recheck binary identity/tuning after entering the expected menu.
            let (_,current,slotRead) = try await squelchSlot(slot)
            guard slotRead.sameSettings(as: before), current.activeSlot == slot, FerriteTuningFingerprint(current).sameSettings(as: reading.fingerprint),
                  try await squelchUI(slot: slot) == quick else { throw FerriteSquelchError.changed }
            try Task.checkCancellation(); try validate()
            let delta = review.level - reading.level
            if delta != 0 {
                submitted = true
                try await squelchKey([0x81,UInt8(bitPattern: Int8(delta))])
            }
            let after = try await squelchUI(slot: slot)
            guard after.screen == "Quick", after.level == review.level,
                  Array(after.rows.dropFirst()) == Array(quick.rows.dropFirst()) else { throw FerriteSquelchError.uncertain }
            try await returnFromSquelch(slot: slot); entered = false
            restorationAttempted = true
            try await restoreSquelchBand(slot: slot, original: reading.fingerprint, hardware: reading.hardwareIdentity)
            let (_,last,readback) = try await squelchSlot(slot)
            guard readback == reading.before, FerriteTuningFingerprint(last) == reading.fingerprint else { throw FerriteSquelchError.uncertain }
        } catch {
            if entered, phase == .live { try? await returnFromSquelch(slot: slot) }
            if !restorationAttempted, phase == .live { try? await restoreSquelchBand(slot: slot, original: reading.fingerprint, hardware: reading.hardwareIdentity) }
            if submitted { throw FerriteSquelchError.uncertain }
            throw error
        }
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
    func invalidateAPRSSetup() { aprsContext = UUID(); aprsReviewGrant = nil }
    private func command(_ command: FerriteAPRSCommand) async throws -> String {
        try Task.checkCancellation()
        guard phase == .live, operationActive, pending == nil, reply == nil, hello?.supportsLineCommands == true,
              command.isRead || controlLease != nil else { throw FerriteAPRSSetupError.unavailable }
        let response: [UInt8] = try await withCheckedThrowingContinuation { completion in
            reply = { completion.resume(with: $0) }
            sendFrame(.aprsCommand, payload: Array(command.line.utf8))
        }
        let value = try command.value(response)
        let expected: String?
        switch command { case .get: expected = nil; case .modeOff: expected = "Off"; case .modeKISS: expected = "KISS"; case .port(let port): expected = port.rawValue; case .cableLink: expected = "Link" }
        if let expected, expected != value { throw FerriteAPRSSetupError.unverified }
        return value
    }
    private func readAPRSRecord() async throws -> FerriteAPRSRecord {
        var bytes: [UInt8] = [], total: Int?
        repeat {
            try Task.checkCancellation()
            let offset = bytes.count
            let reply = try await exchange(.aprsRead, payload: [5, 0, 0, UInt8(truncatingIfNeeded: offset), UInt8(offset >> 8), 200])
            guard reply.count >= 2 else { throw FerriteError.malformed }
            let reported = Int(reply[0]) | Int(reply[1]) << 8
            guard (24...512).contains(reported), total == nil || total == reported,
                  reply.count == 2 + min(200, reported - offset), reported >= offset else { throw FerriteError.malformed }
            total = reported; bytes += reply.dropFirst(2)
        } while bytes.count < (total ?? 0)
        return try FerriteAPRSRecord(bytes)
    }
    private func freshAPRSSnapshot() async throws -> FerriteAPRSSnapshot {
        try Task.checkCancellation()
        guard let expected = identity?.hardwareIdentity, let radioID = tuningRadioID?() else { throw FerriteAPRSSetupError.unavailable }
        guard hello?.supportsLineCommands == true else { throw FerriteAPRSSetupError.commandsUnavailable }
        let info = try FerriteIdentity(try await exchange(.info))
        guard info.hardwareIdentity == expected, info.firmware == hello?.firmware else { fail(.identity); throw FerriteAPRSSetupError.changed }
        let record = try await readAPRSRecord()
        guard let mode = FerriteAPRSMode(rawValue: try await command(.get(.mode))),
              let port = FerriteKISSPort(rawValue: try await command(.get(.port))),
              let cable = FerriteCableMode(rawValue: try await command(.get(.cable))) else { throw FerriteError.malformed }
        let frequency = try FerriteAPRSInput(mhz: await command(.get(.frequency)), power: record.power)
        let frequencyHz = UInt64(frequency.frequency5kHz) * 5_000
        guard record.frequencyHz == nil || record.frequencyHz == frequencyHz else { throw FerriteAPRSSetupError.changed }
        // Capture stable settings, not a mixture spanning a front-panel edit.
        guard try await command(.get(.mode)) == mode.rawValue, try await command(.get(.port)) == port.rawValue,
              try await command(.get(.cable)) == cable.rawValue,
              try await command(.get(.frequency)) == frequency.frequencyText,
              try await readAPRSRecord() == record else { throw FerriteAPRSSetupError.changed }
        let live = try FerriteLiveState(try await exchange(.state))
        let after = try FerriteIdentity(try await exchange(.info))
        guard after == info, tuningRadioID?() == radioID, phase == .live else { throw FerriteAPRSSetupError.changed }
        publish(live)
        let snapshot = FerriteAPRSSnapshot(identity: info, record: record, mode: mode, port: port, cable: cable, frequencyHz: frequencyHz, state: live, readAt: .now)
        onAPRSSettings?(snapshot)
        return snapshot
    }
    func readAPRSSettings() async throws -> FerriteAPRSSnapshot {
        try await beginOperation(); defer { finishOperation() }
        return try await freshAPRSSnapshot()
    }
    /// User firmware omits CMD. Read its dedicated APRS record without requiring
    /// that optional capability, guessing routing, or reading a settings image.
    func readAPRSRecordSettings() async throws -> FerriteAPRSRecordReadback {
        try await beginOperation(); defer { finishOperation() }
        guard let expected = identity?.hardwareIdentity, let radioID = tuningRadioID?() else { throw FerriteAPRSSetupError.unavailable }
        let info = try FerriteIdentity(try await exchange(.info))
        guard info.hardwareIdentity == expected, info.firmware == hello?.firmware else { fail(.identity); throw FerriteAPRSSetupError.changed }
        let record = try await readAPRSRecord()
        let live = try FerriteLiveState(try await exchange(.state))
        guard try await readAPRSRecord() == record else { throw FerriteAPRSSetupError.changed }
        let after = try FerriteIdentity(try await exchange(.info))
        try Task.checkCancellation()
        guard after == info, tuningRadioID?() == radioID, phase == .live else { throw FerriteAPRSSetupError.changed }
        publish(live)
        return .init(identity: info, record: record, state: live, readAt: .now)
    }
    /// Native GPS only. Fixed/manual positions and phone-injected radio fixes
    /// are different sources and never promoted to a native radio GPS fix.
    func readGPS(for radioID: UUID, at date: Date = .now) async throws -> FerriteGPSObservation {
        try await beginOperation(); defer { finishOperation() }
        guard tuningRadioID?() == radioID, let uid = identity?.hardwareIdentity else { throw FerriteAPRSSetupError.unavailable }
        let before = try FerriteIdentity(try await exchange(.info))
        guard before.hardwareIdentity == uid, before.firmware == hello?.firmware else { fail(.identity); throw FerriteAPRSSetupError.changed }
        let bytes = try await exchange(.aprsRead, payload: [14,0,0,0,0,14])
        guard bytes.count == 16, bytes[0] == 14, bytes[1] == 0 else { throw FerriteError.malformed }
        let record = Array(bytes.dropFirst(2))
        let live = try FerriteLiveState(try await exchange(.state))
        let after = try FerriteIdentity(try await exchange(.info))
        try Task.checkCancellation()
        guard after == before, tuningRadioID?() == radioID, phase == .live else { throw FerriteAPRSSetupError.changed }
        publish(live)
        guard record[0] <= 2, record[1] <= 3, record[2] <= 4, record[3] < 6 else { throw FerriteError.malformed }
        let age = UInt16(record[12]) | UInt16(record[13]) << 8
        func coordinate(_ at: Int) -> Double {
            let raw = (0..<4).reduce(UInt32(0)) { $0 | UInt32(record[at+$1]) << ($1*8) }
            return Double(Int32(bitPattern: raw)) / 10_000_000
        }
        let position: APRSPositionFix?
        if [2,3].contains(record[2]), live.gps == 2, age <= 30 {
            position = try .init(source: .radio, provider: uid, latitude: coordinate(4), longitude: coordinate(8),
                                timestamp: date.addingTimeInterval(-Double(age)), receivedAt: date)
        } else { position = nil }
        return .init(position: position, kind: record[2], gpsStatus: live.gps,
                     satellites: live.satellites, reportedAge: age, readAt: date)
    }
    func readBeaconGPS(for radioID: UUID, at date: Date = .now) async throws -> APRSPositionFix? {
        try await readGPS(for: radioID, at: date).position
    }
    private func checkAPRSChange(_ before: FerriteAPRSSnapshot, change: FerriteAPRSReview.Change, radioID: UUID) throws {
        guard before.writable else { throw FerriteAPRSSetupError.incompatible }
        guard before.kissPort != (endpoint.kind == .usbSerial ? .cable : .bluetooth) else { throw FerriteAPRSSetupError.changed }
        if let blocker = aprsSetupBlocker?() { throw FerriteAPRSSetupError.blocked(blocker) }
        guard before.state.flags & 5 == 0, !before.state.slots.contains(where: { $0.flags & 8 != 0 }) else { throw FerriteAPRSSetupError.blocked("Unlock the radio and wait until transmitting stops before reviewing setup.") }
        guard before.mode == .off || before.mode == .kiss else { throw FerriteAPRSSetupError.blocked("Turn native APRS, Tracker or Pager off first. This setup never enables those modes.") }
        switch change {
        case .settings(let input):
            guard before.mode == .off else { throw FerriteAPRSSetupError.blocked("Return KISS to Link before changing RF settings. A separate Link endpoint can perform that reviewed handoff; a single KISS endpoint needs the radio's front-panel step.") }
            let next = try before.record.replacing(input)
            guard UInt64(input.frequency5kHz) * 5_000 != before.frequencyHz || input.power != before.record.power ||
                  (input.disableNativeBeacons && before.record.bytes[2] != 0) else { throw FerriteAPRSSetupError.blocked("No APRS settings differ. Nothing needs applying.") }
            guard !next.nativeAutomaticBeacons else { throw FerriteAPRSSetupError.blocked("Disable radio automatic beacons in this review before changing RF settings.") }
        case .handoff(let target):
            if let blocker = aprsTargetBlocker?(target) { throw FerriteAPRSSetupError.blocked(blocker) }
            _ = try target.commands(before: before, control: endpoint)
        }
    }
    func prepareAPRSSetup(_ change: FerriteAPRSReview.Change) async throws -> FerriteAPRSReview {
        let context = aprsContext; aprsReviewGrant = nil
        try await beginOperation(); defer { finishOperation() }
        let before = try await freshAPRSSnapshot()
        guard let radioID = tuningRadioID?(), context == aprsContext else { throw FerriteAPRSSetupError.changed }
        try checkAPRSChange(before, change: change, radioID: radioID)
        try Task.checkCancellation()
        let review = FerriteAPRSReview(sessionID: id, context: context, radioID: radioID, endpointID: endpoint.id,
            before: before, change: change, deadline: ContinuousClock.now.advanced(by: .seconds(reviewLifetime)), expiresAt: Date.now.addingTimeInterval(reviewLifetime))
        aprsReviewGrant = review.id; return review
    }
    private func validateAPRS(_ review: FerriteAPRSReview) throws {
        guard Date.now < review.expiresAt, ContinuousClock.now < review.deadline else { throw FerriteAPRSSetupError.expired }
        guard review.sessionID == id, review.context == aprsContext, review.endpointID == endpoint.id,
              tuningRadioID?() == review.radioID, identity?.hardwareIdentity == review.before.identity.hardwareIdentity,
              phase == .live else { throw FerriteAPRSSetupError.changed }
    }
    func applyAPRSSetup(_ review: FerriteAPRSReview) async throws -> FerriteAPRSSnapshot {
        guard aprsReviewGrant == review.id else { throw FerriteAPRSSetupError.changed }
        aprsReviewGrant = nil; try validateAPRS(review)
        try await beginOperation(); defer { finishOperation() }
        guard let acquireTuningControl else { throw FerriteAPRSSetupError.unavailable }
        if case .handoff = review.change {
            guard let acquireAPRSRouting else { throw FerriteAPRSSetupError.unavailable }
            controlLease = try acquireAPRSRouting(review.radioID)
        } else { controlLease = try acquireTuningControl(review.radioID) }
        let before = try await freshAPRSSnapshot()
        guard before.sameSettings(review.before), FerriteTuningFingerprint(before.state) == FerriteTuningFingerprint(review.before.state) else { throw FerriteAPRSSetupError.changed }
        try checkAPRSChange(before, change: review.change, radioID: review.radioID)
        try validateAPRS(review); try Task.checkCancellation()
        do {
            switch review.change {
            case .settings(let input):
                let record = try before.record.replacing(input)
                let bytes = record.bytes
                let response: [UInt8] = try await withCheckedThrowingContinuation { completion in
                    reply = { completion.resume(with: $0) }
                    sendFrame(.aprsWrite, payload: [5, 0, 0, 0, 0, UInt8(bytes.count), 0] + bytes, avoidKISS: false)
                }
                guard response.isEmpty else { throw FerriteError.malformed }
            case .handoff(let target):
                for cmd in try target.commands(before: before, control: endpoint) {
                    try validateAPRS(review); try Task.checkCancellation()
                    if cmd == .modeKISS {
                        guard try await command(.get(.port)) == target.port.rawValue,
                              try await command(.get(.mode)) == FerriteAPRSMode.off.rawValue else { throw FerriteAPRSSetupError.changed }
                    }
                    _ = try await command(cmd)
                }
            }
            let after = try await freshAPRSSnapshot()
            guard after.state.activeSlot == before.state.activeSlot,
                  after.state.flags & 1 == 0, !after.state.slots.contains(where: { $0.flags & 8 != 0 }),
                  Array(FerriteTuningFingerprint(after.state).slots.prefix(2)) == Array(FerriteTuningFingerprint(before.state).slots.prefix(2)) else { throw FerriteAPRSSetupError.unverified }
            switch review.change {
            case .settings(let input):
                let expected = try before.record.replacing(input)
                // Ferrite stores its region's default frequency as zero. Accept
                // that canonical form only with matching independent resolved
                // frequency and every other record byte exactly preserved.
                let canonical = after.record.frequency5kHz == 0 && Array(after.record.bytes.dropFirst(2)) == Array(expected.bytes.dropFirst(2))
                guard (after.record == expected || canonical), after.frequencyHz == UInt64(input.frequency5kHz) * 5_000,
                      after.mode == before.mode, after.port == before.port, after.cable == before.cable else { throw FerriteAPRSSetupError.unverified }
            case .handoff(let target):
                guard after.record == before.record, after.frequencyHz == before.frequencyHz,
                      target.kiss ? after.kissPort == target.port : after.kissPort != target.port,
                      target != .usbLink || after.cable == .link else { throw FerriteAPRSSetupError.unverified }
                if target.kiss {
                    guard after.state.slots[2].flags & 16 != 0, after.state.slots[2].frequencyHz == after.frequencyHz else { throw FerriteAPRSSetupError.unverified }
                }
            }
            return after
        } catch {
            // Once a command was submitted, no retry, compensating command or
            // automatic reconnect may guess whether routing/settings changed.
            throw FerriteAPRSSetupError.unverified
        }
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

/// Packet ownership is reported by the Mac packet receiver; Link never polls a
/// KISS-owned endpoint. A packet stream cannot verify a hardware identity.
struct FerritePacketActivity: Equatable {
    var connected: Bool
    var stopping: Bool
    var packetCount: Int
    var lastDataAt: Date?
    var lastPacketAt: Date?
    var status: String
    var beaconTransmitEnabled = false
    var beaconHandoffs = 0
    var beaconRecoveryRequired = false
    var messageTransmitEnabled = false
    var automaticAcknowledgements = false
    var messageHandoffs = 0
    var acknowledgementHandoffs = 0
}

/// Privacy-safe GNSS activity; positions stay in the observing feature.
struct FerriteGPSActivity: Equatable {
    enum Phase: String { case waiting = "Waiting for fix", fix = "GPS fix", stale = "Fix expired" }
    let ownerID: UUID
    let readCount: Int
    let lastReadAt: Date?
    let fixAt: Date?
    var phase: Phase = .waiting
    var status = "Waiting for radio GPS."
}
struct FerriteAudioActivity: Equatable {
    let ownerID: UUID
    let sampleFrames: Int
    let missingSequences: Int
    let lastAudioAt: Date?
    let recording: Bool
    let stopping: Bool
}

/// A display choice, separate from the durable radio/cable association.
struct FerriteConnectionChoice: Identifiable, Equatable {
    let endpoint: RadioEndpoint
    let name: String
    let status: String
    let savedOnly: Bool
    var id: String { endpoint.id }
    var detailTitle: String { "\(name) — \(status)" }
    var title: String { (endpoint.kind == .usbSerial ? "USB " : "Bluetooth ") + detailTitle }
}

@MainActor final class FerriteRadioHub: ObservableObject {
    static let shared = FerriteRadioHub()
    let registry: RadioRegistry
    var inventory: PhysicalRadioInventory { registry.inventory }
    var radios: [PhysicalRadio] { inventory.radios.filter { $0.driver == PhysicalRadioDriver.ferrite.rawValue } }
    @Published private(set) var candidates: [RadioEndpoint] = []
    @Published private(set) var sessions: [String: FerriteRadioSession] = [:]
    @Published private(set) var revision = 0
    @Published private(set) var packetActivities: [String: FerritePacketActivity] = [:]
    @Published private(set) var gpsActivities: [String: FerriteGPSActivity] = [:]
    @Published private(set) var audioActivities: [String: FerriteAudioActivity] = [:]

    /// Bluetooth can reconnect by verified ID without a scan. USB needs a
    /// current port, unless an existing owner still needs its controls.
    func connectionChoices(_ endpoints: [RadioEndpoint], detectedUSB: Set<String>? = nil,
                           activeEndpointID: String? = nil) -> [FerriteConnectionChoice] {
        let discovered = Set(candidates.map(\.id))
        var seen = Set<String>()
        let distinct = endpoints.filter { seen.insert($0.id).inserted }
        var current = [FerriteConnectionChoice](), saved = [FerriteConnectionChoice]()
        for kind in [RadioEndpointKind.usbSerial, .bluetoothLE] {
            let group = distinct.filter { $0.kind == kind }
            for (index, endpoint) in group.enumerated() {
                let id = endpoint.id, usb = kind == .usbSerial
                let detected = (usb ? detectedUSB ?? discovered : discovered).contains(id)
                let active = activeEndpointID == id || sessions[id]?.active == true || packetActivities[id] != nil
                    || audioActivities[id] != nil || gpsActivities[id] != nil
                let savedOnly = usb && !detected && !active
                var name = usb ? "Programming Cable" : "LE"
                // Number before filtering so showing history never renames a visible cable.
                if group.count > 1 { name += usb ? " · Port \(index + 1)" : " · Device \(index + 1)" }
                let status = active ? "In use" : savedOnly ? "Disconnected" : detected ? (usb ? "Detected" : "Available") : "Verified"
                let choice = FerriteConnectionChoice(endpoint: endpoint, name: name, status: status, savedOnly: savedOnly)
                if savedOnly { saved.append(choice) } else { current.append(choice) }
            }
        }
        return current + saved
    }

    private var gpsStopActions: [String: (ownerID: UUID, stop: () -> Void)] = [:]
    func setAudioActivity(_ activity: FerriteAudioActivity?, endpointID: String, ownerID: UUID) {
        if let activity { audioActivities[endpointID] = activity }
        else if audioActivities[endpointID]?.ownerID == ownerID { audioActivities[endpointID] = nil }
    }
    func beginGPSActivity(_ activity: FerriteGPSActivity, endpointID: String, stop: @escaping () -> Void) {
        gpsStopActions[endpointID] = (activity.ownerID, stop)
        gpsActivities[endpointID] = activity
    }
    func setGPSActivity(_ activity: FerriteGPSActivity?, endpointID: String, ownerID: UUID) {
        if let activity {
            guard activity.ownerID == ownerID else { return }
            // Only beginGPSActivity may register a new observer. Late updates
            // cannot reclaim a replacement's activity, even after it stops.
            guard gpsActivities[endpointID]?.ownerID == ownerID else { return }
            gpsActivities[endpointID] = activity
        } else if gpsActivities[endpointID]?.ownerID == ownerID {
            gpsActivities[endpointID] = nil
            if gpsStopActions[endpointID]?.ownerID == ownerID { gpsStopActions[endpointID] = nil }
        }
    }
    /// Stop only the GPS observer shown by the caller, leaving Link and APRS
    /// ownership untouched. An old banner cannot stop a replacement observer.
    @discardableResult func stopGPSActivity(endpointID: String, ownerID: UUID) -> Bool {
        guard gpsActivities[endpointID]?.ownerID == ownerID,
              let action = gpsStopActions[endpointID], action.ownerID == ownerID else { return false }
        action.stop()
        return true
    }
    @Published private(set) var usbKISSSelections: [String: UUID] = [:]
    @Published private(set) var bluetoothKISSSelections: [String: UUID] = [:]
    private let preferences: UserDefaults
    private static let kissPreferenceKey = "FerriteUSBCableKISSSelections.v1"
    private static let bluetoothKISSPreferenceKey = "FerriteBluetoothKISSSelections.v1"
    func usbKISSSelected(_ endpoint: RadioEndpoint) -> Bool {
        endpoint.kind == .usbSerial && usbKISSSelections[endpoint.id].map { $0 == radio(for: endpoint.id)?.id } == true
    }
    func kissSelected(_ endpoint: RadioEndpoint) -> Bool {
        usbKISSSelected(endpoint) || (endpoint.kind == .bluetoothLE && bluetoothKISSSelections[endpoint.id].map { $0 == radio(for: endpoint.id)?.id } == true)
    }
    func setPacketActivity(_ activity: FerritePacketActivity?, endpointID: String) {
        if activity == nil, packetActivities[endpointID] != nil, let radioID = radio(for: endpointID)?.id {
            aprsQuietUntil[radioID] = ContinuousClock.now.advanced(by: aprsQuietPeriod)
        }
        if activity != nil, let radio = radio(for: endpointID), radio.hasFerriteHardwareIdentity,
           radio.endpoints.contains(where: { $0.id == endpointID && $0.kind == .usbSerial }),
           usbKISSSelections[endpointID] != radio.id {
            usbKISSSelections[endpointID] = radio.id
            saveKISSSelections()
        }
        if activity != nil, let radio = radio(for: endpointID), radio.hasFerriteHardwareIdentity,
           radio.endpoints.contains(where: { $0.id == endpointID && $0.kind == .bluetoothLE }),
           bluetoothKISSSelections[endpointID] != radio.id {
            bluetoothKISSSelections[endpointID] = radio.id; saveKISSSelections()
        }
        packetActivities[endpointID] = activity
    }
    /// User has changed the handheld back to Link. Permit one normal read;
    /// retain the old mode hint until a verified INFO proves Link is working.
    func connectUSBLinkAfterModeChange(_ endpoint: RadioEndpoint) {
        guard endpoint.kind == .usbSerial else { return }
        connectLinkAfterModeChange(endpoint)
    }
    func connectLinkAfterModeChange(_ endpoint: RadioEndpoint) {
        guard [.usbSerial, .bluetoothLE].contains(endpoint.kind), packetActivities[endpoint.id] == nil,
              sessions[endpoint.id]?.active != true else { return }
        connect(endpoint, confirmsLink: true)
    }
    private func saveKISSSelections() {
        // Drop obsolete radio/cable associations; a moved cable is not proof
        // that its newly attached radio is in KISS.
        usbKISSSelections = usbKISSSelections.filter { key, value in radio(for: key)?.id == value }
        bluetoothKISSSelections = bluetoothKISSSelections.filter { key, value in radio(for: key)?.id == value }
        if let data = try? JSONEncoder().encode(usbKISSSelections) { preferences.set(data, forKey: Self.kissPreferenceKey) }
        if let data = try? JSONEncoder().encode(bluetoothKISSSelections) { preferences.set(data, forKey: Self.bluetoothKISSPreferenceKey) }
    }
    var inventoryProblem: Bool { registry.storageProblem }
    let bluetooth = FerriteBluetoothDiscovery()
    var makeUSB: ((RadioEndpoint) -> (any RadioByteTransport)?)?
    var makeBluetooth: (RadioEndpoint) -> any RadioByteTransport = { FerriteBLETransport(identifier: String($0.id.dropFirst("ble:".count))) }
    private var registryObservation: AnyCancellable?
    private var leases: [String: UUID] = [:]
    var aprsQuietPeriod: Duration = .seconds(8)
    private var aprsQuietUntil: [UUID: ContinuousClock.Instant] = [:]
    func aprsWriteBlocker(radioID: UUID) -> String? {
        if sessions.values.contains(where: { $0.cableAudioOwner != nil && radio(for: $0.endpoint.id)?.id == radioID }) {
            return "Stop this radio's USB cable audio before changing APRS settings or port routing."
        }
        if packetActivities.keys.contains(where: { radio(for: $0)?.id == radioID }) { return "Stop this radio's APRS receiver first. Queued messages, ACKs and beacon reviews must be cancelled before setup changes." }
        if let until = aprsQuietUntil[radioID], ContinuousClock.now < until { return "Waiting for the radio's last queued KISS frame to settle. Wait a few seconds, then review again." }
        return nil
    }
    private func observedAPRS(_ snapshot: FerriteAPRSSnapshot, session: FerriteRadioSession) {
        guard let radio = radio(for: session.endpoint.id), snapshot.identity.hardwareIdentity == radio.hardwareIdentity else { return }
        for endpoint in radio.endpoints where [.usbSerial, .bluetoothLE].contains(endpoint.kind) {
            let selected = snapshot.kissPort == (endpoint.kind == .usbSerial ? .cable : .bluetooth)
            if endpoint.kind == .usbSerial { usbKISSSelections[endpoint.id] = selected ? radio.id : nil }
            else { bluetoothKISSSelections[endpoint.id] = selected ? radio.id : nil }
        }
        saveKISSSelections(); changed()
    }

    init(defaults: UserDefaults = .standard, registry: RadioRegistry? = nil) {
        preferences = defaults
        self.registry = registry ?? RadioRegistry.using(defaults)
        if let data = defaults.data(forKey: Self.kissPreferenceKey), data.count <= 600_000,
           let saved = try? JSONDecoder().decode([String: UUID].self, from: data), saved.count <= 512,
           saved.keys.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 1024 }) {
            usbKISSSelections = saved.filter { key, value in self.registry.radio(for: key)?.id == value }
        }
        if let data = defaults.data(forKey: Self.bluetoothKISSPreferenceKey), data.count <= 600_000,
           let saved = try? JSONDecoder().decode([String: UUID].self, from: data), saved.count <= 512,
           saved.keys.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 1024 }) {
            bluetoothKISSSelections = saved.filter { key, value in self.registry.radio(for: key)?.id == value }
        }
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
        connect(endpoint, confirmsLink: false)
    }
    private func connect(_ endpoint: RadioEndpoint, confirmsLink: Bool) {
        guard packetActivities[endpoint.id] == nil,
              !kissSelected(endpoint) || confirmsLink else { return }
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
        session.acquireAPRSRouting = { [weak self] radioID in
            guard let self, let parent = self.leases[endpoint.id] else { throw FerriteAPRSSetupError.unavailable }
            return try self.registry.acquireFerriteRouting(parentID: parent, expectedRadioID: radioID)
        }
        session.aprsSetupBlocker = { [weak self] in
            guard let self, let radioID = self.radio(for: endpoint.id)?.id else { return "Radio identity is unavailable." }
            return self.aprsWriteBlocker(radioID: radioID)
        }
        session.aprsTargetBlocker = { [weak self] target in
            guard let self, let radio = self.radio(for: endpoint.id) else { return "Radio identity is unavailable." }
            let targets = Set(radio.endpoints.filter { $0.kind == target.kind }.map(\.id))
            if self.registry.leases.contains(where: { targets.contains($0.endpointID) }) {
                return "Stop the target port's session and wait for it to close before changing its routing. Keep the separate control Link connected."
            }
            return nil
        }
        session.onAPRSSettings = { [weak self, weak session] snapshot in
            guard let self, let session, self.sessions[endpoint.id] === session else { return }
            self.observedAPRS(snapshot, session: session)
        }
        let connection: DiagnosticConnection = endpoint.kind == .usbSerial ? .ferriteUSB : .ferriteBluetooth
        RadioDiagnosticEvents.shared.record(.connectRequested, for: connection)
        session.onIdentity = { [weak self, weak session] info in
            guard let self, self.sessions[endpoint.id] === session, !self.inventoryProblem else { throw FerriteError.inventory }
            guard let identity = info.hardwareIdentity else { throw FerriteError.identity }
            var verifiedEndpoint = endpoint
            verifiedEndpoint.capabilities = [.liveState, .control, .packets]
            _ = try self.registry.identify(endpoint: verifiedEndpoint, driver: .ferrite, identity: identity,
                name: "Radtel RT-950 Pro", firmware: info.firmware, evidence: .reportedHardware, leaseID: self.leases[endpoint.id])
            if self.kissSelected(endpoint) {
                self.usbKISSSelections[endpoint.id] = nil; self.bluetoothKISSSelections[endpoint.id] = nil
                self.saveKISSSelections()
            }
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
        for session in sessions.values { session.invalidateTuning(); session.tuning.cancelReview(); session.squelch.dismiss(); session.aprsSetup.interrupt() }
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
