import Combine
import CoreBluetooth
import Foundation
import IOBluetooth

struct BluetoothReading: Identifiable {
    let id = UUID()
    let time: Date
    let signal: Int
}

struct NearbyBluetoothDevice: Identifiable {
    let id: UUID
    var name: String?
    var connectable: Bool?
    var services: [String] = []
    var lastSeen: Date
    var signal: Int?
    var history: [BluetoothReading] = []

    var label: String { name ?? "Unnamed device" }
    var signalOrder: Int { signal ?? Int.min }
    var connectableLabel: String { connectable.map { $0 ? "Connectable" : "Broadcast only" } ?? "Unknown" }
}

struct PairedBluetoothDevice: Identifiable, Equatable {
    let id: String
    let name: String
    let connected: Bool
}

@MainActor
final class BluetoothMonitor: NSObject, ObservableObject, @preconcurrency CBCentralManagerDelegate {
    @Published private(set) var devices: [UUID: NearbyBluetoothDevice] = [:]
    @Published private(set) var paired: [PairedBluetoothDevice] = []
    @Published private(set) var status = "Choose Scan Nearby to start Bluetooth discovery."
    @Published private(set) var scanning = false
    @Published private(set) var preparing = false
    @Published private(set) var now = Date()

    private var central: CBCentralManager?
    private var stopAt: Date?

    func start() {
        guard !scanning, !preparing else { return }
        preparing = true
        status = "Checking Bluetooth access…"
        if let central {
            centralManagerDidUpdateState(central)
        } else {
            central = CBCentralManager(delegate: self, queue: nil)
        }
    }

    func stop() {
        if scanning {
            central?.stopScan()
            now = Date()
        }
        if scanning || preparing { status = "Scan paused." }
        scanning = false
        preparing = false
        stopAt = nil
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            refreshPaired()
            guard preparing else { return }
            devices = [:]
            now = Date()
            stopAt = now.addingTimeInterval(60)
            preparing = false
            scanning = true
            status = "Listening for Bluetooth LE advertisements…"
            central.scanForPeripherals(withServices: nil,
                                       options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        case .unknown, .resetting:
            if scanning { stop() }
            status = "Waiting for the Bluetooth adapter…"
        default:
            stop()
            paired = []
            devices = [:]
            switch central.state {
            case .poweredOff: status = "Bluetooth is off. Turn it on in System Settings."
            case .unauthorized: status = "Allow Skywave in System Settings → Privacy & Security → Bluetooth."
            case .unsupported: status = "This Mac’s adapter cannot scan for Bluetooth LE devices."
            default: status = "Bluetooth is unavailable."
            }
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard scanning else { return }
        let time = Date()
        let id = peripheral.identifier
        // Nearby devices can advertise many times a second. Sample each at a readable cadence.
        if let previous = devices[id], time.timeIntervalSince(previous.lastSeen) < 0.8 { return }
        var device = devices[id] ?? NearbyBluetoothDevice(id: id, lastSeen: time)
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        if let name, !name.isEmpty { device.name = name }
        if let connectable = advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber {
            device.connectable = connectable.boolValue
        }
        if let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] {
            device.services = Array(Set(device.services + services.map(\.uuidString))).sorted()
        }
        let signal = RSSI.intValue
        device.lastSeen = time
        // Core Bluetooth can report 127 when RSSI is unavailable.
        if (-127...20).contains(signal) {
            device.signal = signal
            device.history.removeAll { time.timeIntervalSince($0.time) > 60 }
            device.history.append(BluetoothReading(time: time, signal: signal))
        }
        devices[id] = device
    }

    func tick() {
        if scanning { now = Date() }
        if let stopAt, now >= stopAt {
            stop()
            status = "Scan complete. Scan Nearby to refresh."
        }
        if central?.state == .poweredOn { refreshPaired() }
    }

    private func refreshPaired() {
        let systemDevices = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] ?? []
        let next = systemDevices.compactMap { device -> PairedBluetoothDevice? in
            guard let address = device.addressString else { return nil }
            return PairedBluetoothDevice(id: address, name: device.name ?? "Unnamed device",
                                         connected: device.isConnected())
        }
        .sorted { $0.connected != $1.connected ? $0.connected : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if next != paired { paired = next }
    }
}
