#if os(macOS)
import AppKit
#else
import UIKit
#endif
import Combine
import Foundation

/// One app-owned KISS session per physical radio, over USB or direct BLE:
/// receive-only by default, with separately enabled,
/// single-use reviewed beacons and bounded two-way messages. Never sends setup/PTT commands.
@MainActor final class RadtelAPRS: ObservableObject {
    enum Phase: String { case stopped = "Stopped", starting = "Opening connection", listening = "Listening", stopping = "Stopping", attention = "Needs attention" }
    static let setupGuide = "For USB Connect & Read, first turn KISS off and explicitly set Cable Port to Link (0 9 2 3), rather than Auto. Identify the Radtel in Receiver Setup, then stop that USB state session. On Ferrite select KISS (0 5 3) and Cable as the KISS port (0 5 8), with the desired APRS frequency and modem settings. Start USB KISS here at 115200 baud. USB then carries packets instead of Link state/tuning; Bluetooth Link can remain connected independently. To return to USB state/tuning, stop reception, turn KISS off on the radio and explicitly select Cable Port → Link again. Stopping Skywave does not change the radio’s KISS setting."
    static let bluetoothSetupGuide = "First turn KISS off and verify this Bluetooth endpoint with Scan Bluetooth → Connect & Read in Receiver Setup. Stop that Bluetooth Link session. On Ferrite enable Bluetooth, select APRS mode → KISS (0 5 3) and KISS port → Bluetooth (0 5 8), then choose the verified Bluetooth connection here. No separate macOS pairing step or B.B. Link is needed. Bluetooth carries raw packets instead of Link state/tuning; USB Link can remain independent. Before returning Bluetooth to Connect & Read, stop APRS and turn KISS off on the radio (or move its port to Cable). Skywave does not change radio settings, send Link probes in KISS, or reconnect automatically."
    let radioID: UUID
    let tools: APRSLocalToolsStore
    let inbox: APRSMessageInbox
    let hub: FerriteRadioHub
    let navigation: APRSBeaconNavigation
    let sentBeaconHistory: APRSSentBeaconHistoryStore
    private var sentHistoryObservation: AnyCancellable?
    private var beaconHistoryAttempt: (writeID: UUID, historyID: UUID)?
    private var navigationObservation: AnyCancellable?
    private var positionObservation: AnyCancellable?
    @Published private(set) var phase = Phase.stopped
    @Published private(set) var status = "Select KISS and its USB / Bluetooth port on the radio, then start reception."
    @Published private(set) var endpointID: String?
    @Published private(set) var packetCount = 0
    @Published private(set) var lastPacketAt: Date?
    @Published private(set) var beaconTransmitEnabled = false
    @Published private(set) var beaconWriteCapable = false
    @Published private(set) var beaconSending = false
    @Published private(set) var beaconPreview: RadtelBeaconReview?
    @Published private(set) var beaconResult: String?
    @Published private(set) var beaconHandoffs = 0
    @Published private(set) var beaconRecoveryRequired: Bool
    @Published private(set) var messageTransmitEnabled = false
    @Published private(set) var automaticAcknowledgements = false
    @Published private(set) var messageSending = false
    @Published private(set) var messageHandoffs = 0
    @Published private(set) var acknowledgementHandoffs = 0
    @Published private(set) var waitingMessageWrites = 0
    @Published private(set) var messageResult: String?
    @Published var beaconDraft: APRSBeaconDraft { didSet {
        let templateChanged = beaconDraft.callsign != oldValue.callsign || beaconDraft.path != oldValue.path || beaconDraft.symbol != oldValue.symbol || beaconDraft.comment != oldValue.comment
        if templateChanged { navigation.disarm("Beacon fields changed; review the movement session again.") }
        if beaconDraft != oldValue { cancelBeaconReview(); cancelQueuedBeacon(includeAutomatic: templateChanged || navigation.source == .manual) }
        let prefix = "radtel.\(radioID.uuidString).manualBeacon."
        preferences.set(beaconDraft.symbol, forKey: prefix + "symbol")
        preferences.set(beaconDraft.comment, forKey: prefix + "comment")
        if navigation.source == .manual {
            preferences.set(beaconDraft.latitude, forKey: prefix + "latitude"); preferences.set(beaconDraft.longitude, forKey: prefix + "longitude")
        }
        if beaconDraft.callsign != oldValue.callsign || beaconDraft.path != oldValue.path { stationChanged() }
    } }
    private(set) var byteCount = 0
    private(set) var lastDataAt: Date?
    var onChange: (() -> Void)?
    private let usbProvider: RadtelUSBProvider?
    private var channel: (any RadtelPacketConnection)?
    @Published private(set) var foreground = true
    let requiresForegroundTransmit: Bool
    var connectionID: UUID? { run }
    var messageAccessID: UUID { messagePermission }
    private(set) var beaconAccessID = UUID()
    private let makeBluetooth: @MainActor (RadioEndpoint) -> any RadioByteTransport
    private let preferences: UserDefaults
    private let registry: RadioRegistry
    private let now: () -> Date
    private let isForeground: @MainActor () -> Bool
    private let reviewLifetime: TimeInterval
    private let minimumBeaconInterval: TimeInterval
    private let beaconRecoveryKey: String
    private var observationLease: UUID?
    private var packetWrite: RadtelPacketWrite?
    private var packetCompletion: CheckedContinuation<Void, Error>?
    private var messageWaiters: [UUID] = []
    private var messagePermission = UUID()
    private var acknowledgementPermission = UUID()
    private var stationContext = UUID()
    private let messageWriteLifetime: Duration
    private let packetWriteInterval: Duration
    private var lastPacketWriteAt: ContinuousClock.Instant?
    private var lastBeaconAttempt: Date?
    private var worker: Task<Void, Never>?
    private var run: UUID?
    private var parser = APRSPacketInput(source: .radtel)
    var active: Bool { worker != nil }
    var connected: Bool { phase == .listening }
    var accessLabel: String {
        let access = [beaconTransmitEnabled ? "Reviewed beacons" : nil,
                      messageTransmitEnabled ? "Messages" : nil, automaticAcknowledgements ? "Auto ACKs" : nil].compactMap { $0 }
        return access.isEmpty ? "Receive only" : access.joined(separator: " · ") + " enabled"
    }
    var messageStationLocked: Bool { inbox.hasPending || beaconSending || messageSending || beaconPreview != nil }
    var radio: PhysicalRadio? { hub.radios.first { $0.id == radioID } }
    var usbEndpoints: [RadioEndpoint] { radio?.endpoints.filter { $0.kind == .usbSerial } ?? [] }
    var packetEndpoints: [RadioEndpoint] { radio?.endpoints.filter { [.usbSerial, .bluetoothLE].contains($0.kind) } ?? [] }
    /// Remote can ask about connections before any Mac setup window has opened.
    /// Enumerate serial ports once per snapshot, independent of saved inventory size.
    var packetConnectionChoices: [FerriteConnectionChoice] {
        let endpoints = packetEndpoints
        var detected = Set<String>()
        if let usbProvider, endpoints.contains(where: { $0.kind == .usbSerial }) {
            detected = usbProvider.detectedIDs?() ?? Set(endpoints.filter {
                $0.kind == .usbSerial && usbProvider.available($0.id)
            }.map(\.id))
        }
        return hub.connectionChoices(endpoints, detectedUSB: detected, activeEndpointID: active ? endpointID : nil)
    }
    var usesBluetooth: Bool { packetEndpoints.first { $0.id == endpointID }?.kind == .bluetoothLE }
    var transportLabel: String { usesBluetooth ? "Bluetooth" : "USB" }
    var transmitRoute: APRSTransmitRoute? {
        guard connected else { return nil }
        return .init(via: .init(kind: usesBluetooth ? .radtelBluetooth : .radtelUSB, radioID: radioID),
            callsign: beaconDraft.callsign, path: beaconDraft.path, connection: connectionID)
    }
    var diagnosticConnection: DiagnosticConnection { usesBluetooth ? .ferriteBluetooth : .ferriteUSB }
    var packetSetupSummary: APRSSetupSummary {
        var summary = APRSSetupSummary(callsign: beaconDraft.callsign, path: beaconDraft.path,
            transport: connectionHealth.transport, connected: connected, transmitAccess: accessLabel,
            packetMode: "KISS · selected connection",
            note: "KISS carries packets and cannot read frequency, modem, power or routing. Check these on the handheld, or explicitly read APRS settings on a separate verified Link for this radio.")
        let readings = hub.sessions.values.compactMap { session -> (FerriteRadioSession, FerriteAPRSRecordReadback)? in
            guard session.phase == .live, hub.radio(for: session.endpoint.id)?.id == radioID,
                  let reading = session.aprsSetup.recordReadback,
                  reading.identity.hardwareIdentity == radio?.hardwareIdentity,
                  reading.identity.hardwareIdentity == session.identity?.hardwareIdentity else { return nil }
            return (session, reading)
        }
        if let (session, reading) = readings.max(by: { $0.1.readAt < $1.1.readAt }) {
            summary.frequencyHz = session.aprsSetup.snapshot?.frequencyHz ?? reading.record.frequencyHz
            summary.power = ["Low", "Mid", "High"][reading.record.power]
            summary.readAt = reading.readAt
            summary.settingsSource = "APRS settings last read on this radio's separate \(session.endpoint.kind == .usbSerial ? "USB" : "Bluetooth") Link"
            if let settings = session.aprsSetup.snapshot {
                summary.packetMode = "\(settings.mode.rawValue) · \(settings.port.rawValue) port · last read"
            }
            summary.note = "The Link read is separate from the KISS packet connection. Modem/speed is not verified by this summary; confirm it on the handheld. Radio-native station/path settings are separate from the outgoing app fields."
            if summary.frequencyHz == nil { summary.note += " The APRS record selects a region default; its resolved RF frequency is unknown." }
        }
        return summary
    }
    var connectionHealth: APRSConnectionHealth {
        #if os(iOS)
        let transport = "iPhone → Radtel Bluetooth"
        #else
        let transport = "Mac → Radtel \(transportLabel)"
        #endif
        let state: APRSConnectionHealth.Phase = switch phase {
        case .stopped: .stopped
        case .starting: .connecting
        case .listening: .connected
        case .stopping: .closing
        case .attention: .attention
        }
        return .init(transport: transport, phase: state, lastBytesAt: lastDataAt,
            packetCount: packetCount, lastPacketAt: lastPacketAt,
            waitingMessages: inbox.records.filter { $0.delivery == .waiting }.count,
            peerReceipt: inbox.peerReceipt.flatMap { $0.localStation == (try? APRSAddress(beaconDraft.callsign))?.text ? $0 : nil })
    }

