import Darwin
import Foundation

private let textPacket = "N0WX>APRS,WIDE1-1*:!4903.50N/07201.75W_220/004g005t068h45"

private func ax25() -> [UInt8] {
    func address(_ call: String, flags: UInt8) -> [UInt8] {
        call.padding(toLength: 6, withPad: " ", startingAt: 0).utf8.map { $0 << 1 } + [flags]
    }
    return address("APRS", flags: 0xE0) + address("N0WX", flags: 0x60) + address("WIDE1", flags: 0xE3)
        + [0x03, 0xF0] + Array("!4903.50N/07201.75W_220/004g005t068h45".utf8)
}

private func kiss(_ payload: [UInt8], command: UInt8 = 0) -> [UInt8] {
    [0xC0] + ([command] + payload).flatMap { byte -> [UInt8] in
        switch byte {
        case 0xC0: [0xDB, 0xDC]
        case 0xDB: [0xDB, 0xDD]
        default: [byte]
        }
    } + [0xC0]
}

private func checkFraming() {
    let date = Date(timeIntervalSince1970: 1_000)
    for source in [APRSInputSource.kenwood, .kiss] {
        let bytes = source == .kiss ? kiss(ax25()) : Array((textPacket + "\r\n").utf8)
        for split in 0...bytes.count {
            var input = APRSPacketInput(source: source)
            let packets = input.append(Array(bytes.prefix(split)), at: date)
                + input.append(Array(bytes.dropFirst(split)), at: date)
            precondition(packets.count == 1, "Packet lost/duplicated at split \(split) for \(source)")
            let packet = packets[0]
            precondition(packet.source == "N0WX" && packet.path == ["WIDE1-1*"])
            precondition(packet.position != nil && packet.weather?.temperatureF == 68 && packet.time == date)
        }
        var input = APRSPacketInput(source: source)
        var packets: [APRSPacket] = []
        for byte in bytes + bytes { packets += input.append([byte], at: date) }
        precondition(packets.count == 2)
    }
    var input = APRSPacketInput(source: .kiss)
    let escaped = ax25() + [0xC0, 0xDB]
    precondition(input.append(kiss(escaped, command: 0x30), at: date).count == 1, "KISS port/escaping failed")
    precondition(input.append(kiss(ax25(), command: 1), at: date).isEmpty, "KISS control frame treated as data")
    let damaged: [[UInt8]] = [
        [0xC0, 0, 0xDB, 1, 0xC0],
        [0xC0, 0, 0xDB, 0xC0],
        [0xC0, 0] + Array(repeating: 1, count: 10_000) + [0xC0],
        [0xC0, 0, 1, 2, 3, 0xC0]
    ]
    for bytes in damaged {
        precondition(input.append(bytes, at: date).isEmpty)
        precondition(input.append(kiss(ax25()), at: date).count == 1, "KISS framing failed to recover")
    }
    var raw = APRSPacketInput(source: .kenwood)
    precondition(raw.append(Array((String(repeating: "x", count: 10_000) + "\r" + textPacket + "\n").utf8), at: date).count == 1)
    precondition(raw.append(Array("not a packet\r\n$GPRMC,ignored\r\n".utf8), at: date).isEmpty)
    print("PASS: Kenwood/KISS split framing, AX.25 parsing, escaping, ports, control-frame rejection, bounded buffers and resynchronization")
}

private final class PseudoTerminal {
    var master: Int32 = -1
    let port: SerialPacketPort

    init() throws {
        var slave: Int32 = -1
        var name = [CChar](repeating: 0, count: 256)
        guard openpty(&master, &slave, &name, nil, nil) == 0 else { throw POSIXError(.EIO) }
        Darwin.close(slave)
        _ = fcntl(master, F_SETFL, O_NONBLOCK)
        let path = String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        port = SerialPacketPort(id: "test-pty", name: "Test TNC", path: path, isKenwood: false)
    }

    func send(_ bytes: [UInt8]) {
        precondition(bytes.withUnsafeBytes { Darwin.write(master, $0.baseAddress, $0.count) } == bytes.count)
    }

    deinit { if master >= 0 { Darwin.close(master) } }
}

