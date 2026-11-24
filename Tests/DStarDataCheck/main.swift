import AppKit
import Foundation
@testable import SkywaveSDR

private final class DataStream: SerialPacketTransport, @unchecked Sendable {
    let lock = NSLock()
    var incoming: [[UInt8]] = []
    var writes: [[UInt8]] = []
    var closed = false
    var failRead = false
    var failWrite = false
    var holdRead = false
    var holdClose = false
    var closing = false
    var reading = false
    func enqueue(_ bytes: [UInt8]) { lock.withLock { incoming.append(bytes) } }
    func read() throws -> [UInt8]? {
        lock.withLock { reading = true }
        while lock.withLock({ holdRead }) {
            try Task.checkCancellation(); Thread.sleep(forTimeInterval: 0.002)
        }
        return try lock.withLock {
            if failRead { throw SerialPacketError.unavailable }
            return incoming.isEmpty ? nil : incoming.removeFirst()
        }
    }
    func write(_ bytes: [UInt8]) throws {
        try lock.withLock {
            if failWrite {
                writes.append(Array(bytes.prefix(1)))
                throw SerialPacketError.system(operation: "write", code: 5)
            }
            writes.append(bytes)
        }
    }
    func close() {
        lock.withLock { closing = true }
        while lock.withLock({ holdClose }) { Thread.sleep(forTimeInterval: 0.002) }
        lock.withLock { closed = true }
    }
    var written: [[UInt8]] { lock.withLock { writes } }
    var isClosed: Bool { lock.withLock { closed } }
}

private final class Factory: @unchecked Sendable {
    let lock = NSLock()
    var streams: [DataStream]
    var writable: [Bool] = []
    init(_ streams: [DataStream]) { self.streams = streams }
    func open(_ endpoint: DStarDataEndpoint, _ enabled: Bool) throws -> any SerialPacketTransport {
        lock.withLock {
            writable.append(enabled)
            precondition(!streams.isEmpty)
            return streams.removeFirst()
        }
    }
    var flags: [Bool] { lock.withLock { writable } }
}

private final class LiveReadOnlyStream: SerialPacketTransport, @unchecked Sendable {
    private let connection: any SerialPacketTransport
    private let lock = NSLock()
    private var closed = false
    private var attempts = 0
    init(_ endpoint: DStarDataEndpoint) throws { connection = try endpoint.open(allowSending: false) }
    func read() throws -> [UInt8]? { try connection.read() }
    func write(_ bytes: [UInt8]) throws {
        lock.withLock { attempts += 1 }
        throw APRSOperationError.invalid("Live probe permits reception only.")
    }
    func close() { connection.close(); lock.withLock { closed = true } }
    var isClosed: Bool { lock.withLock { closed } }
    var writeAttempts: Int { lock.withLock { attempts } }
}

private final class LiveFactory: @unchecked Sendable {
    private let lock = NSLock()
    private var stream: LiveReadOnlyStream?
    func open(_ endpoint: DStarDataEndpoint, writable: Bool) throws -> any SerialPacketTransport {
        precondition(!writable)
        let connection = try LiveReadOnlyStream(endpoint)
        lock.withLock { stream = connection }
        return connection
    }
    var opened: LiveReadOnlyStream? { lock.withLock { stream } }
}

@MainActor private func liveUSB() async throws {
    let endpoints = DStarDataEndpoint.discover().filter { $0.kind == .usb }
    guard endpoints.count == 1, let endpoint = endpoints.first else {
        throw APRSOperationError.invalid("Live check requires exactly one connected TH-D74 USB port.")
    }
    // The owner must have stopped other sessions and manually selected USB,
    // Menu 618 All and fast Data Mode before explicitly invoking this mode.
    let factory = LiveFactory()
    let model = DStarDataModel(discover: { [endpoint] }, connect: { _, writable in
        try factory.open(endpoint, writable: writable)
    }, requireControlAcknowledgement: false)
    model.start(endpointID: endpoint.id, mode: .fast, allowSending: false, setupConfirmed: true)
    await wait { model.phase != .connecting }
    guard model.phase == .connected else {
        throw APRSOperationError.invalid(model.status)
    }
    print("LIVE: USB opened receive-only; ten-second fast-data check; no CAT queries, startup bytes, payload writes or message-body logging")
    try await Task.sleep(for: .seconds(10))
    let failed = model.phase == .failed
    let status = model.status
    model.stop()
    await wait { !model.active }
    guard let stream = factory.opened else { preconditionFailure("No live stream opened") }
    precondition(stream.isClosed && stream.writeAttempts == 0 && model.writtenBytes == 0 && KenwoodUseMonitor.shared.uses.isEmpty)
    guard !failed else { throw APRSOperationError.invalid(status) }
    print("PASS LIVE: \(model.receivedBytes) bytes received, \(model.records.count) presentation segments; zero write attempts; port closed and ownership released")
    print("Radio settings were not changed. Restore PC control on the handheld before other Kenwood sessions. Quiet reception does not validate over-air data.")
}

