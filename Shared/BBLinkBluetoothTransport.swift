import CoreBluetooth
import Foundation

/// Native BLE only: no audio profile, CAT polling, or automatic reconnect.
@MainActor
final class BBLinkBluetoothTransport: NSObject, BBLinkTransport,
    @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    var onEvent: ((BBLinkTransportEvent) -> Void)?
    private var central: CBCentralManager?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var devices: [UUID: BBLinkDevice] = [:]
    private var peripheral: CBPeripheral?
    private var retiring: Set<UUID> = []
    private var disconnectCallbacks: [() -> Void] = []
    private var tx: CBCharacteristic?
    private var rx: CBCharacteristic?
    private var wantsScan = false
    private var opened = false
    private var foreground = true
    private var deadline: Task<Void, Never>?
    private var scanDeadline: Task<Void, Never>?
    private var writeDeadline: Task<Void, Never>?
    private var pending: [UInt8] = []
    private var offset = 0
    private var completion: ((Result<Void, Error>) -> Void)?

    func scan() {
        guard peripheral == nil else { return }
        devices.removeAll(); peripherals.removeAll()
        onEvent?(.devices([])); wantsScan = true
        if central == nil { central = CBCentralManager(delegate: self, queue: .main) }
        else { beginScanIfReady() }
    }

    private func beginScanIfReady() {
        guard let central, wantsScan else { return }
        switch central.state {
        case .unknown, .resetting: return
        case .poweredOn:
            central.scanForPeripherals(withServices: [CBUUID(string: BBLinkProtocol.service)])
            scanDeadline?.cancel()
            scanDeadline = Task { [weak self] in
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, let self, self.wantsScan else { return }
                self.stopScan()
                self.onEvent?(.scanStopped(self.devices.isEmpty
                    ? "No BLE KISS adapter found. Wake B.B. Link and close other packet apps, then scan again."
                    : "Scan finished. Select your B.B. Link adapter."))
            }
        default:
            stopScan(); onEvent?(.scanStopped(bluetoothProblem))
        }
    }

    private var bluetoothProblem: String {
        switch central?.state {
        case .unauthorized: "Allow Bluetooth access for Skywave in Settings."
        case .poweredOff: "Turn on Bluetooth, then scan again."
        case .unsupported: "Bluetooth Low Energy is unavailable on this device."
        default: "Bluetooth is unavailable. Scan again when it is ready."
        }
    }

    private func stopScan() {
        wantsScan = false; central?.stopScan(); scanDeadline?.cancel(); scanDeadline = nil
    }

    func connect(_ id: UUID) {
        guard peripheral == nil, central?.state == .poweredOn,
              !retiring.contains(id), let found = peripherals[id] else {
            onEvent?(.closed("The adapter is unavailable or still disconnecting. Scan and try again.")); return
        }
        stopScan(); peripheral = found; found.delegate = self; opened = false
        central?.connect(found)
        armConnectionDeadline()
    }

    func setForeground(_ foreground: Bool) {
        self.foreground = foreground
        deadline?.cancel(); deadline = nil
        writeDeadline?.cancel(); writeDeadline = nil
        if foreground {
            if peripheral != nil, !opened { armConnectionDeadline() }
            if completion != nil { armWriteDeadline() }
        }
    }

    private func armConnectionDeadline() {
        guard foreground, let found = peripheral else { return }
        deadline?.cancel()
        deadline = Task { [weak self, weak found] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, let self, let found, self.peripheral === found, !self.opened else { return }
            self.fail("B.B. Link connection timed out. Close other packet apps and try again.")
        }
    }

    func disconnect(completion: @escaping () -> Void) {
        disconnectCallbacks.append(completion)
        stopScan(); deadline?.cancel(); deadline = nil
        writeDeadline?.cancel(); writeDeadline = nil
        let old = peripheral
        peripheral = nil; tx = nil; rx = nil; opened = false
        let done = self.completion; self.completion = nil; pending = []; offset = 0
        if let old {
            retiring.insert(old.identifier)
            central?.cancelPeripheralConnection(old)
        }
        done?(.failure(APRSOperationError.invalid("Bluetooth disconnected. The packet may have been partially submitted; it will not be retried.")))
        finishDisconnectIfReady()
    }

    private func finishDisconnectIfReady() {
        guard retiring.isEmpty else { return }
        let callbacks = disconnectCallbacks; disconnectCallbacks = []
        for callback in callbacks { callback() }
    }

    private func fail(_ message: String) {
        disconnect(completion: {}); onEvent?(.closed(message))
    }

    func write(_ bytes: [UInt8], completion: @escaping (Result<Void, Error>) -> Void) {
        guard opened, peripheral?.state == .connected, tx != nil,
              self.completion == nil, !bytes.isEmpty, bytes.count <= 4_100 else {
            completion(.failure(APRSOperationError.invalid("The Bluetooth packet connection is unavailable or busy."))); return
        }
        pending = bytes; offset = 0; self.completion = completion
        armWriteDeadline()
        pumpWrites()
    }

    private func armWriteDeadline() {
        guard foreground else { return }
        writeDeadline?.cancel()
        writeDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self, self.completion != nil else { return }
            self.fail("Bluetooth write timed out. Delivery is uncertain; the packet will not be retried.")
        }
    }

    private func pumpWrites() {
        guard let peripheral, let tx, opened, completion != nil else { return }
        let maximum = peripheral.maximumWriteValueLength(for: .withoutResponse)
        guard maximum > 0 else { fail("The adapter reported an invalid Bluetooth write size."); return }
        while offset < pending.count, peripheral.canSendWriteWithoutResponse {
            let end = min(offset + maximum, pending.count)
            peripheral.writeValue(Data(pending[offset..<end]), for: tx, type: .withoutResponse)
            offset = end
        }
        if offset == pending.count {
            let done = self.completion; self.completion = nil; pending = []; offset = 0
            writeDeadline?.cancel(); writeDeadline = nil
            done?(.success(()))
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state != .poweredOn, peripheral != nil { fail(bluetoothProblem) }
        if central.state != .poweredOn {
            retiring.removeAll(); finishDisconnectIfReady()
        }
        beginScanIfReady()
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard wantsScan else { return }
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "BLE KISS adapter"
        guard devices.count < 40 || devices[peripheral.identifier] != nil else { return }
        peripherals[peripheral.identifier] = peripheral
        devices[peripheral.identifier] = BBLinkDevice(id: peripheral.identifier, name: String(name.prefix(80)))
        onEvent?(.devices(devices.values.sorted { $0.name < $1.name }))
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.peripheral === peripheral else { return }
        peripheral.discoverServices([CBUUID(string: BBLinkProtocol.service)])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        retiring.remove(peripheral.identifier)
        finishDisconnectIfReady()
        guard self.peripheral === peripheral else { return }
        self.peripheral = nil
        fail("Could not connect to B.B. Link. Wake the adapter and close other packet apps.")
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        retiring.remove(peripheral.identifier)
        finishDisconnectIfReady()
        guard self.peripheral === peripheral else { return }
        self.peripheral = nil
        fail("B.B. Link disconnected. Reconnect explicitly; no packet will be retried.")
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard self.peripheral === peripheral else { return }
        guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == CBUUID(string: BBLinkProtocol.service) }) else {
            fail("The adapter did not expose the BLE KISS service."); return
        }
        peripheral.discoverCharacteristics([CBUUID(string: BBLinkProtocol.transmit), CBUUID(string: BBLinkProtocol.receive)], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard self.peripheral === peripheral, !opened else { return }
        tx = service.characteristics?.first { $0.uuid == CBUUID(string: BBLinkProtocol.transmit) }
        rx = service.characteristics?.first { $0.uuid == CBUUID(string: BBLinkProtocol.receive) }
        guard error == nil, let tx, tx.properties.contains(.writeWithoutResponse),
              let rx, rx.properties.contains(.notify) else {
            fail("The adapter does not provide the required BLE KISS write and notification characteristics."); return
        }
        peripheral.setNotifyValue(true, for: rx)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral === peripheral, characteristic === rx else { return }
        guard error == nil, characteristic.isNotifying else { fail("Could not subscribe to B.B. Link packets."); return }
        guard !opened else { return }
        opened = true; deadline?.cancel(); deadline = nil
        onEvent?(.opened(devices[peripheral.identifier]?.name ?? "B.B. Link"))
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard self.peripheral === peripheral, characteristic === rx, opened else { return }
        guard error == nil, let data = characteristic.value else { fail("B.B. Link packet notifications failed."); return }
        onEvent?(.bytes(Array(data)))
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard self.peripheral === peripheral else { return }
        pumpWrites()
    }
}
