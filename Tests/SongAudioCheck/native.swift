import Foundation
@testable import SkywaveSDR

private enum CheckFailure: Error, CustomStringConvertible {
    case failed(String)
    var description: String { switch self { case .failed(let message): message } }
}

private func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw CheckFailure.failed(message) }
}

/// Generated RF, not a recording: a 1.2 kHz tone in either a baseband FM
/// carrier or an AM carrier 128 kHz below the configured capture center.
private final class ToneConnection: IQReceiverConnection, @unchecked Sendable {
    enum Signal { case fm, am }
    private let lock = NSLock()
    private let table: [UInt8]
    private var sampleIndex = 0
    private var cancelled = false
    private var opens = 0
    private var closes = 0
    private var configurations: [(UInt32, UInt32)] = []
    private var hardwareWrites: [ReceiverHardwareFilters] = []

    init(signal: Signal) {
        let rate = 2_048_000.0
        var phase = 0.0
        var bytes: [UInt8] = []
        // 1200 / 2048000 = 3 / 5120; this RF table is exactly periodic.
        for sample in 0..<5120 {
            let tone = sin(2 * Double.pi * 1200 * Double(sample) / rate)
            let amplitude: Double
            switch signal {
            case .fm:
                phase += 2 * Double.pi * 25_000 * tone / rate
                amplitude = 0.6
            case .am:
                phase = -2 * Double.pi * 128_000 * Double(sample) / rate
                amplitude = 0.45 * (1 + 0.35 * tone)
            }
            bytes.append(UInt8(max(0, min(255, 127.5 + 128 * amplitude * cos(phase)))))
            bytes.append(UInt8(max(0, min(255, 127.5 + 128 * amplitude * sin(phase)))))
        }
        table = bytes
    }

    func markOpened() { lock.withLock { opens += 1 } }
    func configure(frequency: UInt32, sampleRate: UInt32) throws {
        lock.withLock { configurations.append((frequency, sampleRate)) }
    }
    func applyHardwareFilters(_ settings: ReceiverHardwareFilters) throws {
        lock.withLock { hardwareWrites.append(settings) }
    }
    func read(_ receive: @escaping (UnsafeMutablePointer<UInt8>, Int) -> Bool) throws {
        while !lock.withLock({ cancelled }) {
            var bytes = [UInt8](repeating: 0, count: 65_536)
            for pair in stride(from: 0, to: bytes.count, by: 2) {
                let offset = (sampleIndex % 5120) * 2
                bytes[pair] = table[offset]
                bytes[pair + 1] = table[offset + 1]
                sampleIndex += 1
            }
            if !bytes.withUnsafeMutableBufferPointer({ receive($0.baseAddress!, $0.count) }) { return }
            Thread.sleep(forTimeInterval: 0.002)
        }
    }
    func cancel() { lock.withLock { cancelled = true } }
    func close() { lock.withLock { closes += 1 } }
    func counts() -> (opens: Int, closes: Int, configurations: Int) {
        lock.withLock { (opens, closes, configurations.count) }
    }
    func filters() -> [ReceiverHardwareFilters] { lock.withLock { hardwareWrites } }
    func center() -> UInt32? { lock.withLock { configurations.last?.0 } }
}

private struct ToneBackend: IQReceiverBackend {
    let connection: ToneConnection
    func discover() throws -> [RadioDevice] { [] }
    func open(device: UInt32, antenna: ReceiverAntenna) throws -> any IQReceiverConnection {
        connection.markOpened()
        return connection
    }
}

private final class AudioProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var frames: [SongAudioFrame] = []
    private var remote: [([Float], Int)] = []
    private var totalSongBlocks = 0
    private var totalRemoteBlocks = 0

    func song(_ frame: SongAudioFrame) {
        lock.withLock {
            totalSongBlocks += 1
            if frames.count < 256 { frames.append(frame) }
        }
    }
    func relay(_ samples: [Float], rate: Int) {
        lock.withLock {
            totalRemoteBlocks += 1
            if remote.count < 256 { remote.append((samples, rate)) }
        }
    }
    func snapshot() -> (frames: [SongAudioFrame], remote: [([Float], Int)], songCount: Int, remoteCount: Int) {
        lock.withLock { (frames, remote, totalSongBlocks, totalRemoteBlocks) }
    }
}

@MainActor
private func waitFor(_ message: String, _ predicate: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(20)
    while !predicate() {
        if Date() >= deadline { throw CheckFailure.failed("Timed out: \(message)") }
        try await Task.sleep(for: .milliseconds(20))
    }
}