    init(radioID: UUID, hub: FerriteRadioHub? = nil, preferences: UserDefaults = .standard,
         usbProvider: RadtelUSBProvider? = nil,
         makeBluetooth: @escaping @MainActor (RadioEndpoint) -> any RadioByteTransport = {
             FerriteBLETransport(identifier: String($0.id.dropFirst(4)), waitsForConfirmedClose: true, maximumWriteBytes: 1_100)
         },
         now: @escaping () -> Date = Date.init, isForeground: @escaping @MainActor () -> Bool = { RadtelAPRSRuntime.isForeground },
         requiresForegroundTransmit: Bool = RadtelAPRSRuntime.isPhone,
         reviewLifetime: TimeInterval = 60, minimumBeaconInterval: TimeInterval = 10,
         messageRetryDelays: [Duration] = [.seconds(30), .seconds(60), .seconds(120), .seconds(120)],
         messageWriteLifetime: Duration = .seconds(30), packetWriteInterval: Duration = .seconds(6)) {
        let hub = hub ?? .shared
        self.radioID = radioID; self.hub = hub; self.preferences = preferences; registry = hub.registry
        navigation = APRSBeaconNavigation(now: now)
        self.usbProvider = usbProvider
        self.requiresForegroundTransmit = requiresForegroundTransmit
        self.makeBluetooth = makeBluetooth
        self.now = now; self.isForeground = isForeground
        self.reviewLifetime = reviewLifetime; self.minimumBeaconInterval = minimumBeaconInterval
        self.messageWriteLifetime = messageWriteLifetime
        self.packetWriteInterval = packetWriteInterval
        let namespace = "radtel.\(radioID.uuidString)"
        sentBeaconHistory = APRSSentBeaconHistoryStore(preferences: preferences, namespace: namespace, now: now)
        beaconRecoveryKey = namespace + ".beaconWriteRecovery.v1"
        beaconRecoveryRequired = preferences.bool(forKey: beaconRecoveryKey)
        beaconDraft = .init(callsign: preferences.string(forKey: namespace + ".callsign") ?? preferences.string(forKey: "aprsStationCallsign") ?? "",
                            path: preferences.string(forKey: namespace + ".path") ?? preferences.string(forKey: "aprsTransmitPath") ?? "",
                            latitude: preferences.string(forKey: namespace + ".manualBeacon.latitude") ?? "",
                            longitude: preferences.string(forKey: namespace + ".manualBeacon.longitude") ?? "",
                            symbol: preferences.string(forKey: namespace + ".manualBeacon.symbol") ?? "-",
                            comment: preferences.string(forKey: namespace + ".manualBeacon.comment") ?? "")
        inbox = APRSMessageInbox(historyURL: nil, preferences: preferences, preferenceKey: namespace + ".messages", retryDelays: messageRetryDelays)
        let watchlist = APRSWatchlist(preferences: preferences,
            notify: { APRSWatchNotifications.post($0, radioID: radioID) }, preferenceKey: namespace + ".watchlist")
        tools = APRSLocalToolsStore(origin: .radtel, inbox: inbox, preferences: preferences,
            notify: { APRSMessageNotifications.post($0, origin: $1, radioID: radioID) },
            watchlist: watchlist, storageNamespace: namespace)
        tools.localCallsign = { [weak self] in self?.beaconDraft.callsign ?? "" }
        navigationObservation = navigation.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        sentHistoryObservation = sentBeaconHistory.objectWillChange.sink { [weak self] in self?.objectWillChange.send(); self?.onChange?() }
        positionObservation = navigation.$fix.sink { [weak self] fix in
            guard let self, let fix, self.navigation.source != .manual else { return }
            self.beaconDraft.latitude = fix.latitudeText; self.beaconDraft.longitude = fix.longitudeText
        }
        #if os(macOS)
        navigation.radioProvider = { [weak self] in
            guard let self, let session = self.hub.sessions.values.first(where: {
                $0.phase == .live && self.hub.radio(for: $0.endpoint.id)?.id == self.radioID
            }) else { throw APRSOperationError.invalid("Keep a separate verified Link connected to read this radio's GPS. KISS cannot provide it.") }
            return try await session.readBeaconGPS(for: self.radioID)
        }
        navigation.radioUnavailable = "Radio GPS needs a separate, already connected Link for this same Radtel. No connection or menu change is made automatically. A phone's sole Bluetooth KISS connection cannot also read Link GPS."
        #else
        navigation.radioUnavailable = "Native radio GPS is unavailable while this phone's sole Bluetooth connection carries KISS. Choose this device's location for movement beaconing. No Mac GPS relay or automatic mode switch is enabled."
        #endif
    }
    deinit {
        worker?.cancel()
        if let write = packetWrite, write.cancel() {
            // An owner destroyed without orderly Stop retains conservative
            // recovery evidence. Normal queued cancellation clears it first.
            registry.release(write.controlLease)
            packetCompletion?.resume(throwing: CancellationError())
        }
    }

