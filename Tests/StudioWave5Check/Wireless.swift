import SwiftUI
@testable import SkywaveSDR

// No CLLocationManager, CWWiFiClient, CBCentralManager or paired-device lookup.
@MainActor private final class SampleWiFi: WiFiMonitoring {
    let link: WiFiLink?
    let networks: [WiFiAccessPoint]
    let history: [WiFiSample]
    let scannedAt: Date?
    let hasLocationAccess: Bool
    let scanning = false, awaitingPermission = false
    let scanError: String? = nil
    var starts = 0, stops = 0

    init(visible: Bool) {
        let now = Date()
        hasLocationAccess = visible
        scannedAt = now
        var samples = [WiFiAccessPoint]()
        let names = ["Workshop", "Courtyard", "Office", "Library", "Terrace", "Workshop Guest", "Studio"]
        for (i, number) in [44, 149, 36, 100, 6, 11, 37].enumerated() {
            let band: WiFiBand = i < 4 ? .five : i < 6 ? .two : .six
            samples.append(.init(name: visible ? names[i] : nil, bssid: visible ? "02:00:00:00:00:0\(i)" : nil,
                channel: WiFiChannel(band: band, number: number, width: band == .two ? 20 : 80),
                signal: -43 - i * 6, noise: -92 - i % 3))
        }
        networks = samples
        let first = samples[0]
        link = WiFiLink(powerOn: true, channel: first.channel, name: first.name, bssid: first.bssid,
                        signal: first.signal, noise: first.noise, rate: 866)
        history = (0...90).map { i in
            WiFiSample(time: now.addingTimeInterval(Double(i - 90)),
                       signal: -43 + Int(4 * sin(Double(i) / 5)), noise: -92 - i % 3)
        }
    }
    func scanNearby() { preconditionFailure("Unexpected Wi-Fi scan") }
    func sampleWhileVisible() async { starts += 1 }
    func stopScan() { stops += 1 }
}

@MainActor private final class SampleBluetooth: BluetoothMonitoring {
    let now = Date()
    let scanning: Bool
    let preparing = false
    let status: String
    var devices = [UUID: NearbyBluetoothDevice]()
    var paired = [PairedBluetoothDevice]()
    var closes = 0

    init(_ samples: [NearbyBluetoothDevice]) {
        scanning = !samples.isEmpty
        status = scanning ? "Listening for Bluetooth LE advertisements…" :
            "Allow Skywave in System Settings → Privacy & Security → Bluetooth."
        devices = Dictionary(uniqueKeysWithValues: samples.map { ($0.id, $0) })
        if scanning {
            paired = [.init(id: "keys", name: "Keyboard", connected: true),
                      .init(id: "audio", name: "Headphones", connected: false)]
        }
    }
    func start() { preconditionFailure("Unexpected Bluetooth scan") }
    func stop() { preconditionFailure("Unexpected scan stop") }
    func close() { closes += 1 }
    func tick() {}
}

@MainActor private final class WirelessLink: BluetoothGATTLink {
    var onEvent: ((BluetoothGATTEvent) -> Void)?
    var opens = 0, closes = 0, subscriptions = 0, reads = 0
    var time = Date()
    func connect(_ id: UUID) { opens += 1; onEvent?(.connected) }
    func disconnect() { closes += 1 }
    func subscribe(_ enabled: Bool, to id: UUID) {
        subscriptions += 1
        onEvent?(.subscription(id, active: enabled, error: nil))
    }
    func read(_ id: UUID) { reads += 1 }
}

