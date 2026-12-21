import AppKit
import Combine
import Foundation

/// A read-only subscriber to an already verified app-owned Link. Setup keeps
/// ownership of the transport: stopping GNSS never closes a shared Link or APRS.
@MainActor final class RadtelGPS: ObservableObject {
    let hub: FerriteRadioHub
    @Published private(set) var active = false
    @Published private(set) var failed = false
    @Published private(set) var status = "Choose a Radtel Link connection opened in Receiver Setup."
    @Published private(set) var observation: FerriteGPSObservation?
    @Published private(set) var fix: APRSPositionFix?
    @Published private(set) var readCount = 0
    @Published private(set) var endpoint: RadioEndpoint?
    private(set) var lastReadAt: Date?
    private var session: FerriteRadioSession?
    private var radioID: UUID?
    private var provider: String?
    private var ownerID = UUID()
    private var activityPhase = FerriteGPSActivity.Phase.waiting
    private var loop: Task<Void, Never>?
    private var phaseObserver: AnyCancellable?
    private var sleepObserver: AnyCancellable?
    private var reading = false
    private var generation = UUID()
    private let now: () -> Date
    private let clockNow: () -> ContinuousClock.Instant
    private var receivedAt: ContinuousClock.Instant?
    private let startsTimer: Bool
    var onUpdate: (() -> Void)?

