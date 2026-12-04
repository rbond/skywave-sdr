import Foundation

struct RadtelBeaconReview: Identifiable {
    let id = UUID()
    let connection: UUID
    let radioID: UUID
    let endpointID: String
    let hardwareIdentity: String
    let draft: APRSBeaconDraft
    let packet: APRSOutboundPacket
    let createdAt: Date
    let expiresAt: Date
    let deadline: ContinuousClock.Instant
    var position: APRSPositionFix? = nil
    var route: APRSTransmitRoute? = nil
}

/// One bounded write grant. Cancelling while queued prevents a later write;
/// once writing starts, a serial submission can no longer be recalled.
final class RadtelPacketWrite: @unchecked Sendable {
    enum Kind { case beacon, message, acknowledgement }
    let id = UUID()
    let controlLease: UUID
    let frame: [UInt8]
    let kind: Kind
    let automatic: Bool
    private let lock = NSLock()
    private enum State { case queued, writing, cancelled }
    private var state = State.queued
    var writingStarted: Bool { lock.withLock { state == .writing } }
    private let expiresAt: Date
    private let createdAt: Date
    private let deadline: ContinuousClock.Instant
    init(review: RadtelBeaconReview, controlLease: UUID, automatic: Bool = false) {
        kind = .beacon
        self.automatic = automatic
        self.controlLease = controlLease; frame = KISSFrame.data(review.packet.ax25)
        createdAt = review.createdAt; expiresAt = review.expiresAt; deadline = review.deadline
    }
    init(packet: [UInt8], kind: Kind, controlLease: UUID, at date: Date, deadline: ContinuousClock.Instant) {
        self.kind = kind; automatic = false; self.controlLease = controlLease; frame = KISSFrame.data(packet)
        createdAt = date; expiresAt = .distantFuture; self.deadline = deadline
    }
    func begin(at date: Date) -> Bool {
        lock.withLock {
            guard state == .queued, date >= createdAt, date < expiresAt, ContinuousClock.now < deadline else { state = .cancelled; return false }
            state = .writing; return true
        }
    }
    @discardableResult func cancel() -> Bool {
        lock.withLock {
            guard state != .writing else { return false }
            state = .cancelled; return true
        }
    }
}

/// Task cancellation marks a queued frame synchronously, before an actor hop
/// can race the USB worker. A write already in progress cannot be recalled.
final class RadtelPacketCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var write: RadtelPacketWrite?
    func install(_ write: RadtelPacketWrite) -> Bool {
        lock.withLock {
            guard !cancelled else { write.cancel(); return false }
            self.write = write; return true
        }
    }
    func cancel() -> UUID? {
        lock.withLock { cancelled = true; write?.cancel(); return write?.id }
    }
}