@MainActor func checkWireless(_ session: RadioSession, _ root: URL) async throws {
    let checkDesk = Fixtures.checkFrame
    defer { Fixtures.checkFrame = checkDesk }
    for visible in [true, false] {
        let wifi = SampleWiFi(visible: visible)
        Fixtures.checkFrame = {
            try checkDesk()
            guard wifi.starts == 1, wifi.stops == 0 else {
                throw RadioError.message("Layout change restarted or stopped Wi-Fi sampling")
            }
        }
        try await render(WiFiView(monitor: wifi, selected: wifi.networks[0]), visible ? "wifi" : "wifi-permission",
                         width: 1000, height: 910, compare: true, rootWindow: true)
    }
    Fixtures.checkFrame = checkDesk
    try await render(VStack(spacing: 12) {
        AntennaGuideView(topic: .wifi, expanded: true)
        AntennaGuideView(topic: .bluetooth, expanded: true)
    }.padding(), "wireless-guides", width: 780, height: 420, compare: true)

    let now = Date()
    let history = (0...59).map { i in
        BluetoothReading(time: now.addingTimeInterval(Double(i - 59)), signal: -54 + Int(5 * cos(Double(i) / 4)))
    }
    let watch = NearbyBluetoothDevice(id: UUID(), name: "Training Watch", connectable: true, services: ["180D", "180F"],
        manufacturerData: Data([0xFF, 0xFF, 0x18, 0x03]), lastSeen: now, signal: history.last?.signal, history: history)
    let sensor = NearbyBluetoothDevice(id: UUID(), name: "Garden Sensor", connectable: true, services: ["181A"],
        manufacturerData: Data([0xFF, 0xFF, 0x31, 0x07]), serviceData: ["181A": Data([0x12, 0x08, 0x40, 0x11])],
        lastSeen: now, signal: -64)
    let beacon = NearbyBluetoothDevice(id: UUID(), name: "Weather Beacon", connectable: false, services: ["181A"],
        serviceData: ["181A": Data([0x0C, 0x07])], lastSeen: now, signal: -79)
    let devices = [watch, sensor, beacon,
        NearbyBluetoothDevice(id: UUID(), name: "Bike Trainer", connectable: true, services: ["1826"], lastSeen: now, signal: -45)]
    for allowed in [true, false] {
        let monitor = SampleBluetooth(allowed ? devices : [])
        let link = WirelessLink()
        let reader = BluetoothReader(registry: session.registry, makeLink: { link })
        Fixtures.checkFrame = {
            try checkDesk()
            guard monitor.closes == 0, reader.device == nil, link.opens == 0 else {
                throw RadioError.message("Bluetooth inspection changed the scan or connected a device")
            }
        }
        try await render(BluetoothView(monitor: monitor, reader: reader, selection: allowed ? watch.id : nil),
                         allowed ? "bluetooth" : "bluetooth-access", width: 1000, height: allowed ? 1010 : 700,
                         compare: true, rootWindow: true)
    }
    Fixtures.checkFrame = checkDesk
    try await render(VStack(spacing: 12) {
        ForEach([sensor, beacon]) { device in
            BluetoothDevicePreview(device: device, canConnect: true, showsPayloads: true) {
                preconditionFailure("Inspecting an advertisement opened a device")
            }
        }
    }.padding(), "bluetooth-advertisement", width: 730, height: 500, compare: true)

    let link = WirelessLink()
    let reader = BluetoothReader(registry: session.registry, clock: { link.time }, makeLink: { link })
    let heart = BluetoothCharacteristic(id: UUID(), uuid: "2A37", readable: false, subscribable: true)
    let battery = BluetoothCharacteristic(id: UUID(), uuid: "2A19", readable: true, subscribable: true)
    let monitor = SampleBluetooth(devices)
    reader.connect(watch)
    link.onEvent?(.services([.init(id: UUID(), uuid: "180D", characteristics: [heart]),
                             .init(id: UUID(), uuid: "180F", characteristics: [battery])], warning: nil))
    let end = Date()
    for i in 0..<120 {
        link.time = end.addingTimeInterval(Double(i - 119))
        link.onEvent?(.value(heart.id, Data([6, UInt8(76 + 5 * sin(Double(i) / 7))]), error: nil))
    }
    reader.read(battery.id)
    link.onEvent?(.value(battery.id, Data([83]), error: nil))
    Fixtures.checkFrame = {
        try checkDesk()
        guard monitor.closes == 0, link.opens == 1, link.closes == 0, link.reads == 1, link.subscriptions == 1,
              reader.phase == .ready, reader.device?.id == watch.id, reader.values[heart.id]?.subscribed == true,
              reader.values[heart.id]?.pulses.count == 120, reader.values[battery.id]?.decoded?.summary == "83%" else {
            throw RadioError.message("Switching layouts changed the simulated Bluetooth connection or values")
        }
    }
    try await render(BluetoothView(monitor: monitor, reader: reader, selection: watch.id, query: "180D"),
                     "bluetooth-reader", width: 990, height: 1050, compare: true, rootWindow: true)
    Fixtures.checkFrame = checkDesk
    for _ in 0..<20 where link.closes == 0 { try await Task.sleep(for: .milliseconds(25)) }
    guard link.closes == 1, reader.phase == .idle, reader.values.isEmpty else {
        throw RadioError.message("Closing Bluetooth did not release the simulated link and its readings")
    }

    let temperature = BluetoothCharacteristic(id: UUID(), uuid: "2A6E", readable: true, subscribable: true)
    let humidity = BluetoothCharacteristic(id: UUID(), uuid: "2A6F", readable: true, subscribable: false)
    reader.connect(sensor)
    defer { reader.disconnect() }
    link.onEvent?(.services([.init(id: UUID(), uuid: "181A", characteristics: [temperature, humidity])], warning: nil))
    reader.read(temperature.id)
    link.onEvent?(.value(temperature.id, Data([0x12, 0x08]), error: nil))
    reader.read(humidity.id)
    link.onEvent?(.value(humidity.id, nil, error: "Pairing required to read this value."))
    try await render(BluetoothReaderPanel(reader: reader, device: sensor).padding(),
                     "bluetooth-services", width: 720, height: 360, compare: true)
    guard link.opens == 2, link.closes == 1, link.subscriptions == 1, link.reads == 3,
          reader.values[humidity.id]?.error != nil else {
        throw RadioError.message("The service inspector repeated a request or lost the protected-value warning")
    }
}
