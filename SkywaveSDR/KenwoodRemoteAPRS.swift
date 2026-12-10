import AppKit
import Combine
import Foundation

extension KenwoodPacketConnection {
    var remoteStatus: RemoteAPRSPacketConnection {
        RemoteAPRSPacketConnection(id: id, band: band.rawValue, frequency: frequency,
            bitsPerSecond: speed == .baud1200 ? 1200 : 9600, power: power?.rawValue,
            verifiedAt: verifiedAt, kiss: mode == .kiss)
    }
}

extension KenwoodBandMonitor {
    func remoteStatus(for portID: String) -> [RemoteKenwoodBandStatus]? {
        guard let reading = readings[portID] else { return nil }
        return KenwoodBand.allCases.map { band in
            let settings = reading.bands[band]
            return RemoteKenwoodBandStatus(band: band.rawValue, frequency: settings?.frequency,
                mode: settings?.modulation, memoryMode: settings?.memoryMode,
                squelch: settings?.squelch, power: settings?.power?.rawValue,
                readAt: reading.readAt, isDataBand: reading.dataBand == band,
                memoryChannel: settings?.memoryChannel, configuration: configurationStatus(for: portID))
        }.filter(\.valid)
    }
}

/// Session-owned USB service shared by Mac windows and paired phones.
@MainActor
final class KenwoodRemoteAPRS {
    let serial: APRSSerialInput
    let beacon: APRSBeaconTransmitter
    let inbox: APRSMessageInbox
    let packets = PassthroughSubject<APRSPacket, Never>()
    let tools: APRSLocalToolsStore
    var usbHistory: APRSStationHistory { tools.history }
    var onActivity: (@MainActor (APRSSerialActivity?) -> Void)?
    private let preferences: UserDefaults
    private var observers: Set<AnyCancellable> = []
    private var acknowledgeMessages = false
    private var history = APRSStationHistory()
    private var positionDates: [String: Date] = [:]
    private var context = UUID()
    private var signature = ""
    private var displaySignature = ""
    private var bandStatus: [RemoteKenwoodBandStatus]?
    private var sourceIdentity = ""
    private var revision = 0
    private var approvals = RemoteBeaconApprovals()
    private var prepared: [UUID: (token: UUID, packet: APRSOutboundPacket, sender: APRSPacketSender)] = [:]
    private var sending = false
    private var paused = false
    private var lastAttempt = Date.distantPast
    private var lastPortRefresh = Date.distantPast
    private var serviceSignature = ""
    private var lastPacketRate = -1
    private var lastHealth: APRSConnectionHealth?
    private var sentHistorySourceLabel = "USB packet radio"
    private var sentHistorySignature = ""
    private var sentHistoryIsKenwood = false

    private func sentHistoryNamespace(portID: String, source: APRSInputSource, isKenwood: Bool) -> String {
        let key = "\(isKenwood ? "kenwood" : "tnc"):\(source.rawValue):\(portID)"
        let archiveKey = "usbSentBeaconHistorySources.v1"
        var mapping = preferences.dictionary(forKey: archiveKey) as? [String: String] ?? [:]
        mapping = mapping.filter { $0.key.utf8.count <= 1_024 && !$0.value.isEmpty && $0.value.utf8.count <= 256 }
        let port = serial.ports.first { $0.id == portID }
        let namespace = port.map { "usb:\(isKenwood ? "kenwood" : "tnc"):\(source.rawValue):\($0.physicalUSBIdentity ?? portID)" }
            ?? mapping[key] ?? "usb:\(isKenwood ? "kenwood" : "tnc"):\(source.rawValue):\(portID)"
        if namespace.utf8.count <= 256, mapping[key] != namespace {
            // This lookup only remembers identity; it never changes a radio or arms a sender.
            if mapping.count >= 512 { mapping = [:] }
            mapping[key] = namespace; preferences.set(mapping, forKey: archiveKey)
        }
        return namespace
    }

