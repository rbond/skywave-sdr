import AppKit
import SwiftUI
@testable import SkywaveSDR

private final class ArchitectureSDR: ScanRadio, @unchecked Sendable {
    let devices: [RadioDevice]
    var running = false
    init(_ devices: [RadioDevice]) { self.devices = devices }
    func discover() {}
    func start(device: UInt32, frequency: UInt32) { running = true }
    func stop() { running = false }
    func tune(_ frequency: UInt32) {}
    func tune(_ frequency: UInt32, mode: ReceiverMode?) {}
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int { 0 }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) { (100_000_000, .broadcastFM, 0, running) }
    func setMode(_ mode: ReceiverMode) {}
    func selectHDProgram(_ value: UInt32) {}
    func setScanMuted(_ value: Bool) {}
    func setForceMono(_ value: Bool) {}
    func setAudio(volume: Float, muted: Bool) {}
    func snapshot() -> RadioSnapshot { .init(devices: devices, status: running ? "Receiving" : "Stopped", running: running) }
}
private final class ArchitectureIQ: IQReceiverConnection, @unchecked Sendable {
    var cancelled = 0, closed = 0
    var closing: (() -> Void)?
    func configure(frequency: UInt32, sampleRate: UInt32) throws {}
    func read(_ receive: @escaping (UnsafeMutablePointer<UInt8>, Int) -> Bool) throws {}
    func cancel() { cancelled += 1 }
    func close() { closing?(); closed += 1 }
}