private func checkTransport() throws {
    let terminal = try PseudoTerminal()
    let connection = try SerialPacketConnection(port: terminal.port, baud: 9_600)
    defer { connection.close() }
    let quiet = try connection.read()
    precondition(quiet == nil, "Quiet serial port should remain connected")
    terminal.send(kiss(ax25()))
    let received = try connection.read()
    precondition(received == kiss(ax25()), "Native transport changed packet bytes")
    var state = pollfd(fd: terminal.master, events: Int16(POLLIN), revents: 0)
    precondition(poll(&state, 1, 100) == 0, "Receive-only input echoed or wrote to the radio")
    do { try connection.write([1]); preconditionFailure("Read-only port allowed writing") } catch {}
    connection.close()
    // Releasing one input must allow the next session to open the serial device.
    let reopened = try SerialPacketConnection(port: terminal.port, baud: 9_600, allowWrites: true)
    defer { reopened.close() }
    terminal.send([0xC0])
    let afterReopen = try reopened.read()
    precondition(afterReopen == [0xC0])
    let output = KISSFrame.data(ax25())
    try reopened.write(output)
    var buffer = [UInt8](repeating: 0, count: 1_024)
    let count = Darwin.read(terminal.master, &buffer, buffer.count)
    precondition(count == output.count && Array(buffer.prefix(count)) == output)
    Darwin.close(terminal.master)
    terminal.master = -1
    do { _ = try reopened.read(); preconditionFailure("Unplug did not fail") }
    catch { precondition(error is SerialPacketError) }
    print("PASS: native serial RX/TX bytes, quiet reception, read-only/echo protection, port release/reopen and unplug detection")
}

private final class ScriptedConnection: SerialPacketTransport, @unchecked Sendable {
    let lock = NSLock()
    var bytes: [[UInt8]] = []
    var fail = false
    var failWrite = false
    var writes: [[UInt8]] = []
    var readDelay: TimeInterval = 0.005
    var enteredRead = false
    var closed = false
    func read() throws -> [UInt8]? {
        let delay = lock.withLock { enteredRead = true; return readDelay }
        Thread.sleep(forTimeInterval: delay)
        return try lock.withLock {
            if fail { throw SerialPacketError.system(operation: "read", code: ENXIO) }
            return bytes.isEmpty ? nil : bytes.removeFirst()
        }
    }
    func close() { lock.withLock { closed = true } }
    func write(_ bytes: [UInt8]) throws {
        try lock.withLock {
            if failWrite { throw SerialPacketError.system(operation: "write", code: EIO) }
            writes.append(bytes)
        }
    }
}

private final class Environment: @unchecked Sendable {
    let lock = NSLock()
    var ports = [SerialPacketPort(id: "kenwood", name: "TH-D74", path: "/dev/test-one", isKenwood: true)]
    var connections: [ScriptedConnection] = []
    var openedPaths: [String] = []
    func discover() -> [SerialPacketPort] { lock.withLock { ports } }
    func open(_ port: SerialPacketPort, baud: Int) throws -> any SerialPacketTransport {
        try lock.withLock {
            openedPaths.append(port.path)
            guard !connections.isEmpty else { throw SerialPacketError.unavailable }
            return connections.removeFirst()
        }
    }
}

@main struct APRSInputChecks {
    @MainActor static func main() async throws {
        checkFraming()
        checkObjectRemoval()
        try checkMessageFormats()
        try checkTransport()
        try await checkLifecycle()
        try await checkTransmitLifecycle()
        try await checkAutomaticBeacons()
        try await checkAutomaticBeaconDisconnect()
        try await checkInbox()
        if CommandLine.arguments.contains("--live") { try await checkLive() }
    }

    static func checkObjectRemoval() {
        func object(_ source: String, alive: Bool) -> APRSPacket {
            APRSPacket(tnc2: "\(source)>APRS:;TESTOBJ  \(alive ? "*" : "_")191200z3400.00N/08400.00WrTest")!
        }
        var history = APRSStationHistory()
        let first = object("N0ONE", alive: true), second = object("N0TWO", alive: true)
        let station = APRSPacket(tnc2: "N0ONE>APRS:!3300.00N/08400.00W>Station")!
        history.receive(first); history.receive(second); history.receive(station)
        let removed = object("N0ONE", alive: false)
        precondition(removed.isObjectRemoval && removed.object == first.object && removed.station == first.station)
        history.receive(removed)
        precondition(history.stations[first.station] == nil && history.stations[second.station] != nil)
        precondition(history.stations[station.station]?.position == station.position)
        precondition(history.recent.first?.isObjectRemoval == true && history.recent.count == 4)
        history.receive(removed)
        precondition(history.stations.count == 2, "An unknown deletion must not create a station")
        history.receive(first)
        precondition(history.stations[first.station]?.position == first.position, "An object can be announced again")
        print("PASS: APRS object removal, source isolation, preserved station position, raw deletion history and reappearance")
    }

    @MainActor static func until(file: StaticString = #fileID, line: UInt = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        preconditionFailure("Timed out waiting for serial input state", file: file, line: line)
    }

