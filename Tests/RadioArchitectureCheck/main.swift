import Foundation

private final class LockedIDs: @unchecked Sendable {
    let lock = NSLock()
    var values: [UUID] = []
    func append(_ value: UUID) { lock.withLock { values.append(value) } }
}
private final class ChangeCounter: @unchecked Sendable {
    let lock = NSLock()
    var value = 0
    func increment() { lock.withLock { value += 1 } }
}

@main struct RadioArchitectureCheck {
    static func main() throws {
        var count = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) { count += 1; precondition(value(), message) }
        func rejects(_ message: String, _ operation: () throws -> Void) {
            do { try operation(); preconditionFailure(message) } catch { count += 1 }
        }
        let suite = "RadioArchitecture.\(UUID())", prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        let registry = RadioRegistry(preferences: prefs)
        let usb1 = RadioConnectionIdentity.kenwoodPort("usb-one")
        let usb2 = RadioConnectionIdentity.kenwoodPort("usb-two")
        let id1 = try registry.registerKenwood(usb1), id2 = try registry.registerKenwood(usb2)
        check(id1 != id2, "Two same-model USB units remain distinct")
        let address1: [UInt8] = [1, 2, 3, 4, 5, 6], address2: [UInt8] = [1, 2, 3, 4, 5, 7]
        let bt1 = RadioConnectionIdentity.kenwoodPort("kenwood-bluetooth:\(RadioConnectionIdentity.bluetoothUUID(address: address1)!)")
        let bt2 = RadioConnectionIdentity.kenwoodPort("kenwood-bluetooth-gps:\(RadioConnectionIdentity.bluetoothUUID(address: address2)!)")
        let btID1 = try registry.registerKenwood(bt1), btID2 = try registry.registerKenwood(bt2)
        check(btID1 != id1 && btID1 != btID2, "Bluetooth names never merge radio identities")
        let useUSB = try registry.acquire(endpointID: usb1.id, driver: .kenwood, access: .exclusive)
        rejects("Unresolved Bluetooth must conservatively exclude USB") { _ = try registry.acquire(endpointID: bt1.id, driver: .kenwood, access: .exclusive, ambiguousKenwoodInterface: true) }
        let useUSB2 = try registry.acquire(endpointID: usb2.id, driver: .kenwood, access: .exclusive)
        check(registry.leases.count == 2, "Independent USB handhelds retain independent ownership")
        rejects("Association during an active session") { try registry.associateKenwood(id1, btID1) }
        registry.release(useUSB); registry.release(useUSB2)
        try registry.associateKenwood(id1, btID1); try registry.associateKenwood(id2, btID2)
        check(registry.radio(for: bt1.id)?.id == id1 && registry.radio(for: bt2.id)?.id == id2, "Explicit USB/Bluetooth association establishes per-radio identity")
        for _ in 0..<20 { _ = try registry.registerKenwood(bt1); _ = try registry.registerKenwood(usb1) }
        check(registry.radio(for: bt1.id)?.id == id1, "Discovery refresh preserves explicit identity aliases")
        let a = try registry.acquire(endpointID: usb1.id, driver: .kenwood, access: .exclusive)
        let b = try registry.acquire(endpointID: bt2.id, driver: .kenwood, access: .exclusive, ambiguousKenwoodInterface: true)
        check(registry.leases.count == 2, "A known second handheld is not blocked by first-handheld USB")
        rejects("Two endpoints cannot control the same handheld") { _ = try registry.acquire(endpointID: bt1.id, driver: .kenwood, access: .exclusive, ambiguousKenwoodInterface: true) }
        rejects("Cannot split an owned radio") { try registry.separateKenwoodEndpoint(bt1.id) }
        registry.release(a); check(registry.leases.count == 1 && registry.leases[0].id == b, "Stop removes only its own physical-radio lease")
        registry.release(b)
        let before = registry.inventory
        rejects("Two native Bluetooth hardware identities cannot be associated") { try registry.associateKenwood(id1, id2) }
        check(registry.inventory == before, "Refused association leaves all routing metadata intact")
        let reloaded = RadioRegistry(preferences: prefs)
        check(reloaded.radio(for: bt1.id)?.id == id1 && reloaded.leases.isEmpty, "Persisted identities and aliases reload without active sessions or auto-connect")
        try registry.separateKenwoodEndpoint(bt1.id)
        check(registry.radio(for: bt1.id)?.id != id1 && registry.radio(for: usb1.id)?.id == id1, "Separating a connection preserves the USB radio ID")
        let lease = try registry.acquire(endpointID: usb1.id, driver: .kenwood, access: .exclusive)
        rejects("Unassociated Bluetooth regains conservative exclusion") { _ = try registry.acquire(endpointID: bt1.id, driver: .kenwood, access: .exclusive, ambiguousKenwoodInterface: true) }
        registry.release(lease)