@MainActor private func nativeChecks() async throws {
    var assertions = 0
    func check(_ value: @autoclosure () -> Bool, _ message: String) { assertions += 1; precondition(value(), message) }
    let suite = "RadioNative.\(UUID())", prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let registry = RadioRegistry(preferences: prefs)
    let monitor = KenwoodUseMonitor(preferences: prefs, registry: registry)
    let usb1 = RadioConnectionIdentity.kenwoodPort("native-usb-one"), usb2 = RadioConnectionIdentity.kenwoodPort("native-usb-two")
    let bt1 = UUID(), bt2 = UUID()
    let b1 = RadioConnectionIdentity.kenwoodPort("kenwood-bluetooth:\(bt1)"), b2 = RadioConnectionIdentity.kenwoodPort("kenwood-bluetooth:\(bt2)")
    let r1 = try registry.registerKenwood(usb1), r2 = try registry.registerKenwood(usb2)
    let br1 = try registry.registerKenwood(b1), br2 = try registry.registerKenwood(b2)
    try registry.associateKenwood(r1, br1); try registry.associateKenwood(r2, br2)
    let a = UUID(), b = UUID()
    check(monitor.begin(id: a, portID: "native-usb-one", owner: .receiverDesk), "Existing Kenwood facade acquires a common physical-radio lease")
    check(monitor.begin(id: b, portID: "kenwood-bluetooth:\(bt2)", owner: .bluetoothGNSS), "Second associated handheld is independent")
    check(monitor.startBlocker(for: "kenwood-bluetooth:\(bt1)") != nil, "Same handheld conflicts across transports")
    check(monitor.use(for: "native-usb-two")?.id == b, "USB status finds its associated Bluetooth owner")
    monitor.update(a, phase: .stopping)
    check(registry.leases.contains { $0.id == a }, "Stopping phase holds ownership through restoration")
    monitor.end(a)
    check(registry.leases.count == 1 && registry.leases[0].id == b, "Legacy end releases only its own common lease")
    monitor.end(b)
    monitor.requireDataModeAcknowledgement()
    check(!monitor.begin(id: UUID(), portID: "native-usb-one", owner: .setup), "Existing D-STAR control-recovery policy remains enforced")
    monitor.acknowledgeControlMode()
    let d1 = RadioDevice(id: 0, name: "Identical SDR", identity: "duplicate-serial", physicalIdentity: "connection-one", provisionalIdentity: true)
    let d2 = RadioDevice(id: 1, name: "Identical SDR", identity: "duplicate-serial", physicalIdentity: "connection-two", provisionalIdentity: true)
    let folder = URL(fileURLWithPath: ".build/radio-architecture/native-data", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let session = RadioSession(radio: ArchitectureSDR([d1, d2]), preferences: prefs,
        pinDatabaseURL: folder.appendingPathComponent("\(UUID()).sqlite"), transmissionFolder: folder.appendingPathComponent("clips"),
        backgroundRadio: ArchitectureSDR([d1, d2]), independentRadioFactory: { _ in ArchitectureSDR([d1, d2]) }, registry: registry)
    session.updateReceiverSelection([d1, d2])
    let owner1 = UUID(), owner2 = UUID()
    let route1 = try session.acquirePhoneReceiver(d1, owner: owner1), route2 = try session.acquirePhoneReceiver(d2, owner: owner2)
    check(route1 !== route2 && session.phoneReceiverSessions.count == 2, "Identical USB serial strings cannot merge phone streams")
    let router = IPhoneReceiverRouter(session: session, findPorts: { [] }, findAudio: { [] })
    let choices = router.choices()
    check(Set(choices.map(\.id)).count == 2 && Set(choices.compactMap(\.physicalRadioID)).count == 2, "Phone choices carry distinct physical identities and legacy-compatible route keys")
    let old = Data(#"{"id":"old","name":"Radio","kind":"rtl","available":true,"detail":"Available"}"#.utf8)
    let oldChoice = try JSONDecoder().decode(RemoteReceiverChoice.self, from: old)
    check(oldChoice.physicalRadioID == nil, "Old remote snapshots omit the new metadata safely")
    struct LegacyChoice: Decodable { let id: String; let name: String; let kind: String; let available: Bool; let detail: String }
    let legacyChoice = try JSONDecoder().decode(LegacyChoice.self, from: JSONEncoder().encode(choices[0]))
    check(legacyChoice.id == choices[0].id, "Old clients ignore optional identity metadata")
    session.releasePhoneReceiver(owner: owner1); session.releasePhoneReceiver(owner: owner2)
    try await Task.sleep(for: .milliseconds(50))
    check(session.phoneReceiverSessions.isEmpty, "Both independent phone routes close")
    let acquired = await session.releaseForExternalReceiver("Registry decoder", receiverID: d1.id)
    check(acquired && registry.leases.count == 1, "External helper/decoder reservation enters the common coordinator")
    let parent = registry.leases[0].id
    let child = try registry.acquire(endpointID: d1.connectionEndpoint.id, driver: .rtlSDR, access: .exclusive, parentID: parent)
    let base = ArchitectureIQ()
    let connection = RegisteredIQReceiver(base: base, registry: registry, lease: child)
    connection.cancel()
    check(base.cancelled == 1 && registry.leases.count == 2, "Native Cancel does not release active USB ownership")
    session.restoreAfterExternalReceiver("Registry decoder")
    check(registry.leases.count == 2, "Outer decoder cleanup cannot free a still-open native connection")
    base.closing = { precondition(registry.leases.contains { $0.id == child }, "Lease released before native close") }
    connection.close(); connection.close()
    check(base.closed == 1 && registry.leases.isEmpty, "Native close releases child/parent exactly once after cleanup")
    var inventory = RTLDeviceInventory()
    let duplicates = inventory.resolve([.init(id: 0, name: "RTL", identity: "same"), .init(id: 1, name: "RTL", identity: "same")])
    check(duplicates[0].device.physicalIdentity != duplicates[1].device.physicalIdentity && duplicates.allSatisfy { $0.device.provisionalIdentity }, "RTL adapter marks duplicate serials as distinct provisional connections")
    let reload = RadioRegistry(preferences: prefs)
    check(!reload.inventory.radios.contains { $0.driver == PhysicalRadioDriver.rtlSDR.rawValue && $0.evidence == .connectionIdentity }, "Provisional SDR identities are not invented durable device records")
    print("Native architecture: \(assertions) assertions passed; common Kenwood ownership, decoder/native cleanup and compatible phone routing. No hardware/RF.")
}

@_cdecl("radio_architecture_native_main")
func radioArchitectureNativeMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        Task { @MainActor in
            do { try await nativeChecks(); exit(0) }
            catch { print("Native architecture failure: \(error)"); exit(1) }
        }
        RunLoop.main.run(); return 0
    }
}
