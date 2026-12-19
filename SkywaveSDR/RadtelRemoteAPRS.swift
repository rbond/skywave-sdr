import Foundation

/// Paired-phone access to the Mac packet service. Start explicitly opens one
/// verified KISS endpoint; no radio setup commands or arbitrary bytes enter it.
@MainActor final class RadtelRemoteAPRS {
    let manager: RadtelAPRSManager
    private struct Context: Equatable {
        let radio: UUID
        let connection: UUID?
        let endpoint: String?
        let identity: String?
        let draft: APRSBeaconDraft
        let beaconAccess: UUID
        let messageAccess: UUID
        let movement: Bool
        let setup: APRSSetupSummary
    }
    private struct Approval {
        let request: UUID
        let token: UUID
        let context: UUID
        let deadline: ContinuousClock.Instant
        let beacon: RadtelBeaconReview?
        let message: RemoteRadtelMessageDraft?
    }
    private var signature: Context?
    private var wasSelected = false
    private(set) var context = UUID()
    private var revision = 0
    private var approvals: [UUID: Approval] = [:]
    private var sends: [UUID: (UUID, Task<RemoteBeaconResult, Never>)] = [:]
    private var messages: [UUID: (RadtelAPRS, Set<UUID>)] = [:]
    init(manager: RadtelAPRSManager? = nil) { self.manager = manager ?? .shared }
    var selected: Bool { manager.relaySelected }
    /// Authenticated server peers can explicitly choose a model. Legacy phones
    /// retain the Mac-selected-source behavior; choice never changes Mac prefs.
    var peerSelection: ((UUID) -> RemoteAPRSRelaySource?)?
    private func allows(_ owner: UUID) -> Bool {
        RemoteAPRSRelaySource.resolve(peerSelection?(owner), macRadtelSelected: selected) == .radtel
    }