    func startBlocker(endpointID: String, detectedUSBIDs: Set<String>? = nil) -> String? {
        guard !active else { return "Stop the existing Radtel APRS session before changing connections." }
        guard !hub.inventoryProblem else { return RadioRegistryError.inventory.localizedDescription }
        guard let radio, radio.hasFerriteHardwareIdentity,
              let endpoint = packetEndpoints.first(where: { $0.id == endpointID }),
              endpoint.identityKey == radio.hardwareIdentity else {
            return "Verify this radio and the selected endpoint with Connect & Read in Receiver Setup first."
        }
        if endpoint.kind == .bluetoothLE {
            guard endpoint.id.hasPrefix("ble:"), UUID(uuidString: String(endpoint.id.dropFirst(4))) != nil else {
                return "Scan and verify the radio's Bluetooth endpoint in Receiver Setup first."
            }
        } else if (detectedUSBIDs?.contains(endpointID) ?? usbProvider?.available(endpointID)) != true {
            return "The previously verified programming cable is not connected. Check USB in Receiver Setup."
        }
        if hub.registry.blocker(endpointID: endpointID, driver: .ferrite, access: .observation) != nil {
            return "This endpoint is in use. Stop its Link/APRS session before selecting KISS on this connection."
        }
        if hub.packetActivities.keys.contains(where: { hub.radio(for: $0)?.id == radioID }) {
            return "This radio already has an APRS connection. Stop it before switching USB / Bluetooth."
        }
        return nil
    }

