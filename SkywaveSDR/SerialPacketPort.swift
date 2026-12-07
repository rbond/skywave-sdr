import Combine
import Darwin
import Foundation
import IOKit

/// Ownership and shutdown coordination. Discovery never takes over a live USB session.
enum KenwoodUseOwner: String {
    case receiverDesk = "Receiver Desk", digitalModes = "Digital Modes", wspr = "WSPR", noaaWeather = "NOAA Weather Radio", aviationWeather = "Aviation WX",
         hfAviation = "HF Aviation", dstar = "D-STAR Listening", dstarData = "D-STAR Text/Data", ais = "Live Ship Map", aprs = "APRS output", kiss = "KISS APRS", bluetoothAPRS = "Kenwood Bluetooth APRS", gnss = "GNSS Lab", bluetoothGNSS = "GNSS Lab Bluetooth", beaconGPS = "Beacon GPS", setup = "Radio settings", iPhoneRemote = "iPhone Remote"
    var windowID: String {
        switch self {
        case .receiverDesk: "receiver"
        case .digitalModes: "ft-activity"
        case .wspr: "wspr"
        case .noaaWeather: "noaa-wx"
        case .aviationWeather: "aviation-wx"
        case .hfAviation: "hf-aviation"
        case .dstar: "dstar-listening"
        case .dstarData: "dstar-data"
        case .ais: "ais-map"
        case .aprs, .kiss, .bluetoothAPRS, .beaconGPS: "kenwood-aprs"
        case .gnss, .bluetoothGNSS: "gps-lab"
        case .setup: "receiver-setup"
        case .iPhoneRemote: "iphone-remote"
        }
    }
}

struct KenwoodPortUse: Identifiable, Equatable {
    enum Phase: String { case starting = "Starting", connected = "Connected", receiving = "Receiving", stopping = "Stopping" }
    let id: UUID
    let portID: String
    let owner: KenwoodUseOwner
    var phase: Phase
    var listeningBand: KenwoodBand? = nil
    var listeningFrequency: UInt32? = nil
    var listeningMode: Int? = nil
    var detail: String? = nil
}

@MainActor final class KenwoodUseMonitor: ObservableObject {
    static let shared = KenwoodUseMonitor()
    @Published private(set) var uses: [KenwoodPortUse] = []
    @Published private(set) var dataModeNeedsAcknowledgement: Bool
    private(set) var isShuttingDown = false
    private let preferences: UserDefaults
    let registry: RadioRegistry
    private var stopActions: [UUID: @MainActor () -> Void] = [:]

    init(preferences: UserDefaults = .standard, registry: RadioRegistry? = nil) {
        self.preferences = preferences
        self.registry = registry ?? RadioRegistry.using(preferences)
        dataModeNeedsAcknowledgement = preferences.bool(forKey: "KenwoodDStarDataModeNeedsAcknowledgement")
    }
    func requireDataModeAcknowledgement() {
        dataModeNeedsAcknowledgement = true
        preferences.set(true, forKey: "KenwoodDStarDataModeNeedsAcknowledgement")
    }
    var canAcknowledgeControlMode: Bool {
        !isShuttingDown && !uses.contains(where: { $0.owner == .dstarData })
    }
    func acknowledgeControlMode() {
        guard canAcknowledgeControlMode else { return }
        dataModeNeedsAcknowledgement = false
        preferences.set(false, forKey: "KenwoodDStarDataModeNeedsAcknowledgement")
    }