    @MainActor static func checkLifecycle() async throws {
        let environment = Environment()
        let first = ScriptedConnection(), second = ScriptedConnection()
        environment.connections = [first, second]
        let input = APRSSerialInput(discover: { environment.discover() }, connect: { port, baud, _ in try environment.open(port, baud: baud) },
                                    verify: { _, source in TestKenwoodTransport.packetSettings(mode: source == .kiss ? .kiss : .aprs) },
                                    retryDelay: .milliseconds(20), maximumReconnects: 2)
        input.refreshPorts()
        var received: [APRSPacket] = []
        let frequencyRead = APRSRadioFrequency(hertz: 144_390_000, bandLabel: "Band B", readAt: Date(timeIntervalSince1970: 1_700_000_000))
        input.rememberFrequency(frequencyRead, for: "another-radio")
        input.start(portID: "kenwood", source: .kiss, baud: 9_600) { received.append($0) }
        precondition(input.activity?.lastReadFrequency == nil, "A different radio's frequency leaked into the active banner")
        input.rememberFrequency(frequencyRead, for: "kenwood")
        precondition(input.activity?.lastReadFrequency == frequencyRead)
        precondition(input.activity?.receiverName == "TH-D74" && input.activity?.source == .kiss)
        precondition(input.activity?.isConnected == false && input.activity?.packetCount == 0)
        try await until { input.isConnected }
        try await Task.sleep(for: .milliseconds(80))
        precondition(input.isRunning && input.isConnected && received.isEmpty, "Quiet RF triggered a reconnect")
        precondition(input.activity?.isConnected == true, "Quiet RF hid the active USB receiver")
        // A partial packet before unplug must not be combined with a new stream.
        first.lock.withLock { first.bytes = [Array(kiss(ax25()).prefix(10))] }
        try await Task.sleep(for: .milliseconds(30))
        environment.lock.withLock {
            environment.ports = [SerialPacketPort(id: "kenwood", name: "TH-D74", path: "/dev/test-renumbered", isKenwood: true)]
        }
        first.lock.withLock { first.fail = true }
        second.lock.withLock { second.bytes = [kiss(ax25())] }
        try await until { input.packetCount == 1 }
        precondition(received.count == 1 && input.lastPacketAt != nil && input.isConnected)
        precondition(input.activity?.packetCount == 1 && input.activity?.isConnected == true)
        precondition(input.activity?.lastReadFrequency == frequencyRead, "Packet reception/reconnect invented a fresh radio read-back")
        precondition(environment.lock.withLock { environment.openedPaths } == ["/dev/test-one", "/dev/test-renumbered"])
        precondition(first.lock.withLock { first.closed })
        // A settings read that omits frequency must clear the old value.
        input.rememberFrequency(nil, for: "kenwood")
        precondition(input.activity?.lastReadFrequency == nil)
        await input.stopAndWait()
        precondition(second.lock.withLock { second.closed }, "Setup could open a second connection before packet input closed")
        precondition(!input.isRunning && !input.isConnected)
        precondition(input.activity == nil, "Stopped USB input remained in Receiver Desk")
        // Missing devices do not fall back to a different connected USB serial device.
        environment.lock.withLock {
            environment.ports = [SerialPacketPort(id: "other", name: "Other TNC", path: "/dev/other", isKenwood: false)]
        }
        input.start(portID: "kenwood", source: .kenwood, baud: 9_600) { received.append($0) }
        try await until { !input.isRunning }
        precondition(environment.lock.withLock { environment.openedPaths.count } == 2)
        precondition(input.status.contains("exhausted"))
        precondition(input.activity == nil, "Failed USB input remained active in Receiver Desk")
        // Cancelling during retry prevents a delayed reconnect.
        input.start(portID: "kenwood", source: .kiss, baud: 9_600) { received.append($0) }
        input.stop()
        try await Task.sleep(for: .milliseconds(90))
        precondition(!input.isRunning && environment.lock.withLock { environment.openedPaths.count } == 2)
        print("PASS: quiet RF, independent USB lifetime, replug/path changes, partial-frame reset, bounded retries, device identity and cancellation")
    }