    init(hub: FerriteRadioHub? = nil, startsTimer: Bool = true,
         now: @escaping () -> Date = Date.init,
         clockNow: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.hub = hub ?? .shared; self.startsTimer = startsTimer; self.now = now; self.clockNow = clockNow
        sleepObserver = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification)
            .sink { [weak self] _ in self?.stop(reason: "Mac sleep ended Radtel GPS listening. Start Listening again when ready.") }
    }

    func blocker(for endpoint: RadioEndpoint?) -> String? {
        guard let endpoint, [.usbSerial, .bluetoothLE].contains(endpoint.kind),
              let radio = hub.radio(for: endpoint.id), radio.hasFerriteHardwareIdentity else {
            return "Connect and identify the Radtel in Receiver Setup first."
        }
        if hub.packetActivities[endpoint.id] != nil {
            return "This connection is carrying KISS APRS. Use the other transport's Link for GPS, or stop APRS and change this port to Link on the handheld."
        }
        guard let session = hub.sessions[endpoint.id], session.phase == .live else {
            if hub.sessions[endpoint.id]?.phase == .pin { return "Complete Bluetooth PIN authentication in Receiver Setup first." }
            return hub.kissSelected(endpoint)
                ? "Last selected: KISS. Return this port to Link on the handheld, then connect it in Receiver Setup."
                : "Open this USB or Bluetooth Link in Receiver Setup first. GNSS Lab shares that connection."
        }
        guard session.identity?.hardwareIdentity == radio.hardwareIdentity, session.state?.isFresh(at: now()) == true else {
            return "Waiting for a current, identity-verified Link state. Check Receiver Setup."
        }
        return nil
    }

    func start(_ endpoint: RadioEndpoint) {
        guard !active else { return }
        self.endpoint = endpoint; observation = nil; fix = nil; readCount = 0; lastReadAt = nil
        if let reason = blocker(for: endpoint) { status = reason; failed = true; onUpdate?(); return }
        guard let session = hub.sessions[endpoint.id], let radio = hub.radio(for: endpoint.id) else { return }
        self.endpoint = endpoint; self.session = session; radioID = radio.id; provider = radio.hardwareIdentity
        ownerID = UUID(); generation = UUID(); active = true; failed = false; reading = false
        observation = nil; fix = nil; receivedAt = nil; readCount = 0; lastReadAt = nil
        activityPhase = .waiting
        status = "Reading Radtel GPS through the existing \(endpoint.kind == .usbSerial ? "USB" : "Bluetooth") Link…"
        publishActivity(registerStop: true)
        RadioDiagnosticEvents.shared.record(.gpsStarted, for: connection)
        phaseObserver = session.$phase.sink { [weak self] phase in
            guard phase != .live else { return }
            self?.stop(reason: "The Radtel Link ended. Reconnect in Receiver Setup, then start GPS again.", failure: true)
        }
        onUpdate?()
        guard startsTimer else { return }
        let token = generation
        loop = Task { [weak self] in
            var nextRead = ContinuousClock.now
            while !Task.isCancelled, let self, self.active, self.generation == token {
                self.expire()
                if ContinuousClock.now >= nextRead {
                    await self.poll()
                    nextRead = ContinuousClock.now.advanced(by: .seconds(5))
                }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    var connection: DiagnosticConnection { endpoint?.kind == .bluetoothLE ? .ferriteBluetooth : .ferriteUSB }

    func poll() async {
        guard active, !reading, let session, let radioID, let endpoint else { return }
        expire()
        guard hub.sessions[endpoint.id] === session, session.phase == .live,
              hub.radio(for: endpoint.id)?.id == radioID, session.identity?.hardwareIdentity == provider else {
            stop(reason: "The selected Radtel connection or identity changed. Start GPS again after checking Receiver Setup.", failure: true); return
        }
        // Tuning, setup and other GPS subscribers serialize through the same
        // session. Wait for its current operation instead of adding a writer.
        guard !session.operationBusy else { return }
        let token = generation
        let readStarted = clockNow()
        reading = true
        defer { if generation == token { reading = false } }
        do {
            let value = try await session.readGPS(for: radioID, at: now())
            guard active, generation == token, hub.sessions[endpoint.id] === session else { return }
            observation = value; receivedAt = readStarted; fix = value.position
            readCount = min(1_000_000_000, readCount + 1); lastReadAt = now()
            failed = false; status = value.detail
            activityPhase = value.position != nil ? .fix :
                (value.gpsStatus == 2 && [2, 3].contains(value.kind) && value.reportedAge > 30 ? .stale : .waiting)
            expire(); publishActivity(); onUpdate?()
        } catch {
            guard active, generation == token else { return }
            // A corrupt/refused record is not a reason to reopen, retry a PIN,
            // change modes or preserve the previous position as current.
            stop(reason: "Radtel GPS read stopped. Check the Link connection and GPS in Receiver Setup, then start again.", failure: true)
        }
    }

    func expire() {
        guard active, let fix else { return }
        let wallAge = now().timeIntervalSince(fix.timestamp)
        let elapsed = receivedAt.map { $0.duration(to: clockNow()) } ?? .seconds(31)
        let ageAtRead = observation.map { Double($0.reportedAge) } ?? 31
        if wallAge < -3 || wallAge > 30 || elapsed > .seconds(max(0, 30 - ageAtRead)) ||
            session?.state?.isFresh(at: now()) != true {
            self.fix = nil
            activityPhase = .stale
            status = "Radtel GPS fix is no longer current. Waiting for a fresh radio fix."
            publishActivity(); onUpdate?()
        }
    }

    func stop(reason: String = "Radtel GPS listening stopped. The shared Link and APRS connections were left running.", failure: Bool = false) {
        guard active else { return }
        let endpointID = endpoint?.id
        active = false; generation = UUID(); reading = false
        loop?.cancel(); loop = nil; phaseObserver = nil
        fix = nil; observation = nil; receivedAt = nil
        session = nil; radioID = nil; provider = nil
        failed = failure; status = reason
        if let endpointID { hub.setGPSActivity(nil, endpointID: endpointID, ownerID: ownerID) }
        RadioDiagnosticEvents.shared.record(failure ? .connectionLost : .stopped, for: connection)
        onUpdate?()
    }

    private func publishActivity(registerStop: Bool = false) {
        guard active, let endpoint else { return }
        let owner = ownerID, endpointID = endpoint.id
        let activity = FerriteGPSActivity(ownerID: owner, readCount: readCount, lastReadAt: lastReadAt, fixAt: fix?.timestamp,
                                         phase: activityPhase, status: status)
        if registerStop {
            hub.beginGPSActivity(activity, endpointID: endpointID) { [weak self] in
                guard let self, self.active, self.ownerID == owner, self.endpoint?.id == endpointID else { return }
                self.stop()
            }
        } else {
            hub.setGPSActivity(activity, endpointID: endpointID, ownerID: owner)
        }
    }
}
