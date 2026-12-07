import Foundation

@MainActor private final class KenwoodPosition: APRSDevicePositionTracking {
    var update: (@MainActor (Result<APRSPositionFix,Error>) -> Void)?
    func start(_ update: @escaping @MainActor (Result<APRSPositionFix,Error>) -> Void) { self.update = update }
    func stop() { update = nil }
}

@main @MainActor struct KenwoodPacketChecks {
    static func wait(_ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<800 { if condition() { return }; try await Task.sleep(for: .milliseconds(5)) }
        preconditionFailure("Packet check timed out")
    }
    static func input(_ radio: TestKenwoodTransport, id: String = UUID().uuidString, retries: Int = 0) -> APRSSerialInput {
        let port = SerialPacketPort(id: id, name: "TH-D74 QA", path: "/dev/qa", isKenwood: true)
        let value = APRSSerialInput(discover: { [port] }, connect: { _, _, writable in
            precondition(writable, "PC verification must use the owning control transport")
            return radio
        }, verify: { connection, source in
            try await (connection as! TestKenwoodTransport).session().verifyPacketInput(mode: source == .kiss ? .kiss : .aprs)
        }, retryDelay: .milliseconds(10), maximumReconnects: retries)
        value.refreshPorts(); return value
    }
    static func main() async throws {
        try await matrix()
        try await failures()
        try await reconnect()
        try await phoneApprovals()
        try await groupedPhoneControl()
        try await windowPhoneControl()
        print("PASS: Band A/B APRS/KISS verification, packet context, ownership, reconnect, cancellation and reviewed beacons")
        if CommandLine.arguments.contains("--live-band-a-receive") { try await liveReceive() }
    }
    static func groupedPhoneControl() async throws {
        let radio = TestKenwoodTransport(); radio.mode = 2; radio.band = 0
        let serial = input(radio)
        let suite = "GroupedKenwoodPhone-\(UUID())", prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set("N0TEST-7", forKey: "aprsStationCallsign")
        prefs.set("", forKey: "aprsTransmitPath")
        MacAPRSSelection.openKenwood(preferred: .kiss, activeUSB: nil, usbIsKenwood: false,
            bluetoothActive: false, preferences: prefs, preferredUSBPort: serial.ports[0].id)
        let bridge = KenwoodRemoteAPRS(serial: serial, inbox: APRSMessageInbox(historyURL: nil), preferences: prefs)
        precondition(bridge.snapshot().service?.canStart == true && prefs.string(forKey: "aprsInputSource") == "kiss",
            "Grouped USB/KISS selection must retain iPhone Start eligibility")
        _ = try bridge.setRemoteRunning(true, allowTransmit: false)
        try await wait { serial.isConnected }
        let identity = serial.transmissionIdentity, commands = radio.commands.count
        precondition(bridge.snapshot().valid && bridge.snapshot().service?.canStop == true && !serial.canTransmit,
            "Phone Start remains receive-only after Mac grouping")
        _ = try bridge.setRemoteRunning(true, allowTransmit: true)
        precondition(!serial.canTransmit && serial.transmissionIdentity == identity && radio.commands.count == commands,
            "Repeated phone Start cannot replace the connection or upgrade transmit permission")
        MacAPRSSelection.openKenwood(preferred: .kenwoodBluetooth, activeUSB: .kiss, usbIsKenwood: true,
            bluetoothActive: false, preferences: prefs)
        precondition(prefs.string(forKey: "aprsInputSource") == "kiss" && serial.transmissionIdentity == identity,
            "A Mac Bluetooth shortcut follows the phone-owned USB session")
        _ = try bridge.setRemoteRunning(false, allowTransmit: false)
        try await wait { !serial.isRunning && radio.closed }
        precondition(!serial.canTransmit && radio.packetWrites.isEmpty, "Phone Stop closes the same engine without RF")
        print("PASS: grouped Kenwood USB selection preserves iPhone Start/Stop, receive-only defaults, ownership and no repeated-Start permission upgrade")
    }