    static func checkMessageFormats() throws {
        precondition(!APRSInputSource.sdr.activityPanels.contains(.beacon) && !APRSInputSource.kenwood.activityPanels.contains(.beacon))
        precondition(APRSInputSource.sdr.supportedPanel(.beacon) == .packets && APRSInputSource.kenwood.supportedPanel(.beacon) == .packets)
        precondition(APRSInputSource.sdr.supportedPanel(.messages) == .messages && APRSInputSource.kiss.supportedPanel(.beacon) == .beacon)
        precondition(APRSOutboundPacket.stationProblem(callsign: "N0TEST-5", path: "WIDE2-1") == nil)
        precondition(APRSOutboundPacket.stationProblem(callsign: "N0TEST-5", path: "New-N")?.contains("Digipeater path entry 1") == true)
        precondition(APRSOutboundPacket.stationProblem(callsign: "N0TEST-16", path: "")?.hasPrefix("My station callsign:") == true)
        let frame = try APRSOutboundPacket.message(from: "n0me-1", to: "n0you-2", path: "WIDE1-1,WIDE2-1", text: "Hello", identifier: "12345")
        let decoded = APRSPacket(ax25: frame.ax25, time: .now)!
        let message = APRSMessage.parse(decoded)!
        precondition(message.source == "N0ME-1" && message.addressee == "N0YOU-2" && message.text == "Hello" && message.identifier == "12345")
        precondition(decoded.path == ["WIDE1-1", "WIDE2-1"] && decoded.destination == "APRS")
        precondition(decoded.body == ":N0YOU-2  :Hello{12345")
        precondition(KISSFrame.data([0xC0, 0xDB]) == [0xC0, 0, 0xDB, 0xDC, 0xDB, 0xDD, 0xC0])
        func packet(_ body: String) -> APRSPacket { APRSPacket(tnc2: "N0YOU>APRS:\(body)")! }
        let reply = APRSMessage.parse(packet(":N0ME-1   :Reply{01}AB"))!
        precondition(reply.text == "Reply" && reply.identifier == "01}AB" && reply.replyAcknowledgement == "AB")
        precondition(APRSMessage.parse(packet(":N0ME-1   :ack01}AB"))?.kind == .acknowledgement)
        precondition(APRSMessage.parse(packet(":N0ME-1   :rej42"))?.kind == .rejection)
        precondition(APRSMessage.parse(packet(":BLN1     :Bulletin"))?.kind == .bulletin)
        precondition(APRSMessage.parse(packet(":N0ME-1   :PARM.Temp"))?.kind == .telemetry)
        precondition(APRSMessage.parse(packet("not a message")) == nil)
        precondition(APRSMessage.parse(packet(":N0ME-1   :" + String(repeating: "x", count: 68))) == nil)
        let zeroSSID = APRSPacket(tnc2: "N0YOU-0>APRS::N0ME-0   :Zero SSID")!
        precondition(APRSMessage.parse(zeroSSID)?.source == "N0YOU" && APRSMessage.parse(zeroSSID)?.addressee == "N0ME")
        let wrapped = APRSPacket(tnc2: "IGATE>APRS:}N0YOU>APRS::N0ME-1   :Hello{42")!
        precondition(APRSMessage.parse(wrapped)?.source == "N0YOU")
        for value in ["", "A234567", "N0ME-16", "N0ME-", "A/B", "A-1-2", "é"] {
            do { _ = try APRSAddress(value); preconditionFailure("Invalid address accepted: \(value)") } catch {}
        }
        for text in [String(repeating: "a", count: 68), "hi\nthere", "pipe|", "brace{", "tilde~", "🙂"] {
            do { _ = try APRSOutboundPacket.message(from: "N0ME", to: "N0YOU", path: "", text: text, identifier: "1"); preconditionFailure("Invalid message accepted") } catch {}
        }
        do { _ = try APRSOutboundPacket.route("WIDE1-1,"); preconditionFailure("Empty path component accepted") } catch {}
        for (lat, lon) in [(33.9526, -84.5499), (-33.5, 151.2), (90.0, -180.0), (12.9999999, 179.9999999)] {
            let beacon = try APRSOutboundPacket.beacon(from: "N0ME-1", path: "", latitude: lat, longitude: lon, symbol: "-", comment: "Test")
            let position = APRSPacket(ax25: beacon.ax25, time: .now)!.position!
            precondition(abs(position.latitude - lat) < 0.0001 && abs(position.longitude - lon) < 0.0001)
        }
        for (lat, lon) in [(Double.nan, 0.0), (0.0, Double.infinity), (90.1, 0.0), (0.0, -180.1)] {
            do { _ = try APRSOutboundPacket.beacon(from: "N0ME", path: "", latitude: lat, longitude: lon, symbol: "-", comment: ""); preconditionFailure("Invalid position accepted") } catch {}
        }
        print("PASS: APRS message/ACK/rejection/reply-ACK/third-party formats, AX.25 addressing, ASCII limits, KISS encoding and beacon coordinate boundaries")
    }