        let fUSB = RadioEndpoint(id: "usb:ferrite", kind: .usbSerial, label: "Serial candidate")
        let fBLE = RadioEndpoint(id: "ble:ferrite", kind: .bluetoothLE, label: "walkie-talkie")
        let ferriteID = try registry.identify(endpoint: fUSB, driver: .ferrite, identity: "00112233445566778899aabb", name: "Radtel", evidence: .reportedHardware)
        _ = try registry.identify(endpoint: fBLE, driver: .ferrite, identity: "00112233445566778899aabb", name: "Radtel", evidence: .reportedHardware)
        check(registry.radio(for: fBLE.id)?.id == ferriteID, "Ferrite hardware proof still matches USB and BLE")
        let f1 = try registry.acquire(endpointID: fUSB.id, driver: .ferrite, access: .observation)
        let f2 = try registry.acquire(endpointID: fBLE.id, driver: .ferrite, access: .observation)
        rejects("Duplicate observation cannot reopen one endpoint") { _ = try registry.acquire(endpointID: fUSB.id, driver: .ferrite, access: .observation) }
        let control = try registry.acquireFerriteControl(parentID: f1, expectedRadioID: ferriteID)
        check(registry.leases.count == 3, "One control child coexists with USB and BLE observations")
        rejects("Second writer on same radio cannot acquire") { _ = try registry.acquireFerriteControl(parentID: f2, expectedRadioID: ferriteID) }
        rejects("Control without a verified observation parent cannot acquire") { _ = try registry.acquire(endpointID: fBLE.id, driver: .ferrite, access: .control) }
        rejects("Control cannot target another radio ID") { _ = try registry.acquireFerriteControl(parentID: f2, expectedRadioID: UUID()) }
        registry.release(f1)
        check(registry.leases.contains { $0.id == f1 }, "Observation release waits for its active control child")
        registry.release(control)
        check(!registry.leases.contains { $0.id == f1 }, "Completed control releases its pending observation parent")
        registry.release(f1); check(registry.leases.contains { $0.id == f2 }, "USB Stop preserves Ferrite BLE observation")
        registry.release(f2)

        let sdr1 = RadioEndpoint(id: "sdr-usb:unique-one", kind: .usbIQ, label: "RTL")
        let sdr2 = RadioEndpoint(id: "sdr-usb:unique-two", kind: .usbIQ, label: "RSP")
        _ = try registry.identify(endpoint: sdr1, driver: .rtlSDR, identity: "unique-one", name: "RTL", evidence: .reportedHardware)
        _ = try registry.identify(endpoint: sdr2, driver: .sdrplay, identity: "unique-two", name: "RSP", evidence: .reportedHardware)
        let parent = try registry.acquire(endpointID: sdr1.id, driver: .rtlSDR, access: .exclusive)
        let child = try registry.acquire(endpointID: sdr1.id, driver: .rtlSDR, access: .exclusive, parentID: parent)
        let independent = try registry.acquire(endpointID: sdr2.id, driver: .sdrplay, access: .exclusive)
        rejects("A second native stream cannot share a decoder reservation") { _ = try registry.acquire(endpointID: sdr1.id, driver: .rtlSDR, access: .exclusive, parentID: parent) }
        registry.release(parent)
        check(registry.leases.contains { $0.id == parent }, "A premature outer release cannot free a still-running native driver")
        rejects("A closing parent cannot authorize a new stream") { _ = try registry.acquire(endpointID: sdr1.id, driver: .rtlSDR, access: .exclusive, parentID: parent) }
        registry.release(child)
        check(!registry.leases.contains { $0.id == parent } && registry.leases.contains { $0.id == independent }, "Driver close releases its pending parent and preserves the independent SDR")
        registry.release(independent)
        rejects("A made-up reservation cannot bypass ownership") { _ = try registry.acquire(endpointID: sdr1.id, driver: .rtlSDR, access: .exclusive, parentID: UUID()) }
        let winners = LockedIDs()
        DispatchQueue.concurrentPerform(iterations: 30) { _ in
            if let id = try? registry.acquire(endpointID: sdr1.id, driver: .rtlSDR, access: .exclusive) { winners.append(id) }
        }
        check(winners.values.count == 1, "Concurrent decoder/Desk opens have exactly one winner")
        registry.release(winners.values[0])