    func synchronize() {
        let receiver = manager.relayReceiver
        let next = receiver.map { Context(radio: $0.radioID, connection: $0.connectionID, endpoint: $0.endpointID,
            identity: $0.radio?.hardwareIdentity, draft: $0.beaconDraft, beaconAccess: $0.beaconAccessID,
            messageAccess: $0.messageAccessID, movement: $0.navigation.armed, setup: $0.packetSetupSummary) }
        let changedRadio = signature != next
        if wasSelected != selected || changedRadio {
            for owner in Set(approvals.keys).union(sends.keys).union(messages.keys)
                where changedRadio || peerSelection?(owner) == nil { forget(owner) }
            signature = next; wasSelected = selected
            if changedRadio { context = UUID() }
        }
    }
    func forget(_ owner: UUID) {
        approvals[owner] = nil; sends.removeValue(forKey: owner)?.1.cancel()
        if let (receiver, ids) = messages.removeValue(forKey: owner) {
            for id in ids { receiver.inbox.cancel(id, reason: "Phone left this relay session; further retries cancelled.") }
        }
    }
    func snapshot() -> RemoteAPRSState {
        synchronize(); revision &+= 1
        let bound = KenwoodRemoteAPRS.bounded
        let receiver = manager.relayReceiver
        let history = receiver?.tools.history ?? APRSStationHistory()
        let stations = history.stations.values.sorted { $0.packet.time > $1.packet.time }.prefix(80).map { station in
            RemoteAPRSStation(id: bound(station.id, 80), source: bound(station.packet.source, 40), heardAt: station.packet.time,
                latitude: station.position?.latitude, longitude: station.position?.longitude, positionAt: station.positionAt,
                detail: bound(station.packet.body, 256), weather: bound(station.weatherSummary, 160),
                trail: station.trail.suffix(8).map { .init(latitude: $0.position.latitude, longitude: $0.position.longitude, time: $0.time, receivedVia: $0.receivedVia, symbol: $0.symbol) },
                reception: APRSReceptionHeader(packet: station.packet).portable, receivedVia: station.packet.receivedVia,
                lastRFHeardAt: station.lastRFHeardAt, lastInternetHeardAt: station.lastInternetHeardAt,
                positionReceivedVia: station.positionReceivedVia,
                positionObservations: station.latestPositions?.map { .init(latitude: $0.position.latitude, longitude: $0.position.longitude, time: $0.time, receivedVia: $0.receivedVia, symbol: $0.symbol) }, positionSymbol: station.positionSymbol)
        }.filter(\.valid)
        let packets = history.recent.prefix(60).map { packet in
            RemoteAPRSPacket(id: packet.id, time: packet.time, source: bound(packet.source, 40),
                line: bound("\(packet.source)>\(packet.destination)\(packet.path.map { "," + $0 }.joined()):\(packet.body)", 512),
                message: APRSMessage.parse(packet).map { bound("\($0.source) → \($0.addressee): \($0.text)", 256) },
                reception: APRSReceptionHeader(packet: packet).portable, dataBody: APRSDataDecoder.portableBody(packet), receivedVia: packet.receivedVia, reportedSymbol: packet.symbol)
        }
        let setup = receiver?.packetSetupSummary ?? APRSSetupSummary(callsign: "", path: "", transport: "Radtel",
            connected: false, transmitAccess: "Unavailable")
        let relaySetup = APRSSetupSummary(callsign: setup.callsign, path: setup.path, transport: "Through Mac → \(setup.transport)",
            connected: setup.connected, transmitAccess: setup.transmitAccess, band: setup.band, packetMode: setup.packetMode,
            frequencyHz: setup.frequencyHz, modem: setup.modem, power: setup.power, readAt: setup.readAt,
            settingsSource: setup.settingsSource, note: setup.note)
        let rows = (receiver?.inbox.records ?? []).prefix(80).map { row in
            var copy = row; copy.detail = copy.detail.map { bound($0, 512) }; return copy
        }
        let missing = "Select and verify a Radtel radio in Receiver Setup on the Mac first."
        let radioLabel = receiver?.radio.map { "\($0.name) · \($0.hardwareIdentity.suffix(6).uppercased())" } ?? "Radtel"
        var snapshot = RemoteAPRSState(revision: revision, receiver: bound("\(radioLabel) · \(receiver?.transportLabel ?? "KISS") · Through Mac", 256),
            status: bound(receiver?.status ?? missing, 512), connected: receiver?.connected ?? false,
            callsign: bound(setup.callsign, 40), path: bound(setup.path, 160),
            beaconBlocker: receiver?.beaconConnectionBlocker ?? (receiver == nil ? missing : nil), stations: stations, packets: packets,
            origin: "radtel", packetsPerMinute: min(6000, history.recent.filter { Date().timeIntervalSince($0.time) >= 0 && Date().timeIntervalSince($0.time) < 60 }.count),
            connectionHealth: receiver?.connectionHealth,
            radtel: .init(context: context, radioID: receiver?.radioID, connectionID: receiver?.connectionID,
                setup: relaySetup, messageBlocker: receiver?.messageBlocker ?? (receiver == nil ? missing : nil), messages: rows,
                control: receiver.map { controlState($0) }),
            sentBeaconHistory: receiver.flatMap {
                RemoteAPRSSentBeaconHistory(store: $0.sentBeaconHistory, sourceLabel: bound("\(radioLabel) · \($0.transportLabel) KISS", 160), origin: "radtel")
            })
            .boundingReceptionMetadata()
        // Message status is optional enrichment too. JSON escaping must never
        // push this newer relay beyond the established wire-frame budget.
        while (try? SkywaveRemote.frame(.aprs(snapshot))) == nil, let current = snapshot.radtel, !current.messages.isEmpty {
            snapshot.radtel = .init(context: current.context, radioID: current.radioID, connectionID: current.connectionID,
                setup: current.setup, messageBlocker: current.messageBlocker, messages: Array(current.messages.prefix(current.messages.count / 2)), control: current.control)
        }
        return snapshot
    }
    private func controlState(_ receiver: RadtelAPRS) -> RemoteRadtelControlState {
        let bound = KenwoodRemoteAPRS.bounded
        // Enumerate hardware once per snapshot. Reserve space for the running
        // connection before applying the wire limit, even in a large inventory.
        var choices = receiver.packetConnectionChoices
        if receiver.active, let index = choices.firstIndex(where: { $0.id == receiver.endpointID }) {
            let active = choices.remove(at: index)
            choices.insert(active, at: 0)
        }
        let detected = Set(choices.filter { $0.endpoint.kind == .usbSerial && !$0.savedOnly }.map(\.id))
        let endpoints = choices.prefix(16).map { choice in
            let endpoint = choice.endpoint
            return RemoteRadtelEndpoint(id: endpoint.id, label: bound(choice.detailTitle, 256),
                transport: endpoint.kind == .bluetoothLE ? .bluetooth : .usb,
                blocker: receiver.startBlocker(endpointID: endpoint.id, detectedUSBIDs: detected).map { bound($0, 512) },
                savedOnly: choice.savedOnly ? true : nil)
        }.filter(\.valid)
        let previous = receiver.endpointID ?? receiver.radio?.preferredEndpointID
        let preferred: String?
        if let previous {
            // A missing cable must not silently route a new review to Bluetooth.
            preferred = endpoints.first { $0.id == previous && ($0.selectable || receiver.active) }?.id
        } else {
            let available = endpoints.filter(\.selectable)
            preferred = available.count == 1 ? available.first?.id : nil
        }
        return .init(running: receiver.active, canStop: receiver.active && receiver.phase != .stopping,
            endpoints: endpoints, preferredEndpointID: preferred,
            transmitBlocker: receiver.beaconRecoveryRequired ? "Resolve the uncertain packet write on the Mac before enabling transmit. Receive-only Start remains available." : nil)
    }

