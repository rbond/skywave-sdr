import CoreBluetooth
import Foundation

@MainActor
private final class FakeLink: BluetoothGATTLink {
    enum Call: Equatable {
        case connect(UUID), read(UUID), subscribe(Bool, UUID), disconnect
    }

    var onEvent: ((BluetoothGATTEvent) -> Void)?
    var calls: [Call] = []

    func connect(_ id: UUID) { calls.append(.connect(id)) }
    func read(_ id: UUID) { calls.append(.read(id)) }
    func subscribe(_ enabled: Bool, to id: UUID) { calls.append(.subscribe(enabled, id)) }
    func disconnect() { calls.append(.disconnect) }
    func send(_ event: BluetoothGATTEvent) { onEvent!(event) }
}

/// These checks instantiate the production reader with a separate link per connection.
/// No CBCentralManager, real peripheral or shared inventory is used.
@main @MainActor
private final class ReaderCheck {
    let registry: RadioRegistry
    var now = Date(timeIntervalSince1970: 1_700_000_000)
    var link: FakeLink!
    lazy var reader = BluetoothReader(registry: registry, clock: { [unowned self] in self.now }, makeLink: { [unowned self] in
        self.link = FakeLink()
        return self.link
    })
    let watch = NearbyBluetoothDevice(id: UUID(), connectable: true, services: ["180D"], lastSeen: .now)
    let other = NearbyBluetoothDevice(id: UUID(), lastSeen: .now)
    let heart = BluetoothCharacteristic(id: UUID(), uuid: "2A37", readable: false, subscribable: true)
    let battery = BluetoothCharacteristic(id: UUID(), uuid: "2A19", readable: true, subscribable: true)
    let spare = BluetoothCharacteristic(id: UUID(), uuid: "2A19", readable: true, subscribable: false)
    let vendor = BluetoothCharacteristic(id: UUID(), uuid: "FFF1", readable: true, subscribable: false)
    var services: [BluetoothService] {
        [.init(id: UUID(), uuid: "180F", characteristics: [battery]),
         .init(id: UUID(), uuid: "180F", characteristics: [spare]),
         .init(id: UUID(), uuid: "180D", characteristics: [heart]),
         .init(id: UUID(), uuid: "FFF0", characteristics: [vendor])]
    }

    init(preferences: UserDefaults) { registry = RadioRegistry(preferences: preferences) }

    static func main() throws {
        let suite = "Skywave.BluetoothReaderCheck.\(UUID())"
        let preferences = UserDefaults(suiteName: suite)!
        defer { preferences.removePersistentDomain(forName: suite) }
        let test = ReaderCheck(preferences: preferences)
        test.advertisements()
        test.inspect()
        test.timeouts()
        test.notifications()
        test.heartRate()
        try test.radioOwnership()
        print("Bluetooth advertisements, reader flow, notifications, heart rate, timeout and radio ownership checks passed.")
    }

    func advertisements() {
        var device = NearbyBluetoothDevice(id: UUID(), lastSeen: now)
        device.update(advertisement: [CBAdvertisementDataIsConnectable: NSNumber(value: true),
                                      CBAdvertisementDataManufacturerDataKey: Data([1, 2])],
                      name: "Watch", rssi: -70, at: now)
        let battery = CBUUID(string: "180F")
        let heart = CBUUID(string: "180D")
        // A scan response can arrive before the next permitted RSSI sample.
        device.update(advertisement: [CBAdvertisementDataLocalNameKey: "fēnix 7X",
                                      CBAdvertisementDataServiceDataKey: [battery: Data([0xCD])],
                                      CBAdvertisementDataServiceUUIDsKey: [heart, heart]],
                      name: nil, rssi: -60, at: now.addingTimeInterval(0.02))
        precondition(device.label == "fēnix 7X" && device.advertisesHeartRate && device.connectable == true)
        precondition(device.serviceLabels == "Heart Rate (180D), Battery (180F)")
        precondition(device.history.count == 1 && device.signal == -70)
        precondition(device.manufacturerData == Data([1, 2]) && device.serviceData["180F"] == Data([0xCD]))
        device.update(advertisement: [CBAdvertisementDataManufacturerDataKey: Data([3, 4])],
                      name: "Watch", rssi: 127, at: now.addingTimeInterval(1))
        precondition(device.manufacturerData == Data([3, 4]) && device.history.count == 1)
        precondition(device.label == "fēnix 7X" && device.advertisesHeartRate)
        device.update(advertisement: [:], name: nil, rssi: -64, at: now.addingTimeInterval(62))
        precondition(device.history.count == 1 && device.signal == -64)
    }

