import Foundation

/// Phone-owned reviews and retry cancellation over the app-owned Kenwood inbox.
/// This layer never opens, configures or grants transmit access to a radio.
@MainActor final class KenwoodRemoteMessages {
    let usb: KenwoodRemoteAPRS
    let bluetooth: MacKenwoodBluetoothAPRS
    var allows: (UUID) -> Bool = { _ in false }
    private struct Signature: Equatable {
        let bluetooth: Bool
        let connection: String
        let setup: APRSSetupSummary
    }
    private struct Review {
        let draft: RemoteRadtelMessageDraft
        let token: UUID
        let deadline: ContinuousClock.Instant
    }
    private var signature: Signature?
    private(set) var context = UUID()
    private var reviews: [UUID: Review] = [:]
    private var owned: [UUID: (APRSMessageInbox, Set<UUID>)] = [:]
    private var revision = 0
    init(usb: KenwoodRemoteAPRS, bluetooth: MacKenwoodBluetoothAPRS) {
        self.usb = usb; self.bluetooth = bluetooth
    }
    private var usesBluetooth: Bool { bluetooth.relaySelected && !usb.serial.isRunning }
    private var inbox: APRSMessageInbox { usesBluetooth ? bluetooth.link.inbox : usb.inbox }
    private var setup: APRSSetupSummary {
        usesBluetooth ? bluetooth.link.packetSetupSummary : usb.serial.packetSetupSummary(callsign: usb.callsign, path: usb.path)
    }
    private var blocker: String? { usesBluetooth ? bluetooth.link.beaconBlocker : usb.messageBlocker }
    private func synchronize() {
        let link = bluetooth.link
        let key = usesBluetooth
            ? "\(link.activitySessionID)|\(link.physicalRadioID?.uuidString ?? "")|\(link.running)|\(link.radioConnected)|\(link.configuringRadio)|\(link.packetSetup.needsManualRecovery)|\(link.foreground)"
            : usb.messageContextKey
        let next = Signature(bluetooth: usesBluetooth, connection: key, setup: setup)
        if next != signature {
            for owner in Set(reviews.keys).union(owned.keys) { forget(owner) }
            signature = next; context = UUID()
        }
    }
    func forget(_ owner: UUID) {
        reviews[owner] = nil
        if let (inbox, ids) = owned.removeValue(forKey: owner) {
            for id in ids { inbox.cancel(id, reason: "Phone left this relay session; further attempts cancelled.") }
        }
    }
    func snapshot(_ base: RemoteAPRSState) -> RemoteAPRSState {
        synchronize(); revision &+= 1
        var result = base
        let guidance = usesBluetooth
            ? "Enable APRS transmit and Read Packet Settings on the Mac. Keep Skywave in the foreground on the Mac. Bluetooth messages use one attempt with a 120-second ACK wait. Configure automatic ACKs on the Mac."
            : "Enable beacon and message transmit in the Kenwood Start review, or on the Mac. USB messages use up to four attempts at 0/30/90/210 seconds, within 330 seconds. Configure automatic ACKs on the Mac."
        let rows = inbox.records.prefix(80).map { row in
            var copy = row; copy.detail = copy.detail.map { KenwoodRemoteAPRS.bounded($0, 512) }; return copy
        }
        result.kenwoodMessages = .init(context: context, messageBlocker: blocker.map { KenwoodRemoteAPRS.bounded($0, 512) }, messages: rows, guidance: guidance)
        // Message changes must refresh even when the underlying packet count does not.
        result = RemoteAPRSState(revision: usesBluetooth ? -revision : revision, receiver: result.receiver,
            status: result.status, connected: result.connected, callsign: result.callsign, path: result.path,
            beaconBlocker: result.beaconBlocker, stations: result.stations, packets: result.packets,
            service: result.service, kenwoodBands: result.kenwoodBands, packetConnection: result.packetConnection,
            origin: result.origin, packetsPerMinute: result.packetsPerMinute, connectionHealth: result.connectionHealth,
            kenwoodMessages: result.kenwoodMessages).boundingReceptionMetadata()
        while (try? SkywaveRemote.frame(.aprs(result))) == nil, let state = result.kenwoodMessages, !state.messages.isEmpty {
            result.kenwoodMessages = .init(context: state.context, messageBlocker: state.messageBlocker,
                messages: Array(state.messages.prefix(state.messages.count / 2)), guidance: state.guidance)
        }
        return result
    }
    private func validate(_ expected: UUID, owner: UUID) throws {
        synchronize()
        guard allows(owner), expected == context else { throw APRSOperationError.invalid("The radio, connection or station changed. Review the message again.") }
    }
    func prepare(_ draft: RemoteRadtelMessageDraft, owner: UUID) throws -> RemoteRadtelMessagePreview {
        try validate(draft.context, owner: owner)
        reviews[owner] = nil
        guard draft.valid else { throw APRSOperationError.invalid("Check the recipient and message text.") }
        if let blocker { throw APRSOperationError.invalid(blocker) }
        let station = setup
        _ = try APRSOutboundPacket.message(from: station.callsign, to: draft.recipient, path: station.path, text: draft.text, identifier: "00001")
        let review = Review(draft: draft, token: UUID(), deadline: .now.advanced(by: .seconds(60)))
        reviews[owner] = review
        return .init(id: draft.id, token: review.token, context: context, station: station.callsign, path: station.path,
            recipient: draft.recipient, text: draft.text, expiresAt: .now.addingTimeInterval(60),
            route: usesBluetooth ? bluetooth.link.transmitRoute : usb.serial.transmitRoute(callsign: usb.callsign, path: usb.path))
    }
    func send(_ token: UUID, owner: UUID) -> RemoteBeaconResult {
        synchronize()
        guard allows(owner), let review = reviews[owner], review.token == token else {
            return .init(id: token, message: "Review expired or changed. Review the message again.")
        }
        reviews[owner] = nil // Consume before queueing; another peer cannot consume this token.
        do {
            try validate(review.draft.context, owner: owner)
            guard ContinuousClock.now < review.deadline else { throw APRSOperationError.invalid("Message review expired.") }
            if let blocker { throw APRSOperationError.invalid(blocker) }
            let source = setup, targetInbox = inbox
            let sender = try usesBluetooth ? bluetooth.link.reviewedMessageSender() : usb.reviewedMessageSender()
            let expected = context
            let route = usesBluetooth ? bluetooth.link.transmitRoute : usb.serial.transmitRoute(callsign: usb.callsign, path: usb.path)
            let id = try targetInbox.sendMessage(from: source.callsign, to: review.draft.recipient, path: source.path, text: review.draft.text, route: route) { [weak self] frame in
                guard let self else { throw CancellationError() }
                try Task.checkCancellation()
                try self.validate(expected, owner: owner)
                if let blocker = self.blocker { throw APRSOperationError.invalid(blocker) }
                try await sender(frame)
            }
            var ids = (owned[owner]?.1 ?? []).filter { saved in targetInbox.records.contains { $0.id == saved && $0.delivery == .waiting } }
            ids.insert(id); owned[owner] = (targetInbox, ids)
            return .init(id: review.draft.id, message: "Message queued on the Mac. Only a matching peer ACK confirms delivery. Leaving Through Mac, backgrounding the phone or disconnecting cancels further phone-owned attempts.")
        } catch { return .init(id: review.draft.id, message: error.localizedDescription) }
    }
    func cancel(context expected: UUID, id: UUID, owner: UUID) {
        guard (try? validate(expected, owner: owner)) != nil else { return }
        inbox.cancel(id); owned[owner]?.1.remove(id)
    }
}
