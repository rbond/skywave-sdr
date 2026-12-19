import Foundation
import IOKit

/// One worker owns the descriptor for its entire lifetime. Main-actor writes
/// enter a bounded queue; Stop waits for the worker to restore/close the port.
private final class FerriteSerialQueue: @unchecked Sendable {
    enum Command { case bytes([UInt8]), baud(Int, UUID) }
    private let lock = NSLock()
    private var outgoing: [Command] = []
    private var cancelled = false
    func enqueue(_ command: Command) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled, outgoing.count < 4 else { return false }
        outgoing.append(command); return true
    }
    func next() -> Command? {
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
    private var baudCallbacks: [UUID: (Bool) -> Void] = [:]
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
                        while let command = queue.next() {
                            switch command {
                            case .bytes(let bytes): try connection.write(bytes)
                            case .baud(let rate, let token):
                                try connection.changeBaud(rate)
                                await self?.configured(token, success: true)
                            }
                        }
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
        completion(!closing && bytes.count <= FerriteWire.maxWire + 1 && queue.enqueue(.bytes(bytes)))
    }
    func changeCableBaud(_ rate: Int, completion: @escaping (Bool) -> Void) {
        let token = UUID()
        guard !closing, worker != nil, [115_200,230_400].contains(rate) else { completion(false); return }
        baudCallbacks[token] = completion
        if !queue.enqueue(.baud(rate, token)) { configured(token, success: false) }
    }
    private func configured(_ token: UUID, success: Bool) { baudCallbacks.removeValue(forKey: token)?(success && !closing) }
    func disconnect(completion: @escaping () -> Void) {
        closeCallbacks.append(completion); closing = true; queue.stop(); worker?.cancel()
        if worker == nil { finished() }
    }
    private func finished() {
        worker = nil
        let baud = baudCallbacks.values; baudCallbacks.removeAll(); baud.forEach { $0(false) }
        let callbacks = closeCallbacks; closeCallbacks.removeAll()
        if !closing { onEvent?(.closed) }
        callbacks.forEach { $0() }
    }
}

/// Watch macOS serial device arrivals and removals without opening any port.
/// The shared hub owns discovery for the app lifetime. Test hubs inject ports.
private final class FerriteUSBNotifications {
    private let port: IONotificationPortRef
    private var iterators: [io_iterator_t] = []

    init?() {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return nil }
        self.port = port
        IONotificationPortSetDispatchQueue(port, .main)
        for event in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            let result = IOServiceAddMatchingNotification(port, event, IOServiceMatching("IOSerialBSDClient"), { _, changes in
                FerriteUSBNotifications.drain(changes)
                Task { @MainActor in FerriteMacDiscovery.refresh() }
            }, nil, &iterator)
            guard result == KERN_SUCCESS else { continue }
            iterators.append(iterator)
            Self.drain(iterator)  // Arm delivery without treating existing devices as a change.
        }
    }

    private static func drain(_ iterator: io_iterator_t) {
        while case let service = IOIteratorNext(iterator), service != 0 { IOObjectRelease(service) }
    }

    deinit {
        for iterator in iterators { IOObjectRelease(iterator) }
        IONotificationPortDestroy(port)
    }
}

@MainActor enum FerriteMacDiscovery {
    private static let notifications = FerriteUSBNotifications()
    static func refresh(_ target: FerriteRadioHub? = nil) {
        let hub = target ?? .shared
        if hub === FerriteRadioHub.shared { _ = notifications }
        // CH340 identifies a programming-cable candidate, never its attached radio.
        let ports = SerialPacketPort.discover().filter { $0.usbVendorID == 0x1A86 }
        hub.makeUSB = { endpoint in
            guard let port = SerialPacketPort.discover().first(where: { "usb:\($0.id)" == endpoint.id && $0.usbVendorID == 0x1A86 }) else { return nil }
            return FerriteUSBTransport(port: port)
        }
        let detected = ports.map { RadioEndpoint(id: "usb:\($0.id)", kind: .usbSerial, label: "Programming cable · \($0.name)") }
        if hub.candidates.filter({ $0.kind == .usbSerial }) != detected {
            hub.updateCandidates(detected, kind: .usbSerial)
        }
    }
}