    @MainActor static func checkTransmitLifecycle() async throws {
        let environment = Environment()
        let kenwood = ScriptedConnection(), readOnly = ScriptedConnection(), writable = ScriptedConnection(), replacement = ScriptedConnection()
        environment.connections = [kenwood, readOnly, writable, replacement]
        let input = APRSSerialInput(discover: { environment.discover() }, connect: { port, baud, writes in
            if port.path == "/dev/test-one", !writes { precondition(environment.lock.withLock { environment.openedPaths.count } < 2) }
            return try environment.open(port, baud: baud)
        }, verify: { _, source in TestKenwoodTransport.packetSettings(mode: source == .kiss ? .kiss : .aprs) }, retryDelay: .milliseconds(10), maximumReconnects: 2)
        input.refreshPorts()
        let outbox = APRSMessageInbox(historyURL: nil, retryDelays: [.seconds(60)])
        let packet = try APRSOutboundPacket.message(from: "N0ME", to: "N0YOU", path: "", text: "Test", identifier: "1")
        for source in [APRSInputSource.kenwood, .kiss] {
            input.start(portID: "kenwood", source: source, baud: 9_600, allowTransmit: source == .kenwood) { _ in }
            try await until { input.isConnected }
            precondition(!input.canTransmit)
            do { try await input.sendAX25(packet.ax25); preconditionFailure("Receive-only source transmitted") } catch {}
            input.stop()
            try await until { (source == .kenwood ? kenwood : readOnly).lock.withLock { (source == .kenwood ? kenwood : readOnly).closed } }
        }
        input.start(portID: "kenwood", source: .kiss, baud: 9_600, allowTransmit: true,
                    onDisconnect: { outbox.cancelPending() }) { _ in }
        try await until { input.canTransmit }
        let oldSender = input.packetSender()!
        try await oldSender(packet.ax25)
        precondition(writable.lock.withLock { writable.writes } == [KISSFrame.data(packet.ax25)])
        let count = writable.lock.withLock { writable.writes.count }
        let cancelled = Task { try await input.sendAX25(packet.ax25) }
        cancelled.cancel()
        do { try await cancelled.value; preconditionFailure("Cancelled send succeeded") } catch {}
        precondition(writable.lock.withLock { writable.writes.count } == count)
        let waiting = try outbox.sendMessage(from: "N0ME", to: "N0YOU", path: "", text: "Waiting", send: { try await input.sendAX25($0) })
        try await until { writable.lock.withLock { writable.writes.count } == count + 1 }
        writable.lock.withLock { writable.failWrite = true }
        do { try await input.sendAX25(packet.ax25); preconditionFailure("Failed write reported success") } catch {}
        try await until { environment.lock.withLock { environment.openedPaths.count } == 4 && input.isConnected }
        precondition(outbox.records.first { $0.id == waiting }?.delivery == .cancelled,
                     "Disconnect did not cancel retries without a SwiftUI render")
        try await Task.sleep(for: .milliseconds(40))
        precondition(replacement.lock.withLock { replacement.writes.isEmpty }, "An old frame was replayed after reconnect")
        do { try await oldSender(packet.ax25); preconditionFailure("A sender from the old USB connection transmitted after reconnect") } catch {}
        precondition(replacement.lock.withLock { replacement.writes.isEmpty })
        try await input.packetSender()!(packet.ax25)
        precondition(replacement.lock.withLock { replacement.writes.count } == 1)
        await input.stopAndWait()
        let stalled = ScriptedConnection()
        stalled.readDelay = 0.08
        let expiring = APRSSerialInput(discover: { environment.discover() }, connect: { _, _, _ in stalled },
                                       verify: { _, source in TestKenwoodTransport.packetSettings(mode: source == .kiss ? .kiss : .aprs) },
                                       transmissionLifetime: .milliseconds(5))
        expiring.refreshPorts()
        expiring.start(portID: "kenwood", source: .kiss, baud: 9_600, allowTransmit: true) { _ in }
        try await until { expiring.isConnected && stalled.lock.withLock { stalled.enteredRead } }
        do { try await expiring.sendAX25(packet.ax25); preconditionFailure("Stale queued packet was transmitted") } catch {}
        precondition(stalled.lock.withLock { stalled.writes.isEmpty })
        expiring.stop()
        print("PASS: Kenwood/read-only transmit rejection, explicit KISS writes, cancelled sends and no replay after USB write failure/reconnect")
    }