    @discardableResult
    func begin(id: UUID, portID: String, owner: KenwoodUseOwner,
               stop: (@MainActor () -> Void)? = nil) -> Bool {
        if let existing = uses.first(where: { $0.id == id }) { return existing.portID == portID && existing.owner == owner }
        guard !isShuttingDown else { return false }
        guard owner == .dstarData || !dataModeNeedsAcknowledgement else { return false }
        let endpoint = RadioConnectionIdentity.kenwoodPort(portID)
        do {
            _ = try registry.registerKenwood(endpoint)
            _ = try registry.acquire(id: id, endpointID: endpoint.id, driver: .kenwood, access: .exclusive,
                ambiguousKenwoodInterface: endpoint.kind == .bluetoothClassic || owner == .dstarData)
        } catch { return false }
        stopActions[id] = stop
        uses.append(.init(id: id, portID: portID, owner: owner, phase: .starting))
        return true
    }
    func update(_ id: UUID?, phase: KenwoodPortUse.Phase) {
        guard let id, let index = uses.firstIndex(where: { $0.id == id }), uses[index].phase != phase else { return }
        uses[index].phase = phase
    }
    func end(_ id: UUID?) {
        if let id { registry.release(id); stopActions[id] = nil; uses.removeAll { $0.id == id } }
    }
    func setDetail(_ id: UUID, _ detail: String) {
        guard let index = uses.firstIndex(where: { $0.id == id }) else { return }
        let bounded = String(detail.prefix(240))
        if uses[index].detail != bounded { uses[index].detail = bounded }
    }
    func setListeningBand(_ id: UUID, _ band: KenwoodBand) {
        guard let index = uses.firstIndex(where: { $0.id == id }) else { return }
        uses[index].listeningBand = band
    }
    /// Published by the existing audio owner after read-back; viewing a banner
    /// never opens or polls a second radio connection.
    func setListeningState(_ id: UUID?, _ state: KenwoodDeskState) {
        guard let id, let index = uses.firstIndex(where: { $0.id == id }) else { return }
        var next = uses[index]
        next.listeningBand = state.band
        next.listeningFrequency = state.frequency
        next.listeningMode = state.mode
        if next != uses[index] { uses[index] = next }
    }
    var phoneAudioUses: [KenwoodPortUse] { uses.filter { $0.owner == .iPhoneRemote } }
    func stop(_ id: UUID) { stopActions[id]?() }
    func use(for portID: String) -> KenwoodPortUse? {
        let endpoint = RadioConnectionIdentity.kenwoodPort(portID)
        guard let lease = registry.blocker(endpointID: endpoint.id, driver: .kenwood, access: .exclusive,
            ambiguousKenwoodInterface: endpoint.kind == .bluetoothClassic) else { return nil }
        return uses.first { $0.id == lease.id }
    }
    func startBlocker(for portID: String, excluding: UUID? = nil, dataMode: Bool = false) -> String? {
        if isShuttingDown { return "Skywave is quitting; wait for radio restoration to finish." }
        if registry.storageProblem { return RadioRegistryError.inventory.localizedDescription }
        let endpoint = RadioConnectionIdentity.kenwoodPort(portID)
        if let lease = registry.blocker(endpointID: endpoint.id, driver: .kenwood, access: .exclusive,
            ambiguousKenwoodInterface: endpoint.kind == .bluetoothClassic || dataMode, excluding: excluding) {
            if let use = uses.first(where: { $0.id == lease.id }) {
                return "Kenwood is in use by \(use.owner.rawValue)\(use.listeningBand.map { " · \($0.label)" } ?? "") · \(use.phase.rawValue). Stop that session in its window first."
            }
            return RadioRegistryError.busy.localizedDescription
        }
        if dataModeNeedsAcknowledgement && !dataMode { return "Kenwood controls are paused by a saved D-STAR digital-data recovery reminder. Check the handheld, then choose Review Radio Control Recovery to confirm the configuration for your USB or Bluetooth connection." }
        return nil
    }

    /// Owners end their use only after serial cleanup and radio restoration finish.
    func prepareForTermination(timeout: Duration = .seconds(20)) async -> Bool {
        isShuttingDown = true
        let actions = Array(stopActions.values)
        for stop in actions { stop() }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !uses.isEmpty, ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(25)) }
            catch { cancelTermination(); return false }
        }
        guard uses.isEmpty else { cancelTermination(); return false }
        return true
    }

    func cancelTermination() { isShuttingDown = false }
}

