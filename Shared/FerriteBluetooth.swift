import Combine
import CoreBluetooth
import Foundation

/// FFE0 is a generic serial service, not proof that an advertisement is a
/// Radtel. Only Link INFO may associate a candidate with a physical radio.
@MainActor final class FerriteBluetoothDiscovery: NSObject, ObservableObject, @preconcurrency CBCentralManagerDelegate {
    static let service = CBUUID(string: "FFE0")
    @Published private(set) var scanning = false
    @Published private(set) var status = "Scan to find nearby Bluetooth serial candidates."
    var onDevices: (([RadioEndpoint]) -> Void)?
    var onChange: (() -> Void)?
    private var central: CBCentralManager?
    private var devices: [UUID: RadioEndpoint] = [:]
    private var timer: Task<Void, Never>?
    func scan() {
        stop(); devices = [:]; onDevices?([]); scanning = true
        status = "Looking for Bluetooth serial candidates…"; onChange?()
        if central == nil { central = CBCentralManager(delegate: self, queue: .main) }
        else { begin() }
    }
    func stop() {
        let wasScanning = scanning
        central?.stopScan(); scanning = false; timer?.cancel(); timer = nil
        if wasScanning { status = "Bluetooth scan stopped." }
        onChange?()
    }
    private func begin() {
        guard scanning, let central else { return }
        switch central.state {
        case .unknown, .resetting: return
        case .poweredOn:
            central.scanForPeripherals(withServices: [Self.service])
            timer?.cancel()
            timer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, let self else { return }
                self.stop(); self.status = self.devices.isEmpty ? "No candidates found. Enable Bluetooth on the radio and close other clients." : "Scan complete. Connect a candidate to verify its radio identity."
                self.onChange?()
            }
        default:
            stop(); status = central.state == .unauthorized ? "Allow Skywave Bluetooth access in system privacy settings." : "Bluetooth is unavailable or powered off."
            onChange?()
        }
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) { begin() }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard scanning, devices.count < 64 else { return }
        let raw = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "BLE serial candidate"
        let label = String(raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.map(String.init).joined().prefix(64))
        devices[peripheral.identifier] = .init(id: "ble:\(peripheral.identifier.uuidString)", kind: .bluetoothLE, label: label)
        onDevices?(devices.values.sorted { $0.id < $1.id }); onChange?()
    }
}

/// Native CoreBluetooth byte transport shared by macOS and iOS. Conservative
/// 20-byte writes at 25 ms spacing; no module reconfiguration/speed unlock.
@MainActor final class FerriteBLETransport: NSObject, RadioByteTransport,
    @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    private static var retiring: [UUID: FerriteBLETransport] = [:]
    var onEvent: ((RadioByteEvent) -> Void)?
    private let identifier: UUID?
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var characteristic: CBCharacteristic?
    private var closing = false
    private var opening = false
    private var opened = false
    private var closeCallbacks: [() -> Void] = []
    private var writer: Task<Void, Never>?
    private var closeDeadline: Task<Void, Never>?
    private var writeCompletion: ((Bool) -> Void)?
    init(identifier: String) { self.identifier = UUID(uuidString: identifier) }
    func connect() {
        guard central == nil, let identifier, Self.retiring[identifier] == nil else { onEvent?(.closed); return }
        opening = true
        central = CBCentralManager(delegate: self, queue: .main)
    }
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard !closing else {
            if central.state == .poweredOff || central.state == .unauthorized { finished() }
            return
        }
        guard opening else {
            if central.state != .poweredOn { onEvent?(.closed) }
            return
        }
        switch central.state {
        case .unknown, .resetting: return
        case .poweredOn:
            guard let identifier, let found = central.retrievePeripherals(withIdentifiers: [identifier]).first else { onEvent?(.closed); return }
            opening = false; peripheral = found; found.delegate = self; central.connect(found)
        default: onEvent?(.closed)
        }
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.peripheral === peripheral, !closing else { central.cancelPeripheralConnection(peripheral); return }
        peripheral.discoverServices([FerriteBluetoothDiscovery.service])
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard self.peripheral === peripheral, !closing else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == FerriteBluetoothDiscovery.service }) else { onEvent?(.closed); return }
        peripheral.discoverCharacteristics([CBUUID(string: "FFE1")], for: service)
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard self.peripheral === peripheral, !closing else { return }
        guard error == nil, let ch = service.characteristics?.first(where: { $0.uuid == CBUUID(string: "FFE1") }),
              ch.properties.contains(.notify), ch.properties.contains(.writeWithoutResponse) else { onEvent?(.closed); return }
        characteristic = ch; peripheral.setNotifyValue(true, for: ch)
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral === peripheral, self.characteristic === characteristic, !closing else { return }
        guard error == nil, characteristic.isNotifying else { onEvent?(.closed); return }
        guard !opened else { return }
        opened = true; onEvent?(.opened)
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral === peripheral, self.characteristic === characteristic, opened, !closing else { return }
        guard error == nil, let data = characteristic.value else { onEvent?(.closed); return }
        onEvent?(.bytes(Array(data)))
    }
    func write(_ bytes: [UInt8], completion: @escaping (Bool) -> Void) {
        guard opened, !closing, writer == nil, bytes.count <= FerriteWire.maxWire + 1,
              let peripheral, let characteristic else { completion(false); return }
        writeCompletion = completion
        writer = Task { [weak self, weak peripheral] in
            guard let self, let peripheral else { return }
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            var offset = 0
            while offset < bytes.count, !Task.isCancelled, !self.closing {
                guard ContinuousClock.now < deadline else { self.completeWrite(false); return }
                if peripheral.canSendWriteWithoutResponse {
                    let end = min(offset + 20, bytes.count)
                    peripheral.writeValue(Data(bytes[offset..<end]), for: characteristic, type: .withoutResponse)
                    offset = end
                }
                if offset < bytes.count { try? await Task.sleep(for: .milliseconds(25)) }
            }
            self.completeWrite(offset == bytes.count && !Task.isCancelled && !self.closing)
        }
    }
    private func completeWrite(_ success: Bool) {
        let callback = writeCompletion; writeCompletion = nil; writer = nil; callback?(success)
    }
    func disconnect(completion: @escaping () -> Void) {
        closeCallbacks.append(completion)
        if closing { return }
        closing = true; opening = false; writer?.cancel(); writer = nil; completeWrite(false)
        guard let peripheral, let central else { finished(); return }
        Self.retiring[peripheral.identifier] = self
        central.cancelPeripheralConnection(peripheral)
        // UI shutdown is bounded. Retain the retiring channel until the OS
        // confirms closure; a new connection to this UUID stays blocked meanwhile.
        closeDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self else { return }
            self.completeCloseCallbacks()
        }
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) { ended(peripheral) }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) { ended(peripheral) }
    private func ended(_ peripheral: CBPeripheral) {
        guard self.peripheral === peripheral else { return }
        let notify = !closing; finished()
        if notify { onEvent?(.closed) }
    }
    private func completeCloseCallbacks() {
        let callbacks = closeCallbacks; closeCallbacks.removeAll(); callbacks.forEach { $0() }
    }
    private func finished() {
        if let identifier { Self.retiring.removeValue(forKey: identifier) }
        closeDeadline?.cancel(); closeDeadline = nil
        peripheral?.delegate = nil; peripheral = nil; characteristic = nil; opened = false
        completeCloseCallbacks()
    }
}
