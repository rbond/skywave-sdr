import Combine
import Foundation

struct BBLinkBeaconPreview: Identifiable {
    let id = UUID()
    let connection: UUID
    let packet: APRSOutboundPacket
    let expiresAt: Date
    var position: APRSPositionFix? = nil
    var route: APRSTransmitRoute? = nil
}

/// One direct packet service per app, independent of the Mac remote protocol.
@MainActor
final class BBLinkAPRSSession: ObservableObject, APRSStationToolsSource {
    static let shared = BBLinkAPRSSession(transport: BBLinkBluetoothTransport())
    let watchlist: APRSWatchlist
    let navigation: APRSBeaconNavigation
    private var navigationObservation: AnyCancellable?
    @Published private(set) var sentBeaconHistory: APRSSentBeaconHistoryStore
    private var sentHistoryObservation: AnyCancellable?

    @Published private(set) var devices: [BBLinkDevice] = []
    @Published private(set) var scanning = false
    @Published private(set) var running = false
    @Published private(set) var stopping = false
    @Published private(set) var adapterConnected = false
    @Published private(set) var radioConnected = false
    @Published private(set) var transmitEnabled = false
    @Published private(set) var sending = false
    @Published private(set) var adapterName = "B.B. Link"
    @Published private(set) var status = "Scan for your paired B.B. Link adapter. No Mac connection is needed."
    @Published private(set) var result: String?
    @Published private var localHistory = APRSStationHistory()
    @Published private var localPacketCount = 0
    var history: APRSStationHistory { sharedSavedHistory?.history ?? localHistory }
    var packetCount: Int { sharedSavedHistory?.packetCount ?? localPacketCount }
    var historyScopeDescription: String? { sharedSavedHistory?.scopeDescription }
    private var sharedSavedHistory: APRSSavedHistory?
    private var savedHistoryObservation: AnyCancellable?
    @Published private(set) var preview: BBLinkBeaconPreview?
    @Published private(set) var foreground = true
    @Published private(set) var startedAt: Date?
    @Published private var localLastPacketAt: Date?
    var lastPacketAt: Date? {
        if let sharedSavedHistory { return sharedSavedHistory.lastPacketAt }
        return localLastPacketAt
    }
    private(set) var lastSessionPacketAt: Date?
    @Published private var localLastSource: String?
    var lastSource: String? {
        if let sharedSavedHistory { return sharedSavedHistory.history.recent.first?.source }
        return localLastSource
    }
    @Published private(set) var checkingRadio = false
    @Published private(set) var packetSettings: PacketRadioSettings?
    @Published private(set) var configuringRadio = false
    @Published private(set) var reconnecting = false
    @Published private(set) var reconnectAttempt = 0
    @Published private(set) var autoReconnect: Bool
    @Published private(set) var favorites: Set<String>
    @Published private var localStorageError: String?
    var storageError: String? {
        if let sharedSavedHistory { return sharedSavedHistory.storageError }
        return localStorageError
    }
    @Published private(set) var messageNotifications: Bool
    @Published private(set) var automaticAcknowledgements = false
    @Published private(set) var lastBytesAt: Date?
    @Published private(set) var sessionPacketCount = 0
    @Published private(set) var undecodedFrames = 0
    @Published private(set) var lastDisconnect: String?
    private(set) var diagnosticSettingsFailed = false
    private(set) var diagnosticFailedCommand: DiagnosticControlCommand?
    let inbox: APRSMessageInbox
    lazy var packetSetup = BBLinkPacketSetupModel(session: self, preferences: preferences, now: now)
    private var setupControl: BBLinkRadioControl?
    @Published var callsign: String { didSet { stationChanged(); preferences.set(callsign, forKey: "bbLinkCallsign") } }
    @Published var path: String { didSet { stationChanged(); preferences.set(path, forKey: "bbLinkPath") } }