struct SerialPacketPort: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let path: String
    let isKenwood: Bool
    var usbVendorID: Int? = nil
    var physicalUSBIdentity: String? = nil
    var supportsKenwoodSetup: Bool { isKenwood && name.uppercased().contains("TH-D74") }

    /// Enumerate USB serial interfaces without opening a receiver or changing its mode.
    static func discover() -> [Self] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOSerialBSDClient"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var ports: [Self] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            guard let path = property(service, "IOCalloutDevice") as? String else { continue }
            var parent: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(service, kIOServicePlane, &parent) == KERN_SUCCESS else { continue }
            var vendor: Int?, product: Int?, location: Int?, interface: Int?
            var name: String?, serial: String?
            while parent != 0 {
                vendor = vendor ?? (property(parent, "idVendor") as? NSNumber)?.intValue
                product = product ?? (property(parent, "idProduct") as? NSNumber)?.intValue
                location = location ?? (property(parent, "locationID") as? NSNumber)?.intValue
                interface = interface ?? (property(parent, "bInterfaceNumber") as? NSNumber)?.intValue
                name = name ?? property(parent, "USB Product Name") as? String
                serial = serial ?? property(parent, "USB Serial Number") as? String
                // Stop at this USB device; do not accidentally identify its upstream hub.
                if IOObjectConformsTo(parent, "IOUSBHostDevice") != 0 || IOObjectConformsTo(parent, "IOUSBDevice") != 0 {
                    IOObjectRelease(parent)
                    break
                }
                var next: io_registry_entry_t = 0
                let result = IORegistryEntryGetParentEntry(parent, kIOServicePlane, &next)
                IOObjectRelease(parent)
                parent = result == KERN_SUCCESS ? next : 0
            }
            guard let vendor, let product else { continue }
            let identity = serial.flatMap { $0.isEmpty ? nil : $0 } ?? String(location ?? 0)
            // The USB interface number remains stable when macOS renumbers /dev/cu.*.
            ports.append(Self(id: "\(vendor):\(product):\(identity):\(interface ?? 0)",
                              name: (name ?? "USB serial device").replacingOccurrences(of: "_", with: "-"),
                              path: path, isKenwood: vendor == 0x2166, usbVendorID: vendor,
                              physicalUSBIdentity: "\(vendor):\(product):\(identity)"))
        }
        for port in ports where port.supportsKenwoodSetup {
            var endpoint = RadioConnectionIdentity.kenwoodPort(port.id)
            endpoint.identityKey = "kenwood-usb-device:\(port.physicalUSBIdentity ?? port.id)"
            _ = try? RadioRegistry.shared.registerKenwood(endpoint)
        }
        return ports.sorted { $0.isKenwood != $1.isKenwood ? $0.isKenwood : $0.path < $1.path }
    }
}

enum SerialPacketError: LocalizedError {
    case unavailable
    case system(operation: String, code: Int32)

    var errorDescription: String? {
        switch self {
        case .unavailable: "The selected USB radio is disconnected."
        case .system(let operation, let code):
            "Could not \(operation) the USB serial connection (\(code): \(String(cString: strerror(code))))."
        }
    }

    var diagnostic: String {
        switch self {
        case .unavailable: "device unavailable"
        case .system(let operation, let code): "\(operation), POSIX \(code)"
        }
    }
}

protocol SerialPacketTransport: AnyObject, Sendable {
    /// nil means no bytes arrived during this polling interval, not a receiver failure.
    func read() throws -> [UInt8]?
    func write(_ bytes: [UInt8]) throws
    func close()
}

extension SerialPacketTransport {
    func write(_ bytes: [UInt8]) throws {
        throw APRSOperationError.invalid("This connection is receive-only.")
    }
}

/// Read-only by default. KISS transmission and the separate Kenwood setup adapter
/// explicitly request writing; setup sends PC commands, never packet data or PTT.
/// A connection is owned and used exclusively by its input's worker task.
final class SerialPacketConnection: SerialPacketTransport, @unchecked Sendable {
    private var descriptor: Int32 = -1
    private var originalSettings: termios?
    private var exclusive = false
    private let allowWrites: Bool