    func start(endpointID: String, confirmsCableAndKISS: Bool, allowBeaconTransmit: Bool = false, allowMessageTransmit: Bool = false, selectAPRSInputSource: Bool = true) {
        guard !active else { return }
        guard !requiresForegroundTransmit || (foreground && isForeground()) else { status = "Return to Skywave to start a connection."; return }
        guard confirmsCableAndKISS else { status = "Confirm the selected radio, cable and KISS mode before starting."; return }
        if let blocker = startBlocker(endpointID: endpointID) { status = blocker; return }
        if allowBeaconTransmit || allowMessageTransmit, beaconRecoveryRequired { status = "Resolve the uncertain packet write in Messages or Beacon before enabling transmit again."; return }
        guard let endpoint = packetEndpoints.first(where: { $0.id == endpointID }) else { return }
        let registry = hub.registry
        let lease: UUID
        do { lease = try registry.acquire(endpointID: endpointID, driver: .ferrite, access: .observation) }
        catch { status = error.localizedDescription; return }
        guard registry.radio(for: endpointID)?.id == radioID else {
            registry.release(lease); status = "The cable association changed. Select and confirm the radio again."; return
        }
        let token = UUID()
        observationLease = lease
        run = token; self.endpointID = endpointID; phase = .starting
        beaconWriteCapable = allowBeaconTransmit || allowMessageTransmit; beaconTransmitEnabled = allowBeaconTransmit
        messagePermission = UUID(); acknowledgementPermission = UUID()
        messageTransmitEnabled = allowMessageTransmit; automaticAcknowledgements = false
        messageHandoffs = 0; acknowledgementHandoffs = 0; messageResult = nil
        messageWaiters = []; waitingMessageWrites = 0
        lastPacketWriteAt = nil
        beaconHandoffs = 0; beaconResult = nil; beaconPreview = nil; lastBeaconAttempt = nil
        packetCount = 0; byteCount = 0; lastDataAt = nil; lastPacketAt = nil
        inbox.beginConnection()
        parser = .init(source: .radtel); tools.beginSession()
        status = "Opening \(transportLabel) KISS · \(accessLabel.lowercased())."
        let writable = allowBeaconTransmit || allowMessageTransmit
        let connection: any RadtelPacketConnection
        if endpoint.kind == .bluetoothLE {
            let bluetooth = RadtelBLEPacketConnection(transport: makeBluetooth(endpoint), writable: writable)
            bluetooth.consumeBytes = { [weak self] bytes in
                guard let self, self.run == token, self.connected else { return false }
                self.receive(bytes, token: token); return true
            }
            connection = bluetooth
        } else if let usbProvider { connection = usbProvider.make(endpoint, writable) }
        else { registry.release(lease); run = nil; observationLease = nil; phase = .attention; tools.endSession(); return }
        channel = connection
        #if os(macOS)
        // Like native Kenwood Bluetooth Connect, an explicit packet Start
        // selects the session exposed by Through Mac; it never starts a peer.
        if selectAPRSInputSource { preferences.set(APRSInputSource.radtel.rawValue, forKey: "aprsInputSource") }
        preferences.set(radioID.uuidString, forKey: "radtelAPRSRadioID")
        #endif
        worker = Task { [weak self] in
            var failed = false
            do {
                try await connection.open()
                try Task.checkCancellation()
                self?.opened(token)
                while !Task.isCancelled {
                    if let write = self?.nextPacketWrite(token) {
                        if write.begin(at: self?.currentTime() ?? .distantFuture) {
                            var writerInvoked = false
                            do {
                                try Task.checkCancellation()
                                writerInvoked = true
                                try await connection.write(write.frame)
                                self?.completedPacket(write, failed: false)
                            } catch {
                                self?.completedPacket(write, failed: true, writerInvoked: writerInvoked)
                                registry.release(write.controlLease); throw error
                            }
                        } else { self?.cancelledPacket(write) }
                        registry.release(write.controlLease)
                    }
                    if let bytes = try await connection.read() { self?.receive(bytes, token: token) }
                    if self?.packetWrite != nil { try await Task.sleep(for: .milliseconds(20)) }
                    else { await connection.waitForActivity() }
                }
            } catch { failed = !Task.isCancelled }
            self?.closingConnection(token, failed: failed)
            await connection.close()
            registry.release(lease)
            self?.finished(token, failed: failed)
        }
        publish()
        RadioDiagnosticEvents.shared.record(.connectRequested, for: diagnosticConnection)
    }
    private func closingConnection(_ token: UUID, failed: Bool) {
        guard run == token else { return }
        setBeaconAccess(false)
        setMessageAccess(false, reason: "Connection ended; further message transmissions cancelled.")
        phase = .stopping; status = failed ? "\(transportLabel) disconnected · closing channel. Start again explicitly when ready." : "Closing \(transportLabel) KISS…"
        tools.endSession(); publish()
    }
    func setForeground(_ value: Bool) {
        foreground = value
        guard requiresForegroundTransmit, !value else { return }
        navigation.stop("iPhone left the foreground; position tracking and movement beaconing stopped.")
        let inFlight = packetWrite?.writingStarted == true
        setBeaconAccess(false)
        setMessageAccess(false, reason: "Skywave left the foreground; further message transmissions cancelled.")
        tools.flushHistory()
        if phase == .starting || inFlight { stop() }
    }
    func stop() {
        navigation.stop("Packet reception stopped; movement session ended.")
        guard active, phase != .stopping else { return }
        setBeaconAccess(false)
        setMessageAccess(false, reason: "\(transportLabel) reception stopped; further message transmissions cancelled.")
        phase = .stopping; status = "Closing \(transportLabel) KISS…"; tools.endSession(); worker?.cancel(); publish()
    }
    func stopAndWait() async {
        let task = worker
        stop(); await task?.value
    }
    private func opened(_ token: UUID) {
        guard run == token, phase == .starting else { return }
        phase = .listening; status = "\(transportLabel) open · waiting for a valid APRS packet."
        publish()
    }
    private func receive(_ bytes: [UInt8], token: UUID) {
        guard run == token, phase == .listening, !bytes.isEmpty else { return }
        lastDataAt = .now; byteCount = min(1_000_000_000, byteCount + bytes.count)
        let packets = parser.append(bytes, at: .now)
        for decoded in packets {
            let packet = decoded.received(on: .init(kind: usesBluetooth ? .radtelBluetooth : .radtelUSB, radioID: radioID))
            tools.receive(packet)
            inbox.receive(packet, localCallsign: beaconDraft.callsign, path: beaconDraft.path,
                          acknowledge: automaticAcknowledgements, send: acknowledgementSender())
        }
        if !packets.isEmpty {
            if packetCount == 0 { RadioDiagnosticEvents.shared.record(.firstData, for: diagnosticConnection) }
            packetCount = min(1_000_000_000, packetCount + packets.count)
            lastPacketAt = packets.last?.time; status = "Receiving APRS over \(transportLabel) KISS · \(accessLabel.lowercased())."
        }
        if requiresForegroundTransmit && !foreground && !packets.isEmpty { tools.flushHistory() }
        publish()
    }
    private func finished(_ token: UUID, failed: Bool) {
        guard run == token else { return }
        worker = nil; run = nil; channel = nil; tools.endSession()
        navigation.stop("Packet connection ended; movement session ended.")
        cancelBeaconReview(); cancelQueuedBeacon()
        setMessageAccess(false, reason: beaconRecoveryRequired
            ? "\(transportLabel) submission failed or is uncertain; further transmissions cancelled. No automatic retry."
            : "\(transportLabel) connection ended; further transmissions cancelled. Any submitted packet remains unconfirmed until a peer acknowledgement arrives.")
        beaconTransmitEnabled = false; beaconWriteCapable = false; observationLease = nil
        phase = failed ? .attention : .stopped
        status = failed ? "\(transportLabel) connection closed or could not open. Check the selected KISS port and other clients, then start again. No automatic reconnect was attempted."
            : "\(transportLabel) APRS stopped. The radio’s KISS setting is unchanged."
        if let endpointID { hub.setPacketActivity(nil, endpointID: endpointID) }
        onChange?()
        RadioDiagnosticEvents.shared.record(failed ? .connectionLost : .stopped, for: diagnosticConnection)
    }
    private func publish() {
        if let endpointID {
            hub.setPacketActivity(.init(connected: connected, stopping: phase == .stopping,
                packetCount: packetCount, lastDataAt: lastDataAt, lastPacketAt: lastPacketAt, status: status,
                beaconTransmitEnabled: beaconTransmitEnabled, beaconHandoffs: beaconHandoffs,
                beaconRecoveryRequired: beaconRecoveryRequired, messageTransmitEnabled: messageTransmitEnabled,
                automaticAcknowledgements: automaticAcknowledgements, messageHandoffs: messageHandoffs,
                acknowledgementHandoffs: acknowledgementHandoffs), endpointID: endpointID)
        }
        onChange?()
    }

