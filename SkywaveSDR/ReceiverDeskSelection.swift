import Foundation

struct DeskReceiverActivity: Identifiable, Equatable {
    let device: RadioDevice
    let frequency: UInt32
    let mode: ReceiverMode
    let receiving: Bool
    let muted: Bool
    var id: String { device.identity }
}

extension RadioSession {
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
        // Idle selection still prepares the receiver for normal desk tuning. During
        // reception, only the view changes; selectReceiver's ownership guards remain.
        if !session.scanning && (!session.radio.snapshot().running || session.phoneSharesDesk) { session.selectReceiver(id) }
        return true
    }
}