private func energy(_ frames: [SongAudioFrame]) -> Double {
    let samples = frames.flatMap(\.samples).suffix(24_000)
    return samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(max(samples.count, 1))
}

@MainActor
private func runTone(mode: ReceiverMode, notch: Bool, lifecycle: Bool) async throws -> Double {
    let connection = ToneConnection(signal: mode == .broadcastFM ? .fm : .am)
    let radio = ReceiverRadio(backend: ToneBackend(connection: connection), monitorAudio: false)
    let probe = AudioProbe()
    var filters = ReceiverSignalSettings()
    filters.audio.manualNotch = notch
    filters.audio.notchFrequency = 1200
    filters.hardware.bandwidth = 300_000
    radio.setSignalControls(filters)
    radio.setMode(mode)
    radio.setForceMono(true)
    radio.setAudio(volume: 0, muted: true)
    radio.setSongAudioTap { probe.song($0) }
    radio.setRemoteAudioTap { probe.relay($0, rate: $1) }
    let frequency: UInt32 = mode == .broadcastFM ? 101_100_000 : 1_000_000
    radio.start(device: 0, frequency: frequency)
    defer { radio.stop() }
    try await waitFor("\(mode.rawValue) PCM") {
        let captured = probe.snapshot()
        return captured.frames.reduce(0) { $0 + $1.samples.count } >= 72_000
            && captured.remote.count >= captured.frames.count
    }
    let captured = probe.snapshot()
    let generation = radio.songAudioState()!.generation
    try check(captured.frames.allSatisfy {
        $0.sampleRate == 48_000 && $0.samples.count.isMultiple(of: 2)
            && $0.frequency == frequency && $0.mode == mode && $0.program == 0
            && $0.generation == generation && $0.samples.allSatisfy(\.isFinite)
    }, "Song frames must carry actual stereo PCM rate, tuning, mode and generation")
    let pairedCount = min(captured.frames.count, captured.remote.count)
    try check(pairedCount > 0 && (0..<pairedCount).allSatisfy {
        captured.frames[$0].samples == captured.remote[$0].0 && captured.remote[$0].1 == 48_000
    }, "Song capture and remote relay must receive the identical decoded PCM blocks")
    try check(connection.counts().opens == 1 && connection.counts().configurations == 1,
              "Adding song capture must not open or reconfigure a receiver")
    try check(connection.filters().contains { $0.bandwidth == 300_000 },
              "Song capture must preserve requested listening hardware filters")
    let measuredEnergy = energy(captured.frames)

    if lifecycle {
        let suite = "SignalID-" + UUID().uuidString
        let prefs = UserDefaults(suiteName: suite)!
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            prefs.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let session = RadioSession(radio: radio, preferences: prefs, pinDatabaseURL: folder.appendingPathComponent("pins"),
                                   transmissionFolder: folder)
        let desk = SignalIDDesk()
        desk.useDial(session)
        desk.start(session)
        try await waitFor("Signal ID and remote audio together") {
            desk.measurements.seconds > 0 && probe.snapshot().remoteCount > captured.remoteCount
        }
        desk.finish()
        try await waitFor("Signal ID in-memory comparison clip") { desk.clip != nil }
        try check(desk.clip?.starts(with: Data("RIFF".utf8)) == true, "capture must be WAV")
        desk.start(session)
        desk.clear()
        try check(!desk.analyzing && desk.clip == nil && radio.snapshot().receiving, "closing analysis must preserve listening")
        desk.useDial(session)
        desk.start(session)
        session.radio = radio.independentReceiver()
        try await waitFor("receiver switch invalidation") { !desk.analyzing && desk.observation == nil }
        session.radio = radio
        desk.useDial(session)
        desk.start(session)
        try check(connection.counts().opens == 1 && connection.counts().configurations == 1,
                  "Signal ID must never open or retune the source")
        radio.selectHDProgram(1)
        let programGeneration = radio.songAudioState()!.generation
        try check(programGeneration != generation, "Program selection must immediately invalidate old source generation")
        radio.selectHDProgram(0)
        let newFrequency = frequency + 100_000
        let previous = radio.songAudioState()!.generation
        radio.tune(newFrequency)
        let retuning = radio.songAudioState()!
        try check(retuning.generation != previous && retuning.frequency == newFrequency,
                  "Retuning must immediately invalidate old source generation")
        try await waitFor("PCM at the new frequency") {
            probe.snapshot().frames.contains { $0.frequency == newFrequency && $0.generation == radio.songAudioState()?.generation }
        }
        try check(connection.counts().opens == 1, "Retuning must reuse the same hardware connection")
        try await waitFor("discard old Signal ID results after retuning") {
            !desk.analyzing && desk.observation == nil && desk.measurements.rows.isEmpty
        }

        radio.setScanMuted(true)
        try check(radio.songAudioState()?.available == false, "Scan-muted audio must be unavailable to recognition")
        try await Task.sleep(for: .milliseconds(100))
        let scanCount = probe.snapshot().songCount
        try await Task.sleep(for: .milliseconds(160))
        try check(probe.snapshot().songCount == scanCount, "Scan muting must suppress song PCM")
        radio.setScanMuted(false)
        try await waitFor("capture after scan muting ends") { probe.snapshot().songCount > scanCount }

        radio.setRFMeasurement(true)
        try check(radio.songAudioState()?.available == false, "RF measurement must make recognition unavailable")
        try await Task.sleep(for: .milliseconds(100))
        let measuredCount = probe.snapshot().songCount
        try await Task.sleep(for: .milliseconds(160))
        try check(probe.snapshot().songCount == measuredCount, "RF measurement must suppress song PCM")
        radio.setRFMeasurement(false)
        try await waitFor("capture after RF measurement ends") { probe.snapshot().songCount > measuredCount }

        radio.setSongAudioTap(nil)
        try await Task.sleep(for: .milliseconds(100))
        let detached = probe.snapshot()
        try await waitFor("remote relay after song capture detaches") { probe.snapshot().remoteCount >= detached.remoteCount + 3 }
        try check(probe.snapshot().songCount == detached.songCount,
                  "Detaching recognition must stop song capture without stopping the remote relay")
        let beforeStop = radio.songAudioState()!.generation
        radio.stop()
        let stopping = radio.songAudioState()!
        try check(stopping.generation != beforeStop && !stopping.available,
                  "Stopping must immediately invalidate song source availability and generation")
    }
    radio.stop()
    await radio.waitUntilStopped()
    try check(connection.counts().closes == 1, "The single receiver connection must close cleanly")
    return measuredEnergy
}

