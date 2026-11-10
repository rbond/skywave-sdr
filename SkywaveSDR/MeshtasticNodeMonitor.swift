import Combine
import Darwin
import Foundation

@MainActor
final class MeshtasticNodeMonitor: ObservableObject {
    @Published private(set) var ports: [String] = []
    @Published private(set) var packets: [MeshtasticPacket] = []
    @Published private(set) var names: [UInt32: String] = [:]
    @Published private(set) var status = "Connect a Meshtastic node by USB to see decoded packets."
    @Published private(set) var busy = false
    @Published private(set) var example = false
    private var task: Task<Void, Never>?

    func refreshPorts() {
        ports = ((try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? [])
            .filter { $0.hasPrefix("cu.") && ["usb", "uart", "serial"].contains(where: $0.lowercased().contains) }
            .map { "/dev/" + $0 }.sorted()
    }

    func connect(_ port: String) {
        guard !busy, ports.contains(port) else { return }
        busy = true
        example = false
        packets = []
        names = [:]
        status = "Connecting to the USB node…"
        task = Task {
            defer { busy = false; task = nil }
            do {
                try await receive(on: port)
            } catch is CancellationError {
                status = "USB node disconnected."
            } catch {
                SkywaveLog.failure(.decoder, "Meshtastic USB reception failed.", error)
                status = error.localizedDescription
            }
        }
    }

    func disconnect() { task?.cancel() }

    func loadExample() {
        guard !busy else { return }
        example = true
        names = [0x33ab21ce: "Trail Node", 0x9ba041e2: "Ridge Node"]
        let now = Date.now
        packets = [
            MeshtasticPacket(time: now, sender: 0x33ab21ce, destination: .max, kind: "Text",
                             detail: "Checking in from the trailhead.", rssi: -91, snr: 6.5, hopsRemaining: 2, viaMQTT: false),
            MeshtasticPacket(time: now.addingTimeInterval(-12), sender: 0x9ba041e2, destination: .max, kind: "Telemetry",
                             detail: "Battery reported at 84%.", rssi: -113, snr: -5.3, hopsRemaining: 1, viaMQTT: false)
        ]
        status = "Showing example packets."
    }

    func label(for node: UInt32) -> String {
        node == .max ? "Broadcast" : names[node] ?? MeshtasticPacket.nodeID(node)
    }

    private func receive(on port: String) async throws {
        let fd = Darwin.open(port, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { throw serialError("Couldn’t open the USB port.") }
        defer { Darwin.close(fd) }
        var previous = termios()
        guard tcgetattr(fd, &previous) == 0 else { throw serialError("Couldn’t read the USB port settings.") }
        var settings = previous
        cfmakeraw(&settings)
        settings.c_cflag |= tcflag_t(CLOCAL | CREAD)
        settings.c_cflag &= ~tcflag_t(HUPCL | CRTSCTS)
        guard cfsetspeed(&settings, speed_t(B115200)) == 0, tcsetattr(fd, TCSANOW, &settings) == 0 else {
            throw serialError("Couldn’t configure the USB port.")
        }
        defer { _ = tcsetattr(fd, TCSANOW, &previous) }

        try send([UInt8](repeating: 0xc3, count: 32), to: fd)
        try await Task.sleep(for: .milliseconds(150))
        let nonce = UInt8.random(in: 1...127)
        try send(MeshtasticStream.frame([0x18, nonce]), to: fd)
        defer { try? send(MeshtasticStream.frame([0x20, 1]), to: fd) }

        var stream = MeshtasticStream()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        var connected = false
        let deadline = ContinuousClock.now + .seconds(15)
        var heartbeat = ContinuousClock.now + .seconds(20)
        while !Task.isCancelled {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count > 0 {
                for event in stream.ingest(buffer.prefix(count)) {
                    switch event {
                    case .configured(let value) where value == UInt32(nonce):
                        connected = true
                        status = "USB node connected · waiting for packets."
                    case .node(let id, let name): names[id] = name
                    case .packet(let packet):
                        packets.insert(packet, at: 0)
                        if packets.count > 200 { packets.removeLast() }
                        if connected { status = "Receiving packets from the USB node." }
                    case .rebooted where connected:
                        throw RadioError.message("The Meshtastic node restarted. Connect again after it finishes booting.")
                    default: break
                    }
                }
            } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
                throw RadioError.message("The USB node disconnected. Reconnect the cable and try again.")
            }
            let now = ContinuousClock.now
            if !connected, now >= deadline {
                throw RadioError.message("The port did not respond as a Meshtastic node. Check the USB port and close other Meshtastic apps.")
            }
            if connected, now >= heartbeat {
                try send(MeshtasticStream.frame([0x3a, 0]), to: fd)
                heartbeat = now + .seconds(20)
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        try Task.checkCancellation()
    }

    private func send(_ bytes: [UInt8], to fd: Int32) throws {
        let count = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        guard count == bytes.count else { throw serialError("Couldn’t send a USB request to the Meshtastic node.") }
    }

    private func serialError(_ message: String) -> RadioError {
        let code = errno
        return .message("\(message) \(String(cString: strerror(code)))")
    }
}
