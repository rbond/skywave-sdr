import Foundation

/// Platform transport boundary. The shared radio session owns packet framing,
/// permissions, pacing, history and radio-level leases above this interface.
@MainActor protocol RadtelPacketConnection: AnyObject {
    func open() async throws
    func read() async throws -> [UInt8]?
    func write(_ frame: [UInt8]) async throws
    func close() async
    func waitForActivity() async
    func wake()
}
extension RadtelPacketConnection {
    func waitForActivity() async {}
    func wake() {}
}

@MainActor struct RadtelUSBProvider {
    var available: (String) -> Bool
    var make: (RadioEndpoint, Bool) -> any RadtelPacketConnection
    var detectedIDs: (() -> Set<String>)? = nil
}