// A wanted 1 kHz tone and a station 5 kHz up with a sideband at +3 kHz.
private func checkShortwaveFilter() throws {
    var block: [UInt8] = []
    for n in 0..<2048 {
        let t = Double(n) * 2 * Double.pi / 2048
        let wanted = 0.50 + 0.12 * sin(t)
        let adjacent = 0.18 + 0.12 * sin(2 * t)
        let i = wanted * cos(-128 * t) + adjacent * cos(-123 * t)
        let q = wanted * sin(-128 * t) + adjacent * sin(-123 * t)
        block.append(UInt8(127.5 + 128 * i))
        block.append(UInt8(127.5 + 128 * q))
    }
    let iq = Array(Array(repeating: block, count: 150).joined())
    var decoder = FMDemodulator(mode: .shortwaveAM, frequency: 9_580_000)
    func amplitudes(_ width: Int?) -> (wanted: Double, adjacent: Double) {
        decoder.setDeskBandwidth(width)
        let audio = decoder.process(iq, count: iq.count)
        func tone(_ khz: Double) -> Double {
            var real = 0.0, imag = 0.0
            for n in 0..<2400 {
                let value = Double(audio[audio.count - 4800 + 2 * n])
                let phase = Double(n) * 2 * Double.pi * khz / 48
                real += value * cos(phase)
                imag += value * sin(phase)
            }
            return hypot(real, imag) / 1200
        }
        return (tone(1), tone(3))
    }
    // Let the envelope detector's 100 ms carrier estimate settle before comparing levels.
    for _ in 0..<3 { _ = decoder.process(iq, count: iq.count) }
    let normal = amplitudes(nil), narrow = amplitudes(4_000), reset = amplitudes(nil)
    try check(normal.adjacent > 0.01 && narrow.adjacent < normal.adjacent * 0.1, "Adjacent station rejection")
    try check(narrow.wanted > 0.1 && narrow.wanted > normal.wanted * 0.85, "Wanted tone lost")
    try check(reset.adjacent > normal.adjacent * 0.85, "Default AM passband did not return")
    print("PASS: Narrowing from 8 to 4 kHz reduced adjacent audio by \(Int(20 * log10(normal.adjacent / narrow.adjacent))) dB and preserved the wanted tone")
}

