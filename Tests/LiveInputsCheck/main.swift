import Foundation
@testable import SkywaveSDR

// A quiet IQ source exercises the real acquisition loop without USB, playback,
// recordings or a network connection.
private final class Fixture: IQReceiverConnection, @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var opens = 0
    private var configurations = 0
    private var remote = 0
    private var closed = false
    private var paused = false

    var counts: (opens: Int, tunes: Int, closed: Bool) { lock.withLock { (opens, configurations, closed) } }
    var remoteCount: Int { lock.withLock { remote } }
    func receiveRemote() { lock.withLock { remote += 1 } }
    func open() { lock.withLock { opens += 1 } }
    func configure(frequency: UInt32, sampleRate: UInt32) throws { lock.withLock { configurations += 1 } }
    func read(_ receive: @escaping (UnsafeMutablePointer<UInt8>, Int) -> Bool) throws {
        var bytes = [UInt8](repeating: 128, count: 65_536)
        while !lock.withLock({ cancelled }) {
            if !lock.withLock({ paused }),
               !bytes.withUnsafeMutableBufferPointer({ receive($0.baseAddress!, $0.count) }) { return }
            Thread.sleep(forTimeInterval: 0.012)
        }
    }
    func pause(_ value: Bool) { lock.withLock { paused = value } }
    func cancel() { lock.withLock { cancelled = true } }
    func close() { lock.withLock { closed = true } }
}

private struct TestBackend: IQReceiverBackend {
    let devices: [RadioDevice]
    let fixtures: [UInt32: Fixture]
    func discover() throws -> [RadioDevice] { devices }
    func open(device: UInt32, antenna: ReceiverAntenna) throws -> any IQReceiverConnection {
        let fixture = fixtures[device]!
        fixture.open()
        return fixture
    }
}

@MainActor private func waitFor<T>(_ description: @autoclosure () -> String,
                                   _ read: () -> T?) async -> T {
    let deadline = ContinuousClock.now + .seconds(6)
    while .now < deadline {
        if let value = read() { return value }
        try? await Task.sleep(for: .milliseconds(20))
    }
    fatalError(description())
}