    private let transport: any BBLinkTransport
    private let preferences: UserDefaults
    let registry: RadioRegistry
    @Published private(set) var physicalRadioID: UUID?
    private var registryLease: UUID?
    private var registryEndpoint: RadioEndpoint?
    private let now: () -> Date
    private let startTimers: Bool
    private let setupSettle: Duration
    private let setupTimeout: Duration
    private var decoder = KISSStreamDecoder()
    private var context = UUID()
    private var pairedAddress: [UInt8]?
    private(set) var lastRadioReply: Date?
    private var openedAt: Date?
    private var lastAttempt: Date?
    private var writing = false
    private var radioQueryPending = false
    private var monitor: Task<Void, Never>?
    private var archiveTask: Task<Void, Never>?
    private var recoveryTask: Task<Void, Never>?
    private var desiredDevice: BBLinkDevice?
    private var expectedRadio: [UInt8]?
    private var packetTimes: [Date] = []
    private let reconnectDelay: Duration
    init(transport: any BBLinkTransport, preferences: UserDefaults = .standard,
         startTimers: Bool = true, setupSettle: Duration = .milliseconds(500), setupTimeout: Duration = .seconds(3),
         reconnectDelay: Duration = .seconds(2), now: @escaping () -> Date = { .now }, watchlist: APRSWatchlist? = nil,
         registry: RadioRegistry? = nil) {
        self.transport = transport; self.preferences = preferences; self.startTimers = startTimers; self.now = now
        navigation = APRSBeaconNavigation(now: now, timers: startTimers)
        sentBeaconHistory = APRSSentBeaconHistoryStore(preferences: nil, namespace: "rf.kenwood.bluetooth.unassigned", now: now)
        self.registry = registry ?? RadioRegistry.using(preferences)
        self.watchlist = watchlist ?? APRSWatchlist(preferences: preferences, now: now)
        self.setupSettle = setupSettle; self.setupTimeout = setupTimeout
        self.reconnectDelay = reconnectDelay
        inbox = APRSMessageInbox(historyURL: nil, preferences: preferences, retryDelays: [.seconds(120)])
        autoReconnect = preferences.bool(forKey: "directAPRSAutoReconnect")
        messageNotifications = preferences.bool(forKey: "directAPRSMessageNotifications")
        favorites = Set((preferences.stringArray(forKey: "directAPRSFavorites") ?? []).prefix(500))
        callsign = preferences.string(forKey: "bbLinkCallsign") ?? ""
        path = preferences.string(forKey: "bbLinkPath") ?? ""
        if !transport.usesAdapterStatus {
            adapterName = "Kenwood Bluetooth"
            status = "Pair the TH-D74 with this Mac, then refresh paired Kenwoods to connect."
        }
        if let data = preferences.data(forKey: "directAPRSHistory") {
            if data.count <= 4_000_000, let archive = try? JSONDecoder().decode(APRSDirectArchive.self, from: data), archive.valid {
                localHistory = archive.history; localPacketCount = archive.packetCount
                localLastPacketAt = history.recent.first?.time; localLastSource = history.recent.first?.source
            } else { localStorageError = "Saved APRS history could not be loaded. Export or clear it before starting a new archive." }
        }
        inbox.recoverTerminatedMessages(from: history.recent)
        inbox.onNewMessage = { [weak self] record in
            guard let self, self.messageNotifications, record.kind == .text,
                  let local = try? APRSAddress(self.callsign).text, record.addressee == local, record.source != local else { return }
            APRSMessageNotifications.post(record)
        }
        transport.onEvent = { [weak self] event in self?.accept(event) }
        navigationObservation = navigation.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        observeSentHistory()
        navigation.radioUnavailable = "This KISS connection does not expose a live Kenwood GPS stream. Use device location for movement beaconing. Radio GPS in GNSS Lab uses a separate, exclusive session."
    }

    deinit { monitor?.cancel(); archiveTask?.cancel(); recoveryTask?.cancel() }

    private func observeSentHistory() {
        sentHistoryObservation = sentBeaconHistory.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }
    private func selectSentHistory(address: [UInt8]) {
        guard address.count == 6, address.contains(where: { $0 != 0 }) else { return }
        let identity = address.map { String(format: "%02X", $0) }.joined()
        let namespace = "rf.kenwood.\(usesAdapterStatus ? "bb-link" : "bluetooth").\(identity)"
        guard sentBeaconHistory.namespace != namespace else { return }
        sentBeaconHistory = APRSSentBeaconHistoryStore(preferences: preferences, namespace: namespace, now: now)
        observeSentHistory()
    }

    var activitySessionID: UUID { context }
    var usesAdapterStatus: Bool { transport.usesAdapterStatus }
    var packetSetupSummary: APRSSetupSummary {
        var summary = APRSSetupSummary(callsign: callsign, path: path, transport: connectionHealth.transport,
            connected: running && radioConnected && !stopping,
            transmitAccess: transmitEnabled ? "Beacons and messages enabled · auto-ACKs \(automaticAcknowledgements ? "on" : "off")" : "Receive only",
            packetMode: "KISS · selected connection")
        if let settings = packetSettings, settings.valid {
            summary.band = settings.band == 0 ? "A" : "B"
            summary.frequencyHz = UInt64(settings.selected.frequency)
            summary.modem = "\(settings.bitsPerSecond) bps"
            summary.packetMode = "KISS · last verified"
            summary.readAt = settings.readAt
            summary.settingsSource = "Packet Setup read on this Bluetooth connection"
            summary.note = "This focused read does not report TX power. The radio's native APRS station settings are separate from Skywave's outgoing station/path."
        }
        return summary
    }
    var connectionHealth: APRSConnectionHealth {
        #if os(iOS)
        let host = "iPhone"
        #else
        let host = "Mac"
        #endif
        let state: APRSConnectionHealth.Phase = stopping ? .closing : adapterConnected ? .connected
            : reconnecting ? .recovering : running ? .connecting : .stopped
        return .init(transport: usesAdapterStatus ? "\(host) → B.B. Link" : "\(host) → Kenwood Bluetooth",
            phase: state, adapterRadioConnected: usesAdapterStatus ? radioConnected : nil,
            adapterRadioReportedAt: usesAdapterStatus ? lastRadioReply : nil, lastBytesAt: lastBytesAt,
            packetCount: sessionPacketCount, lastPacketAt: lastSessionPacketAt,
            waitingMessages: inbox.records.filter { $0.delivery == .waiting }.count,
            peerReceipt: inbox.peerReceipt.flatMap { $0.localStation == (try? APRSAddress(callsign))?.text ? $0 : nil })
    }
    var diagnosticConnection: DiagnosticConnection { usesAdapterStatus ? .bbLink : .kenwoodBluetooth }