    var beaconConnectionBlocker: String? {
        if navigation.armed { return "Stop movement beaconing before reviewing a separate manual beacon." }
        guard isForeground() else { return "Return to Skywave to review and send a beacon." }
        guard connected else { return "Start the Radtel KISS connection first." }
        guard !beaconRecoveryRequired else { return "Resolve the uncertain packet write before enabling transmit again." }
        guard beaconWriteCapable, beaconTransmitEnabled else {
            return requiresForegroundTransmit ? "Enable reviewed beacons before starting KISS, or enable access again on this writable connection."
                : "Enable APRS transmit in Radtel APRS Map’s connection controls. Stop and reopen a receive-only connection."
        }
        guard packetWrite == nil, waitingMessageWrites == 0 else { return "Wait for the current packet submissions to finish." }
        return APRSOutboundPacket.stationProblem(callsign: beaconDraft.callsign, path: beaconDraft.path)
    }
    var beaconBlocker: String? {
        beaconConnectionBlocker ?? navigation.positionProblem() ?? beaconDraft.problem
    }
    func setBeaconAccess(_ enabled: Bool) {
        beaconAccessID = UUID()
        if !enabled { navigation.disarm("Beacon transmit access was disabled; movement session ended.") }
        cancelBeaconReview()
        if !enabled { beaconTransmitEnabled = false; cancelQueuedBeacon() }
        else if connected, beaconWriteCapable, !beaconRecoveryRequired,
                !requiresForegroundTransmit || (foreground && isForeground()) { beaconTransmitEnabled = true }
        if connected { status = "\(transportLabel) KISS connected · \(accessLabel.lowercased())." }
        if active { publish() }
    }
    func cancelBeaconReview() { beaconPreview = nil }
    func cancelBeaconOperation(preserveMovement: Bool = false) {
        if !preserveMovement || !navigation.armed { navigation.stop("Beacon operation ended; movement session stopped.") }
        cancelBeaconReview(); cancelQueuedBeacon(includeAutomatic: !preserveMovement)
    }
    func reviewBeacon() {
        cancelBeaconReview(); beaconResult = nil
        if let blocker = beaconBlocker { beaconResult = blocker; return }
        guard let run, let endpointID, let radio, hub.radio(for: endpointID)?.id == radioID else { return }
        do {
            let packet = try beaconDraft.packet(messagingCapable: messageTransmitEnabled)
            let date = now()
            let position = navigation.source == .manual ? nil : navigation.fix
            navigation.stop("Position frozen for this one-shot review; restart updates for movement beaconing.")
            let lifetime = min(reviewLifetime, position.map { max(0,120-date.timeIntervalSince($0.timestamp)) } ?? reviewLifetime)
            beaconPreview = .init(connection: run, radioID: radioID, endpointID: endpointID,
                hardwareIdentity: radio.hardwareIdentity, draft: beaconDraft, packet: packet,
                createdAt: date, expiresAt: date.addingTimeInterval(lifetime),
                deadline: ContinuousClock.now.advanced(by: .seconds(lifetime)), position: position, route: transmitRoute)
        } catch { beaconResult = error.localizedDescription }
    }
    func transmitBeacon(_ reviewID: UUID, confirmsRadioSettings: Bool) {
        guard let review = beaconPreview, review.id == reviewID else { beaconResult = "Review a new beacon before sending."; return }
        cancelBeaconReview() // Consume even refused, failed or uncertain attempts.
        guard confirmsRadioSettings else { beaconResult = "Check the radio’s APRS settings and position, then review again."; return }
        if let blocker = beaconBlocker { beaconResult = blocker; return }
        guard review.connection == run, review.endpointID == endpointID, review.radioID == radioID,
              review.hardwareIdentity == radio?.hardwareIdentity, hub.radio(for: review.endpointID)?.id == radioID,
              review.draft == beaconDraft, now() >= review.createdAt, now() < review.expiresAt,
              ContinuousClock.now < review.deadline, let observationLease else {
            beaconResult = "The connection, radio, settings or review changed or expired. Review again."; return
        }
        do { _ = try enqueueReviewedBeacon(review, observationLease: observationLease) }
        catch { beaconResult = error.localizedDescription }
    }

