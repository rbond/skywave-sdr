import Foundation

@MainActor final class DeskReceiverSession {
    let device: RadioDevice
    let radio: any ScanRadio
    var volume: Double
    var muted: Bool
    var antenna: ReceiverAntenna
    var requestedPlayback = true
    var closing = false
    init(device: RadioDevice, radio: any ScanRadio, volume: Double, muted: Bool, antenna: ReceiverAntenna) {
        self.device = device; self.radio = radio; self.volume = volume; self.muted = muted; self.antenna = antenna
    }
    func isUsing(_ other: any ScanRadio) -> Bool { (radio as AnyObject) === (other as AnyObject) }
}

struct DeskReceiverActivity: Identifiable, Equatable {
    let device: RadioDevice
    let frequency: UInt32
    let mode: ReceiverMode
    let receiving: Bool
    let muted: Bool
    var detail = ""
    var failed = false
    var id: String { device.physicalIdentity }
}

extension RadioSession {
    func deskSession(for device: RadioDevice) -> DeskReceiverSession? { deskReceiverSessions[device.physicalIdentity] }
    func deskOwnsPlayback(_ device: RadioDevice) -> Bool {
        guard let route = deskSession(for: device), route.requestedPlayback else { return false }
        return !externalReceiverReservations.contains { $0.device.physicalIdentity == device.physicalIdentity }
            && !receiverActivities.contains { assignedReceiver(for: $0)?.physicalIdentity == device.physicalIdentity }
    }
    func updateDeskAudioState() {
        guard let route = deskReceiverSessions.values.first(where: { $0.isUsing(radio) }) else { return }
        route.volume = volume; route.muted = muted
    }
    func stopDeskReceiver(_ device: RadioDevice) {
        guard deskOwnsPlayback(device) else { return }
        deskSession(for: device)?.requestedPlayback = false
        if let route = deskSession(for: device) {
            route.closing = true; route.radio.stop()
            Task { [weak self, weak route] in
                guard let route else { return }
                await route.radio.waitUntilStopped()
                guard let self, deskSession(for: device) === route else { return }
                route.closing = false; objectWillChange.send()
            }
        }
        objectWillChange.send()
    }
    var deskReceiverActivities: [DeskReceiverActivity] {
        var rows = deskReceiverSessions.values.compactMap { route -> DeskReceiverActivity? in
            guard keepsDeskPlayback, deskOwnsPlayback(route.device) else { return nil }
            let snapshot = route.radio.snapshot(), settings = route.radio.settings()
            return DeskReceiverActivity(device: route.device, frequency: snapshot.tunedFrequency > 0 ? snapshot.tunedFrequency : settings.frequency,
                mode: snapshot.mode, receiving: snapshot.receiving,
                muted: route.isUsing(radio) ? muted || volume == 0 : route.muted || route.volume == 0,
                detail: snapshot.status, failed: !snapshot.running)
        }
        if let current = deskReceiverActivity, !rows.contains(where: { $0.id == current.id }) { rows.append(current) }
        return rows.sorted { $0.id < $1.id }
    }
    /// Mac playback remains active when the desk only changes the viewed receiver.
    /// Scans and external decoders already have their own activity rows.
    var deskReceiverActivity: DeskReceiverActivity? {
        guard !listeningBusy, keepsDeskPlayback, let device = listeningReceiver else { return nil }
        let snapshot = radio.snapshot()
        guard snapshot.running else { return nil }
        let settings = radio.settings()
        return DeskReceiverActivity(device: device,
            frequency: snapshot.tunedFrequency > 0 ? snapshot.tunedFrequency : settings.frequency,
            mode: snapshot.mode, receiving: snapshot.receiving, muted: muted || volume == 0)
    }
}

/// The receiver being viewed is independent of the SDR engines' physical assignments.
struct ReceiverDeskSelection {
    var receiverID: UInt32?

    @MainActor func device(in session: RadioSession) -> RadioDevice? {
        session.receiverDevices.first { $0.id == (receiverID ?? session.selectedDevice) } ?? session.listeningReceiver
    }

    @MainActor @discardableResult mutating func select(_ id: UInt32, in session: RadioSession) -> Bool {
        guard session.receiverDevices.contains(where: { $0.id == id }) else { return false }
        receiverID = id
        // Free Desk receivers retain their own engine. Decoder/scan ownership
        // continues to select inspection only, without reassigning those engines.
        session.selectDeskReceiver(id)
        return true
    }
}
