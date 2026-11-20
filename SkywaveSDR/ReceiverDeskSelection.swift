import Foundation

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
        if !session.scanning && !session.radio.snapshot().running { session.selectReceiver(id) }
        return true
    }
}
