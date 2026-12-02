import Foundation

@MainActor final class FakeRFCOMMDriver: KenwoodRFCOMMDriver {
    var onEvent: ((KenwoodRFCOMMEvent) -> Void)?
    var connectionStage = "serial-channel opening"
    let radio = PacketRadio()
    let peer = KenwoodBluetoothPeer(name: "TH-D74 QA", address: "01:02:03:04:05:06")!
    var opens = 0
    var closes = 0
    var writes: [[UInt8]] = []
    var autoOpen = true
    var holdWrite = false
    var deferClose = false
    var listFailure = false
    var delayedWrites: [() -> Void] = []
    private var closeAction: (() -> Void)?
    init() {
        radio.usesAdapterStatus = false
        radio.onEvent = { [weak self] event in if case .bytes(let bytes) = event { self?.onEvent?(.bytes(bytes)) } }
    }
    func pairedRadios() throws -> [KenwoodBluetoothPeer] {
        if listFailure { throw APRSOperationError.invalid("Bluetooth off QA") }
        return [peer]
    }
    func open(_ peer: KenwoodBluetoothPeer) { opens += 1; if autoOpen { onEvent?(.opened) } }
    func close(completion: @escaping () -> Void) {
        closes += 1
        if deferClose { closeAction = completion } else { completion() }
    }
    func finishClose() { let action = closeAction; closeAction = nil; action?() }
    func write(_ bytes: [UInt8], completion: @escaping (Result<Void, Error>) -> Void) {
        precondition(bytes != BBLinkProtocol.query(BBLinkProtocol.pairedRadio), "A native Kenwood channel received adapter telemetry commands")
        writes.append(bytes)
        radio.write(bytes) { result in
            if self.holdWrite { self.delayedWrites.append { completion(result) } }
            else { completion(result) }
        }
    }
    func finishWrites() { let callbacks = delayedWrites; delayedWrites = []; callbacks.forEach { $0() } }
}