@MainActor
private func checkShortwave() async throws {
    let suite = "Shortwave-" + UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    let connection = ToneConnection(signal: .am)
    let radio = ReceiverRadio(backend: ToneBackend(connection: connection), monitorAudio: false)
    defer {
        radio.stop()
        prefs.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
    }
    let session = RadioSession(radio: radio, preferences: prefs, pinDatabaseURL: folder.appendingPathComponent("pins"),
                               transmissionFolder: folder)
    let mode = ReceiverMode.shortwaveAM
    let dial: UInt32 = 9_580_000
    let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "RSP", family: .sdrplay)
    for hz: UInt32 in [1_699_999, 1_700_000, dial, 30_000_000, 30_000_001] {
        let allowed = (1_700_000...30_000_000).contains(hz)
        try check((session.receptionIssue(hz, mode: mode, receiver: rsp, antenna: .a) == nil) == allowed, "Dial limits")
        let view = WaterfallViewport(frequency: hz, offset: mode.tunerOffset, rate: mode.radioRate,
                                     mode: mode, bins: 8192, zoom: 16)
        try check((view != nil) == allowed, "Waterfall bounds")
        if let view {
            try check(view.visible.contains(Double(hz)) && view.visible.lowerBound >= 1_700_000
                      && view.visible.upperBound <= 30_000_000, "Clipped waterfall")
        }
    }
    try check(session.receptionIssue(29_872_000, mode: mode, receiver: rsp, antenna: .highZ) == nil
              && session.receptionIssue(29_872_001, mode: mode, receiver: rsp, antenna: .highZ) != nil, "High-Z offset")
    try check(session.deskStep(for: mode) == 5_000 && mode.deskSteps == [1_000, 5_000], "Shortwave steps")
    session.setDeskStep(1_000, for: mode)
    session.setDeskStep(10_000, for: mode)
    try check(session.deskStep(for: mode) == 1_000 && session.deskStep(for: .broadcastAM) == 10_000, "Step isolation")
    session.setDeskBandwidth(6_000, for: mode)
    session.setDeskBandwidth(16_000, for: mode)
    try check(session.deskBandwidth(for: mode) == 6_000 && session.deskBandwidth(for: .broadcastAM) == nil, "Width isolation")
    session.setDeskBandwidth(nil, for: mode)
    try check(session.deskBandwidth(for: mode) == nil && mode.defaultDeskBandwidth(at: dial) == 8_000, "Width reset")
    func listing(_ modulation: String) -> ReceiverMode? {
        ShortwaveBroadcast(id: 1, frequency: dial, startMinute: 0, endMinute: 60, firstDay: .now, lastDay: .now,
                           weekdays: "1", broadcaster: "Test", site: "", languages: [], target: "", zones: [],
                           modulation: modulation).mode
    }
    try check(listing("D") == mode && listing("T") == .amateurUSB && listing("N") == nil, "Guide mode selection")
    let probe = AudioProbe()
    radio.setRemoteAudioTap { probe.relay($0, rate: $1) }
    session.listen(dial, mode: mode)
    try await waitFor("Shortwave waterfall and audio") {
        radio.snapshot().activitySpectrum.count == 8192 && probe.snapshot().remoteCount >= 16
    }
    try check(connection.center() == dial + 128_000 && radio.snapshot().tunedFrequency == dial, "Capture offset")
    session.updateReceiverSelection([RadioDevice(id: session.selectedDevice, name: "Test SDR")])
    let router = IPhoneReceiverRouter(session: session, findPorts: { [] }, findAudio: { [] })
    try check(router.modes(nil).contains(mode.rawValue), "Phone mode advertisement")
    let desk = SignalIDDesk()
    var detector = WaterfallDetector()
    let snapshot = radio.snapshot()
    detector.receive(snapshot, rows: [snapshot.activitySpectrum], sensitivity: .normal)
    let station = detector.active.first { abs($0.frequency - Double(dial)) <= 1_500 }
    try check(station != nil, "Waterfall detection must find the generated shortwave station")
    if let station {
        let journal = SignalJournalStore(folder: folder.appendingPathComponent("capture"))
        let hunt = SignalHunt(preferences: prefs, store: HuntReportStore(url: folder.appendingPathComponent("activity.json")), journal: journal)
        await hunt.prepare(using: HuntIndex())
        hunt.autoRecord = true
        hunt.watch(dial, name: "Demo")
        hunt.overnight.start(session: session, hunt: hunt, deadline: Date().addingTimeInterval(3.2))
        try check(hunt.overnight.holdingAwake && hunt.overnight.running, "Acquire the overnight idle sleep hold")
        let stamp = Date()
        detector.receive(snapshot, rows: [snapshot.activitySpectrum], sensitivity: .normal, now: stamp.addingTimeInterval(1.1))
        hunt.update(detector, session: session, now: stamp.addingTimeInterval(1.1))
        try check(hunt.recording != nil, "Auto record the watched station on the dial")
        let remoteCount = probe.snapshot().remoteCount
        desk.inspectDetection(session, signal: station, measurements: detector.measurement(for: station), live: true)
        try check(desk.observation?.live == true && desk.measurements.waterfallBinHz == 250, "Inspect the live detection")
        desk.start(session)
        try await waitFor("Analyze from a waterfall detection") { desk.measurements.seconds > 0 }
        try await waitFor("Remote audio alongside the hunt") { probe.snapshot().remoteCount > remoteCount }
        hunt.finishRecording()
        try await waitFor("Recorded discovery") { hunt.report.events.first?.discovery != nil }
        let media = try await journal.media(hunt.report.events.first!.discovery!)
        try check(media.clip?.starts(with: Data("RIFF".utf8)) == true && !media.rows.isEmpty, "Recording must include stereo WAV and waterfall")
        try check(hunt.overnight.report?.clips == 1, "Count saved audio only after writing")
        try await waitFor("Overnight timer") { !hunt.overnight.running }
        try check(!hunt.overnight.holdingAwake && !hunt.enabled && !hunt.autoRecord && radio.snapshot().receiving,
                  "Deadline releases sleep hold and stops discovery without stopping the radio")
        try check(hunt.overnight.report?.completion == "Timer finished", "Finish the morning report")
        print("PASS: Overnight timer, sleep assertion, auto capture and independent listening")
        print("PASS: Auto-recorded watched channel alongside Signal ID and remote audio")
        let id = desk.observation?.id
        desk.inspectDetection(session, signal: station, measurements: detector.measurement(for: station), live: false)
        try check(desk.analyzing && desk.observation?.id == id, "A second click must preserve active analysis")
        desk.clear()
        try check(connection.counts().opens == 1 && connection.counts().configurations == 1,
                  "Detection, inspection and analysis must share the original stream")
        print("PASS: Live waterfall detection, inspection, analysis and original receiver ownership")
    }
    desk.useDial(session)
    let entry = SignalReference(name: "Amplitude Modulation (AM)", source: folder, details: "",
        frequencies: [153_000, 137_000_000], widths: [10_000], modes: ["AM"], modulations: [], categories: ["HF"],
        location: "", acf: "", picture: nil, audio: nil)
    try check(desk.observation?.mode == "AM" && entry.shortwaveTarget(desk.observation) == Double(dial)
              && entry.receiverMode(dial) == mode && entry.receiverMode(810_000) == .broadcastAM, "Signal ID routing")
    desk.start(session)
    try await waitFor("Shortwave Signal ID") { desk.measurements.seconds > 0 }
    desk.finish()
    try await waitFor("Shortwave comparison audio") { desk.clip != nil }
    let pcm = probe.snapshot().remote.flatMap { $0.0 }.suffix(12_000)
    let mono = stride(from: pcm.startIndex, to: pcm.endIndex, by: 2).map { pcm[$0] }
    let crossings = zip(mono, mono.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
    try check(abs(Double(crossings) * 48_000 / Double(mono.count) - 1_200) < 12, "Shortwave audio pitch")
    try check(connection.counts().configurations == 1, "Signal ID retuned receiver")
    radio.stop()
    await radio.waitUntilStopped()
    print("PASS: Shortwave AM limits, steps, filter settings, guide, waterfall, Signal ID, 1.2 kHz audio and remote mode")
}

@_cdecl("song_audio_native_main")
func songAudioNativeMain() -> Int32 {
    MainActor.assumeIsolated {
        var result: Int32 = 1
        var finished = false
        Task { @MainActor in
            defer { finished = true }
            do {
                try checkShortwaveFilter()
                try await checkShortwave()
                for mode in [ReceiverMode.broadcastFM, .broadcastAM] {
                    let plain = try await runTone(mode: mode, notch: false, lifecycle: mode == .broadcastAM)
                    let filtered = try await runTone(mode: mode, notch: true, lifecycle: false)
                    try check(plain > 0.000_001, "Muted \(mode.rawValue) must still supply nonzero recognition PCM")
                    try check(filtered < plain * 0.15,
                              "Song capture must leave the actual listening notch active (\(mode.rawValue): \(filtered) / \(plain))")
                    print("PASS: \(mode.rawValue) production PCM, pre-volume/mute capture, independent remote relay, preserved listening filters")
                }
                print("PASS: source generations on retune/program/stop; scan/RF suppression; remote relay survives recognition removal; no hardware/audio output/network")
                result = 0
            } catch {
                fputs("FAIL: \(error)\n", stderr)
            }
        }
        while !finished { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        return result
    }
}