    var beaconBlocker: String? {
        if navigation.armed { return "Stop movement beaconing before reviewing a separate manual beacon." }
        return navigation.positionProblem() ?? transmissionBlocker(allowBackground: false)
    }
    private func transmissionBlocker(allowBackground: Bool) -> String? {
        guard foreground || allowBackground else { return "Return to Skywave to review and transmit APRS." }
        if configuringRadio { return "Finish packet setup before transmitting APRS." }
        if packetSetup.needsManualRecovery { return "Restore KISS on the handheld or complete a fresh settings read before enabling beacons." }
        guard running, radioConnected else { return usesAdapterStatus ? "Connect the adapter and its paired Kenwood radio first." : "Connect the Kenwood Bluetooth radio first." }
        guard transmitEnabled else { return "Select Enable APRS transmit before reviewing a transmission." }
        if usesAdapterStatus && foreground {
            guard let lastRadioReply, now().timeIntervalSince(lastRadioReply) < 6 else { return "The radio connection has not been confirmed recently. Reconnect before transmitting." }
        } else if !usesAdapterStatus && packetSettings == nil {
            return "Read Packet Settings to verify the direct Kenwood KISS connection before reviewing a beacon."
        }
        if sending { return "Wait for the current Bluetooth submission to finish." }
        return APRSOutboundPacket.stationProblem(callsign: callsign, path: path)
    }

    func scan() {
        guard foreground, !running, !stopping else { return }
        scanning = true; status = usesAdapterStatus ? "Scanning for BLE KISS adapters…" : "Finding paired Kenwood Bluetooth radios…"; result = nil
        transport.scan()
    }

    func connect(_ device: BBLinkDevice, allowTransmit: Bool) {
        guard foreground, !running, !stopping else { return }
        recoveryTask?.cancel(); recoveryTask = nil; reconnecting = false; reconnectAttempt = 0
        desiredDevice = device; expectedRadio = nil
        startConnection(device, allowTransmit: allowTransmit)
    }
    private func startConnection(_ device: BBLinkDevice, allowTransmit: Bool) {
        if allowTransmit, let problem = APRSOutboundPacket.stationProblem(callsign: callsign, path: path) {
            result = problem; return
        }
        if usesAdapterStatus {
            let endpoint = RadioEndpoint(id: "bb-link:\(device.id.uuidString.lowercased())", kind: .bbLink,
                label: "B.B. Link", capabilities: [.packets, .control])
            do {
                _ = try registry.registerKenwood(endpoint)
                registryLease = try registry.acquire(endpointID: endpoint.id, driver: .kenwood, access: .exclusive, ambiguousKenwoodInterface: true)
                registryEndpoint = endpoint; physicalRadioID = nil
            } catch { status = error.localizedDescription; return }
        }
        cancelReview(); context = UUID(); decoder = KISSStreamDecoder()
        sentBeaconHistory = APRSSentBeaconHistoryStore(preferences: nil,
            namespace: "rf.kenwood.bluetooth.unassigned.\(device.id.uuidString)", now: now)
        observeSentHistory()
        pairedAddress = nil; lastRadioReply = nil; openedAt = nil; packetSettings = nil; radioQueryPending = false
        result = nil; automaticAcknowledgements = false; diagnosticSettingsFailed = false; diagnosticFailedCommand = nil
        startedAt = now(); lastBytesAt = nil; sessionPacketCount = 0; undecodedFrames = 0; packetTimes = []; checkingRadio = true
        lastSessionPacketAt = nil; inbox.beginConnection()
        running = true; scanning = false; adapterConnected = false; radioConnected = false
        transmitEnabled = allowTransmit; adapterName = device.name
        status = "Connecting to \(device.name)…"
        RadioDiagnosticEvents.shared.record(.connectRequested, for: diagnosticConnection, at: now())
        transport.connect(device.id)
    }