    @MainActor static func checkInbox() async throws {
        final class Sent {
            var frames: [[UInt8]] = []
        }
        let sent = Sent()
        let sender: APRSPacketSender = { sent.frames.append($0) }
        let inbox = APRSMessageInbox(historyURL: nil, retryDelays: [.milliseconds(40), .milliseconds(60)])
        func incoming(from: String = "N0YOU", to: String = "N0ME-1", text: String, time: Date = .now) -> APRSPacket {
            APRSPacket(tnc2: "\(from)>APRS::\(to.padding(toLength: 9, withPad: " ", startingAt: 0)):\(text)", time: time)!
        }
        func receive(_ packet: APRSPacket, ack: Bool = true, send: APRSPacketSender? = nil) {
            inbox.receive(packet, localCallsign: "N0ME-1", path: "WIDE2-1", acknowledge: ack, send: send)
        }
        receive(incoming(text: "Read only{1"))
        receive(incoming(text: "Disabled ACK{2"), ack: false, send: sender)
        receive(incoming(to: "N0OTHER", text: "Not mine{3"), send: sender)
        receive(incoming(to: "BLN1", text: "Bulletin{4"), send: sender)
        receive(incoming(text: "No identifier"), send: sender)
        receive(incoming(text: "?APRSD{5"), send: sender)
        receive(incoming(text: "PARM.Temp{6"), send: sender)
        try await Task.sleep(for: .milliseconds(15))
        precondition(sent.frames.isEmpty)
        let base = Date.now
        receive(incoming(text: "Hello{A1", time: base), send: sender)
        try await until { sent.frames.count == 1 }
        receive(incoming(text: "Hello{A1", time: base.addingTimeInterval(5)), send: sender)
        try await Task.sleep(for: .milliseconds(15))
        precondition(sent.frames.count == 1)
        receive(incoming(text: "Hello{A1", time: base.addingTimeInterval(31)), send: sender)
        try await until { sent.frames.count == 2 }
        precondition(inbox.records.filter { $0.text == "Hello" }.count == 1 && inbox.records.first { $0.text == "Hello" }?.copies == 3)
        precondition(APRSMessage.parse(APRSPacket(ax25: sent.frames[0], time: .now)!)?.text == "ackA1")
        sent.frames.removeAll()
        let id = try inbox.sendMessage(from: "N0ME-1", to: "N0YOU", path: "", text: "Outgoing", send: sender)
        try await until { sent.frames.count == 1 }
        let number = inbox.records.first { $0.id == id }!.identifier!
        receive(incoming(from: "N0BAD", text: "ack\(number)"))
        receive(incoming(to: "N0OTHER", text: "ack\(number)"))
        precondition(inbox.records.first { $0.id == id }?.delivery == .waiting)
        receive(incoming(text: "ack\(number)"))
        precondition(inbox.records.first { $0.id == id }?.delivery == .acknowledged)
        try await Task.sleep(for: .milliseconds(130))
        precondition(sent.frames.count == 1, "ACK did not stop retries")
        let rejected = try inbox.sendMessage(from: "N0ME-1", to: "N0YOU", path: "", text: "Reject", send: sender)
        try await until { inbox.records.first { $0.id == rejected }?.attempts == 1 }
        receive(incoming(text: "rej\(inbox.records.first { $0.id == rejected }!.identifier!)"))
        precondition(inbox.records.first { $0.id == rejected }?.delivery == .rejected)
        let timeout = try inbox.sendMessage(from: "N0ME-1", to: "N0YOU", path: "", text: "Timeout", send: sender)
        try await until { inbox.records.first { $0.id == timeout }?.delivery == .timedOut }
        precondition(inbox.records.first { $0.id == timeout }?.attempts == 2)
        receive(incoming(text: "ack\(inbox.records.first { $0.id == timeout }!.identifier!)"))
        precondition(inbox.records.first { $0.id == timeout }?.delivery == .acknowledged, "Late ACK was ignored")
        let cancel = try inbox.sendMessage(from: "N0ME-1", to: "N0YOU", path: "", text: "Cancel", send: sender)
        try await until { inbox.records.first { $0.id == cancel }?.attempts == 1 }
        inbox.cancelPending()
        let count = sent.frames.count
        try await Task.sleep(for: .milliseconds(130))
        precondition(sent.frames.count == count && inbox.records.first { $0.id == cancel }?.delivery == .cancelled)
        let failed = try inbox.sendMessage(from: "N0ME-1", to: "N0YOU", path: "", text: "Fail", send: { _ in throw SerialPacketError.unavailable })
        try await until { inbox.records.first { $0.id == failed }?.delivery == .failed }
        let folder = URL(fileURLWithPath: ".build/aprs-history-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("messages.json")
        let persistent = APRSMessageInbox(historyURL: file, retryDelays: [.seconds(60)])
        let pending = try persistent.sendMessage(from: "N0ME-1", to: "N0YOU", path: "", text: "Persist", send: sender)
        try await until { persistent.records.first?.attempts == 1 }
        let restored = APRSMessageInbox(historyURL: file)
        precondition(restored.records.first?.id == pending && restored.records.first?.delivery == .cancelled && !restored.hasPending)
        persistent.cancelPending()
        let limited = APRSMessageInbox(historyURL: nil, retryDelays: [.seconds(60)])
        for _ in 0..<5 { try limited.sendMessage(from: "N0ME", to: "N0YOU", path: "", text: "Pending", send: sender) }
        do {
            try limited.sendMessage(from: "N0ME", to: "N0YOU", path: "", text: "Too many", send: sender)
            preconditionFailure("Pending-message limit was ignored")
        } catch {}
        limited.cancelPending()
        let delayed = APRSMessageInbox(historyURL: nil, retryDelays: [.milliseconds(15), .milliseconds(15)])
        let stale = try delayed.sendMessage(from: "N0ME", to: "N0YOU", path: "", text: "Late", send: { _ in try await Task.sleep(for: .milliseconds(80)) })
        try await until { delayed.records.first { $0.id == stale }?.delivery == .timedOut }
        precondition(delayed.records.first { $0.id == stale }?.attempts == 1, "Old message retried beyond its lifetime")
        let bounded = APRSMessageInbox(historyURL: nil)
        for index in 0..<510 { bounded.receive(incoming(text: "Message \(index)"), localCallsign: "N0ME", path: "", acknowledge: false, send: nil) }
        precondition(bounded.records.count == 500)
        print("PASS: shared inbox, ACK mode/address gating, duplicate suppression/re-ACK spacing, endpoint correlation, retries, rejection, cancellation, failures, bounded history and no resend on relaunch")
    }

    @MainActor static func checkAutomaticBeacons() async throws {
        final class Sent {
            var frames: [[UInt8]] = []
            var times: [ContinuousClock.Instant] = []
            var inflight = 0
            var maximumInflight = 0
        }
        let packet = try APRSOutboundPacket.beacon(from: "N0TEST-1", path: "WIDE2-1", latitude: 34, longitude: -84, symbol: "-", comment: "Test")
        let sent = Sent()
        let sender: APRSPacketSender = { frame in sent.frames.append(frame); sent.times.append(.now) }
        let beacon = APRSBeaconTransmitter(minuteDuration: .milliseconds(80))
        precondition(!beacon.isAutomatic && !beacon.isSending && beacon.nextBeaconAt == nil)
        for interval in [0, -1, 1_441, Int.max] {
            do { try beacon.start(packet, every: interval, send: sender); preconditionFailure("Invalid interval accepted") } catch {}
        }
        precondition(sent.frames.isEmpty)
        try beacon.start(packet, every: 1, send: sender)
        do { try beacon.start(packet, every: 1, send: sender); preconditionFailure("Duplicate schedule accepted") } catch {}
        beacon.sendOnce(packet, send: sender)
        try await until { beacon.sentCount == 3 }
        precondition(sent.frames == Array(repeating: packet.ax25, count: 3))
        precondition(sent.times[0].duration(to: sent.times[1]) >= .milliseconds(80))
        precondition(sent.times[1].duration(to: sent.times[2]) >= .milliseconds(80))
        precondition(beacon.nextBeaconAt != nil && beacon.intervalMinutes == 1)
        beacon.stop()
        let count = sent.frames.count
        try await Task.sleep(for: .milliseconds(120))
        precondition(!beacon.isAutomatic && beacon.nextBeaconAt == nil && sent.frames.count == count)
        beacon.sendOnce(packet, send: sender)
        try await until { sent.frames.count == count + 1 && !beacon.isSending }

        let slow = APRSBeaconTransmitter(minuteDuration: .milliseconds(20))
        let slowSender: APRSPacketSender = { _ in
            sent.inflight += 1; sent.maximumInflight = max(sent.maximumInflight, sent.inflight)
            defer { sent.inflight -= 1 }
            try await Task.sleep(for: .milliseconds(65))
        }
        try slow.start(packet, every: 1, send: slowSender)
        try await until { slow.sentCount >= 2 }
        slow.stop()
        try await until { sent.inflight == 0 }
        precondition(sent.maximumInflight == 1, "Automatic beacons overlapped")

        let failure = APRSBeaconTransmitter(minuteDuration: .milliseconds(20))
        var attempts = 0
        try failure.start(packet, every: 1, send: { _ in attempts += 1; throw SerialPacketError.unavailable })
        try await until { !failure.isAutomatic }
        try await Task.sleep(for: .milliseconds(60))
        precondition(attempts == 1 && failure.status.contains("not completed") && failure.nextBeaconAt == nil)

        var owner: APRSBeaconTransmitter? = APRSBeaconTransmitter(minuteDuration: .milliseconds(40))
        weak let weakOwner = owner
        try owner!.start(packet, every: 1, send: sender)
        try await until { owner?.nextBeaconAt != nil }
        let ownerCount = sent.frames.count
        owner = nil
        precondition(weakOwner == nil, "Sleeping schedule retained its owner")
        try await Task.sleep(for: .milliseconds(80))
        precondition(sent.frames.count == ownerCount)

        let late = APRSBeaconTransmitter(minuteDuration: .milliseconds(50), latenessTolerance: .milliseconds(10))
        try late.start(packet, every: 1, send: sender)
        try await until { late.nextBeaconAt != nil }
        let firstDue = late.nextBeaconAt, firstCount = sent.frames.count
        blockMainThread(0.12)
        try await until { late.nextBeaconAt != firstDue }
        precondition(sent.frames.count == firstCount, "An overdue beacon was sent immediately after a stall")
        try await until { sent.frames.count == firstCount + 1 }
        late.stop()

        let cancelled = APRSBeaconTransmitter(minuteDuration: .milliseconds(20))
        var completion: CheckedContinuation<Void, Never>?
        try cancelled.start(packet, every: 1, send: { _ in await withCheckedContinuation { completion = $0 } })
        try await until { completion != nil }
        cancelled.stop(reason: "Stopped for setup")
        cancelled.sendOnce(packet, send: sender)
        completion?.resume()
        try await until { !cancelled.isSending }
        precondition(!cancelled.isAutomatic && cancelled.sentCount == 1, "A cancelled send corrupted a later operation")
        print("PASS: explicit automatic-beacon opt-in, immediate/interval sends, fixed packet, interval bounds, no duplicate/overlapping sends, manual send, stop/error/deinit cleanup, late-beacon skipping and cancelled-generation isolation")
    }

    private static func blockMainThread(_ seconds: Double) { Thread.sleep(forTimeInterval: seconds) }

    @MainActor static func checkAutomaticBeaconDisconnect() async throws {
        let environment = Environment()
        let first = ScriptedConnection(), replacement = ScriptedConnection()
        environment.connections = [first, replacement]
        let input = APRSSerialInput(discover: { environment.discover() }, connect: { port, baud, _ in try environment.open(port, baud: baud) },
                                    verify: { _, source in TestKenwoodTransport.packetSettings(mode: source == .kiss ? .kiss : .aprs) },
                                    retryDelay: .milliseconds(10), maximumReconnects: 2)
        let beacon = APRSBeaconTransmitter(minuteDuration: .milliseconds(40))
        input.refreshPorts()
        input.start(portID: "kenwood", source: .kiss, baud: 9_600, allowTransmit: true,
                    onDisconnect: { beacon.stop(reason: "USB disconnected") }) { _ in }
        try await until { input.canTransmit }
        let packet = try APRSOutboundPacket.beacon(from: "N0TEST", path: "", latitude: 34, longitude: -84, symbol: "-", comment: "Test")
        try beacon.start(packet, every: 1, send: input.packetSender()!)
        try await until { first.lock.withLock { first.writes.count } >= 2 }
        first.lock.withLock { first.failWrite = true }
        try await until { input.isConnected && environment.lock.withLock { environment.openedPaths.count } == 2 }
        precondition(!beacon.isAutomatic && !beacon.isSending && beacon.nextBeaconAt == nil)
        try await Task.sleep(for: .milliseconds(100))
        precondition(replacement.lock.withLock { replacement.writes.isEmpty }, "A beacon schedule silently resumed after USB reconnect")
        try beacon.start(packet, every: 1, send: input.packetSender()!)
        try await until { replacement.lock.withLock { replacement.writes.count } == 1 }
        await input.stopAndWait()
        precondition(!beacon.isAutomatic)
        let stoppedCount = replacement.lock.withLock { replacement.writes.count }
        try await Task.sleep(for: .milliseconds(80))
        precondition(replacement.lock.withLock { replacement.writes.count } == stoppedCount)
        print("PASS: USB failure immediately cancels beaconing before any SwiftUI render; reconnect never rearms it, explicit restart works, and receiver stop cancels the schedule")
    }

    @MainActor static func checkLive() async throws {
        let ports = SerialPacketPort.discover()
        for port in ports { print("USB serial: \(port.name) · \(port.path)") }
        guard let port = ports.first(where: \.isKenwood) else { throw SerialPacketError.unavailable }
        let connection = try SerialPacketConnection(port: port, baud: 9_600)
        defer { connection.close() }
        var raw = APRSPacketInput(source: .kenwood), kissInput = APRSPacketInput(source: .kiss)
        var bytes = 0, rawCount = 0, kissCount = 0
        let requestedSeconds = CommandLine.arguments.first { $0.hasPrefix("--live-seconds=") }
            .flatMap { Int($0.dropFirst("--live-seconds=".count)) } ?? 30
        let seconds = min(180, max(1, requestedSeconds))
        let deadline = Date.now.addingTimeInterval(Double(seconds))
        var capture = Data()
        print("LIVE: listening read-only for \(seconds) seconds…")
        fflush(nil)
        while Date.now < deadline {
            if let data = try connection.read() {
                bytes += data.count
                if capture.count < 65_536 { capture.append(contentsOf: data.prefix(65_536 - capture.count)) }
                let previous = rawCount + kissCount
                rawCount += raw.append(data, at: .now).count
                kissCount += kissInput.append(data, at: .now).count
                if previous == 0, rawCount + kissCount > 0 {
                    print("LIVE: first APRS packet received (text: \(rawCount), KISS: \(kissCount)).")
                    fflush(nil)
                }
            }
        }
        if CommandLine.arguments.contains("--capture"), !capture.isEmpty {
            let path = ".build/kenwood-live-capture.bin"
            precondition(FileManager.default.createFile(atPath: path, contents: capture, attributes: [.posixPermissions: 0o600]))
            print("LIVE: saved bounded packet sample in \(path).")
        }
        print("LIVE: TH-D74 read-only connection stayed open for \(seconds) seconds; \(bytes) bytes, \(rawCount) APRS text packets, \(kissCount) KISS packets. No commands sent.")
    }
}