@MainActor private func runChecks() async throws {
    // The offset tuner centers on 1,100 Hz. A conventional Remote crop stays
    // inside the requested span. A monitor includes each intersecting bin.
    func crop(_ range: ClosedRange<Double>? = nil) -> RemoteSpectrumFrame? {
        RemoteSpectrumFrame.make(bins: [-80, -60, -40, -20], frequency: 1_000, mode: "AM",
                                 sequence: 1, sampleRate: 400, offset: 100, span: 350, range: range)
    }
    let standard = crop()!
    precondition(standard.lowerHz == 900 && standard.upperHz == 1_100 && standard.powers == [-80, -60])
    let slice = crop(1_095...1_205)!
    precondition(slice.lowerHz == 1_000 && slice.upperHz == 1_300 && slice.powers == [-60, -40, -20])
    precondition(crop(1_300...1_400) == nil)
    print("PASS conventional Remote bounds and off-center monitor bin edges")

    let tap = LiveDialBuffer(generation: 1, rate: 8)
    tap.append([1, 2])
    tap.append([3, 4])
    tap.append([5, 6])
    tap.append([7])
    precondition(tap.drain() == [3, 4, 5, 6] && tap.drain().isEmpty)
    tap.append([1, 2])
    try await Task.sleep(for: .milliseconds(300))
    precondition(tap.drain().isEmpty)
    print("PASS bounded stereo buffer drops oldest, partial and stale blocks")

    let rtl = RadioDevice(id: 0, name: "RTL-SDR", identity: "live-rtl")
    let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay RSP2pro", family: .sdrplay, identity: "live-rsp")
    let usb = Fixture(), other = Fixture()
    let backend = TestBackend(devices: [rtl, rsp], fixtures: [rtl.id: usb, rsp.id: other])
    let radio = ReceiverRadio(backend: backend, monitorAudio: false)
    radio.discover()
    await radio.waitUntilDiscoveryFinished()
    let suite = "LiveInputs-" + UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let root = FileManager.default.temporaryDirectory
    let fleet = DiscoveryFleet(root: root, preferences: prefs,
                               journal: SignalJournalStore(folder: root.appendingPathComponent("journal")))
    let session = RadioSession(radio: radio, preferences: prefs, pinDatabaseURL: root.appendingPathComponent("pins.sqlite"),
        transmissionFolder: root.appendingPathComponent("clips"), channelActivityURL: root.appendingPathComponent("activity.sqlite"),
        independentRadioFactory: { _ in radio.independentReceiver(monitorAudio: false) }, discoveryFleet: fleet)
    session.updateReceiverSelection(backend.devices)
    try await checkSettings(session, rtl, rsp, prefs)
    let desk = LiveReceiverInputs(), background = LiveReceiverInputs()
    precondition(desk.read(rtl, in: session, audio: true) == nil && usb.counts.opens == 0)
    radio.setRemoteAudioTap { _, _ in usb.receiveRemote() }
    let initial: UInt32 = 462_650_000
    radio.tune(initial, mode: .gmrsFM)
    radio.start(device: rtl.id, frequency: initial)
    let first = await waitFor("No desk spectrum: \(radio.snapshot().status)") {
        desk.read(rtl, in: session, audio: false)
    }
    precondition(first.frame.valid && first.frame.frequency == initial && first.frame.mode == ReceiverMode.gmrsFM.rawValue)
    precondition(first.audio.isEmpty && !first.audioAvailable && first.sampleRate == 48_000)
    precondition(background.read(rsp, in: session, audio: true) == nil && other.counts.opens == 0)
    let remoteStart = usb.remoteCount
    let audible = await waitFor("No live PCM") {
        desk.read(rtl, in: session, audio: true).flatMap { $0.audioAvailable && !$0.audio.isEmpty ? $0 : nil }
    }
    precondition(audible.audio.count.isMultiple(of: 2) && (2...24_000).contains(audible.audio.count))
    precondition(usb.remoteCount > remoteStart && usb.counts == (1, 1, false))
    // A subscription change must not let an in-flight block into the new dial.
    let held = radio.liveSnapshot(device: rtl.id, audio: true)!.dial!
    desk.stop()
    let fresh = radio.liveSnapshot(device: rtl.id, audio: true)!.dial!
    precondition(fresh !== held)
    usb.pause(true)
    try await Task.sleep(for: .milliseconds(50))
    _ = radio.scanTune(462_675_000, mode: .gmrsFM)
    precondition(desk.read(rtl, in: session, audio: true) == nil, "Previous spectrum escaped during a retune")
    usb.pause(false)
    let next = await waitFor("Expected new dial after retuning") { desk.read(rtl, in: session, audio: true) }
    precondition(next.frame.frequency == 462_675_000 && next.tuneEpoch != first.tuneEpoch)
    precondition(radio.liveSnapshot(device: rtl.id, audio: true)?.dial !== fresh)
    precondition(desk.read(rtl, in: session, audio: false)?.audio.isEmpty == true)
    radio.setAudioTap(epoch: radio.snapshot().tuneEpoch) { _, _ in }
    try await Task.sleep(for: .milliseconds(70))
    precondition(desk.read(rtl, in: session, audio: true)?.audioAvailable == false)
    precondition(radio.liveSnapshot(device: rtl.id, audio: true)?.dial == nil, "Decoder audio reached Live")
    radio.clearAudioTap()
    let phone = PhoneReceiverSession(device: rtl, radio: radio, antenna: .a)
    phone.owners.insert(UUID())
    session.phoneReceiverSessions[rtl.physicalIdentity] = phone
    precondition(desk.read(rtl, in: session, audio: true) != nil)
    phone.closing = true
    precondition(desk.read(rtl, in: session, audio: true) == nil)
    session.phoneReceiverSessions.removeAll()
    print("PASS passive desk/phone routing, independent Remote audio, opt-in, stop, retune and decoder isolation")

    var plan = ActivityMonitorPlan(name: "HF test", receiverID: rsp.physicalIdentity,
                                   receiverName: rsp.discoveryLabel, enabled: true)
    plan.isBandDiscovery = true
    plan.ranges = [.init(lower: 9_400_000, upper: 9_900_000, step: 0, mode: .shortwaveAM)]
    let manager = session.activityMonitors
    try manager.save(plan)
    manager.start()
    let band = await waitFor("No settled background band: \(manager.status)") {
        background.read(rsp, in: session, audio: true)
    }
    precondition(band.frame.lowerHz == 9_400_000 && band.frame.upperHz == 9_900_000)
    precondition(band.audio.isEmpty && !band.audioAvailable && other.counts == (1, 1, false))
    precondition(desk.read(rtl, in: session, audio: false)?.frame.frequency == next.frame.frequency)
    await manager.stop()
    fleet.notebook.waitForWrites()
    precondition(background.read(rsp, in: session, audio: true) == nil && other.counts.closed)
    precondition(usb.counts == (1, 2, false))
    print("PASS independent RTL-SDR and silent SDRplay monitoring with exact band edges and cleanup")

    usb.pause(true)
    try await Task.sleep(for: .milliseconds(1200))
    precondition(desk.read(rtl, in: session, audio: true) == nil)
    radio.stop()
    await radio.waitUntilStopped()
    precondition(desk.read(rtl, in: session, audio: true) == nil && usb.counts.closed)
    print("PASS stale and stopped hardware cannot supply a live frame")
}

@_cdecl("live_inputs_check_main")
func liveInputsCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        var finished = false
        Task { @MainActor in
            do { try await runChecks() } catch { fatalError("Unexpected error: \(error)") }
            finished = true
        }
        while !finished { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return 0
    }
}