    /// The phone supplies a frozen one-shot position. Never replaces the Mac's
    /// draft, navigation source or local review, and never enables transmit.
    func makeRemoteBeaconReview(_ remote: RemoteBeaconDraft) throws -> RadtelBeaconReview {
        guard remote.valid else { throw APRSOperationError.invalid("Invalid beacon position or comment.") }
        if let blocker = beaconConnectionBlocker { throw APRSOperationError.invalid(blocker) }
        guard let run, let endpointID, let radio, hub.radio(for: endpointID)?.id == radioID else { throw CancellationError() }
        var draft = beaconDraft
        draft.latitude = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), remote.latitude)
        draft.longitude = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), remote.longitude)
        draft.symbol = remote.symbol; draft.comment = remote.comment
        let date = now(), lifetime = min(60, reviewLifetime)
        return try .init(connection: run, radioID: radioID, endpointID: endpointID, hardwareIdentity: radio.hardwareIdentity,
            draft: draft, packet: draft.packet(messagingCapable: messageTransmitEnabled), createdAt: date,
            expiresAt: date.addingTimeInterval(lifetime), deadline: .now.advanced(by: .seconds(lifetime)))
    }

    func transmitRemoteBeacon(_ review: RadtelBeaconReview, localDraft: APRSBeaconDraft, access: UUID) async throws {
        if let blocker = beaconConnectionBlocker { throw APRSOperationError.invalid(blocker) }
        guard access == beaconAccessID, localDraft == beaconDraft, review.connection == run,
              review.endpointID == endpointID, review.radioID == radioID, review.hardwareIdentity == radio?.hardwareIdentity,
              hub.radio(for: review.endpointID)?.id == radioID, now() >= review.createdAt, now() < review.expiresAt,
              ContinuousClock.now < review.deadline, let observationLease else {
            throw APRSOperationError.invalid("The radio, connection, station, access or review changed. Review again.")
        }
        let cancellation = RadtelPacketCancellation()
        try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            let write = try enqueueReviewedBeacon(review, observationLease: observationLease)
            guard cancellation.install(write) else { cancelPacket(write.id); throw CancellationError() }
            try await withCheckedThrowingContinuation { packetCompletion = $0 }
        }, onCancel: {
            if let id = cancellation.cancel() { Task { @MainActor [weak self] in self?.cancelPacket(id) } }
        })
    }

    private func enqueueReviewedBeacon(_ review: RadtelBeaconReview, observationLease: UUID) throws -> RadtelPacketWrite {
        if let lastBeaconAttempt, now().timeIntervalSince(lastBeaconAttempt) < minimumBeaconInterval {
            throw APRSOperationError.invalid("Wait at least \(Int(minimumBeaconInterval)) seconds between beacon attempts, then review again.")
        }
        let control = try hub.registry.acquireFerriteControl(parentID: observationLease, expectedRadioID: radioID)
        // Persist before the worker can write. Relaunch never rearms TX; an
        // interrupted/partial serial frame requires acknowledged recovery.
        preferences.set(true, forKey: beaconRecoveryKey)
        guard preferences.synchronize() else {
            preferences.set(false, forKey: beaconRecoveryKey); hub.registry.release(control)
            throw APRSOperationError.invalid("Could not save beacon recovery state. Nothing was submitted; review again when storage is available.")
        }
        let write = RadtelPacketWrite(review: review, controlLease: control)
        do {
            let historyID = try sentBeaconHistory.begin(packet: review.packet, origin: .manual, positionSource: review.position?.source,
                routeLabel: "Radtel \(transportLabel)", route: review.route ?? transmitRoute)
            beaconHistoryAttempt = (write.id, historyID)
        } catch {
            preferences.set(false, forKey: beaconRecoveryKey); hub.registry.release(control); throw error
        }
        packetWrite = write
        beaconSending = true; lastBeaconAttempt = now(); channel?.wake()
        beaconResult = "Submitting one reviewed beacon to \(transportLabel)…"
        return packetWrite!
    }
    private var navigationTemplate: APRSBeaconTemplate {
        .init(callsign: beaconDraft.callsign, path: beaconDraft.path, symbol: beaconDraft.symbol,
              comment: beaconDraft.comment, messaging: messageTransmitEnabled)
    }
    private var navigationContext: String? {
        guard connected, beaconTransmitEnabled, beaconWriteCapable, !beaconRecoveryRequired,
              !requiresForegroundTransmit || (foreground && isForeground()),
              let run, let endpointID, let radio, hub.radio(for: endpointID)?.id == radioID else { return nil }
        return "\(radioID)|\(run)|\(endpointID)|\(radio.hardwareIdentity)|\(beaconDraft.callsign)|\(beaconDraft.path)|\(beaconDraft.symbol)|\(beaconDraft.comment)|\(messageTransmitEnabled)"
    }
    func reviewMovementSession() {
        cancelBeaconReview()
        navigation.configure(template: navigationTemplate,
            label: "Radtel RT-950 Pro · \(transportLabel) KISS · \(radio?.hardwareIdentity.suffix(6).uppercased() ?? "unverified")",
            context: { [weak self] in self?.navigationContext }, busy: { [weak self] in
            guard let self else { return "Packet service unavailable." }
            if let last = self.lastPacketWriteAt, ContinuousClock.now < last.advanced(by: self.packetWriteInterval) { return "Waiting for the TNC packet pacing interval." }
            if let last = self.lastBeaconAttempt, self.now().timeIntervalSince(last) < self.minimumBeaconInterval { return "Waiting for the beacon spacing interval." }
            return self.packetWrite != nil || self.waitingMessageWrites > 0 ? "Another packet submission is pending." : nil
        }, send: { [weak self] packet, fix in
            guard let self else { throw CancellationError() }
            try await self.submitMovementBeacon(packet, fix: fix)
        })
    }
    private func submitMovementBeacon(_ packet: APRSOutboundPacket, fix: APRSPositionFix) async throws {
        try Task.checkCancellation()
        guard navigation.armed, navigation.sending, navigationContext != nil,
              navigation.positionProblem(movement: true) == nil, fix.problem(at: now(), maximumAge: 30, movement: true) == nil,
              packet.ax25 == (try navigationTemplate.packet(at: fix)).ax25,
              packetWrite == nil, waitingMessageWrites == 0, let run, let endpointID, let radio, let observationLease else {
            throw APRSOperationError.invalid("Movement beacon authorization, position or connection changed.")
        }
        if let lastBeaconAttempt, now().timeIntervalSince(lastBeaconAttempt) < minimumBeaconInterval {
            throw APRSOperationError.invalid("Wait before starting another beacon session.")
        }
        let date = now(), ttl = min(10,max(0,30-now().timeIntervalSince(fix.timestamp)))
        guard ttl > 0 else { throw APRSOperationError.invalid("GPS position expired before submission.") }
        var draft = beaconDraft; draft.latitude = fix.latitudeText; draft.longitude = fix.longitudeText
        let review = RadtelBeaconReview(connection: run, radioID: radioID, endpointID: endpointID,
            hardwareIdentity: radio.hardwareIdentity, draft: draft, packet: packet, createdAt: date,
            expiresAt: date.addingTimeInterval(ttl), deadline: .now.advanced(by: .seconds(ttl)), position: fix)
        let cancellation = RadtelPacketCancellation()
        try await withTaskCancellationHandler(operation: {
            try Task.checkCancellation()
            let control = try hub.registry.acquireFerriteControl(parentID: observationLease, expectedRadioID: radioID)
            let write = RadtelPacketWrite(review: review, controlLease: control, automatic: true)
            guard cancellation.install(write) else { hub.registry.release(control); throw CancellationError() }
            preferences.set(true, forKey: beaconRecoveryKey)
            guard preferences.synchronize() else {
                preferences.set(false, forKey: beaconRecoveryKey); hub.registry.release(control)
                throw APRSOperationError.invalid("Could not persist packet recovery state.")
            }
            do {
                let historyID = try sentBeaconHistory.begin(packet: packet, origin: .movement, positionSource: fix.source,
                    routeLabel: "Radtel \(transportLabel)", route: transmitRoute)
                beaconHistoryAttempt = (write.id, historyID)
            } catch {
                preferences.set(false, forKey: beaconRecoveryKey); hub.registry.release(control); throw error
            }
            try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void,Error>) in
                packetCompletion = completion; packetWrite = write; beaconSending = true
                lastBeaconAttempt = now(); channel?.wake()
            }
        }, onCancel: {
            if let id = cancellation.cancel() { Task { @MainActor [weak self] in self?.cancelPacket(id) } }
        })
    }
    private func currentTime() -> Date { now() }
    private func nextPacketWrite(_ token: UUID) -> RadtelPacketWrite? {
        guard let write = packetWrite else { return nil }
        let permitted = (!requiresForegroundTransmit || (foreground && isForeground())) && (write.kind == .beacon ? beaconTransmitEnabled && (isForeground() || (write.automatic && navigation.armed && !requiresForegroundTransmit))
            : messageTransmitEnabled && (write.kind != .acknowledgement || automaticAcknowledgements))
        guard run == token, connected, permitted,
              hub.radio(for: endpointID ?? "")?.id == radioID else { cancelPacket(write.id); return nil }
        // Ferrite has one waiting KISS frame with a five-second clear-channel
        // expiry. Space submissions beyond that window; USB is not an RF ACK.
        if let lastPacketWriteAt, ContinuousClock.now < lastPacketWriteAt.advanced(by: packetWriteInterval) { return nil }
        lastPacketWriteAt = ContinuousClock.now
        return write
    }
    private func cancelQueuedBeacon(includeAutomatic: Bool = true) {
        guard let write = packetWrite, write.kind == .beacon else { return }
        guard includeAutomatic || !write.automatic else { return }
        cancelPacket(write.id)
    }
    private func cancelledPacket(_ write: RadtelPacketWrite) {
        guard packetWrite?.id == write.id else { return }
        finishPacket(write, error: CancellationError())
        if write.kind == .beacon { beaconResult = "The queued beacon was cancelled or expired before \(transportLabel) submission. Review again." }
    }
    private func completedPacket(_ write: RadtelPacketWrite, failed: Bool, writerInvoked: Bool = true) {
        guard packetWrite?.id == write.id else { return }
        if failed && !writerInvoked {
            finishPacket(write, error: CancellationError(), historyStatus: .cancelled)
            if write.kind == .beacon { beaconResult = "Beacon cancelled before \(transportLabel) submission." }
            return
        }
        if failed {
            navigation.disarm("Packet submission was uncertain; movement session stopped with no retry.")
            beaconTransmitEnabled = false; messageTransmitEnabled = false; automaticAcknowledgements = false
            messagePermission = UUID(); acknowledgementPermission = UUID(); beaconRecoveryRequired = true
            preferences.set(true, forKey: beaconRecoveryKey)
            let detail = "\(transportLabel) packet submission failed or is uncertain. No automatic retry. Stop reception, restart the radio, restore the selected KISS port and acknowledge recovery before enabling transmit again."
            beaconResult = detail; messageResult = detail
            finishPacket(write, error: APRSOperationError.invalid(detail), uncertain: true)
        } else {
            switch write.kind {
            case .beacon:
                beaconHandoffs += 1
                beaconResult = "Beacon submitted to \(transportLabel). Radio acceptance, RF transmission and reception by another station are unconfirmed."
            case .message: messageHandoffs += 1
            case .acknowledgement: acknowledgementHandoffs += 1
            }
            finishPacket(write, error: nil)
        }
        publish()
    }
    func acknowledgeBeaconRecovery() {
        guard !active else { return }
        beaconRecoveryRequired = false; preferences.set(false, forKey: beaconRecoveryKey)
        beaconResult = "Recovery acknowledged. Transmit remains off until explicitly enabled for a new connection."
    }

    private func cancelPacket(_ id: UUID) {
        guard let write = packetWrite, write.id == id, write.cancel() else { return }
        finishPacket(write, error: CancellationError())
        if write.kind == .beacon { beaconResult = "Queued beacon cancelled before \(transportLabel) submission." }
    }
    private func finishPacket(_ write: RadtelPacketWrite, error: Error?, uncertain: Bool = false,
                              historyStatus: APRSSentBeaconRecord.Status? = nil) {
        guard packetWrite?.id == write.id else { return }
        if let attempt = beaconHistoryAttempt, attempt.writeID == write.id {
            let status: APRSSentBeaconRecord.Status = historyStatus ?? (uncertain ? .uncertain : error == nil ? .submitted : write.writingStarted ? .uncertain : .cancelled)
            sentBeaconHistory.finish(attempt.historyID, status: status, detail: error?.localizedDescription)
            beaconHistoryAttempt = nil
        }
        let completion = packetCompletion; packetCompletion = nil
        hub.registry.release(write.controlLease); packetWrite = nil; beaconSending = false; messageSending = false
        if !uncertain { preferences.set(false, forKey: beaconRecoveryKey) }
        if let error { completion?.resume(throwing: error) } else { completion?.resume() }
    }
    private func stationChanged() {
        stationContext = UUID(); acknowledgementPermission = UUID(); automaticAcknowledgements = false
        cancelBeaconReview(); inbox.cancelPending(reason: "The Radtel station callsign or path changed; further transmissions cancelled.")
        if let write = packetWrite, write.kind != .beacon { cancelPacket(write.id) }
        preferences.set(beaconDraft.callsign, forKey: "radtel.\(radioID.uuidString).callsign")
        preferences.set(beaconDraft.path, forKey: "radtel.\(radioID.uuidString).path")
    }
    var messageBlocker: String? {
        guard !requiresForegroundTransmit || (foreground && isForeground()) else { return "Return to Skywave to enable messages or transmit." }
        guard connected else { return "Start the Radtel KISS connection first." }
        guard !beaconRecoveryRequired else { return "Resolve the uncertain packet write before enabling transmit again." }
        guard beaconWriteCapable, messageTransmitEnabled else {
            return requiresForegroundTransmit ? "Enable messages for this connection. A read-only connection must be stopped and reopened with transmit enabled."
                : "Enable APRS transmit in Radtel APRS Map’s connection controls. Stop and reopen a receive-only connection."
        }
        return APRSOutboundPacket.stationProblem(callsign: beaconDraft.callsign, path: beaconDraft.path)
    }
    func setMessageAccess(_ enabled: Bool, reason: String = "Radtel message access changed; further transmissions cancelled.") {
        navigation.disarm("Message permission changed; review the movement session again.")
        cancelBeaconReview(); cancelQueuedBeacon()
        messagePermission = UUID(); acknowledgementPermission = UUID()
        automaticAcknowledgements = false
        inbox.cancelPending(reason: reason)
        if let write = packetWrite, write.kind != .beacon { cancelPacket(write.id) }
        messageTransmitEnabled = enabled && connected && beaconWriteCapable && !beaconRecoveryRequired
            && (!requiresForegroundTransmit || (foreground && isForeground()))
        if connected { status = "\(transportLabel) KISS connected · \(accessLabel.lowercased())." }
        if active { publish() }
    }
    func setAutomaticAcknowledgements(_ enabled: Bool) {
        acknowledgementPermission = UUID(); inbox.cancelAcknowledgements()
        if let write = packetWrite, write.kind == .acknowledgement { cancelPacket(write.id) }
        automaticAcknowledgements = enabled && messageBlocker == nil
        if active { publish() }
    }
    func messageSender() -> APRSPacketSender? { packetSender(acknowledgement: false) }
    private func acknowledgementSender() -> APRSPacketSender? { packetSender(acknowledgement: true) }
    private func packetSender(acknowledgement: Bool) -> APRSPacketSender? {
        guard messageBlocker == nil, !acknowledgement || automaticAcknowledgements,
              let run, let endpointID, let radio else { return nil }
        let permission = messagePermission, ackPermission = acknowledgementPermission, station = stationContext
        let callsign = beaconDraft.callsign, path = beaconDraft.path, identity = radio.hardwareIdentity
        return { [weak self] frame in
            guard let self else { throw CancellationError() }
            try await self.submitMessage(frame, connection: run, endpoint: endpointID, identity: identity,
                permission: permission, ackPermission: ackPermission, station: station,
                callsign: callsign, path: path, acknowledgement: acknowledgement)
        }
    }
    private func submitMessage(_ frame: [UInt8], connection: UUID, endpoint: String, identity: String,
        permission: UUID, ackPermission: UUID, station: UUID, callsign: String, path: String, acknowledgement: Bool) async throws {
        let local = try APRSAddress(callsign).text
        guard frame.count <= 512, let packet = APRSPacket(ax25: frame, time: now()),
              let message = APRSMessage.parse(packet), message.source == local, let number = message.identifier,
              message.kind == (acknowledgement ? .acknowledgement : .text) else {
            throw APRSOperationError.invalid("Only validated individual APRS messages and acknowledgements use this sender.")
        }
        _ = try APRSOutboundPacket.messageRecipient(message.addressee)
        guard message.addressee != local else { throw APRSOperationError.invalid("Choose another station as the recipient.") }
        let expected = try acknowledgement
            ? APRSOutboundPacket.acknowledgement(from: callsign, to: message.addressee, path: path, identifier: number)
            : APRSOutboundPacket.message(from: callsign, to: message.addressee, path: path, text: message.text, identifier: number)
        guard frame == expected.ax25 else { throw APRSOperationError.invalid("The packet does not match this Radtel's station and path.") }
        guard messageWaiters.count < 16 else { throw APRSOperationError.invalid("The bounded packet message queue is full. Try again later.") }
        let waiter = UUID(), deadline = ContinuousClock.now.advanced(by: messageWriteLifetime)
        messageWaiters.append(waiter); waitingMessageWrites = messageWaiters.count
        defer { messageWaiters.removeAll { $0 == waiter }; waitingMessageWrites = messageWaiters.count }
        let cancellation = RadtelPacketCancellation()
        try await withTaskCancellationHandler(operation: { () async throws -> Void in
            while true {
                try Task.checkCancellation()
                guard run == connection, endpointID == endpoint, radio?.hardwareIdentity == identity,
                      hub.radio(for: endpoint)?.id == radioID, messagePermission == permission,
                      stationContext == station, !acknowledgement || (automaticAcknowledgements && acknowledgementPermission == ackPermission),
                      messageBlocker == nil, let observationLease else {
                    throw APRSOperationError.invalid("The Radtel connection, station or transmit access changed. Send again on the current connection.")
                }
                guard ContinuousClock.now < deadline else { throw APRSOperationError.invalid("The queued packet expired before submission.") }
                if messageWaiters.first == waiter, packetWrite == nil {
                    var control: UUID?
                    do { control = try hub.registry.acquireFerriteControl(parentID: observationLease, expectedRadioID: radioID) }
                    catch RadioRegistryError.busy { /* An independent control operation may finish within this bounded wait. */ }
                    if let control {
                        if Task.isCancelled { hub.registry.release(control); throw CancellationError() }
                        return try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, Error>) in
                            let write = RadtelPacketWrite(packet: frame, kind: acknowledgement ? .acknowledgement : .message,
                                controlLease: control, at: now(), deadline: deadline)
                            guard cancellation.install(write) else { hub.registry.release(control); completion.resume(throwing: CancellationError()); return }
                            preferences.set(true, forKey: beaconRecoveryKey)
                            guard preferences.synchronize() else {
                                preferences.set(false, forKey: beaconRecoveryKey); hub.registry.release(control)
                                completion.resume(throwing: APRSOperationError.invalid("Could not save packet transmission recovery state. Nothing was submitted.")); return
                            }
                            packetCompletion = completion; packetWrite = write; messageSending = true; channel?.wake()
                        }
                    }
                }
                try await Task.sleep(for: .milliseconds(50))
            }
        }, onCancel: {
            if let id = cancellation.cancel() { Task { @MainActor [weak self] in self?.cancelPacket(id) } }
        })
    }
}

