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
    var manufacturerData: Data?
    var serviceData: [String: Data] = [:]
    var lastSeen: Date
    var signal: Int?
    var history: [BluetoothReading] = []

    var label: String { name ?? "Unnamed device" }
    var signalOrder: Int { signal ?? Int.min }
    var connectableLabel: String { connectable.map { $0 ? "Connectable" : "Broadcast only" } ?? "Unknown" }
    var advertisesHeartRate: Bool { services.contains("180D") }
    var serviceLabels: String {
        services.map { id in
            BluetoothValueDecoder.serviceName(id).map { "\($0) (\(id))" } ?? id
        }.joined(separator: ", ")
    }

    /// macOS may report the advertisement and scan response separately. Keep
    /// the last payload for each field, even when RSSI sampling is throttled.
    mutating func update(advertisement: [String: Any], name fallback: String?, rssi: Int, at time: Date) {
        let local = advertisement[CBAdvertisementDataLocalNameKey] as? String
        if let label = local ?? name ?? fallback, !label.isEmpty { name = label }
        if let flag = advertisement[CBAdvertisementDataIsConnectable] as? NSNumber {
            connectable = flag.boolValue
        }
        if let bytes = advertisement[CBAdvertisementDataManufacturerDataKey] as? Data {
            manufacturerData = bytes
        }
        if let payloads = advertisement[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] {
            for (id, bytes) in payloads { serviceData[id.uuidString] = bytes }
        }
        let offered = advertisement[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        services = Set(services + offered.map(\.uuidString)).union(serviceData.keys).sorted()
        lastSeen = time
        // Core Bluetooth can report 127 when RSSI is unavailable.
        guard (-127...20).contains(rssi),
              time.timeIntervalSince(history.last?.time ?? .distantPast) >= 0.8 else { return }
        signal = rssi
        history.removeAll { time.timeIntervalSince($0.time) > 60 }
        history.append(BluetoothReading(time: time, signal: rssi))
    }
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
    private var pending: [UUID: NearbyBluetoothDevice] = [:]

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
            publishPending()
            now = Date()
        }
        if scanning || preparing { status = "Scan paused." }
        scanning = false
        preparing = false
        stopAt = nil
    }

    func close() {
        stop()
        devices = [:]
        paired = []
        status = "Choose Scan Nearby to start Bluetooth discovery."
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
        var device = pending[id] ?? devices[id] ?? NearbyBluetoothDevice(id: id, lastSeen: time)
        device.update(advertisement: advertisementData, name: peripheral.name, rssi: RSSI.intValue, at: time)
        pending[id] = device
    }

    private func publishPending() {
        guard !pending.isEmpty else { return }
        devices.merge(pending) { _, latest in latest }
        pending.removeAll(keepingCapacity: true)
    }

    func tick() {
        if scanning { publishPending(); now = Date() }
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