    init(port: SerialPacketPort, baud: Int, allowWrites: Bool = false) throws {
        self.allowWrites = allowWrites
        let speeds: [Int: speed_t] = [9_600: speed_t(B9600), 19_200: speed_t(B19200),
                                     38_400: speed_t(B38400), 57_600: speed_t(B57600), 115_200: speed_t(B115200)]
        guard let speed = speeds[baud] else { throw SerialPacketError.system(operation: "configure", code: EINVAL) }
        descriptor = Darwin.open(port.path, (allowWrites ? O_RDWR : O_RDONLY) | O_NOCTTY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw SerialPacketError.system(operation: "open", code: errno) }
        do {
            guard ioctl(descriptor, TIOCEXCL) == 0 else { throw SerialPacketError.system(operation: "reserve", code: errno) }
            exclusive = true
            var settings = termios()
            guard tcgetattr(descriptor, &settings) == 0 else { throw SerialPacketError.system(operation: "inspect", code: errno) }
            originalSettings = settings
            cfmakeraw(&settings)
            settings.c_cflag |= tcflag_t(CLOCAL | CREAD)
            settings.c_cflag &= ~tcflag_t(CCTS_OFLOW | CRTS_IFLOW)
            cfsetspeed(&settings, speed)
            guard tcsetattr(descriptor, TCSANOW, &settings) == 0 else { throw SerialPacketError.system(operation: "configure", code: errno) }
        } catch {
            close()
            throw error
        }
    }

    deinit { close() }

    /// Called only by the descriptor's owning worker, after a verified Link
    /// BAUD acknowledgement. It never opens another device or changes routing.
    func changeBaud(_ baud: Int) throws {
        guard descriptor >= 0, [115_200,230_400].contains(baud) else { throw SerialPacketError.unavailable }
        var settings = termios()
        guard tcgetattr(descriptor, &settings) == 0 else { throw SerialPacketError.system(operation: "inspect baud", code: errno) }
        cfsetspeed(&settings, baud == 230_400 ? speed_t(B230400) : speed_t(B115200))
        guard tcsetattr(descriptor, TCSANOW, &settings) == 0 else { throw SerialPacketError.system(operation: "change baud", code: errno) }
    }

    func read() throws -> [UInt8]? {
        var state = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        let ready = poll(&state, 1, 250)
        if ready < 0 {
            if errno == EINTR { return nil }
            throw SerialPacketError.system(operation: "poll", code: errno)
        }
        guard ready > 0 else { return nil }
        if state.revents & Int16(POLLIN) != 0 {
            var buffer = [UInt8](repeating: 0, count: 4_096)
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count > 0 { return Array(buffer.prefix(count)) }
            if count < 0, errno == EAGAIN || errno == EINTR { return nil }
            throw SerialPacketError.system(operation: "read", code: count == 0 ? ENXIO : errno)
        }
        if state.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 {
            throw SerialPacketError.system(operation: "read", code: ENXIO)
        }
        return nil
    }

    func close() {
        guard descriptor >= 0 else { return }
        if var originalSettings { tcsetattr(descriptor, TCSANOW, &originalSettings) }
        if exclusive { _ = ioctl(descriptor, TIOCNXCL) }
        Darwin.close(descriptor)
        descriptor = -1
        exclusive = false
    }

    func write(_ bytes: [UInt8]) throws {
        guard allowWrites else { throw APRSOperationError.invalid("This connection is receive-only.") }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        var offset = 0
        while offset < bytes.count {
            guard !Task<Never, Never>.isCancelled else { throw CancellationError() }
            guard clock.now < deadline else { throw SerialPacketError.system(operation: "write", code: ETIMEDOUT) }
            var state = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
            let ready = poll(&state, 1, 100)
            if ready < 0 {
                if errno == EINTR { continue }
                throw SerialPacketError.system(operation: "write", code: errno)
            }
            if state.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 {
                throw SerialPacketError.system(operation: "write", code: ENXIO)
            }
            guard ready > 0, state.revents & Int16(POLLOUT) != 0 else { continue }
            let count = bytes.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress!.advanced(by: offset), $0.count - offset) }
            if count > 0 { offset += count }
            else if count < 0, errno == EAGAIN || errno == EINTR { continue }
            else { throw SerialPacketError.system(operation: "write", code: count == 0 ? EIO : errno) }
        }
    }
}