    func setRunning(_ request: RemoteRadtelServiceRequest, owner: UUID) throws -> String {
        guard request.valid else { throw APRSOperationError.invalid("Select a verified endpoint and confirm the radio's KISS routing before starting.") }
        let receiver = try receiver(expected: request.context, owner: owner)
        if !request.running {
            guard receiver.active else { return "Radtel APRS is already stopped." }
            guard receiver.phase != .stopping else { return "Radtel KISS is closing on the Mac." }
            receiver.stop()
            return "Stopping the shared Radtel KISS connection, beaconing and pending message attempts. The radio's KISS setting is unchanged."
        }
        guard let endpoint = request.endpointID else { throw APRSOperationError.invalid("Choose a verified Mac connection.") }
        if let blocker = receiver.startBlocker(endpointID: endpoint) { throw APRSOperationError.invalid(blocker) }
        if (request.allowBeacons || request.allowMessages), receiver.beaconRecoveryRequired {
            throw APRSOperationError.invalid("Resolve packet recovery on the Mac before enabling transmit, or start receive-only.")
        }
        receiver.start(endpointID: endpoint, confirmsCableAndKISS: true,
            allowBeaconTransmit: request.allowBeacons, allowMessageTransmit: request.allowMessages, selectAPRSInputSource: false)
        guard receiver.active else { throw APRSOperationError.invalid(receiver.status) }
        return "Opening the Mac's Radtel \(receiver.transportLabel) KISS connection · \(receiver.accessLabel). No RF packets were sent by Start."
    }