private final class Receiver: ScanRadio, @unchecked Sendable {
    var writes = 0
    let devices = [RadioDevice(id: 0, name: "RTL QA", family: .rtlSDR), RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay QA", family: .sdrplay)]
    func discover() {}
    func start(device: UInt32, frequency: UInt32) { writes += 1 }
    func stop() { writes += 1 }
    func tune(_ frequency: UInt32) { writes += 1 }
    func tune(_ frequency: UInt32, mode: ReceiverMode?) { writes += 1 }
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int { writes += 1; return 0 }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) { (94_900_000, .broadcastFM, 0, true) }
    func setMode(_ mode: ReceiverMode) { writes += 1 }
    func selectHDProgram(_ value: UInt32) { writes += 1 }
    func setScanMuted(_ value: Bool) { writes += 1 }
    func setForceMono(_ value: Bool) { writes += 1 }
    func setAudio(volume: Float, muted: Bool) { writes += 1 }
    func snapshot() -> RadioSnapshot { RadioSnapshot(devices: devices, status: "Receiving", running: true, tunedFrequency: 94_900_000, mode: .broadcastFM) }
}

@MainActor private func wait(_ condition: () -> Bool) async {
    for _ in 0..<1000 { if condition() { return }; try? await Task.sleep(for: .milliseconds(5)) }
    preconditionFailure("Timed out waiting for D-STAR data state")
}

private func checkCodec() throws {
    precondition(try! DStarDataCodec.encode("Hi", format: .text, ending: .crlf) == [72, 105, 13, 10])
    precondition(try! DStarDataCodec.encode("00 c0 FF 11", format: .hex, ending: .crlf) == [0, 192, 255, 17])
    for (text, format) in [("", DStarDataFormat.text), ("ABC", .hex), ("GG", .hex), (String(repeating: "a", count: 257), .text), ("\u{1b}TX", .text)] {
        do { _ = try DStarDataCodec.encode(text, format: format, ending: .none); preconditionFailure() } catch {}
    }
    precondition(try! DStarDataCodec.encode(String(repeating: "a", count: 254), format: .text, ending: .crlf).count == 256)
    var framer = DStarDataFramer()
    let start = ContinuousClock.now
    precondition(framer.append([0xE2], now: start).isEmpty)
    let unicode = framer.append([0x82, 0xAC, 10], now: start)
    precondition(unicode.count == 1 && String(bytes: unicode[0].bytes, encoding: .utf8) == "€\n")
    precondition(framer.append([0, 0xC0, 0xFF], now: start).isEmpty)
    precondition(framer.flush(now: start.advanced(by: .milliseconds(100))).isEmpty)
    let binary = framer.flush(now: start.advanced(by: .milliseconds(350)))
    precondition(binary[0].bytes == [0, 0xC0, 0xFF] && DStarDataCodec.display(binary[0].bytes).hasPrefix("Binary"))
    precondition(DStarDataCodec.display([27, 65]).contains("\\u{1B}"))
    let big = framer.append([UInt8](repeating: 0xC0, count: 16_384))
    precondition(big.count == 16 && big.allSatisfy { $0.bytes.count == 1024 })
    print("PASS: exact text/line-ending and binary payloads, bounds/invalid input rejection, split UTF-8, idle/size framing, raw KISS-like bytes and visible controls")
}

