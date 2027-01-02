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
    private var sstv = 0
    private var closed = false
    private var paused = false

    var counts: (opens: Int, tunes: Int, closed: Bool) { lock.withLock { (opens, configurations, closed) } }
    var remoteCount: Int { lock.withLock { remote } }
    func receiveRemote() { lock.withLock { remote += 1 } }
    var sstvCount: Int { lock.withLock { sstv } }
    func receiveSSTV(_ samples: [Float], rate: Int) {
        precondition(rate == 48_000 && !samples.isEmpty && samples.count.isMultiple(of: 2))
        lock.withLock { sstv += 1 }
    }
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
    for mode in ReceiverMode.allCases {
        precondition(LiveAudioCodec.isBroadcast(mode.rawValue) == (mode == .broadcastFM || mode == .hdRadio))
    }
    precondition(ReceiverMode.broadcastFM.audioRate == 48_000 && ReceiverMode.hdRadio.audioRate == 44_100)
    print("PASS only Broadcast FM and HD Radio select stereo, including actual input rates")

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

    var trace = ReceiverSpectrumTrace()
    for (dbFS, bars) in [(Float(-101), 0), (-100, 1), (-85, 2), (-70, 3), (-55, 4), (-40, 5), (-30, 5), (-110, 0)] {
        trace.update([-115, -116, dbFS], smoothing: .raw, at: 1)
        precondition(trace.livePeak(at: 1)?.dbFS == dbFS && trace.livePeak(at: 1)?.bars == bars)
    }
    precondition(trace.livePeak(at: 2.21) == nil)
    trace.update([-80, -110, -40], smoothing: .smooth, at: 3)
    precondition(trace.livePeak(at: 3)?.dbFS == trace.bins.max())
    trace.update([], smoothing: .raw, at: 4)
    precondition(trace.livePeak(at: 4) == nil && SpectrumPeak(dbFS: .nan).bars == 0)
    print("PASS Receiver Desk threshold edges, rise, fall, smoothing and stale peak reset")

    let tap = LiveDialBuffer(generation: 1, rate: 6)
    tap.append([1, 2])
    tap.append([3, 4])
    tap.append([5, 6])
    tap.append([7])
    let latest = tap.drain()
    precondition(latest.samples == [3, 4, 5, 6] && latest.discardedFrames == 1 && tap.drain().samples.isEmpty)
    tap.append([1, 2])
    try await Task.sleep(for: .milliseconds(500))
    let stale = tap.drain()
    precondition(stale.samples.isEmpty && stale.discardedFrames == 1)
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
    // Foundation can retain the login session's temporary directory even
    // when the test script supplied a new TMPDIR. Never reuse a prior store.
    let scratch = ProcessInfo.processInfo.environment["TMPDIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    let root = (scratch ?? FileManager.default.temporaryDirectory)
        .appendingPathComponent("receiver-tests-" + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let fleet = DiscoveryFleet(root: root, preferences: prefs,
                               journal: SignalJournalStore(folder: root.appendingPathComponent("journal")))
    let session = RadioSession(radio: radio, preferences: prefs, pinDatabaseURL: root.appendingPathComponent("pins.sqlite"),
        transmissionFolder: root.appendingPathComponent("clips"), channelActivityURL: root.appendingPathComponent("activity.sqlite"),
        independentRadioFactory: { _ in radio.independentReceiver(monitorAudio: false) }, discoveryFleet: fleet)
    session.updateReceiverSelection(backend.devices)
    try await checkSettings(session, rtl, rsp, prefs)
    let desk = LiveReceiverInputs(), background = LiveReceiverInputs()
    precondition(desk.read(rtl, in: session, audio: true) == nil && usb.counts.opens == 0)
    precondition(!SSTVDeskInput.available(in: session))
    radio.setRemoteAudioTap { _, _ in usb.receiveRemote() }
    let initial: UInt32 = 462_650_000
    radio.tune(initial, mode: .gmrsFM)
    radio.start(device: rtl.id, frequency: initial)
    let first = await waitFor("No desk spectrum: \(radio.snapshot().status)") {
        desk.read(rtl, in: session, audio: false)
    }
    precondition(first.frame.valid && first.frame.frequency == initial && first.frame.mode == ReceiverMode.gmrsFM.rawValue)
    precondition(first.dial == nil && !first.audioAvailable && first.sampleRate == 48_000 && first.monitor == nil)
    precondition(background.read(rsp, in: session, audio: true) == nil && other.counts.opens == 0)
    precondition(SSTVDeskInput.label(in: session).contains("462.650 MHz"))
    radio.setAudio(volume: 0, muted: true)
    var sstvEnded = false
    let sstv = SSTVDeskInput(session: session, receive: { usb.receiveSSTV($0, rate: $1) },
                             ended: { sstvEnded = true })!
    precondition(SSTVDeskInput(session: session, receive: { _, _ in }, ended: {}) == nil)
    let remoteStart = usb.remoteCount
    let audible: [Float] = await waitFor("No live PCM") {
        guard let samples = desk.read(rtl, in: session, audio: true)?.dial?.drain().samples,
              !samples.isEmpty else { return nil }
        return samples
    }
    precondition(audible.count.isMultiple(of: 2) && (2...43_200).contains(audible.count))
    precondition(usb.remoteCount > remoteStart && usb.sstvCount > 0 && usb.counts == (1, 1, false))
    // A subscription change must not let an in-flight block into the new dial.
    let held = radio.liveSnapshot(device: rtl.id, audio: true)!.dial!
    desk.stop()
    let fresh = radio.liveSnapshot(device: rtl.id, audio: true)!.dial!
    precondition(fresh !== held)
    usb.pause(true)
    try await Task.sleep(for: .milliseconds(50))
    let priorSSTV = usb.sstvCount
    _ = radio.scanTune(462_675_000, mode: .gmrsFM)
    precondition(desk.read(rtl, in: session, audio: true) == nil, "Previous spectrum escaped during a retune")
    usb.pause(false)
    let next = await waitFor("Expected new dial after retuning") { desk.read(rtl, in: session, audio: true) }
    precondition(next.frame.frequency == 462_675_000 && next.tuneEpoch != first.tuneEpoch)
    _ = await waitFor("SSTV did not detach on retune") { sstvEnded ? true : nil }
    precondition(usb.sstvCount == priorSSTV, "New tuning reached previous SSTV decode")
    let replacement = SSTVDeskInput(session: session, receive: { usb.receiveSSTV($0, rate: $1) },
                                    ended: { fatalError("Manual stop should not report an interruption") })!
    sstv.stop()
    _ = await waitFor("Previous stop detached replacement SSTV tap") { usb.sstvCount > priorSSTV ? true : nil }
    replacement.stop()
    let remoteAfterStop = usb.remoteCount
    _ = await waitFor("Stopping SSTV interrupted the remote relay") { usb.remoteCount > remoteAfterStop ? true : nil }
    precondition(radio.liveSnapshot(device: rtl.id, audio: true)?.dial !== fresh)
    precondition(desk.read(rtl, in: session, audio: false)?.audioAvailable == false)
    radio.setAudioTap(epoch: radio.snapshot().tuneEpoch) { _, _ in }
    precondition(!SSTVDeskInput.available(in: session))
    try await Task.sleep(for: .milliseconds(70))
    precondition(desk.read(rtl, in: session, audio: true)?.audioAvailable == false)
    precondition(radio.liveSnapshot(device: rtl.id, audio: true)?.dial == nil, "Decoder audio reached Live")
    radio.clearAudioTap()
    print("PASS SSTV receives muted desk PCM alongside Remote and Live, detaches on retune and excludes decoder audio")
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
    precondition(band.dial == nil && !band.audioAvailable && other.counts == (1, 1, false))
    let visit = await waitFor("Missing live monitoring state") {
        background.read(rsp, in: session, audio: true)?.monitor
    }
    precondition(visit.state == .hold && visit.signalsHz.isEmpty)
    precondition(desk.read(rtl, in: session, audio: false)?.monitor == nil)
    precondition(desk.read(rtl, in: session, audio: false)?.frame.frequency == next.frame.frequency)
    await manager.stop()
    fleet.notebook.waitForWrites()
    precondition(background.read(rsp, in: session, audio: true) == nil && other.counts.closed)
    precondition(usb.counts == (1, 2, false))
    print("PASS independent RTL-SDR and silent SDRplay monitoring with exact band edges and cleanup")

    usb.pause(true)
    try await Task.sleep(for: .milliseconds(1200))
    precondition(desk.read(rtl, in: session, audio: true) == nil)
    precondition(!SSTVDeskInput.available(in: session))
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