        let adapter = RadioEndpoint(id: "bb-link:adapter", kind: .bbLink, label: "B.B. Link")
        _ = try registry.registerKenwood(adapter)
        let adapterLease = try registry.acquire(endpointID: adapter.id, driver: .kenwood, access: .exclusive, ambiguousKenwoodInterface: true)
        let mapped = try registry.identify(endpoint: adapter, driver: .kenwood, identity: bt1.id, name: "Kenwood", evidence: .connectionIdentity, leaseID: adapterLease)
        check(mapped == registry.radio(for: bt1.id)?.id && registry.leases.first { $0.id == adapterLease }?.radioID == mapped,
            "B.B. Link's paired address retargets its held lease to the same native Bluetooth radio")
        registry.release(adapterLease)
        let notifications = ChangeCounter()
        let observer = NotificationCenter.default.addObserver(forName: RadioRegistry.changed, object: registry, queue: nil) { _ in notifications.increment() }
        _ = try registry.registerKenwood(RadioConnectionIdentity.kenwoodPort("usb-notification"))
        check(notifications.value > 0, "A real metadata change reaches identity observers")
        _ = try registry.registerKenwood(usb1)
        let initial = notifications.value
        for _ in 0..<30 { _ = try registry.registerKenwood(usb1) }
        check(notifications.value == initial, "Repeated snapshots do not cause a discovery/render notification loop")
        NotificationCenter.default.removeObserver(observer)

        let legacySuite = "RadioLegacy.\(UUID())", legacyPrefs = UserDefaults(suiteName: legacySuite)!
        defer { legacyPrefs.removePersistentDomain(forName: legacySuite) }
        let oldID = UUID()
        let json = "{\"version\":1,\"radios\":[{\"id\":\"\(oldID)\",\"driver\":\"radtel.rt950pro.ferrite\",\"hardwareIdentity\":\"00112233445566778899aabb\",\"name\":\"Radtel RT-950 Pro\",\"firmware\":\"v0.9.8\",\"endpoints\":[{\"id\":\"usb:old\",\"kind\":\"usbSerial\",\"label\":\"Cable\"}]}]}"
        legacyPrefs.set(Data(json.utf8), forKey: "PhysicalRadioInventory.v1")
        let legacy = RadioRegistry(preferences: legacyPrefs)
        check(!legacy.storageProblem && legacy.radio(for: "usb:old")?.id == oldID, "First-milestone inventory loads without losing its radio UUID")
        legacyPrefs.set(Data("invalid".utf8), forKey: "PhysicalRadioInventory.v1")
        let corrupt = RadioRegistry(preferences: legacyPrefs)
        rejects("Unreadable inventory must not authorize a new connection") { _ = try corrupt.acquire(endpointID: "x", driver: .kenwood, access: .exclusive) }
        check(legacyPrefs.data(forKey: "PhysicalRadioInventory.v1") == Data("invalid".utf8), "Unreadable state is preserved")
        check(registry.leases.isEmpty, "All test sessions released their own resources")
        print("Radio architecture: \(count) checks passed; no hardware opened or RF sent.")
    }
}