@MainActor final class RadtelAPRSManager: ObservableObject {
    static let shared = RadtelAPRSManager()
    @Published private(set) var revision = 0
    private(set) var receivers: [UUID: RadtelAPRS] = [:]
    private let hub: FerriteRadioHub
    private let preferences: UserDefaults
    var usbProvider: RadtelUSBProvider?
    private var foreground = true
    private let receiverFactory: ((UUID) -> RadtelAPRS)?
    private var foregroundObservation: AnyCancellable?
    init(hub: FerriteRadioHub? = nil, preferences: UserDefaults = .standard,
         receiverFactory: ((UUID) -> RadtelAPRS)? = nil) {
        self.hub = hub ?? .shared; self.preferences = preferences
        self.receiverFactory = receiverFactory
        #if os(macOS)
        // Repair the value written by the first relay implementation. The
        // existing Mac picker has always persisted .radtel as "radtelUSB".
        if preferences.string(forKey: "aprsInputSource") == "radtel" {
            preferences.set(APRSInputSource.radtel.rawValue, forKey: "aprsInputSource")
        }
        foregroundObservation = NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)
            .receive(on: RunLoop.main).sink { [weak self] _ in
                for receiver in self?.receivers.values ?? Dictionary<UUID, RadtelAPRS>().values {
                    if receiver.navigation.armed { receiver.cancelBeaconReview() }
                    else { receiver.setBeaconAccess(false); receiver.cancelBeaconOperation() }
                }
            }
        #endif
    }
    var relaySelected: Bool {
        preferences.string(forKey: "aprsInputSource").flatMap(APRSInputSource.init(rawValue:)) == .radtel
    }
    var relayReceiver: RadtelAPRS? {
        if let raw = preferences.string(forKey: "radtelAPRSRadioID"), !raw.isEmpty {
            return UUID(uuidString: raw).flatMap { receiver(for: $0) }
        }
        if activeReceivers.count == 1 { return activeReceivers.first }
        // Loading a stopped, verified radio's tools/history never opens its
        // endpoint. Ambiguous inventories still require a selection on Mac.
        return hub.radios.count == 1 ? receiver(for: hub.radios[0].id) : nil
    }
    var activeReceivers: [RadtelAPRS] { receivers.values.filter(\.active).sorted { $0.radioID.uuidString < $1.radioID.uuidString } }
    func receiver(for id: UUID) -> RadtelAPRS? {
        if let receiver = receivers[id] { return receiver }
        guard hub.radios.contains(where: { $0.id == id }) else { return nil }
        let receiver = receiverFactory?(id) ?? RadtelAPRS(radioID: id, hub: hub, preferences: preferences, usbProvider: usbProvider)
        receiver.setForeground(foreground)
        receiver.onChange = { [weak self] in self?.revision &+= 1 }
        receivers[id] = receiver
        return receiver
    }
    func setForeground(_ value: Bool) { foreground = value; for receiver in receivers.values { receiver.setForeground(value) } }
    func cancelReviews() {
        for receiver in receivers.values {
            receiver.cancelBeaconOperation()
            if receiver.requiresForegroundTransmit { receiver.setBeaconAccess(false); receiver.setMessageAccess(false, reason: "Foreground transmission review ended; further attempts cancelled.") }
        }
    }
    func stopAll() { for receiver in receivers.values { receiver.stop() } }
    @discardableResult func closeForTermination() async -> Bool {
        stopAll()
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while receivers.values.contains(where: \.active), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }
        return !receivers.values.contains(where: \.active)
    }
}

@MainActor enum RadtelAPRSRuntime {
    nonisolated static var isPhone: Bool {
        #if os(iOS)
        true
        #else
        false
        #endif
    }
    static var isForeground: Bool {
        #if os(iOS)
        UIApplication.shared.connectedScenes.contains {
            $0.session.role == .windowApplication && $0.activationState == .foregroundActive
        }
        #else
        NSApplication.shared.isActive
        #endif
    }
}