    static func windowPhoneControl() async throws {
        // Exercise the production service's preference boundary, rather than
        // repeating the window's selection helpers in a test.
        for (name, dedicatedInput, dedicatedPort, legacyInput, allowed) in [
            ("new-keys", "kiss", "selected", "kenwoodBluetooth", true),
            ("legacy-only", "", "", "kiss", true),
            ("new-output-mode", "kenwood", "selected", "kiss", false),
            ("missing-new-port", "kiss", "missing", "kiss", false)
        ] {
            let radio = TestKenwoodTransport(); radio.mode = 2; radio.band = 0
            let serial = input(radio)
            let portID = serial.ports[0].id
            let suite = "WindowKenwoodPhone-\(name)-\(UUID())", prefs = UserDefaults(suiteName: suite)!
            defer { prefs.removePersistentDomain(forName: suite) }
            prefs.set(legacyInput, forKey: "aprsInputSource")
            prefs.set(name == "new-keys" ? "stale-legacy-radio" : portID, forKey: "aprsSerialPortID")
            prefs.set(APRSInputSource.sdr.rawValue, forKey: "aprsLocalWindowInput")
            prefs.set("saved-generic-tnc", forKey: "aprsOtherKISSSerialPortID")
            prefs.set("N0TEST-7", forKey: "aprsStationCallsign")
            prefs.set("", forKey: "aprsTransmitPath")
            if !dedicatedInput.isEmpty { prefs.set(dedicatedInput, forKey: "aprsKenwoodWindowInput") }
            if !dedicatedPort.isEmpty { prefs.set(dedicatedPort == "selected" ? portID : "missing-new-radio", forKey: "aprsKenwoodSerialPortID") }
            let bridge = KenwoodRemoteAPRS(serial: serial, inbox: APRSMessageInbox(historyURL: nil), preferences: prefs)
            precondition(bridge.snapshot().service?.canStart == allowed,
                "Phone Start must prefer dedicated Kenwood mode/port while retaining legacy-only fallback: \(name)")
            if allowed {
                _ = try bridge.setRemoteRunning(true, allowTransmit: false)
                try await wait { serial.isConnected }
                precondition(serial.isKenwoodSession && serial.activePortID == portID && !serial.canTransmit,
                    "Phone Start must connect the intended window's radio without transmit access: \(name)")
                precondition(prefs.string(forKey: "aprsKenwoodWindowInput") == "kiss"
                    && prefs.string(forKey: "aprsKenwoodSerialPortID") == portID
                    && prefs.string(forKey: "aprsInputSource") == "kiss"
                    && prefs.string(forKey: "aprsSerialPortID") == portID,
                    "Remote Start must synchronize the Kenwood window and legacy peers: \(name)")
                _ = try bridge.setRemoteRunning(false, allowTransmit: false)
                await serial.stopAndWait()
            } else {
                do {
                    _ = try bridge.setRemoteRunning(true, allowTransmit: false)
                    preconditionFailure("Ineligible dedicated Kenwood setup started via legacy preference fallback: \(name)")
                } catch {}
                precondition(!serial.isRunning && radio.commands.isEmpty,
                    "An invalid dedicated Kenwood mode/port must not open or probe a legacy radio: \(name)")
            }
            precondition(prefs.string(forKey: "aprsLocalWindowInput") == APRSInputSource.sdr.rawValue
                && prefs.string(forKey: "aprsOtherKISSSerialPortID") == "saved-generic-tnc"
                && radio.packetWrites.isEmpty,
                "Kenwood phone controls preserve the local window and never submit RF in receive-only checks: \(name)")
        }
        print("PASS: independent Kenwood window preferences override stale legacy selections; legacy-only peers work, invalid new setup cannot fall back to another radio, and local window preferences remain unchanged")
    }