    func stop(reason: String = "APRS stopped. Saved history is retained.") {
        stopSession(reason: reason, recover: false)
    }
    private func stopSession(reason: String, recover: Bool) {
        navigation.stop("Packet connection stopped; movement session ended.")
        sentBeaconHistory.interruptPending("Bluetooth submission was interrupted. TNC acceptance and RF transmission are unknown; no automatic retry.")
        if running { RadioDiagnosticEvents.shared.record(.stopped, for: diagnosticConnection, at: now()) }
        recoveryTask?.cancel(); recoveryTask = nil
        reconnecting = recover
        if !recover { desiredDevice = nil; expectedRadio = nil; reconnectAttempt = 0 }
        inbox.cancelPending(reason: "The packet connection ended; review and send again on the new connection.")
        automaticAcknowledgements = false
        setupControl?.invalidate(); setupControl = nil; configuringRadio = false; packetSettings = nil
        packetSetup.connectionEnded()
        if sending { result = "Bluetooth submission was interrupted. The packet may have been partly or fully submitted; no automatic retry." }
        context = UUID(); cancelReview(); monitor?.cancel(); monitor = nil
        running = false; scanning = false; adapterConnected = false; radioConnected = false
        transmitEnabled = false; sending = false; writing = false
        radioQueryPending = false
        checkingRadio = false
        lastRadioReply = nil; openedAt = nil; decoder = KISSStreamDecoder()
        stopping = true
        let lease = registryLease; registryLease = nil
        transport.disconnect { [weak self] in
            guard let self else { return }
            self.registry.release(lease)
            self.stopping = false
            if self.reconnecting { self.scheduleRecovery() }
        }
        status = reason
        flushHistory()
    }

