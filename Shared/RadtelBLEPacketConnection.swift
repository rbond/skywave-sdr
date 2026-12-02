import Foundation

/// Raw KISS over Ferrite's transparent BLE serial service. No Link handshake,
/// authentication, module configuration, keepalive or automatic reconnect.
/// Queues are bounded while the shared packet worker awaits a write callback.
@MainActor final class RadtelBLEPacketConnection: RadtelPacketConnection {
    /// Return true when the owner consumed this notification synchronously.
    /// iOS background delivery must not depend on a polling task being resumed.
    var consumeBytes: (([UInt8]) -> Bool)?
    private let transport: any RadioByteTransport
    private let writable: Bool
    private let openTimeout: Duration
    private var opened = false
    private var closing = false
    private var failed = false
    private var input: [[UInt8]] = []
    private var buffered = 0
    private var waiter: CheckedContinuation<Void, Never>?
    private var pendingWake = false
    init(transport: any RadioByteTransport, writable: Bool, openTimeout: Duration = .seconds(15)) {
        self.transport = transport; self.writable = writable; self.openTimeout = openTimeout
    }
    func open() async throws {
        transport.onEvent = { [weak self] event in
            guard let self, !self.closing, !self.failed else { return }
            switch event {
            case .opened: self.opened = true
            case .closed: self.failed = true; self.wake()
            case .bytes(let bytes):
                guard self.opened, !bytes.isEmpty else { return }
                guard bytes.count <= 65_536 else { self.failed = true; self.wake(); return }
                // Preserve notification order across startup: any queued bytes
                // must reach the parser before newer direct-delivery bytes.
                if self.input.isEmpty, self.consumeBytes?(bytes) == true { return }
                guard bytes.count <= 65_536 - self.buffered, self.input.count < 512 else { self.failed = true; self.wake(); return }
                self.input.append(bytes); self.buffered += bytes.count
                self.wake()
            }
        }
        transport.connect()
        let deadline = ContinuousClock.now.advanced(by: openTimeout)
        while !opened {
            try Task.checkCancellation()
            guard !failed, ContinuousClock.now < deadline else { throw FerriteError.transport }
            try await Task.sleep(for: .milliseconds(20))
        }
        try Task.checkCancellation()
        guard !failed else { throw FerriteError.transport }
    }
    func read() throws -> [UInt8]? {
        guard opened, !failed, !closing else { throw FerriteError.disconnected }
        guard !input.isEmpty else { return nil }
        let bytes = input.removeFirst(); buffered -= bytes.count
        // Deliver on this actor before returning across an async witness, so a
        // later notification cannot overtake the chunk just removed above.
        if consumeBytes?(bytes) == true { return nil }
        return bytes
    }
    func write(_ frame: [UInt8]) async throws {
        try Task.checkCancellation()
        guard writable, opened, !failed, !closing, frame.count <= 4_100 else { throw FerriteError.transport }
        try await withCheckedThrowingContinuation { (completion: CheckedContinuation<Void, Error>) in
            transport.write(frame) { success in
                if success { completion.resume() } else { completion.resume(throwing: FerriteError.transport) }
            }
        }
    }
    func close() async {
        guard !closing else { return }
        closing = true; input = []; buffered = 0; transport.onEvent = nil; consumeBytes = nil; wake()
        // Production BLE transport confirms actual OS closure before returning;
        // keep the endpoint lease until then, including during a slow disconnect.
        await withCheckedContinuation { completion in transport.disconnect { completion.resume() } }
    }
    func wake() { pendingWake = true; let waiting = waiter; waiter = nil; waiting?.resume() }
    func waitForActivity() async {
        if pendingWake { pendingWake = false; return }
        guard input.isEmpty, !failed, !closing, !Task.isCancelled else { return }
        await withTaskCancellationHandler {
            await withCheckedContinuation { completion in
                if pendingWake || Task.isCancelled || !input.isEmpty || failed || closing { pendingWake = false; completion.resume() }
                else { waiter = completion }
            }
        } onCancel: { Task { @MainActor [weak self] in self?.wake() } }
    }
}
