import Foundation

/// One worker owns the descriptor for its entire lifetime. Main-actor writes
/// enter a bounded queue; Stop waits for the worker to restore/close the port.
private final class FerriteSerialQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var outgoing: [[UInt8]] = []
    private var cancelled = false
    func enqueue(_ bytes: [UInt8]) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled, outgoing.count < 4 else { return false }
        outgoing.append(bytes); return true
    }
    func next() -> [UInt8]? {
        lock.lock(); defer { lock.unlock() }
        return outgoing.isEmpty ? nil : outgoing.removeFirst()
    }
    func stop() { lock.lock(); cancelled = true; outgoing.removeAll(); lock.unlock() }
    var stopped: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}

@MainActor final class FerriteUSBTransport: RadioByteTransport {
    var onEvent: ((RadioByteEvent) -> Void)?
    private let port: SerialPacketPort
    private let queue = FerriteSerialQueue()
    private var worker: Task<Void, Never>?
    private var closeCallbacks: [() -> Void] = []
    private var closing = false
    init(port: SerialPacketPort) { self.port = port }
    func connect() {
        guard worker == nil, !closing else { return }
        let port = port, queue = queue
        worker = Task.detached { [weak self] in
            do {
                let connection = try SerialPacketConnection(port: port, baud: 115_200, allowWrites: true)
                do {
                    await self?.opened()
                    while !queue.stopped, !Task.isCancelled {
                        while let bytes = queue.next() { try connection.write(bytes) }
                        if let bytes = try connection.read() { await self?.received(bytes) }
                    }
                } catch { connection.close(); throw error }
                connection.close()
            } catch { /* Raw errors/paths never enter shared diagnostics. */ }
            await self?.finished()
        }
    }
    private func opened() { if !closing { onEvent?(.opened) } }
    private func received(_ bytes: [UInt8]) { if !closing { onEvent?(.bytes(bytes)) } }
    func write(_ bytes: [UInt8], completion: @escaping (Bool) -> Void) {
        completion(!closing && bytes.count <= FerriteWire.maxWire + 1 && queue.enqueue(bytes))
    }
    func disconnect(completion: @escaping () -> Void) {
        closeCallbacks.append(completion); closing = true; queue.stop(); worker?.cancel()
        if worker == nil { finished() }
    }
    private func finished() {
        worker = nil
        let callbacks = closeCallbacks; closeCallbacks.removeAll()
        if !closing { onEvent?(.closed) }
        callbacks.forEach { $0() }
    }
}

@MainActor enum FerriteMacDiscovery {
    static func refresh(_ target: FerriteRadioHub? = nil) {
        let hub = target ?? .shared
        // CH340 identifies a programming-cable candidate, never its attached radio.
        let ports = SerialPacketPort.discover().filter { $0.usbVendorID == 0x1A86 }
        hub.makeUSB = { endpoint in
            guard let port = SerialPacketPort.discover().first(where: { "usb:\($0.id)" == endpoint.id && $0.usbVendorID == 0x1A86 }) else { return nil }
            return FerriteUSBTransport(port: port)
        }
        hub.updateCandidates(ports.map { .init(id: "usb:\($0.id)", kind: .usbSerial, label: "Programming cable · \($0.name)") }, kind: .usbSerial)
    }
}