    func ready(_ target: NearbyBluetoothDevice) {
        reader.connect(target)
        link.send(.connected)
        link.send(.services(services, warning: nil))
        precondition(reader.phase == .ready)
    }

    func checkClosed() {
        precondition(reader.phase == .idle && reader.device == nil)
        precondition(reader.services.isEmpty && reader.values.isEmpty && reader.heartMeasurement == nil)
        precondition(link.onEvent == nil && link.calls.last == .disconnect)
    }

    func inspect() {
        var beacon = other
        beacon.connectable = false
        reader.connect(beacon)
        precondition(reader.phase == .idle && reader.message != nil && link == nil)
        reader.connect(other)
        reader.connect(watch)
        link.send(.services(services, warning: nil))
        precondition(reader.phase == .connecting && reader.device?.id == other.id)
        link.send(.connected)
        precondition(reader.phase == .discovering)
        reader.read(battery.id)
        link.send(.services(services, warning: "Partial discovery"))
        precondition(reader.phase == .ready && reader.message == "Partial discovery")
        reader.read(heart.id)
        reader.read(UUID())
        reader.subscribe(true, to: spare.id)
        link.send(.value(battery.id, Data([98]), error: nil))
        precondition(link.calls == [.connect(other.id)] && reader.values.isEmpty)

        // Two battery service instances share both the service and characteristic UUIDs.
        reader.read(battery.id)
        reader.read(battery.id)
        reader.subscribe(true, to: battery.id)
        reader.read(spare.id)
        precondition(link.calls == [.connect(other.id), .read(battery.id), .read(spare.id)])
        link.send(.value(spare.id, Data([38]), error: nil))
        link.send(.value(battery.id, Data([79]), error: nil))
        link.send(.value(battery.id, Data([1]), error: nil))
        precondition(reader.values[spare.id]?.decoded?.summary == "38%")
        precondition(reader.values[battery.id]?.decoded?.summary == "79%")
        reader.read(battery.id)
        link.send(.value(battery.id, Data([80]), error: "Read denied"))
        precondition(reader.values[battery.id]?.error == "Read denied" && reader.values[battery.id]?.count == 1)
        reader.read(battery.id)
        link.send(.value(battery.id, nil, error: nil))
        precondition(reader.values[battery.id]?.error != nil && reader.values[battery.id]?.pending == nil)
        reader.read(vendor.id)
        let payload = Data([0, 0x5A, 0xFF])
        link.send(.value(vendor.id, payload, error: nil))
        precondition(reader.values[vendor.id]?.data == payload)
        precondition(reader.values[vendor.id]?.decoded?.summary == "00 5A FF")
        now.addTimeInterval(30)
        reader.tick()
        precondition(reader.phase == .ready)
        reader.disconnect()
        checkClosed()
    }

    func timeouts() {
        reader.connect(other)
        now.addTimeInterval(15)
        reader.tick()
        checkClosed()
        precondition(reader.message != nil)
        reader.connect(other)
        link.send(.connected)
        now.addTimeInterval(20)
        reader.tick()
        checkClosed()
        ready(other)
        reader.read(battery.id)
        let previousLink = link!
        let late = previousLink.onEvent!
        now.addTimeInterval(20)
        reader.tick()
        checkClosed()
        ready(other)
        reader.read(battery.id)
        late(.value(battery.id, Data([40]), error: nil))
        late(.ended("Old connection"))
        precondition(reader.phase == .ready && reader.values[battery.id]?.pending == .read)
        precondition(reader.values[battery.id]?.count == 0 && previousLink !== link)
        link.send(.value(battery.id, Data([99]), error: nil))
        reader.subscribe(true, to: battery.id)
        now.addTimeInterval(20)
        reader.tick()
        checkClosed()
    }