    static func liveReceive() async throws {
        guard let port = SerialPacketPort.discover().first(where: \.supportsKenwoodSetup) else { throw SerialPacketError.unavailable }
        func session() throws -> KenwoodControlSession {
            KenwoodControlSession(transport: try SerialPacketConnection(port: port, baud: 9600, allowWrites: true))
        }
        let original = try await session().run()
        if let problem = original.configurationProblem { throw KenwoodControlError.message(problem) }
        let database = try RadioConfigurationStore(url: URL(fileURLWithPath: ".build/priority3-hardware-configurations.sqlite"))
        let baseline = RadioConfiguration(name: "Before Priority 3 receive-only Band A check", radioID: port.id, settings: original)
        try database.save(baseline)
        try baseline.encoded().write(to: URL(fileURLWithPath: ".build/priority3-hardware-baseline.json"), options: .atomic)
        let recovery: @Sendable (KenwoodSettings) throws -> Void = { value in
            try database.save(RadioConfiguration(name: "Recovery during Priority 3 check", radioID: port.id, settings: value, recovery: true))
        }
        var target = original.draft()
        target.mode = .kiss; target.band = .a; target.speed = .baud1200
        target.frequencyMHz = "144.390000"; target.squelch = original.bands[.a]?.squelch
        target.allowVFOTransition = true
        for change in try target.changes(from: original) { print("LIVE PREVIEW: \(change)") }
        let serial = APRSSerialInput(discover: { [port] })
        var failure: (any Error)?
        do {
            let configured = try await session().run(apply: target, expected: original, beforeApply: recovery)
            guard configured.bands[.b] == original.bands[.b] else { throw KenwoodControlError.message("Band B changed during Band A setup.") }
            guard configured.dualBand == original.dualBand,
                  configured.controlBand == (original.dualBand == 1 ? 0 : original.controlBand) else {
                throw KenwoodControlError.message("The active band/display did not match the setup preview.")
            }
            serial.refreshPorts()
            serial.start(portID: port.id, source: .kiss, baud: 9600, allowTransmit: false) { _ in }
            for _ in 0..<4000 {
                if serial.isConnected || !serial.isRunning { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            guard serial.isConnected, serial.packetConnection?.band == .a,
                  serial.packetConnection?.frequency == 144_390_000, !serial.canTransmit else {
                throw KenwoodControlError.message("Live receive verification failed: \(serial.status)")
            }
            print("LIVE: \(serial.packetConnection!.summary); receive-only; observing for 8 seconds")
            try await Task.sleep(for: .seconds(8))
            guard serial.isConnected, !serial.canTransmit else { throw KenwoodControlError.message("Receive connection ended: \(serial.status)") }
            print("LIVE: received \(serial.packetCount) packets; no packet TX enabled")
        } catch { failure = error }
        await serial.stopAndWait()
        // Always restore the complete captured baseline, including Call/memory and hidden VFO selection.
        let current = try await session().run()
        _ = try await session().restoreConfiguration(original, expected: current, beforeWrite: recovery)
        let final = try await session().run()
        guard final == original else { throw KenwoodControlError.message("Final hardware settings differ from the saved baseline.") }
        try database.recordResult(baseline.id, message: "Full baseline restored and independently reread after receive-only check")
        print("LIVE PASS: both bands, Call/memory/VFO selections, power and original TNC routing restored and independently reread; no packet or PTT sent")
        if let failure { throw failure }
    }
    static func matrix() async throws {
        for band in KenwoodBand.allCases {
            for source in [APRSInputSource.kiss, .kenwood] {
                let radio = TestKenwoodTransport(); radio.mode = source == .kiss ? 2 : 1
                radio.band = band.rawValue; radio.frequencies[band.rawValue] = 144_390_000
                radio.allowPacketWrites = true
                let before = radio.frequencies, powers = radio.powers, memories = radio.memories
                let serial = input(radio)
                serial.start(portID: serial.ports[0].id, source: source, baud: 9600, allowTransmit: true) { _ in }
                precondition(!serial.canTransmit && serial.packetConnection == nil)
                try await wait { serial.isConnected }
                precondition(serial.packetConnection?.band == band && serial.packetConnection?.frequency == 144_390_000)
                precondition(!radio.closed, "Verification closed the transport before packet reception")
                precondition(radio.packetWrites.isEmpty, "Start sent a packet")
                precondition(radio.frequencies == before && radio.powers == powers && radio.memories == memories)
                precondition(!radio.commands.contains { $0.hasPrefix("FQ 0,") || $0.hasPrefix("FQ 1,") || $0.hasPrefix("PC 0,") || $0.hasPrefix("PC 1,") })
                let verified = serial.packetConnection
                serial.rememberFrequency(APRSRadioFrequency(hertz: 145_000_000, bandLabel: "Other band", readAt: Date()), for: serial.ports[0].id)
                precondition(serial.packetConnection == verified, "A historical read-back changed the fixed packet context")
                let reads = radio.commands.count
                let position = APRSPacket(tnc2: "N1TEST>APRS:!3400.00N/08400.00W>Packet test")!
                let outbound = try APRSOutboundPacket.beacon(from: "N0TEST", path: "", latitude: 34, longitude: -84, symbol: "-", comment: "Simulated")
                if source == .kiss {
                    radio.enqueuePacket(KISSFrame.data(outbound.ax25))
                    try await wait { serial.packetCount == 1 }
                    try await serial.sendAX25(outbound.ax25)
                    precondition(radio.packetWrites == [KISSFrame.data(outbound.ax25)] && radio.band == band.rawValue)
                    if band == .a {
                        let transmitter = APRSBeaconTransmitter(), location = KenwoodPosition()
                        transmitter.navigation.deviceProvider = location
                        transmitter.navigation.select(.device); transmitter.navigation.startTracking()
                        let fix = try APRSPositionFix(source:.device,provider:"synthetic-mac",latitude:35,longitude:-84,
                            timestamp:.now,receivedAt:.now,accuracy:5,speed:20,course:90)
                        location.update?(.success(fix))
                        let template = APRSBeaconTemplate(callsign:"N0TEST",path:"",symbol:">",comment:"Moving USB",messaging:true)
                        transmitter.reviewMovement(template:template,connection:{ serial.canTransmit ? serial.transmissionIdentity.uuidString : nil },send:serial.packetSender()!,positionSend:serial.positionBeaconSender())
                        precondition(transmitter.navigation.preview != nil && radio.packetWrites.count == 1, "Review cannot send")
                        transmitter.navigation.arm(transmitter.navigation.preview!.id,confirmed:true)
                        try await wait { radio.packetWrites.count == 2 }
                        let expectedMovement = try template.packet(at:fix)
                        precondition(radio.packetWrites.last == KISSFrame.data(expectedMovement.ax25), "Movement uses the proven Kenwood USB sender")
                        transmitter.stop()
                        precondition(!transmitter.navigation.armed && !transmitter.navigation.tracking, "USB beacon Stop cancels movement and location")
                    }
                } else {
                    radio.enqueuePacket(Array("\(position.source)>\(position.destination):\(position.body)\r".utf8))
                    try await wait { serial.packetCount == 1 }
                    precondition(!serial.canTransmit)
                    do { try await serial.sendAX25(outbound.ax25); preconditionFailure("APRS output transmitted") } catch {}
                }
                precondition(radio.commands.count == reads, "Packet reception polled PC settings")
                await serial.stopAndWait()
                precondition(!serial.isRunning && serial.packetConnection == nil && radio.closed)
                precondition(KenwoodUseMonitor.shared.use(for: serial.ports[0].id) == nil)
            }
        }
        print("PASS: A/B × APRS/KISS reception, simulated KISS TX, no retune/power writes, one retained transport and no PC polling")
    }
    static func failures() async throws {
        for wrongMode in [true, false] {
            let radio = TestKenwoodTransport(); radio.mode = wrongMode ? 0 : 2; radio.band = 0
            if !wrongMode { radio.modulations[0] = 4 }
            let serial = input(radio)
            serial.start(portID: serial.ports[0].id, source: .kiss, baud: 9600, allowTransmit: true) { _ in }
            try await wait { !serial.isRunning }
            precondition(!serial.canTransmit && serial.packetConnection == nil && radio.closed)
            precondition(radio.mode == (wrongMode ? 0 : 2) && radio.band == 0 && radio.packetWrites.isEmpty)
        }
        let radio = TestKenwoodTransport(); radio.mode = 2; radio.band = 0; radio.stall = ["FV"]
        let serial = input(radio)
        serial.start(portID: serial.ports[0].id, source: .kiss, baud: 9600) { _ in }
        try await wait { radio.lock.withLock { radio.commands.contains("FV") } }
        await serial.stopAndWait()
        precondition(radio.mode == 2 && radio.band == 0 && radio.closed && !serial.canTransmit)
        print("PASS: wrong TNC/mode rejection, original Band A KISS restoration on verification failure/cancellation and port release")
    }
    static func reconnect() async throws {
        let first = TestKenwoodTransport(), second = TestKenwoodTransport()
        first.mode = 2; first.band = 0; second.mode = 2; second.band = 1
        first.frequencies[0] = 144_390_000; second.frequencies[1] = 144_390_000
        let port = SerialPacketPort(id: "reconnect-qa", name: "TH-D74 QA", path: "/dev/qa", isKenwood: true)
        let sequence = PacketConnectionSequence([first, second])
        let serial = APRSSerialInput(discover: { [port] }, connect: { _, _, _ in sequence.next() }, verify: { connection, source in
            try await (connection as! TestKenwoodTransport).session().verifyPacketInput(mode: source == .kiss ? .kiss : .aprs)
        }, retryDelay: .milliseconds(10), maximumReconnects: 1)
        serial.refreshPorts(); serial.start(portID: port.id, source: .kiss, baud: 9600, allowTransmit: true) { _ in }
        try await wait { serial.isConnected }
        let oldSender = serial.packetSender()!
        first.lock.withLock { first.failReads = true }
        try await wait { !serial.isRunning }
        precondition(serial.packetConnection == nil && serial.status.contains("settings changed"))
        let packet = try APRSOutboundPacket.beacon(from: "N0TEST", path: "", latitude: 34, longitude: -84, symbol: "-", comment: "")
        do { try await oldSender(packet.ax25); preconditionFailure("Old connection sender was reused") } catch {}
        precondition(first.packetWrites.isEmpty && second.packetWrites.isEmpty && second.closed)
        print("PASS: changed-band reconnect rejected, explicit restart required and old senders invalidated")
    }
    static func phoneApprovals() async throws {
        let radio = TestKenwoodTransport(); radio.mode = 2; radio.band = 0; radio.allowPacketWrites = true
        let serial = input(radio)
        let suite = "PacketBand-\(UUID())"
        let prefs = UserDefaults(suiteName: suite)!
        defer { prefs.removePersistentDomain(forName: suite) }
        prefs.set("N0TEST", forKey: "aprsStationCallsign"); prefs.set("", forKey: "aprsTransmitPath")
        let bridge = KenwoodRemoteAPRS(serial: serial, inbox: APRSMessageInbox(historyURL: nil), preferences: prefs)
        bridge.start(portID: serial.ports[0].id, source: .kiss, baud: 9600, allowTransmit: true, acknowledge: true)
        try await wait { serial.isConnected }
        precondition(bridge.snapshot().packetConnection?.band == 0 && bridge.snapshot().valid)
        let incoming = try APRSOutboundPacket.message(from: "N1TEST", to: "N0TEST", path: "", text: "Band A test", identifier: "1")
        radio.enqueuePacket(KISSFrame.data(incoming.ax25))
        try await wait { !radio.lock.withLock { radio.packetWrites.isEmpty } }
        precondition(bridge.inbox.records.contains { $0.text == "Band A test" })
        let draft = RemoteBeaconDraft(id: UUID(), latitude: 34, longitude: -84, symbol: "[", comment: "Simulated", positionDescription: "Test")
        let owner = UUID(), preview = try bridge.prepare(draft, owner: owner)
        precondition(preview.packetConnection?.band == 0 && preview.packetConnection?.id == bridge.snapshot().packetConnection?.id)
        let writes = radio.packetWrites.count
        _ = await bridge.send(token: preview.token, owner: owner)
        precondition(radio.packetWrites.count == writes + 1)
        let pending = try bridge.prepare(draft, owner: owner)
        bridge.setPaused(true)
        _ = await bridge.send(token: pending.token, owner: owner)
        precondition(radio.packetWrites.count == writes + 1, "A setup-invalidated approval transmitted")
        bridge.stop(); await serial.stopAndWait()
        print("PASS: Band A phone metadata, message/ACK path, exact reviewed beacon and setup invalidation")
    }
}

private final class PacketConnectionSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var radios: [TestKenwoodTransport]
    init(_ radios: [TestKenwoodTransport]) { self.radios = radios }
    func next() -> TestKenwoodTransport { lock.withLock { precondition(!radios.isEmpty); return radios.removeFirst() } }
}
