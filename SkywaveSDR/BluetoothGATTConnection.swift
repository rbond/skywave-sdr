import CoreBluetooth
import Foundation

/// One user-requested connection. Discovery and the radio transports keep their own managers.
@MainActor
final class BluetoothGATTConnection: NSObject, BluetoothGATTLink,
    @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    var onEvent: ((BluetoothGATTEvent) -> Void)?
    private var target: UUID?
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var pendingServices = Set<ObjectIdentifier>()
    private var services: [BluetoothService] = []
    private var unavailableServices: [String] = []
    // GATT permits multiple instances of the same service or characteristic UUID.
    private var characteristics: [UUID: CBCharacteristic] = [:]
    private var ids: [ObjectIdentifier: UUID] = [:]
    private var reads = Set<UUID>()
    private var subscriptionChanges: [UUID: Bool] = [:]
    private var subscriptions = Set<UUID>()

    func connect(_ id: UUID) {
        guard target == nil else { return }
        target = id
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard self.central === central, let target else { return }
        switch central.state {
        case .poweredOn:
            guard peripheral == nil else { return }
            guard let device = central.retrievePeripherals(withIdentifiers: [target]).first,
                  device.identifier == target else {
                finish("This device is no longer available. Scan nearby and select it again.")
                return
            }
            peripheral = device
            device.delegate = self
            central.connect(device)
        case .unknown, .resetting:
            if peripheral != nil { finish("The Bluetooth adapter reset. Scan nearby and reconnect.") }
        case .poweredOff: finish("Bluetooth is off. Turn it on in System Settings.")
        case .unauthorized: finish("Allow Skywave in System Settings → Privacy & Security → Bluetooth.")
        default: finish("Bluetooth Low Energy is unavailable on this Mac.")
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.central === central, self.peripheral === peripheral else { return }
        onEvent?(.connected)
        guard self.peripheral === peripheral else { return }
        peripheral.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard self.central === central, self.peripheral === peripheral else { return }
        finish(error?.localizedDescription ?? "Could not connect. Wake the device and try again.")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard self.central === central, self.peripheral === peripheral else { return }
        finish(error?.localizedDescription ?? "The device disconnected.")
    }

    func disconnect() { finish(nil) }

    private func finish(_ message: String?) {
        guard let central else { return }
        self.central = nil
        central.delegate = nil
        if let peripheral {
            self.peripheral = nil
            peripheral.delegate = nil
            if central.state == .poweredOn && (peripheral.state == .connecting || peripheral.state == .connected) {
                central.cancelPeripheralConnection(peripheral)
            }
        }
        characteristics.removeAll()
        onEvent?(.ended(message))
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard self.peripheral === peripheral, !invalidatedServices.isEmpty else { return }
        finish("Device services changed. Reconnect to discover the current services.")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard self.peripheral === peripheral else { return }
        guard error == nil, let found = peripheral.services, !found.isEmpty else {
            finish(error?.localizedDescription ?? "This device exposed no Bluetooth LE services.")
            return
        }
        pendingServices = Set(found.map(ObjectIdentifier.init))
        for service in found { peripheral.discoverCharacteristics(nil, for: service) }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard self.peripheral === peripheral, pendingServices.remove(ObjectIdentifier(service)) != nil else { return }
        if error == nil, let found = service.characteristics, !found.isEmpty {
            let values = found.map { characteristic in
                let id = UUID()
                characteristics[id] = characteristic
                ids[ObjectIdentifier(characteristic)] = id
                return BluetoothCharacteristic(id: id, uuid: characteristic.uuid.uuidString,
                                               readable: characteristic.properties.contains(.read),
                                               subscribable: supportsUpdates(characteristic))
            }
            services.append(BluetoothService(id: UUID(), uuid: service.uuid.uuidString, characteristics: values))
        } else {
            unavailableServices.append(service.uuid.uuidString)
        }
        guard pendingServices.isEmpty else { return }
        guard !services.isEmpty else {
            finish(error?.localizedDescription ?? "No characteristics could be discovered on this device.")
            return
        }
        let warning = unavailableServices.isEmpty ? nil :
            "Could not discover characteristics for \(unavailableServices.joined(separator: ", "))."
        onEvent?(.services(services, warning: warning))
    }

    private func supportsUpdates(_ characteristic: CBCharacteristic) -> Bool {
        characteristic.properties.contains(.notify) || characteristic.properties.contains(.indicate)
    }

    func read(_ id: UUID) {
        guard let peripheral, let characteristic = characteristics[id],
              characteristic.properties.contains(.read), reads.insert(id).inserted else { return }
        peripheral.readValue(for: characteristic)
    }

    func subscribe(_ enabled: Bool, to id: UUID) {
        guard let peripheral, let characteristic = characteristics[id],
              supportsUpdates(characteristic), subscriptionChanges[id] == nil else { return }
        subscriptionChanges[id] = enabled
        peripheral.setNotifyValue(enabled, for: characteristic)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard self.peripheral === peripheral, let id = ids[ObjectIdentifier(characteristic)] else { return }
        let requested = subscriptionChanges.removeValue(forKey: id)
        guard requested != nil || subscriptions.contains(id) else { return }
        let active = characteristic.isNotifying && (subscriptions.contains(id) || (requested == true && error == nil))
        if active { subscriptions.insert(id) } else { subscriptions.remove(id) }
        let mismatch = requested.map { $0 != active } ?? false
        let message = error?.localizedDescription ?? (mismatch ? "The device did not change notifications." : nil)
        onEvent?(.subscription(id, active: active, error: message))
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        // A device may send its initial value before the subscription acknowledgement.
        guard self.peripheral === peripheral, let id = ids[ObjectIdentifier(characteristic)],
              reads.remove(id) != nil || subscriptions.contains(id) || subscriptionChanges[id] == true else { return }
        // Core Bluetooth can retain an older value on a failed read.
        onEvent?(.value(id, error == nil ? characteristic.value : nil, error: error?.localizedDescription))
    }
}