    func notifications() {
        ready(other)
        reader.subscribe(true, to: battery.id)
        reader.subscribe(true, to: battery.id)
        reader.read(battery.id)
        precondition(link.calls == [.connect(other.id), .subscribe(true, battery.id)])
        link.send(.subscription(battery.id, active: false, error: "Denied"))
        precondition(reader.values[battery.id]?.error == "Denied")
        reader.subscribe(true, to: battery.id)
        link.send(.subscription(battery.id, active: false, error: nil))
        precondition(reader.values[battery.id]?.error != nil)
        reader.subscribe(true, to: battery.id)
        link.send(.subscription(battery.id, active: true, error: nil))
        reader.read(battery.id)
        precondition(!link.calls.contains(.read(battery.id)))
        link.send(.value(battery.id, Data([87]), error: nil))
        precondition(reader.values[battery.id]?.error == nil && reader.values[battery.id]?.data == Data([87]))
        link.send(.ended("Lost link"))
        checkClosed()
        precondition(reader.message == "Lost link")
    }

    func heartRate() {
        reader.connect(watch)
        link.send(.connected)
        let wrongService = BluetoothService(id: UUID(), uuid: "FFF0", characteristics: [heart])
        link.send(.services([wrongService], warning: nil))
        precondition(reader.message != nil && reader.heartMeasurement == nil && link.calls == [.connect(watch.id)])
        reader.disconnect()
        ready(watch)
        let id = heart.id
        precondition(link.calls == [.connect(watch.id), .subscribe(true, id)])
        // A few sensors send the first sample before confirming the subscription.
        link.send(.value(id, Data([0, 66]), error: nil))
        precondition(reader.values[id]?.liveHeartRate(at: now) == nil)
        link.send(.subscription(id, active: true, error: nil))
        precondition(reader.values[id]?.liveHeartRate(at: now)?.bpm == 66)
        reader.disconnect()
        ready(watch)
        link.send(.subscription(id, active: true, error: nil))
        func live() -> Int? { reader.values[id]?.liveHeartRate(at: now)?.bpm }
        func sample(_ bpm: UInt8) { link.send(.value(id, Data([0, bpm]), error: nil)) }
        precondition(live() == nil)
        sample(75)
        precondition(live() == 75)
        now.addTimeInterval(BluetoothValueState.freshness)
        precondition(live() == nil)
        sample(72)
        let pulses = reader.values[id]!.pulses
        precondition(pulses.count == 2 && pulses[0].segment != pulses[1].segment)
        link.send(.value(id, Data([1]), error: nil))
        precondition(live() == nil && reader.values[id]?.pulses.count == 2)
        sample(71)
        link.send(.value(id, nil, error: "Update failed"))
        precondition(live() == nil)
        sample(70)
        precondition(live() == 70)
        reader.subscribe(false, to: id)
        precondition(live() == nil && link.calls.last == .subscribe(false, id))
        link.send(.subscription(id, active: false, error: nil))
        let count = reader.values[id]?.count
        sample(99)
        precondition(live() == nil && reader.values[id]?.count == count)
        reader.subscribe(true, to: id)
        link.send(.subscription(id, active: true, error: nil))
        precondition(live() == nil, "A new subscription needs a new sample")
        for _ in 0...600 { sample(72) }
        precondition(live() == 72 && reader.values[id]?.pulses.count == 600)
        now.addTimeInterval(BluetoothValueState.historyDuration + 1)
        sample(73)
        precondition(reader.values[id]?.pulses.map(\.bpm) == [73])
        reader.disconnect()
        checkClosed()
    }

    func radioOwnership() throws {
        let endpoints: [(String, PhysicalRadioDriver)] = [
            ("ble:\(other.id.uuidString)", .ferrite),
            ("bb-link:\(other.id.uuidString.lowercased())", .kenwood)
        ]
        for (endpoint, driver) in endpoints {
            let busy = try registry.acquire(endpointID: endpoint, driver: driver, access: .exclusive)
            let old = link
            reader.connect(other)
            precondition(reader.phase == .idle && reader.message != nil && old === link)
            ready(watch)
            reader.checkRadioOwnership()
            precondition(reader.phase == .ready && registry.leases.first?.id == busy)
            reader.disconnect()
            registry.release(busy)
            ready(other)
            let acquired = try registry.acquire(endpointID: endpoint, driver: driver, access: .exclusive)
            reader.checkRadioOwnership()
            checkClosed()
            precondition(registry.leases.first?.id == acquired)
            registry.release(acquired)
        }
    }
}
