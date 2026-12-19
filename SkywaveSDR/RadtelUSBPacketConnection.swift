import AppKit
import Foundation

/// The Mac serial driver stays outside the shared radio/session layer. Each
/// blocking descriptor operation runs off the main actor, in sequence.
@MainActor final class RadtelUSBPacketConnection: RadtelPacketConnection {
    private let endpoint: RadioEndpoint
    private let writable: Bool
    private let discover: @Sendable () -> [SerialPacketPort]
    private let connect: @Sendable (SerialPacketPort, Int, Bool) throws -> any SerialPacketTransport
    private var connection: (any SerialPacketTransport)?
    init(endpoint: RadioEndpoint, writable: Bool, discover: @escaping @Sendable () -> [SerialPacketPort],
         connect: @escaping @Sendable (SerialPacketPort, Int, Bool) throws -> any SerialPacketTransport) {
        self.endpoint = endpoint; self.writable = writable; self.discover = discover; self.connect = connect
    }
    func open() async throws {
        let endpoint = endpoint, writable = writable, discover = discover, connect = connect
        connection = try await Task.detached(priority: .utility) {
            guard let port = discover().first(where: { "usb:\($0.id)" == endpoint.id && $0.usbVendorID == 0x1A86 }) else { throw SerialPacketError.unavailable }
            return try connect(port, 115_200, writable)
        }.value
    }
    func read() async throws -> [UInt8]? {
        guard let connection else { throw SerialPacketError.unavailable }
        return try await Task.detached(priority: .utility) { try connection.read() }.value
    }
    func write(_ frame: [UInt8]) async throws {
        guard let connection else { throw SerialPacketError.unavailable }
        try await Task.detached(priority: .utility) { try connection.write(frame) }.value
    }
    func close() async {
        guard let connection else { return }
        self.connection = nil
        await Task.detached(priority: .utility) { connection.close() }.value
    }
    static func provider(discover: @escaping @Sendable () -> [SerialPacketPort] = { SerialPacketPort.discover() },
        connect: @escaping @Sendable (SerialPacketPort, Int, Bool) throws -> any SerialPacketTransport = { try SerialPacketConnection(port: $0, baud: $1, allowWrites: $2) }) -> RadtelUSBProvider {
        let detected = { Set(discover().filter { $0.usbVendorID == 0x1A86 }.map { "usb:\($0.id)" }) }
        return .init(available: { detected().contains($0) },
                     make: { RadtelUSBPacketConnection(endpoint: $0, writable: $1, discover: discover, connect: connect) },
                     detectedIDs: detected)
    }
}

extension RadtelAPRS {
    convenience init(radioID: UUID, hub: FerriteRadioHub = .shared, preferences: UserDefaults = .standard,
        discover: @escaping @Sendable () -> [SerialPacketPort],
        connect: @escaping @Sendable (SerialPacketPort, Int, Bool) throws -> any SerialPacketTransport = { try SerialPacketConnection(port: $0, baud: $1, allowWrites: $2) },
        makeBluetooth: @escaping @MainActor (RadioEndpoint) -> any RadioByteTransport = { FerriteBLETransport(identifier: String($0.id.dropFirst(4)), waitsForConfirmedClose: true, maximumWriteBytes: 1_100) },
        now: @escaping () -> Date = Date.init, isForeground: @escaping @MainActor () -> Bool = { NSApplication.shared.isActive },
        reviewLifetime: TimeInterval = 60, minimumBeaconInterval: TimeInterval = 10,
        messageRetryDelays: [Duration] = [.seconds(30), .seconds(60), .seconds(120), .seconds(120)],
        messageWriteLifetime: Duration = .seconds(30), packetWriteInterval: Duration = .seconds(6)) {
        self.init(radioID: radioID, hub: hub, preferences: preferences,
            usbProvider: RadtelUSBPacketConnection.provider(discover: discover, connect: connect), makeBluetooth: makeBluetooth,
            now: now, isForeground: isForeground, reviewLifetime: reviewLifetime, minimumBeaconInterval: minimumBeaconInterval,
            messageRetryDelays: messageRetryDelays, messageWriteLifetime: messageWriteLifetime, packetWriteInterval: packetWriteInterval)
    }
}
