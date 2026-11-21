import Combine
import Foundation

/// Owned by the APRS window, so changing activity tabs does not end an explicit schedule.
@MainActor
final class APRSBeaconTransmitter: ObservableObject {
    @Published private(set) var isAutomatic = false
    @Published private(set) var isSending = false
    @Published private(set) var nextBeaconAt: Date?
    @Published private(set) var intervalMinutes: Int?
    @Published private(set) var sentCount = 0
    @Published private(set) var status = ""
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private let minuteDuration: Duration
    private let latenessTolerance: Duration

    init(minuteDuration: Duration = .seconds(60), latenessTolerance: Duration = .seconds(30)) {
        self.minuteDuration = minuteDuration
        self.latenessTolerance = latenessTolerance
    }

    deinit { task?.cancel() }

    func sendOnce(_ packet: APRSOutboundPacket, send: @escaping APRSPacketSender) {
        guard !isAutomatic, !isSending else { return }
        generation = UUID()
        let token = generation
        isSending = true
        task = Task { [weak self] in
            _ = await self?.transmit(packet, send: send, token: token)
            if self?.generation == token { self?.task = nil }
        }
    }

    func start(_ packet: APRSOutboundPacket, every minutes: Int, send: @escaping APRSPacketSender) throws {
        guard (1...1_440).contains(minutes) else {
            throw APRSOperationError.invalid("Choose an automatic beacon interval from 1 to 1440 whole minutes.")
        }
        guard !isAutomatic, !isSending else {
            throw APRSOperationError.invalid("Stop the current beacon operation before starting another schedule.")
        }
        generation = UUID()
        let token = generation
        let interval = minuteDuration * minutes
        let tolerance = latenessTolerance
        isAutomatic = true; isSending = true
        intervalMinutes = minutes; sentCount = 0; nextBeaconAt = nil
        status = "Automatic beaconing started; sending the reviewed position now…"
        SkywaveLog.event(.receiver, "APRS automatic beaconing started (every \(minutes) minutes).")
        // Keep only a weak reference across sleeps; destroying the owner cancels its schedule.
        task = Task { [weak self] in
            guard await self?.transmit(packet, send: send, token: token) == true else { return }
            while !Task.isCancelled, self?.generation == token, self?.isAutomatic == true {
                let due = ContinuousClock.now.advanced(by: interval)
                self?.nextBeaconAt = Date.now.addingTimeInterval(Double(minutes) * 60)
                do { try await Task.sleep(until: due, clock: .continuous) }
                catch { return }
                guard !Task.isCancelled, self?.generation == token, self?.isAutomatic == true else { return }
                // A long main-thread stall must not flush overdue beacons in a burst.
                if ContinuousClock.now > due.advanced(by: tolerance) { continue }
                guard await self?.transmit(packet, send: send, token: token) == true else { return }
            }
        }
    }

    func stop(reason: String = "Automatic beaconing stopped.") {
        guard isAutomatic || isSending || task != nil else { return }
        let automatic = isAutomatic
        generation = UUID()
        task?.cancel(); task = nil
        isAutomatic = false; isSending = false; nextBeaconAt = nil; intervalMinutes = nil
        status = reason
        if automatic { SkywaveLog.event(.receiver, "APRS automatic beaconing stopped.") }
    }

    private func transmit(_ packet: APRSOutboundPacket, send: APRSPacketSender, token: UUID) async -> Bool {
        guard generation == token, !Task.isCancelled else { return false }
        isSending = true; nextBeaconAt = nil
        do {
            try Task.checkCancellation()
            try await send(packet.ax25)
            try Task.checkCancellation()
            guard generation == token else { return false }
            isSending = false; sentCount += 1
            status = "Beacon handed to the TNC at \(Date.now.formatted(date: .omitted, time: .standard))."
            return true
        } catch {
            guard generation == token else { return false }
            stop(reason: "Beacon not completed: \(error.localizedDescription)\(isAutomatic ? " Automatic beaconing stopped; start it again when ready." : "")")
            return false
        }
    }
}