@MainActor private func checkModel() async throws {
    let endpoint = DStarDataEndpoint(id: "data-qa", name: "TH-D74 QA", path: "/dev/no-physical-port", kind: .usb)
    let first = DataStream(), second = DataStream(), third = DataStream(), partial = DataStream(), queued = DataStream()
    let factory = Factory([first, second, third, partial, queued])
    let model = DStarDataModel(discover: { [endpoint] }, connect: { try factory.open($0, $1) }, requireControlAcknowledgement: false)
    model.start(endpointID: endpoint.id, mode: .normal, allowSending: false, setupConfirmed: false)
    precondition(model.phase == .failed && factory.flags.isEmpty && KenwoodUseMonitor.shared.uses.isEmpty)
    let occupied = UUID()
    precondition(KenwoodUseMonitor.shared.begin(id: occupied, portID: "other-usb-identity", owner: .kiss))
    model.start(endpointID: endpoint.id, mode: .normal, allowSending: false, setupConfirmed: true)
    precondition(model.phase == .failed && factory.flags.isEmpty)
    KenwoodUseMonitor.shared.end(occupied)
    model.start(endpointID: endpoint.id, mode: .normal, allowSending: false, setupConfirmed: true)
    await wait { model.phase == .connected }
    precondition(factory.flags == [false] && first.written.isEmpty && model.receivedBytes == 0)
    precondition(!KenwoodUseMonitor.shared.begin(id: UUID(), portID: "different-usb-alias", owner: .receiverDesk))
    precondition(KenwoodUseMonitor.shared.startBlocker(for: "different-usb-alias")?.contains("Text/Data") == true)
    precondition(KenwoodDeskActivity.current(portID: "different-usb-alias", digital: [], aprs: nil, uses: KenwoodUseMonitor.shared.uses)?.audioActivity == nil)
    let folder = URL(fileURLWithPath: ".build/dstar-data/fixtures")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let radio = Receiver(), spare = Receiver()
    let prefs = UserDefaults(suiteName: "DStarDataRouter-\(UUID())")!
    let session = RadioSession(radio: radio, preferences: prefs, pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"),
                               transmissionFolder: folder.appendingPathComponent("clips"), backgroundRadio: spare)
    let serial = SerialPacketPort(id: "phone-usb-alias", name: "TH-D74 QA", path: "/dev/never-opened", isKenwood: true)
    let router = IPhoneReceiverRouter(session: session, findPorts: { [serial] }, findAudio: { [KenwoodAudioDevice(id: "audio", name: "ADC stream IN", sampleRate: 48_000)] })
    precondition(router.choices().first { $0.kind == "kenwood" }?.available == false)
    precondition(router.choices().first { $0.kind == "kenwood" }?.detail.contains("Text/Data") == true)
    let writes = (radio.writes, spare.writes)
    model.start(endpointID: endpoint.id, mode: .fast, allowSending: true, setupConfirmed: true)
    precondition(factory.flags == [false] && !model.canSend, "Repeated connect upgraded a receive-only session")
    do { _ = try model.review("test", format: .text, ending: .lf); preconditionFailure() } catch {}
    first.enqueue([0xE2]); first.enqueue([0x82, 0xAC, 10]); first.enqueue([0, 0xC0, 0xFF])
    await wait { model.receivedBytes == 7 && model.records.count == 2 }
    precondition(model.records[0].bytes == [0xE2, 0x82, 0xAC, 10] && model.records[1].bytes == [0, 0xC0, 0xFF])
    precondition(first.written.isEmpty && !model.records[0].connection.isEmpty && model.phase == .connected)
    for _ in 0..<75 { first.enqueue([UInt8](repeating: 0xC0, count: 4096)) }
    await wait { model.receivedBytes == 307_207 }
    precondition(model.records.count <= 200 && model.records.reduce(0, { $0 + $1.bytes.count }) <= 131_072)
    first.lock.withLock { first.holdClose = true }
    model.stop()
    await wait { first.lock.withLock { first.closing } }
    precondition(model.phase == .stopping && !KenwoodUseMonitor.shared.uses.isEmpty)
    first.lock.withLock { first.holdClose = false }
    await wait { !model.active }
    precondition(first.isClosed && KenwoodUseMonitor.shared.uses.isEmpty && router.choices().first { $0.kind == "kenwood" }?.available == true)

    model.start(endpointID: endpoint.id, mode: .fast, allowSending: true, setupConfirmed: true)
    await wait { model.canSend }
    let review = try model.review("41 00 FF", format: .hex, ending: .crlf)
    let forged = DStarDataReview(id: review.id, session: review.session, endpoint: review.endpoint, mode: review.mode, bytes: [0], expires: review.expires)
    do { try model.send(forged); preconditionFailure() } catch {}
    try model.send(review)
    do { try model.send(review); preconditionFailure() } catch {}
    await wait { !model.sending && model.writtenBytes == 3 }
    precondition(second.written == [[0x41, 0, 0xFF]] && factory.flags == [false, true])
    precondition(model.records.last?.direction == .sent && model.records.last?.detail.contains("not verified") == true)
    let stale = try model.review("old", format: .text, ending: .lf)
    model.stop(); await wait { !model.active }
    model.start(endpointID: endpoint.id, mode: .normal, allowSending: true, setupConfirmed: true)
    await wait { model.canSend }
    do { try model.send(stale); preconditionFailure() } catch {}
    precondition(third.written.isEmpty)
    third.lock.withLock { third.failRead = true }
    await wait { model.phase == .failed }
    precondition(!model.canSend && third.isClosed && KenwoodUseMonitor.shared.uses.isEmpty)
    partial.failWrite = true
    model.start(endpointID: endpoint.id, mode: .fast, allowSending: true, setupConfirmed: true)
    await wait { model.canSend }
    try model.send(model.review("abc", format: .text, ending: .none))
    await wait { model.phase == .failed }
    precondition(partial.written == [[97]] && model.records.last?.direction == .failed && model.records.last?.detail.contains("some bytes") == true)
    queued.holdRead = true
    model.start(endpointID: endpoint.id, mode: .normal, allowSending: true, setupConfirmed: true)
    await wait { model.canSend }
    await wait { queued.lock.withLock { queued.reading } }
    try model.send(model.review("queued", format: .text, ending: .lf))
    model.stop(); await wait { !model.active }
    precondition(queued.written.isEmpty && model.records.last?.direction == .cancelled)
    precondition(radio.writes == writes.0 && spare.writes == writes.1 && KenwoodUseMonitor.shared.uses.isEmpty)
    print("PASS: zero startup/read-only writes, cross-interface ownership and phone blocker, raw RX without ACKs, bounded transcript, close barrier, exact one-shot review, forgery/replay/reconnect rejection, ambiguous partial writes/no retries, queued-send cancellation and both SDRs untouched")

    let expiredStream = DataStream()
    let expiring = DStarDataModel(discover: { [endpoint] }, connect: { _, _ in expiredStream }, reviewLifetime: 0.01, requireControlAcknowledgement: false)
    expiring.start(endpointID: endpoint.id, mode: .normal, allowSending: true, setupConfirmed: true)
    await wait { expiring.canSend }
    let expired = try expiring.review("expire", format: .text, ending: .none)
    try await Task.sleep(for: .milliseconds(20))
    do { try expiring.send(expired); preconditionFailure() } catch {}
    NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.willSleepNotification, object: nil)
    await wait { !expiring.active }
    precondition(expiredStream.isClosed && expiredStream.written.isEmpty)
    let suite = "DStarDataInterlock-\(UUID())"
    let settings = UserDefaults(suiteName: suite)!
    defer { settings.removePersistentDomain(forName: suite) }
    let monitor = KenwoodUseMonitor(preferences: settings)
    monitor.requireDataModeAcknowledgement()
    precondition(!monitor.begin(id: UUID(), portID: "usb", owner: .setup))
    let reloaded = KenwoodUseMonitor(preferences: settings)
    precondition(reloaded.dataModeNeedsAcknowledgement && reloaded.startBlocker(for: "usb")?.contains("digital-data") == true)
    let use = UUID()
    precondition(reloaded.begin(id: use, portID: "bt", owner: .dstarData))
    reloaded.acknowledgeControlMode(); precondition(reloaded.dataModeNeedsAcknowledgement)
    reloaded.end(use); reloaded.acknowledgeControlMode()
    precondition(!KenwoodUseMonitor(preferences: settings).dataModeNeedsAcknowledgement)
    precondition(reloaded.begin(id: UUID(), portID: "usb", owner: .setup))
    print("PASS: review expiry, sleep cleanup, persistent data-mode interlock blocks CAT after disconnect/restart and clears only after data stream closes and explicit control-mode acknowledgement")
}

@_cdecl("dstar_data_check_main")
func dstarDataCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        _ = NSApplication.shared; NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
        var finished = false
        Task { @MainActor in
            do {
                if CommandLine.arguments.contains("--live-usb-fast") { try await liveUSB() }
                else { try checkCodec(); try await checkModel() }
            }
            catch { fatalError(error.localizedDescription) }
            finished = true
        }
        while !finished { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.01)) }
    }
    return 0
}