    /// Read the chosen window's physical source without replacing an active writer's store.
    func sentHistory(portID: String, source: APRSInputSource, isKenwood: Bool) -> APRSSentBeaconHistoryStore {
        guard !portID.isEmpty, source == .kiss || source == .kenwood else {
            return beacon.historyStore(namespace: "usb:unselected:\(isKenwood ? "kenwood" : "tnc")", preferences: nil)
        }
        let namespace = sentHistoryNamespace(portID: portID, source: source, isKenwood: isKenwood)
        guard namespace.utf8.count <= 256 else {
            return beacon.historyStore(namespace: "usb:unselected:\(isKenwood ? "kenwood" : "tnc")", preferences: nil)
        }
        return beacon.historyStore(namespace: namespace, preferences: preferences)
    }

    init(serial: APRSSerialInput? = nil, beacon: APRSBeaconTransmitter? = nil,
         inbox: APRSMessageInbox? = nil, preferences: UserDefaults = .standard, watchlist: APRSWatchlist? = nil) {
        self.serial = serial ?? APRSSerialInput()
        self.beacon = beacon ?? APRSBeaconTransmitter()
        self.inbox = inbox ?? APRSMessageInbox()
        self.preferences = preferences
        self.tools = APRSLocalToolsStore(origin: .usb, inbox: self.inbox, preferences: preferences, watchlist: watchlist)
        self.tools.onClearHistory = { [weak self] in
            self?.history = APRSStationHistory(); self?.positionDates.removeAll(); self?.revision += 1
        }
        self.serial.$activity.sink { [weak self] activity in self?.onActivity?(activity) }.store(in: &observers)
        self.serial.$isRunning.sink { [weak self] running in
            if !running {
                self?.tools.endSession()
                self?.beacon.stop(reason: "Beaconing stopped with APRS reception.")
                self?.inbox.cancelPending()
                self?.cancelApprovals()
            }
        }.store(in: &observers)
        self.serial.$isConnected.sink { [weak self] connected in
            if connected { self?.inbox.beginConnection() }
        }.store(in: &observers)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.willSleepNotification).sink { [weak self] _ in
            self?.cancelApprovals()
            self?.beacon.stop(reason: "Beaconing stopped because the Mac is going to sleep.")
        }.store(in: &observers)
    }

    func setPaused(_ paused: Bool) { self.paused = paused; synchronize() }

    func start(portID: String, source: APRSInputSource, baud: Int, allowTransmit: Bool, acknowledge: Bool) {
        guard !serial.isRunning, !KenwoodUseMonitor.shared.isShuttingDown else { return }
        acknowledgeMessages = acknowledge
        serial.start(portID: portID, source: source, baud: baud, allowTransmit: allowTransmit,
                     onDisconnect: { [weak self] in
                         self?.inbox.cancelPending(reason: "USB disconnected; further transmissions cancelled.")
                         self?.beacon.stop(reason: "Beaconing stopped because the USB connection closed.")
                         self?.cancelApprovals()
                     }) { [weak self] packet in
            guard let self else { return }
            receive(packet, from: serial)
        }
        if serial.isRunning {
            tools.beginSession()
            // Keep legacy peers following the last explicitly started USB
            // source while each Mac window retains its own presentation.
            preferences.set(source.rawValue, forKey: "aprsInputSource")
            preferences.set(portID, forKey: "aprsSerialPortID")
            preferences.set(source.rawValue, forKey: serial.isKenwoodSession ? "aprsKenwoodWindowInput" : "aprsLocalWindowInput")
            preferences.set(portID, forKey: serial.isKenwoodSession ? "aprsKenwoodSerialPortID" : "aprsOtherKISSSerialPortID")
        }
        synchronize()
    }

    func stop() {
        beacon.stop(reason: "Beaconing stopped with APRS reception.")
        inbox.cancelPending(); cancelApprovals(); serial.stop(); synchronize()
    }

    private func refreshPorts(force: Bool = false) {
        guard force || (!serial.isRunning && Date().timeIntervalSince(lastPortRefresh) > 5) else { return }
        serial.refreshPorts(); lastPortRefresh = .now
    }

    private var selectedPort: SerialPacketPort? {
        let saved = preferences.string(forKey: "aprsKenwoodSerialPortID") ?? preferences.string(forKey: "aprsSerialPortID") ?? ""
        if !saved.isEmpty { return serial.ports.first { $0.id == saved && $0.supportsKenwoodSetup } }
        let candidates = serial.ports.filter(\.supportsKenwoodSetup)
        return candidates.count == 1 ? candidates[0] : nil
    }

    private func serviceState() -> RemoteAPRSServiceState {
        refreshPorts()
        let port = selectedPort
        let issue: String?
        if paused { issue = "Finish Kenwood setup or the GPS read on the Mac first." }
        else if KenwoodUseMonitor.shared.isShuttingDown { issue = "Skywave is shutting down." }
        else if serial.isRunning { issue = "An APRS USB session is already running." }
        else if (preferences.string(forKey: "aprsKenwoodWindowInput") ?? preferences.string(forKey: "aprsInputSource")) != APRSInputSource.kiss.rawValue {
            issue = "One-time setup on Mac: in Kenwood APRS Map choose Connection → USB, USB mode → KISS, and configure the TH-D74 for KISS over USB."
        } else if port == nil { issue = "Connect the saved TH-D74 USB radio, or select its port in Kenwood APRS Map on the Mac." }
        else { issue = KenwoodUseMonitor.shared.startBlocker(for: port!.id) }
        return RemoteAPRSServiceState(running: activity != nil, canStart: issue == nil,
            canStop: activity != nil && !paused, portName: Self.bounded(activity?.receiverName ?? port?.name ?? "Kenwood TH-D74", 256),
            startBlocker: issue.map { Self.bounded($0, 512) }, transmitEnabled: activity != nil && serial.transmitEnabled,
            configurationHint: port.flatMap { port in
                guard let reading = KenwoodBandMonitor.shared.readings[port.id], let band = reading.dataBand else { return nil }
                return Self.bounded("Last read \(band.label) · \(reading.bands[band]?.frequency.map(KenwoodSetupDraft.mhz) ?? "unknown") MHz. Start verifies the radio without retuning.", 512)
            })
    }

    func setRemoteRunning(_ running: Bool, allowTransmit: Bool) throws -> String {
        if !running {
            guard !paused else { throw APRSOperationError.invalid("Finish Kenwood setup or the GPS read on the Mac first.") }
            // A phone must not stop a generic TNC or another Kenwood feature.
            guard activity != nil else { return "Kenwood APRS is already stopped." }
            stop()
            return "Kenwood APRS stopped."
        }
        if activity != nil { return "Kenwood APRS is already running. Stop it before changing transmit access." }
        refreshPorts(force: true)
        let state = serviceState()
        if let issue = state.startBlocker { throw APRSOperationError.invalid(issue) }
        guard let port = selectedPort else { throw APRSOperationError.invalid("No configured TH-D74 USB port is available.") }
        if allowTransmit, let problem = APRSOutboundPacket.stationProblem(callsign: callsign, path: path) {
            throw APRSOperationError.invalid(problem)
        }
        let configuredBaud = preferences.integer(forKey: "aprsSerialBaud")
        let baud = configuredBaud == 0 ? 9_600 : configuredBaud
        guard [9_600, 19_200, 38_400, 57_600, 115_200].contains(baud) else {
            throw APRSOperationError.invalid("Choose a supported APRS serial baud rate on the Mac first.")
        }
        preferences.set(port.id, forKey: "aprsSerialPortID")
        preferences.set(port.id, forKey: "aprsKenwoodSerialPortID")
        preferences.set(APRSInputSource.kiss.rawValue, forKey: "aprsKenwoodWindowInput")
        preferences.set(allowTransmit, forKey: "aprsAllowKISSTransmit")
        preferences.set(false, forKey: "aprsAcknowledgeMessages")
        start(portID: port.id, source: .kiss, baud: baud, allowTransmit: allowTransmit, acknowledge: false)
        guard serial.isRunning else { throw APRSOperationError.invalid(serial.status) }
        return "Starting Kenwood KISS APRS\(allowTransmit ? " with beacon and message transmit enabled" : " in receive-only mode")…"
    }

    var callsign: String { preferences.string(forKey: "aprsStationCallsign") ?? "" }
    var path: String { preferences.string(forKey: "aprsTransmitPath") ?? "" }
    private var activity: APRSSerialActivity? {
        guard let activity = serial.activity, activity.kenwoodPortID != nil else { return nil }
        return activity
    }

    func synchronize() {
        let active = activity
        // The history owner is a physical USB/source identity, not a reconnect or
        // review generation. Generic USB TNCs share this transmitter too.
        if let portID = serial.activePortID, let input = serial.activity?.source {
            let port = serial.ports.first { $0.id == portID }
            let label = "\(port?.name ?? "USB packet radio") · USB \(input == .kiss ? "KISS" : "APRS output")"
            sentHistorySourceLabel = Self.bounded(label, 160)
            sentHistoryIsKenwood = serial.isKenwoodSession
            beacon.setHistorySource(namespace: sentHistoryNamespace(portID: portID, source: input, isKenwood: serial.isKenwoodSession),
                label: sentHistorySourceLabel, preferences: preferences)
        }
        if let active {
            let identity = "\(active.kenwoodPortID ?? ""):\(active.source):\(serial.transmissionIdentity)"
            if identity != sourceIdentity {
                sourceIdentity = identity; history = APRSStationHistory(); positionDates.removeAll(); revision += 1
            }
        }
        let next = "\(sourceIdentity)|\(active != nil)|\(active?.isConnected ?? false)|\(serial.canTransmit)|\(callsign)|\(path)|\(beacon.isAutomatic)|\(beacon.navigation.armed)|\(beacon.navigation.source.rawValue)|\(beacon.navigation.fix?.timestamp.timeIntervalSince1970 ?? 0)|\(beacon.isSending)|\(paused)|\(serial.packetConnection?.id.uuidString ?? "unverified")"
        if next != signature {
            signature = next; context = UUID(); approvals.clear(); prepared.removeAll(); revision += 1
        }
        let display = "\(active?.status ?? "")|\(active?.packetCount ?? 0)"
        if display != displaySignature { displaySignature = display; revision += 1 }
    }

    func receive(_ packet: APRSPacket, from input: APRSSerialInput) {
        guard input === serial, serial.isRunning else { return }
        tools.receive(packet)
        inbox.receive(packet, localCallsign: callsign, path: path, acknowledge: acknowledgeMessages, send: serial.packetSender())
        packets.send(packet)
        guard activity != nil else { return }
        synchronize()
        history.receive(packet)
        if packet.isObjectRemoval { positionDates[packet.station] = nil }
        else if packet.position != nil { positionDates[packet.station] = packet.time }
        positionDates = positionDates.filter { history.stations[$0.key] != nil }
        revision += 1
    }

    private var blocker: String? {
        if paused { return "Finish Kenwood setup on the Mac before reviewing a phone beacon." }
        guard let activity else { return "Start the Kenwood APRS service before reviewing a beacon." }
        guard activity.source == .kiss else { return "On the Mac, choose Kenwood USB / Bluetooth → Connection → USB → USB mode → KISS to send beacons." }
        guard activity.isConnected, serial.canTransmit else {
            return "Start a KISS connection with beacon and message transmit enabled to transmit."
        }
        if let problem = APRSOutboundPacket.stationProblem(callsign: callsign, path: path) { return problem }
        if beacon.navigation.armed {
            let source = beacon.navigation.fix.map { $0.summary(at: .now) } ?? "Position unavailable"
            return "Movement beaconing is armed on the Mac · \(source). Stop it on the Mac before reviewing a phone beacon."
        }
        if beacon.isAutomatic || beacon.isSending || sending { return "A beacon operation is already active. Stop it or wait on the Mac." }
        return nil
    }

    var messageBlocker: String? {
        if paused { return "Finish Kenwood setup on the Mac before reviewing a message." }
        guard let activity, activity.source == .kiss else { return "Start Kenwood KISS APRS to send messages." }
        guard activity.isConnected, serial.canTransmit, serial.packetConnection != nil else {
            return "Start a verified Kenwood KISS connection with transmit enabled to send messages."
        }
        return APRSOutboundPacket.stationProblem(callsign: callsign, path: path)
    }
    var messageContextKey: String {
        "\(serial.transmissionIdentity)|\(serial.packetConnection?.id.uuidString ?? "")|\(activity?.isConnected ?? false)|\(paused)"
    }
    func reviewedMessageSender() throws -> APRSPacketSender {
        if let blocker = messageBlocker { throw APRSOperationError.invalid(blocker) }
        guard let sender = serial.packetSender() else { throw APRSOperationError.invalid("The Kenwood connection changed.") }
        return sender
    }

    func snapshot() -> RemoteAPRSState {
        synchronize()
        let sentHistory = sentHistoryIsKenwood && (activity != nil || !serial.isRunning)
            ? RemoteAPRSSentBeaconHistory(store: beacon.sentBeaconHistory, sourceLabel: sentHistorySourceLabel, origin: "usb") : nil
        let sentKey = sentHistory.map { "\($0.sourceID)|\($0.totalRecords)|\($0.persistent)|" + $0.records.map { "\($0.id)|\($0.status)|\($0.updatedAt.timeIntervalSince1970)" }.joined(separator: ";") } ?? ""
        if sentHistorySignature != sentKey { sentHistorySignature = sentKey; revision += 1 }
        let health = serial.connectionHealth(inbox: inbox)
        if health != lastHealth { lastHealth = health; revision += 1 }
        let rate = tools.packetsPerMinute(at: .now)
        if rate != lastPacketRate { lastPacketRate = rate; revision += 1 }
        let service = serviceState()
        let bands = activity?.kenwoodPortID.flatMap { KenwoodBandMonitor.shared.remoteStatus(for: $0) }
        if bandStatus != bands { bandStatus = bands; revision += 1 }
        let serviceKey = "\(service.running)|\(service.canStart)|\(service.canStop)|\(service.portName)|\(service.startBlocker ?? "")|\(service.transmitEnabled)|\(service.configurationHint ?? "")"
        if serviceSignature != serviceKey { serviceSignature = serviceKey; revision += 1 }
        let stations = history.stations.values.sorted { $0.packet.time > $1.packet.time }.prefix(80).map { station in
            var weather: [String] = []
            if let value = station.weather?.temperatureF { weather.append("\(value)°F") }
            if let value = station.weather?.humidity { weather.append("\(value)% humidity") }
            if let value = station.weather?.windMPH { weather.append("Wind \(value) mph") }
            return RemoteAPRSStation(id: station.packet.station, source: station.packet.source, heardAt: station.packet.time,
                latitude: station.position?.latitude, longitude: station.position?.longitude, positionAt: station.positionAt,
                detail: Self.bounded(station.packet.body, 256), weather: weather.joined(separator: " · "),
                trail: station.trail.suffix(8).map { .init(latitude: $0.position.latitude, longitude: $0.position.longitude, time: $0.time, receivedVia: $0.receivedVia, symbol: $0.symbol) },
                reception: APRSReceptionHeader(packet: station.packet).portable, receivedVia: station.packet.receivedVia,
                lastRFHeardAt: station.lastRFHeardAt, lastInternetHeardAt: station.lastInternetHeardAt,
                positionReceivedVia: station.positionReceivedVia,
                positionObservations: station.latestPositions?.map { .init(latitude: $0.position.latitude, longitude: $0.position.longitude, time: $0.time, receivedVia: $0.receivedVia, symbol: $0.symbol) }, positionSymbol: station.positionSymbol)
        }.filter(\.valid)
        let packets = history.recent.prefix(60).map { packet in
            let message = APRSMessage.parse(packet).map { "\($0.source) → \($0.addressee): \($0.text)" }
            return RemoteAPRSPacket(id: packet.id, time: packet.time, source: Self.bounded(packet.source, 40),
                line: Self.bounded("\(packet.source)>\(packet.destination)\(packet.path.map { "," + $0 }.joined()):\(packet.body)", 512),
                message: message.map { Self.bounded($0, 256) }, reception: APRSReceptionHeader(packet: packet).portable,
                dataBody: APRSDataDecoder.portableBody(packet), receivedVia: packet.receivedVia, reportedSymbol: packet.symbol)
        }
        return RemoteAPRSState(revision: revision, receiver: Self.bounded(activity?.receiverName ?? "Kenwood APRS", 256),
            status: Self.bounded(activity?.status ?? (serial.activity == nil ? serial.status : "Kenwood APRS is stopped; another USB APRS source is active on the Mac."), 512),
            connected: activity?.isConnected == true, callsign: Self.bounded(callsign, 40), path: Self.bounded(path, 160), beaconBlocker: blocker.map { Self.bounded($0, 512) },
            stations: stations, packets: packets, service: service,
            kenwoodBands: bands, packetConnection: serial.packetConnection?.remoteStatus, origin: "usb", packetsPerMinute: rate,
            connectionHealth: activity == nil ? nil : health, sentBeaconHistory: sentHistory).boundingReceptionMetadata()
    }

    func prepare(_ draft: RemoteBeaconDraft, owner: UUID) throws -> RemoteBeaconPreview {
        synchronize()
        guard draft.valid else { throw APRSOperationError.invalid("Check the position, symbol and comment (43 printable ASCII characters maximum).") }
        if let blocker { throw APRSOperationError.invalid(blocker) }
        guard let sender = serial.packetSender() else { throw APRSOperationError.invalid("The Kenwood KISS connection is unavailable.") }
        let packet = try APRSOutboundPacket.beacon(from: callsign, path: path, latitude: draft.latitude,
            longitude: draft.longitude, symbol: draft.symbol, comment: draft.comment)
        let entry = approvals.prepare(owner: owner, request: draft.id, context: context)
        prepared[owner] = (entry.token, packet, sender)
        return RemoteBeaconPreview(id: draft.id, token: entry.token, tnc2: packet.tnc2,
            expiresAt: entry.expiresAt, positionDescription: draft.positionDescription,
            packetConnection: serial.packetConnection?.remoteStatus, route: serial.transmitRoute(callsign: callsign, path: path))
    }

    func send(token: UUID, owner: UUID) async -> RemoteBeaconResult {
        synchronize()
        let request = prepared[owner]
        // Remove even on errors. A changed radio/settings context requires a new preview.
        guard let entry = approvals.consume(owner: owner, token: token, context: context),
              let request, request.token == token else {
            prepared[owner] = nil
            return RemoteBeaconResult(id: token, message: "The preview expired or the radio/settings changed. Review a new beacon.")
        }
        prepared[owner] = nil
        if let blocker { return RemoteBeaconResult(id: entry.request, message: blocker) }
        guard Date().timeIntervalSince(lastAttempt) >= 10 else {
            return RemoteBeaconResult(id: entry.request, message: "Wait 10 seconds between phone beacon attempts, then review again.")
        }
        lastAttempt = .now; sending = true; revision += 1
        defer { sending = false; revision += 1 }
        let history = beacon.sentBeaconHistory
        let route = serial.transmitRoute(callsign: callsign, path: path)
        var historyID: UUID?
        var writerStarted = false
        do {
            historyID = try history.begin(packet: request.packet, origin: .manual,
                routeLabel: sentHistorySourceLabel, route: route)
            try Task.checkCancellation()
            writerStarted = true
            try await request.sender(request.packet.ax25)
            let uncertain = Task.isCancelled || history.records.first(where: { $0.id == historyID })?.status == .uncertain
            if let historyID {
                history.finish(historyID, status: uncertain ? .uncertain : .submitted,
                    detail: uncertain ? "The phone request or source ended during the host write. The frame may have reached the TNC; it will not be replayed." : nil)
            }
            if uncertain {
                return RemoteBeaconResult(id: entry.request,
                    message: "Beacon submission is uncertain. It may have reached the TNC; check the radio before trying again. It will not be retried automatically.")
            }
            SkywaveLog.event(.receiver, "iPhone APRS beacon handed to Kenwood KISS TNC.")
            return RemoteBeaconResult(id: entry.request, message: "Beacon handed to the Kenwood TNC. RF reception by another station is not confirmed.")
        } catch {
            if let historyID {
                history.finish(historyID, status: writerStarted ? .uncertain : (error is CancellationError ? .cancelled : .failed),
                    detail: error.localizedDescription)
            }
            return RemoteBeaconResult(id: entry.request, message: "Beacon not completed: \(error.localizedDescription). It will not be retried automatically.")
        }
    }

    func forget(_ owner: UUID) { approvals.remove(owner); prepared[owner] = nil }
    func cancelApprovals() { approvals.clear(); prepared.removeAll() }

    static func bounded(_ text: String, _ limit: Int) -> String {
        var result = "", count = 0
        for scalar in text.unicodeScalars {
            if scalar.value < 32 || scalar.value == 127 {
                guard count < limit else { break }
                result.append(" "); count += 1; continue
            }
            let bytes = scalar.utf8.count
            guard count + bytes <= limit else { break }
            result.unicodeScalars.append(scalar); count += bytes
        }
        return result
    }
}