@main @MainActor struct DirectKenwoodChecks {
    static func main() async throws {
        var checks = 0
        func check(_ value: @autoclosure () -> Bool, _ message: String) { checks += 1; precondition(value(), message) }
        func wait(_ predicate: () -> Bool) async {
            for _ in 0..<200 { if predicate() { return }; try? await Task.sleep(for: .milliseconds(5)) }
            preconditionFailure("Timed out waiting for RFCOMM lifecycle")
        }
        // The real macOS failure updates service records but never delivers an
        // SDP callback. Drive the production observer without any such callback.
        let discovery = KenwoodSPPDiscovery(interval: .milliseconds(5))
        var advertised: UInt8?
        var queries = 0
        var channels: [UInt8] = []
        discovery.start(readChannel: { advertised }, query: { queries += 1; return 0 }, completion: { result in
            if case .success(let channel) = result { channels.append(channel) }
        })
        check(queries == 1 && channels.isEmpty, "An empty paired service cache requests discovery without guessing a channel")
        advertised = 2
        await wait { channels == [2] }
        check(channels == [2], "Advertised SPP record opens without an SDP completion callback")
        try await Task.sleep(for: .milliseconds(20))
        check(channels.count == 1, "Repeated service observations do not open duplicate channels")
        discovery.start(readChannel: { advertised }, query: { queries += 1; return -1 }, completion: { result in
            if case .success(let channel) = result { channels.append(channel) }
        })
        check(queries == 1 && channels == [2, 2], "Valid advertised cached services remain the fast path")
        advertised = nil
        discovery.start(readChannel: { advertised }, query: { queries += 1; return 0 }, completion: { _ in preconditionFailure("Cancelled discovery opened a late service") })
        discovery.cancel(); advertised = 3
        try await Task.sleep(for: .milliseconds(20))
        check(channels == [2, 2], "Stop suppresses late discovery metadata")
        var discoveryFailure: Int?
        advertised = nil
        discovery.start(readChannel: { advertised }, query: { -7 }, completion: { result in
            if case .failure(let error) = result { discoveryFailure = error.code }
        })
        check(discoveryFailure == -7, "Immediate SDP request failure is reported without waiting or opening")
        discovery.start(readChannel: { nil }, query: { discovery.cancel(); return 0 }, completion: { _ in preconditionFailure("Cancelled query callback cannot reopen") })
        advertised = 5
        try await Task.sleep(for: .milliseconds(15))
        check(channels == [2, 2], "Cancellation while issuing discovery cannot restart observation")
        advertised = 0
        discovery.start(readChannel: { advertised }, query: { 0 }, completion: { _ in preconditionFailure("Channel zero cannot open") })
        try await Task.sleep(for: .milliseconds(15)); discovery.cancel()
        check(channels == [2, 2], "Missing/invalid channel metadata is never guessed")
        for _ in 0..<12 {
            advertised = nil
            discovery.start(readChannel: { advertised }, query: { 0 }, completion: { _ in preconditionFailure("Stopped attempt revived") })
            discovery.cancel()
        }
        advertised = 4
        discovery.start(readChannel: { advertised }, query: { 0 }, completion: { result in
            if case .success(let channel) = result { channels.append(channel) }
        })
        check(channels == [2, 2, 4], "Repeated missing-callback cancellations cannot exhaust future discovery attempts")
        let suite = "DirectKenwood.\(UUID())"
        let prefs = UserDefaults(suiteName: suite)!
        // Each run owns its own in-memory test preference domain.
        defer { prefs.removePersistentDomain(forName: suite) }
        let peer = KenwoodBluetoothPeer(name: "TH-D74A", address: "AA-BB-CC-DD-EE-FF")!
        check(peer.address == [0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF], "Use real paired radio address as recovery identity")
        check(peer.id == KenwoodBluetoothPeer(name: "TH-D74A", address: "aa:bb:cc:dd:ee:ff")?.id, "Discovery identity is stable across address formatting")
        check(KenwoodBluetoothPeer(name: "Headset", address: "AA:BB:CC:DD:EE:FF") == nil, "Do not offer unrelated paired devices")
        check(KenwoodBluetoothPeer(name: "TH-D74", address: "00:00:00:00:00:00") == nil, "Reject empty radio identity")
        check(KenwoodBluetoothPeer(name: "TH-D74", address: "not-an-address") == nil, "Reject malformed radio identity")

        let driver = FakeRFCOMMDriver()
        let transport = KenwoodBluetoothTransport(driver: driver, connectionTimeout: .milliseconds(100), writeTimeout: .milliseconds(100))
        var now = Date()
        let link = BBLinkAPRSSession(transport: transport, preferences: prefs, startTimers: false,
            setupSettle: .zero, setupTimeout: .milliseconds(100), now: { now })
        check(!link.status.contains("B.B. Link") && link.adapterName == "Kenwood Bluetooth", "Initial native guidance names the Mac connection rather than the phone adapter")
        link.callsign = "N0CALL-1"
        link.scan()
        check(link.devices.count == 1 && driver.opens == 0 && driver.writes.isEmpty && !link.scanning, "Refresh lists paired radios without opening or writing to one")
        driver.listFailure = true; link.scan()
        check(link.devices.isEmpty && !link.scanning && driver.opens == 0, "A failed refresh clears stale radio choices without opening a connection")
        driver.listFailure = false; link.scan()
        let device = link.devices[0]
        link.connect(device, allowTransmit: true)
        check(link.adapterConnected && link.radioConnected && !link.checkingRadio && driver.opens == 1, "Real RFCOMM open establishes the native radio endpoint")
        check(!link.usesAdapterStatus && driver.writes.isEmpty, "Direct connect sends neither CAT nor adapter hardware frames")
        check(link.beaconBlocker?.contains("Read Packet Settings") == true, "Require verified settings before first direct beacon")
        now += 120; link.checkRadio()
        check(link.running && driver.writes.isEmpty, "Native connection does not use B.B. Link's six-second heartbeat or polling")
        let heard = try APRSOutboundPacket.beacon(from: "N0RX-7", path: "", latitude: 39.7, longitude: -105, symbol: "[", comment: "Native QA")
        let frame = KISSFrame.data(heard.ax25)
        for byte in frame { driver.onEvent?(.bytes([byte])) }
        check(link.packetCount == 1 && link.history.stations.count == 1, "Fragmented native RFCOMM packets use the common KISS decoder/history")
        driver.radio.sources[1] = 1
        await link.packetSetup.read()
        check(link.packetSettings?.radioAddress == driver.peer.address && !link.checkingRadio && driver.radio.mode == 2,
              "Native read binds real identity and resumes KISS without bridge telemetry")
        let preset = PacketRadioPreset(name: "Native APRS", band: 1, frequency: 144_390_000, bitsPerSecond: 1200)
        await link.packetSetup.review(preset)
        check(link.packetSetup.preview?.changes.contains { $0.contains("→ VFO") } == true, "Native setup reviews memory-to-VFO explicitly")
        await link.packetSetup.applyReviewed()
        check(driver.radio.sources[1] == 0 && link.packetSettings?.selected.frequency == preset.frequency && driver.radio.dataPackets == 0,
              "Native Apply verifies VFO and tuning with no RF packet")
        check(!link.transmitEnabled && !link.packetSetup.needsManualRecovery, "Setup retains receive-only gating")
        link.setBeaconAccess(true)
        link.review(latitude: 39.7, longitude: -105, symbol: "[", comment: "One native beacon")
        check(link.preview != nil && driver.radio.dataPackets == 0, "Native beacon review never sends")
        driver.holdWrite = true
        link.transmit()
        check(link.sending && driver.radio.dataPackets == 1, "Explicit confirmation submits exactly one simulated native beacon")
        driver.deferClose = true
        link.stop()
        check(link.stopping && !link.running && link.preview == nil, "Stop invalidates sends/reviews and waits for native close")
        let opens = driver.opens
        link.connect(device, allowTransmit: false)
        driver.onEvent?(.opened)
        check(driver.opens == opens && !link.radioConnected, "Late open/early reconnect cannot revive a closing session")
        driver.finishClose()
        link.connect(device, allowTransmit: false)
        driver.finishWrites(); driver.holdWrite = false
        check(link.running && !link.sending && !link.transmitEnabled && link.packetSettings == nil && driver.radio.dataPackets == 1,
              "A late write completion does not affect a new receive-only connection or replay RF")
        driver.deferClose = false
        driver.onEvent?(.closed("Simulated radio loss"))
        check(!link.running && !link.radioConnected && !link.stopping, "Actual native close stops the packet session")

        let slow = FakeRFCOMMDriver(); slow.autoOpen = false
        var diagnostics: [String] = []
        let pendingTransport = KenwoodBluetoothTransport(driver: slow, connectionTimeout: .milliseconds(30), diagnostic: { diagnostics.append($0) })
        let pending = BBLinkAPRSSession(transport: pendingTransport, preferences: prefs, startTimers: false)
        pending.scan(); pending.connect(pending.devices[0], allowTransmit: false)
        await wait { !pending.running }
        slow.onEvent?(.opened)
        check(!pending.radioConnected && slow.closes == 1 && slow.writes.isEmpty, "Connection timeout closes native resources and ignores a late open")
        check(diagnostics.contains { $0.contains("timed out during serial-channel opening") }
            && pending.status.contains("serial-channel opening"), "Timeout identifies the failed native connection stage in UI and support diagnostics")
        check(diagnostics.allSatisfy { !$0.contains(slow.peer.name) && !$0.contains("01:02:03:04:05:06") },
              "Connection diagnostics omit paired-device names and addresses")

        let stuck = FakeRFCOMMDriver()
        let stuckTransport = KenwoodBluetoothTransport(driver: stuck, writeTimeout: .milliseconds(30))
        let stuckLink = BBLinkAPRSSession(transport: stuckTransport, preferences: prefs, startTimers: false, setupSettle: .zero)
        stuckLink.callsign = "N0CALL-1"; stuckLink.scan(); stuckLink.connect(stuckLink.devices[0], allowTransmit: false)
        await stuckLink.packetSetup.read(); stuckLink.setBeaconAccess(true)
        stuckLink.review(latitude: 39.7, longitude: -105, symbol: "[", comment: "Timeout QA")
        stuck.holdWrite = true; stuckLink.transmit()
        await wait { !stuckLink.running }
        stuck.finishWrites()
        check(stuck.radio.dataPackets == 1 && !stuckLink.transmitEnabled && !stuckLink.sending, "Native write timeout disconnects without retrying a possibly submitted beacon")
        check(driver.writes.allSatisfy { $0 != BBLinkProtocol.query(BBLinkProtocol.pairedRadio) }, "No B.B. Link commands anywhere in direct receive/setup/send lifecycle")
        print("PASS: \(checks) direct Kenwood Bluetooth assertions; paired identity, RFCOMM lifecycle/deadlines, no adapter commands, KISS packets, reviewed setup/beacons and stale callbacks. No physical Bluetooth/RF.")
    }
}