    private func receiver(expected: UUID, owner: UUID) throws -> RadtelAPRS {
        synchronize()
        guard allows(owner), expected == context, let receiver = manager.relayReceiver else {
            throw APRSOperationError.invalid("The Mac's radio, connection or permissions changed. Review again.")
        }
        return receiver
    }
    func prepareBeacon(_ draft: RemoteBeaconDraft, owner: UUID) throws -> RemoteBeaconPreview {
        guard let expected = draft.radtelContext else { throw APRSOperationError.invalid("Refresh the Radtel relay before reviewing.") }
        let receiver = try receiver(expected: expected, owner: owner)
        guard sends[owner] == nil else { throw APRSOperationError.invalid("Wait for the current submission to finish.") }
        approvals[owner] = nil
        let review = try receiver.makeRemoteBeaconReview(draft), token = UUID()
        approvals[owner] = .init(request: draft.id, token: token, context: context, deadline: review.deadline, beacon: review, message: nil)
        return .init(id: draft.id, token: token, tnc2: review.packet.tnc2, expiresAt: review.expiresAt,
            positionDescription: draft.positionDescription, radtelContext: context, route: receiver.transmitRoute)
    }
    func sendBeacon(_ token: UUID, owner: UUID) async -> RemoteBeaconResult {
        synchronize()
        guard allows(owner), let approval = approvals.removeValue(forKey: owner), approval.token == token,
              approval.context == context, ContinuousClock.now < approval.deadline,
              let review = approval.beacon, let signature, let receiver = manager.relayReceiver else {
            return .init(id: token, message: "Review expired or changed. Nothing was submitted; review again.")
        }
        let task = Task { @MainActor in
            do {
                try await receiver.transmitRemoteBeacon(review, localDraft: signature.draft, access: signature.beaconAccess)
                return RemoteBeaconResult(id: approval.request, message: "Beacon submitted to the Mac's Radtel \(receiver.transportLabel) connection. RF transmission and peer reception remain unconfirmed.")
            } catch { return RemoteBeaconResult(id: approval.request, message: "Beacon submission ended: \(error.localizedDescription). A started write cannot be recalled; check the Mac before retrying.") }
        }
        let sendID = UUID()
        sends[owner] = (sendID, task)
        let result = await task.value
        if sends[owner]?.0 == sendID { sends[owner] = nil }
        return result
    }
    func prepareMessage(_ draft: RemoteRadtelMessageDraft, owner: UUID) throws -> RemoteRadtelMessagePreview {
        let receiver = try receiver(expected: draft.context, owner: owner)
        approvals[owner] = nil
        if let blocker = receiver.messageBlocker { throw APRSOperationError.invalid(blocker) }
        _ = try APRSOutboundPacket.message(from: receiver.beaconDraft.callsign, to: draft.recipient, path: receiver.beaconDraft.path, text: draft.text, identifier: "00001")
        let token = UUID(), expires = Date().addingTimeInterval(60)
        approvals[owner] = .init(request: draft.id, token: token, context: context, deadline: .now.advanced(by: .seconds(60)), beacon: nil, message: draft)
        return .init(id: draft.id, token: token, context: context, station: receiver.beaconDraft.callsign,
            path: receiver.beaconDraft.path, recipient: draft.recipient, text: draft.text, expiresAt: expires, route: receiver.transmitRoute)
    }
    func sendMessage(_ token: UUID, owner: UUID) -> RemoteBeaconResult {
        synchronize()
        guard allows(owner), let approval = approvals.removeValue(forKey: owner), approval.token == token,
              approval.context == context, ContinuousClock.now < approval.deadline,
              let draft = approval.message else { return .init(id: token, message: "Review expired or changed. Review the message again.") }
        do {
            let receiver = try receiver(expected: approval.context, owner: owner)
            guard let sender = receiver.messageSender() else { throw APRSOperationError.invalid(receiver.messageBlocker ?? "Message access is unavailable.") }
            let id = try receiver.inbox.sendMessage(from: receiver.beaconDraft.callsign, to: draft.recipient,
                path: receiver.beaconDraft.path, text: draft.text, route: receiver.transmitRoute, send: sender)
            var ids = (messages[owner]?.1 ?? []).filter { saved in receiver.inbox.records.contains { $0.id == saved && $0.delivery == .waiting } }; ids.insert(id); messages[owner] = (receiver, ids)
            return .init(id: approval.request, message: "Message queued on the Mac with up to four bounded attempts. Only a matching peer ACK confirms delivery. Leaving Through Mac or disconnecting cancels further retries.")
        } catch { return .init(id: approval.request, message: error.localizedDescription) }
    }
    func cancelMessage(context expected: UUID, id: UUID, owner: UUID) {
        guard let receiver = try? receiver(expected: expected, owner: owner) else { return }
        // Explicit cancellation may also stop a waiting message created on the Mac.
        receiver.inbox.cancel(id)
        messages[owner]?.1.remove(id)
    }
}