    private func connectionLost(_ reason: String) {
        RadioDiagnosticEvents.shared.record(.connectionLost, for: diagnosticConnection, at: now())
        lastDisconnect = reason
        let recover = autoReconnect && desiredDevice != nil && reconnectAttempt < 5 && !configuringRadio && !packetSetup.needsManualRecovery
        stopSession(reason: recover ? "\(reason) Listening recovery pending; transmissions are disabled." : reason, recover: recover)
    }
    private func scheduleRecovery() {
        guard reconnecting, !running, !stopping, let device = desiredDevice else { return }
        recoveryTask?.cancel()
        recoveryTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: self.reconnectDelay * (1 << min(self.reconnectAttempt, 4)))
            guard !Task.isCancelled, self.reconnecting, self.autoReconnect, !self.running, !self.stopping else { return }
            self.reconnectAttempt += 1
            self.startConnection(device, allowTransmit: false)
        }
    }
    private func didRecover() { reconnecting = false; reconnectAttempt = 0; recoveryTask = nil }

    func cancelReview() { preview = nil }

    /// Background BLE notifications continue without polling or RF writes. The
    /// foreground watchdog starts a fresh window after any iOS suspension.
    func setForeground(_ foreground: Bool) {
        guard self.foreground != foreground else { return }
        self.foreground = foreground
        transport.setForeground(foreground)
        monitor?.cancel(); monitor = nil
        cancelReview(); packetSetup.cancelPreview()
        if !foreground {
            navigation.stop("Skywave left the foreground; movement beaconing and location tracking stopped.")
            flushHistory(); inbox.cancelPending(reason: "Message submission left the foreground; no further attempts will be made.")
            if configuringRadio { setupControl?.abort(); return }
            if scanning || (running && !adapterConnected && !reconnecting) || sending {
                stop(reason: sending ? "Beacon submission interrupted when Skywave entered the background. No automatic retry."
                    : "Connection setup stopped. Open Skywave and connect when ready.")
            }
            return
        }
        if reconnecting, !running, !stopping { scheduleRecovery() }
        guard running, adapterConnected, !configuringRadio else { return }
        lastRadioReply = nil; openedAt = now(); checkingRadio = usesAdapterStatus; radioQueryPending = false
        status = usesAdapterStatus ? "Bluetooth connected · refreshing the paired radio status…" : "Kenwood Bluetooth connected · KISS reception active."
        checkRadio(); startMonitor()
    }

    private func startMonitor() {
        guard usesAdapterStatus, startTimers, foreground, running, !configuringRadio else { return }
        monitor?.cancel()
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self, self.running, self.foreground else { return }
                self.checkRadio()
            }
        }
    }

    func review(latitude: Double, longitude: Double, symbol: String, comment: String) {
        cancelReview(); result = nil
        if let blocker = beaconBlocker { result = blocker; return }
        do {
            let position = navigation.source == .manual ? nil : navigation.fix
            let packet = try APRSOutboundPacket.beacon(from: callsign, path: path,
                latitude: position?.latitude ?? latitude, longitude: position?.longitude ?? longitude, symbol: symbol, comment: comment)
            navigation.stop("Position frozen for this one-shot review; restart updates for movement beaconing.")
            let ttl = min(60,position.map { max(0,120-now().timeIntervalSince($0.timestamp)) } ?? 60)
            preview = BBLinkBeaconPreview(connection: context, packet: packet, expiresAt: now().addingTimeInterval(ttl), position: position, route: transmitRoute)
        } catch { result = error.localizedDescription }
    }

    func transmit() {
        guard let reviewed = preview else { return }
        cancelReview() // Single use, even when submission fails or is uncertain.
        guard reviewed.connection == context, now() < reviewed.expiresAt else {
            result = "The connection changed or the review expired. Review a new beacon."; return
        }
        if let blocker = beaconBlocker { result = blocker; return }
        guard !writing else { result = "The adapter is busy. Review the beacon again."; return }
        if let lastAttempt, now().timeIntervalSince(lastAttempt) < 10 {
            result = "Wait at least 10 seconds between beacon attempts, then review again."; return
        }
        let history = sentBeaconHistory
        let historyID: UUID
        do { historyID = try history.begin(packet: reviewed.packet, origin: .manual, positionSource: reviewed.position?.source,
            routeLabel: usesAdapterStatus ? "B.B. Link → Kenwood" : "Kenwood Bluetooth", route: reviewed.route) }
        catch { result = error.localizedDescription; return }
        lastAttempt = now(); writing = true; sending = true
        let connection = context
        transport.write(KISSFrame.data(reviewed.packet.ax25)) { [weak self] outcome in
            switch outcome {
            case .success: history.finish(historyID, status: .submitted)
            case .failure(let error): history.finish(historyID, status: .uncertain, detail: error.localizedDescription)
            }
            guard let self, self.context == connection else { return }
            self.writing = false; self.sending = false
            switch outcome {
            case .success:
                self.result = "Beacon submitted to Bluetooth. Radio transmission and reception by another station are unconfirmed."
            case .failure(let error):
                self.result = "Beacon submission failed or is uncertain: \(error.localizedDescription) No automatic retry."
            }
        }
    }

    private func accept(_ event: BBLinkTransportEvent) {
        switch event {
        case .devices(let found): devices = found
        case .scanStopped(let message):
            scanning = false
            if !running { status = message }
        case .opened(let name):
            guard usesAdapterStatus else { return }
            guard running, !adapterConnected else { return }
            adapterConnected = true; adapterName = name; openedAt = now()
            RadioDiagnosticEvents.shared.record(.transportOpened, for: diagnosticConnection, at: now())
            status = "Adapter connected · checking its paired Kenwood radio…"
            checkRadio(allowBackground: reconnecting)
            startMonitor()
        case .radioOpened(let name, let address):
            guard !usesAdapterStatus, running, !adapterConnected else { return }
            guard address.count == 6, address.contains(where: { $0 != 0 }) else {
                stop(reason: "The Kenwood Bluetooth identity could not be verified."); return
            }
            guard expectedRadio == nil || expectedRadio == address else { stop(reason: "The radio identity changed. Connect explicitly to use the new radio."); return }
            expectedRadio = address; didRecover()
            RadioDiagnosticEvents.shared.record(.transportOpened, for: diagnosticConnection, at: now())
            adapterConnected = true; radioConnected = true; checkingRadio = false
            adapterName = name; pairedAddress = address; openedAt = now()
            selectSentHistory(address: address)
            status = "Kenwood Bluetooth connected · \(transmitEnabled ? "reviewed beacons enabled" : "receive only"). Keep the radio in KISS 12/96; Read Packet Settings verifies tuning."
        case .closed(let message): connectionLost(message)
        case .bytes(let bytes):
            guard running, adapterConnected else { return }
            if lastBytesAt == nil { RadioDiagnosticEvents.shared.record(.firstData, for: diagnosticConnection, at: now()) }
            lastBytesAt = now()
            if let setupControl { setupControl.receive(bytes); return }
            for frame in decoder.append(bytes) {
                if usesAdapterStatus, frame.command == 0x06, frame.payload.first == BBLinkProtocol.pairedRadio {
                    acceptRadioStatus(frame.payload)
                } else if frame.command & 0x0F == 0, radioConnected,
                          let decoded = APRSPacket(ax25: frame.payload, time: now()) {
                    let packet = decoded.received(on: .init(kind: usesAdapterStatus ? .bbLink : .kenwoodBluetooth, radioID: physicalRadioID))
                    if let sharedSavedHistory { sharedSavedHistory.receive(packet) }
                    else {
                        localHistory.receive(packet); localPacketCount = min(1_000_000_000, localPacketCount + 1)
                        localLastPacketAt = packet.time; localLastSource = packet.source
                    }
                    if sessionPacketCount == 0 { RadioDiagnosticEvents.shared.record(.firstPacket, for: diagnosticConnection, at: now()) }
                    sessionPacketCount += 1; packetTimes.append(packet.time); packetTimes = Array(packetTimes.filter { now().timeIntervalSince($0) < 60 }.suffix(6_000))
                    lastSessionPacketAt = packet.time
                    watchlist.receive(packet, origin: .bluetooth)
                    inbox.receive(packet, localCallsign: callsign, path: path, acknowledge: automaticAcknowledgements,
                                  send: automaticAcknowledgements ? packetSender(allowBackground: true) : nil)
                    saveHistorySoon()
                } else if frame.command & 0x0F == 0, radioConnected {
                    undecodedFrames += 1
                }
                if !running { break }
            }
        }
    }

    private func acceptRadioStatus(_ payload: [UInt8]) {
        guard payload.count >= 8, payload.count <= 256, payload[1] <= 1 else { return }
        let address = Array(payload[2..<8])
        guard payload[1] == 0 || address.contains(where: { $0 != 0 }) else { return }
        if let pairedAddress, address != pairedAddress {
            stop(reason: "The adapter's paired radio changed. Reconnect and review the new station setup."); return
        }
        if payload[1] == 1 {
            guard expectedRadio == nil || expectedRadio == address else { stop(reason: "The paired radio changed. Connect explicitly before using it."); return }
            expectedRadio = address
            selectSentHistory(address: address)
            if let endpoint = registryEndpoint, let id = RadioConnectionIdentity.bluetoothUUID(address: address) {
                do {
                    physicalRadioID = try registry.identify(endpoint: endpoint, driver: .kenwood,
                        identity: RadioConnectionIdentity.kenwoodBluetooth(id), name: "Kenwood TH-D74",
                        evidence: .connectionIdentity, leaseID: registryLease)
                } catch { stop(reason: "The paired radio conflicts with another active radio session. Stop it before reconnecting."); return }
            }
        }
        pairedAddress = address; lastRadioReply = now(); checkingRadio = false; radioQueryPending = false
        if payload[1] == 0 {
            if radioConnected {
                connectionLost("The paired Kenwood disconnected."); return
            }
            radioConnected = false
            status = "Adapter connected · paired radio disconnected. Wake the Kenwood and check its Bluetooth connection."
        } else {
            didRecover()
            if !radioConnected { RadioDiagnosticEvents.shared.record(.radioConfirmed, for: diagnosticConnection, at: now()) }
            radioConnected = true
            status = "Kenwood packet link connected · \(transmitEnabled ? "reviewed beacons enabled" : "receive only"). Packet band and frequency are set on the radio."
        }
    }

    /// Adapter telemetry only. Never exits KISS, tunes the radio, or sends RF.
    func checkRadio() {
        checkRadio(allowBackground: false)
    }
    private func checkRadio(allowBackground: Bool) {
        // A newly restored BLE link gets one identity query from its connection callback.
        // Periodic polling remains foreground-only; this query cannot transmit RF.
        guard usesAdapterStatus, (foreground || allowBackground), running, adapterConnected, !configuringRadio else { return }
        if let since = lastRadioReply ?? openedAt, now().timeIntervalSince(since) >= 6 {
            connectionLost("The adapter stopped confirming its radio connection."); return
        }
        guard !writing, !radioQueryPending else { return }
        writing = true
        radioQueryPending = true
        let connection = context
        transport.write(BBLinkProtocol.query(BBLinkProtocol.pairedRadio)) { [weak self] outcome in
            guard let self, self.context == connection else { return }
            self.writing = false
            if case .failure(let error) = outcome {
                self.connectionLost("Could not check the paired radio: \(error.localizedDescription)")
            }
        }
    }

    func beginPacketSetup() throws -> BBLinkRadioControl {
        guard foreground, running, adapterConnected, radioConnected, !sending, !writing, !radioQueryPending,
              !configuringRadio, let pairedAddress else {
            throw APRSOperationError.invalid("Connect the Kenwood and wait for the current operation before reading packet settings.")
        }
        diagnosticSettingsFailed = false
        diagnosticFailedCommand = nil
        RadioDiagnosticEvents.shared.record(.settingsStarted, for: diagnosticConnection, at: now())
        monitor?.cancel(); monitor = nil; cancelReview(); transmitEnabled = false
        automaticAcknowledgements = false; inbox.cancelPending(reason: "Message attempts cancelled for radio setup.")
        let connection = context
        let control = BBLinkRadioControl(address: pairedAddress, settle: setupSettle, timeout: setupTimeout, connectionName: usesAdapterStatus ? "B.B. Link" : "Kenwood Bluetooth", now: now) { [weak self] bytes, completion in
            guard let self, self.context == connection, self.running, self.adapterConnected, self.configuringRadio else {
                completion(.failure(APRSOperationError.invalid("The packet setup connection ended."))); return
            }
            self.transport.write(bytes, completion: completion)
        }
        setupControl = control; configuringRadio = true; packetSettings = nil; transmitEnabled = false
        status = "Packet setup · KISS reception is briefly paused."
        return control
    }

    func completePacketSetup(settings: PacketRadioSettings?, retuned: Bool) {
        if settings != nil, !diagnosticSettingsFailed {
            RadioDiagnosticEvents.shared.record(.settingsSucceeded, for: diagnosticConnection, at: now())
        }
        setupControl = nil; configuringRadio = false; packetSettings = settings
        decoder = KISSStreamDecoder(); lastRadioReply = nil; openedAt = now(); checkingRadio = foreground && usesAdapterStatus; radioQueryPending = false
        if retuned {
            context = UUID(); startedAt = now(); sessionPacketCount = 0; packetTimes = []
            lastSessionPacketAt = nil; inbox.beginConnection()
        }
        status = "KISS reception resumed · receive only · packet settings \(settings == nil ? "unverified" : "last read on this connection")."
        checkRadio(); startMonitor()
    }

    func recordDiagnosticSettingsFailure(command: DiagnosticControlCommand?) {
        diagnosticSettingsFailed = true
        diagnosticFailedCommand = command
        RadioDiagnosticEvents.shared.record(.settingsFailed, for: diagnosticConnection, at: now(), command: command)
    }

    func setBeaconAccess(_ enabled: Bool) {
        if !enabled { navigation.disarm("Transmit access was disabled; movement session ended.") }
        cancelReview(); packetSetup.cancelPreview()
        guard !enabled || (foreground && running && radioConnected && !configuringRadio && !sending
            && !packetSetup.needsManualRecovery && APRSOutboundPacket.stationProblem(callsign: callsign, path: path) == nil) else {
            result = "Finish setup and use a valid station before enabling APRS transmit."; return
        }
        transmitEnabled = enabled
        if !enabled { automaticAcknowledgements = false; inbox.cancelPending(reason: "APRS transmit access was disabled.") }
    }

    private func stationChanged() {
        navigation.disarm("Station callsign or path changed; review movement beaconing again.")
        cancelReview(); inbox.cancelPending(reason: "The station callsign or path changed."); automaticAcknowledgements = false
    }
    func setAutoReconnect(_ enabled: Bool) {
        autoReconnect = enabled; preferences.set(enabled, forKey: "directAPRSAutoReconnect")
        if !enabled {
            let pending = reconnecting && running && !radioConnected
            recoveryTask?.cancel(); recoveryTask = nil; reconnecting = false
            if pending { stop(reason: "Listening recovery disabled.") }
        }
    }
    func setAutomaticAcknowledgements(_ enabled: Bool) {
        guard !enabled || beaconBlocker == nil else { result = beaconBlocker; return }
        automaticAcknowledgements = enabled
        if !enabled { inbox.cancelPending(reason: "Automatic acknowledgements and pending message attempts were cancelled.") }
    }
    func setMessageNotifications(_ enabled: Bool) async {
        messageNotifications = enabled ? await APRSMessageNotifications.requestPermission() : false
        preferences.set(messageNotifications, forKey: "directAPRSMessageNotifications")
        if enabled && !messageNotifications { result = "Allow APRS message notifications in system notification settings." }
    }
    private func packetSender(allowBackground: Bool, beacon: APRSOutboundPacket? = nil, position: APRSPositionFix? = nil) -> APRSPacketSender {
        let connection = context, station = callsign, route = path
        return { [weak self] bytes in
            guard let self, self.context == connection, self.callsign == station, self.path == route else {
                throw APRSOperationError.invalid("The packet connection or station changed. Review and send again.")
            }
            if let blocker = self.transmissionBlocker(allowBackground: allowBackground) { throw APRSOperationError.invalid(blocker) }
            guard !self.writing else { throw APRSOperationError.invalid("The radio is busy. Review and send again.") }
            try Task.checkCancellation()
            let history = self.sentBeaconHistory
            let historyID = try beacon.map { try history.begin(packet: $0, origin: .movement, positionSource: position?.source,
                routeLabel: self.usesAdapterStatus ? "B.B. Link → Kenwood" : "Kenwood Bluetooth", route: self.transmitRoute) }
            self.writing = true; self.sending = true
            defer { if self.context == connection { self.writing = false; self.sending = false } }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                self.transport.write(KISSFrame.data(bytes)) { outcome in
                    if let historyID {
                        switch outcome {
                        case .success: history.finish(historyID, status: .submitted)
                        case .failure(let error): history.finish(historyID, status: .uncertain, detail: error.localizedDescription)
                        }
                    }
                    continuation.resume(with: outcome)
                }
            }
        }
    }
    private var movementContext: String? {
        guard foreground, running, radioConnected, transmitEnabled, !configuringRadio, !packetSetup.needsManualRecovery else { return nil }
        return "\(context)|\(physicalRadioID?.uuidString ?? "")|\(callsign)|\(path)"
    }
    func reviewMovementSession(symbol: String, comment: String) {
        cancelReview()
        let template = APRSBeaconTemplate(callsign: callsign, path: path, symbol: symbol, comment: comment, messaging: true)
        navigation.configure(template: template, label: "\(adapterName) · \(usesAdapterStatus ? "B.B. Link → paired Kenwood" : "Direct Kenwood Bluetooth")", context: { [weak self] in self?.movementContext },
            busy: { [weak self] in
                guard let self else { return "Packet service unavailable." }
                if let last = self.lastAttempt, self.now().timeIntervalSince(last) < 10 { return "Waiting for the beacon spacing interval." }
                return self.transmissionBlocker(allowBackground: false)
            },
            send: { [weak self] packet, fix in
                guard let self else { throw CancellationError() }
                try Task.checkCancellation()
                guard self.navigation.armed, self.navigation.sending, self.movementContext != nil,
                      self.navigation.positionProblem(movement: true) == nil, fix.problem(at: self.now(), maximumAge: 30, movement: true) == nil,
                      packet.ax25 == (try template.packet(at: fix)).ax25 else { throw APRSOperationError.invalid("Movement position or authorization changed.") }
                if let last = self.lastAttempt, self.now().timeIntervalSince(last) < 10 { throw APRSOperationError.invalid("Wait before another beacon session.") }
                self.lastAttempt = self.now()
                try await withTaskCancellationHandler(operation: {
                    do { try await self.packetSender(allowBackground: false, beacon: packet, position: fix)(packet.ax25) }
                    catch { self.stop(reason: "Movement beacon submission failed or was uncertain. No automatic retry."); throw error }
                }, onCancel: {
                    Task { @MainActor [weak self] in
                        if self?.writing == true { self?.stop(reason: "Movement beacon submission interrupted; outcome uncertain. No automatic retry.") }
                    }
                })
            })
    }
    // Uses the same foreground, verification, recovery and transmit checks as
    // the native composer. Captured sender cannot move to a later connection.
    func reviewedMessageSender() throws -> APRSPacketSender {
        if let blocker = beaconBlocker { throw APRSOperationError.invalid(blocker) }
        return packetSender(allowBackground: false)
    }
    func sendMessage(to recipient: String, text: String) throws {
        if let blocker = beaconBlocker { throw APRSOperationError.invalid(blocker) }
        try inbox.sendMessage(from: callsign, to: recipient, path: path, text: text, route: transmitRoute, send: packetSender(allowBackground: false))
    }
    var transmitRoute: APRSTransmitRoute? {
        guard running, radioConnected else { return nil }
        return .init(via: .init(kind: usesAdapterStatus ? .bbLink : .kenwoodBluetooth, radioID: physicalRadioID),
            callsign: callsign, path: path, connection: activitySessionID)
    }
    func toggleFavorite(_ station: String) {
        if favorites.contains(station) { favorites.remove(station) }
        else if favorites.count < 500 { favorites.insert(station) }
        preferences.set(favorites.sorted(), forKey: "directAPRSFavorites")
    }
    func stations(filter: APRSStationFilter, search: String = "", at date: Date = .now) -> [APRSStationHistory.Station] {
        history.filteredStations(filter, favorites: favorites, search: search, at: date)
    }
    func packetsPerMinute(at date: Date) -> Int { packetTimes.filter { date.timeIntervalSince($0) >= 0 && date.timeIntervalSince($0) < 60 }.count }
    /// Mac-only wiring: iPhone direct sessions continue using their own archive.
    func shareSavedHistory(_ archive: APRSSavedHistory) {
        guard sharedSavedHistory !== archive else { return }
        archiveTask?.cancel(); archiveTask = nil
        archive.mergeLegacyArchive(forKey: "directAPRSHistory",
            current: localStorageError == nil ? APRSDirectArchive(version: 1, history: localHistory, packetCount: localPacketCount) : nil)
        sharedSavedHistory = archive
        savedHistoryObservation = archive.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        objectWillChange.send()
    }
    func clearSavedHistory() {
        if let sharedSavedHistory { sharedSavedHistory.clear(); return }
        localHistory = APRSStationHistory(); localPacketCount = 0; localLastPacketAt = nil; localLastSource = nil; flushHistory()
    }
    private func saveHistorySoon() {
        guard sharedSavedHistory == nil else { return }
        if !foreground { flushHistory(); return }
        guard archiveTask == nil else { return }
        archiveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self else { return }
            self.flushHistory()
        }
    }
    func flushHistory() {
        archiveTask?.cancel(); archiveTask = nil
        if let sharedSavedHistory { sharedSavedHistory.flush(); return }
        do {
            let data = try JSONEncoder().encode(APRSDirectArchive(version: 1, history: history, packetCount: packetCount))
            guard data.count <= 4_000_000 else { throw APRSOperationError.invalid("Archive limit reached") }
            preferences.set(data, forKey: "directAPRSHistory"); localStorageError = nil
        } catch { localStorageError = "Could not save APRS history. Export the current packets before closing Skywave." }
    }
}
