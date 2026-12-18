import Foundation
@testable import SkywaveSDR

private enum CheckFailure: Error, CustomStringConvertible {
    case failed(String)
    var description: String { switch self { case .failed(let message): message } }
}

func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw CheckFailure.failed(message) }
}

/// Generated RF, not a recording: a 1.2 kHz tone in either a baseband FM
/// carrier or an AM carrier 128 kHz below the configured capture center.
private final class ToneConnection: IQReceiverConnection, @unchecked Sendable {
    enum Signal { case fm, am }
    private let lock = NSLock()
    private let table: [UInt8]
    private var noiseOnly = false
    // A repeatable empty channel with audible hiss, so a zero-filled input
    // cannot make a broken listening gate appear to pass.
    private static let noise: [UInt8] = {
        var seed: UInt32 = 0x51_47_4E_4C
        return (0..<65_536).map { _ in
            seed = seed &* 1_664_525 &+ 1_013_904_223
            return 112 + UInt8(seed >> 27)
        }
    }()
    private var sampleIndex = 0
    private var cancelled = false
    private var opens = 0
    private var closes = 0
    private var configurations: [(UInt32, UInt32)] = []
    private var hardwareWrites: [ReceiverHardwareFilters] = []

    init(signal: Signal, amOffset: Double = -128_000) {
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
                phase = 2 * Double.pi * amOffset * Double(sample) / rate
                amplitude = 0.45 * (1 + 0.35 * tone)
            }
            bytes.append(UInt8(max(0, min(255, 127.5 + 128 * amplitude * cos(phase)))))
            bytes.append(UInt8(max(0, min(255, 127.5 + 128 * amplitude * sin(phase)))))
        }
        table = bytes
    }

    func markOpened() { lock.withLock { opens += 1 } }
    func setNoiseOnly(_ enabled: Bool) { lock.withLock { noiseOnly = enabled } }
    func configure(frequency: UInt32, sampleRate: UInt32) throws {
        lock.withLock { configurations.append((frequency, sampleRate)) }
    }
    func applyHardwareFilters(_ settings: ReceiverHardwareFilters) throws {
        lock.withLock { hardwareWrites.append(settings) }
    }
    func read(_ receive: @escaping (UnsafeMutablePointer<UInt8>, Int) -> Bool) throws {
        while !lock.withLock({ cancelled }) {
            var bytes: [UInt8]
            if lock.withLock({ noiseOnly }) {
                bytes = Self.noise
            } else {
                bytes = [UInt8](repeating: 0, count: 65_536)
                for pair in stride(from: 0, to: bytes.count, by: 2) {
                    let offset = (sampleIndex % 5120) * 2
                    bytes[pair] = table[offset]
                    bytes[pair + 1] = table[offset + 1]
                    sampleIndex += 1
                }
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

/// Match each phone audio block to the raw Signal ID tap on the same IQ read.
/// Require several blocks after the gain ramp to rule out momentary dropouts.
private final class SquelchProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var rawCount = 0
    private var audible = 0
    private var silent = 0

    func signalID(_ samples: [Float]) {
        lock.withLock { rawCount = samples.contains { abs($0) > 0.000_01 } ? samples.count : 0 }
    }
    func phone(_ samples: [Float]) {
        lock.withLock {
            let paired = rawCount > 0 && rawCount == samples.count
            rawCount = 0
            audible = paired && samples.contains { abs($0) > 0.000_01 } ? audible + 1 : 0
            silent = paired && samples.allSatisfy { abs($0) < 0.000_001 } ? silent + 1 : 0
        }
    }
    func matches(open: Bool) -> Bool {
        lock.withLock { (open ? audible : silent) >= 8 }
    }
}

@MainActor
private func checkWeatherSquelch() async throws {
    let connection = ToneConnection(signal: .fm)
    connection.setNoiseOnly(true)
    let radio = ReceiverRadio(backend: ToneBackend(connection: connection), monitorAudio: false)
    let probe = SquelchProbe()
    radio.suspendDeskControls(true)
    radio.setMode(.weather)
    radio.setAudioTap(epoch: 0) { samples, _ in probe.signalID(samples) }
    radio.setRemoteAudioTap { samples, _ in probe.phone(samples) }
    radio.setListeningSquelch([ReceiverMode.weather.rawValue: ReceiverSquelchSettings(mode: .adaptive)])
    radio.start(device: 0, frequency: 162_550_000)
    defer { radio.stop() }
    try await waitFor("Quiet NOAA playback with live recording and alert input") {
        probe.matches(open: false) && !radio.snapshot().activitySpectrum.isEmpty
    }
    radio.setListeningSquelch([:])
    try await waitFor("Live NOAA squelch bypass") { probe.matches(open: true) }
    radio.stop()
    await radio.waitUntilStopped()
    print("PASS: NOAA alert and recording tap keeps receiving audio while listening squelch is closed")
}

@MainActor
private func checkListeningSquelch(_ mode: ReceiverMode) async throws {
    let connection = ToneConnection(signal: mode == .broadcastFM ? .fm : .am)
    connection.setNoiseOnly(true)
    let radio = ReceiverRadio(backend: ToneBackend(connection: connection), monitorAudio: false)
    let probe = SquelchProbe()
    radio.setMode(mode)
    radio.setForceMono(true)
    radio.setRemoteAudioTap { samples, _ in probe.phone(samples) }
    radio.setListeningSquelch([mode.rawValue: ReceiverSquelchSettings(mode: .adaptive, threshold: 12, margin: 6)])
    radio.start(device: 0, frequency: mode == .broadcastFM ? 101_100_000 : 9_580_000)
    defer { radio.stop() }
    // Committing a tune on the receiver queue advances the source generation.
    try await waitFor("First \(mode.rawValue) squelch frame") { !radio.snapshot().spectrum.isEmpty }
    let generation = radio.songAudioState()!.generation
    radio.observeSignalID(generation) { _, samples in probe.signalID(samples) }

    @MainActor func expect(_ open: Bool, _ message: String) async throws {
        let frame = radio.snapshot().frame
        try await waitFor("\(mode.rawValue) squelch \(message)") {
            let state = radio.snapshot()
            return state.frame > frame && !state.spectrum.isEmpty && state.squelchOpen == open
                && probe.matches(open: open)
        }
    }

    try await expect(false, "rejects empty channel while Signal ID continues")
    connection.setNoiseOnly(false)
    try await expect(true, "opens on a carrier")
    connection.setNoiseOnly(true)
    try await expect(false, "closes after carrier loss")
    radio.setListeningSquelch([mode.rawValue: ReceiverSquelchSettings(mode: .off)])
    try await expect(true, "bypasses live on the same noise")
    radio.setListeningSquelch([mode.rawValue: ReceiverSquelchSettings(mode: .manual, threshold: 18, margin: 6)])
    try await expect(false, "closes on a manual threshold")
    connection.setNoiseOnly(false)
    try await expect(true, "opens above the manual threshold")
    connection.setNoiseOnly(true)
    try await expect(false, "closes below the manual threshold")
    try check(connection.counts().configurations == 1 && radio.songAudioState()?.generation == generation,
              "Live squelch changes must preserve the tuning and Signal ID source")

    radio.tune(1_000_000, mode: .broadcastAM)
    try await waitFor("Broadcast AM retune") {
        let state = radio.snapshot()
        return state.mode == .broadcastAM && state.tunedFrequency == 1_000_000 && !state.spectrum.isEmpty
    }
    radio.observeSignalID(radio.songAudioState()!.generation) { _, samples in probe.signalID(samples) }
    try await expect(true, "uses the independent default on a mode change")
    radio.stop()
    await radio.waitUntilStopped()
    print("PASS: \(mode.rawValue) manual and adaptive listening squelch, independent mode defaults, ungated Signal ID")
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

    if mode == .broadcastFM {
        try check(radio.snapshot().exploreSpectrum.isEmpty, "Explore spectrum starts off")
        let original = radio.settings()
        radio.setExploring(true)
        try await waitFor("Explore WFM detail") { radio.snapshot().exploreSpectrum.count == 8192 }
        try check(radio.snapshot().activitySpectrum.isEmpty && radio.settings().frequency == original.frequency &&
                  radio.settings().mode == original.mode && radio.songAudioState()?.generation == generation,
                  "Suggestion data does not change discovery bins, audio generation, mode or dial")
        radio.setExploring(false)
        let frame = radio.snapshot().frame
        try await waitFor("Stop WFM detail") { radio.snapshot().frame > frame + 1 && radio.snapshot().exploreSpectrum.isEmpty }
        print("PASS: high-resolution Explore spectrum is opt-in and leaves WFM and Discovery unchanged")
    }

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

private func checkTrainingPeak(_ sample: TrainingSample, hz: Double) throws {
    guard let detail = sample.detail, let peak = detail.levels.indices.max(by: { detail.levels[$0] < detail.levels[$1] }) else {
        throw CheckFailure.failed("Missing fine RF detail")
    }
    try check(detail.binHz == 7.8125 && detail.levels.count == 513 && detail.levels.allSatisfy(\.isFinite),
              "Bounded, finite spectrum at the actual capture rate")
    try check(detail.lowerHz + Double(peak) * detail.binHz == hz && detail.levels[peak] > -12,
              "Map the signed RF offset to the correct absolute frequency")
}

private func checkOffDialDetail(_ folder: URL) async throws {
    let store = TrainingStore(root: folder.appendingPathComponent("detail"))
    let state = RadioSnapshot(tunedFrequency: 9_580_000, mode: .shortwaveAM, tunerOffset: 128_000)
    let center = state.tunedFrequency + state.tunerOffset
    // Complex tone at +Fs/4. Put the observation a few bins away from the
    // peak, as it would be with a coarse initial waterfall measurement.
    let hz = Double(center) + Double(state.inputRate) / 4
    let target = SignalObservation(snapshot: state, rows: [], frequency: hz - 75, frozen: true, device: 0, generation: nil)
    let cycle: [UInt8] = [255, 128, 128, 255, 0, 128, 128, 0]
    let block = Array(repeating: cycle, count: 8192).flatMap { $0 }
    var measurements = SignalMeasurements()
    measurements.rows = [[-83, -35, -85]]
    let media = SignalDiscoveryMedia(target: target, measurements: measurements, clip: nil)
    for (blocks, cancel) in [(9, false), (9, true), (7, false)] {
        let entry = SignalDiscovery(target: target, measurements: measurements, filter: nil, suggestions: [])
        let tap = TrainingTap(audioRate: 0, includeIQ: false, fineDetail: true)
        for _ in 0..<blocks { tap.append(block, [0.1, -0.1]) }
        if cancel { tap.cancelDetail() }
        try await store.save(entry, media: media, tap: tap, run: nil, center: center, rate: state.inputRate, reserveGB: 0)
        guard let item = try await store.list().samples.first(where: { $0.id == entry.id }) else {
            throw CheckFailure.failed("Missing off-dial sample")
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: store.folder(item.id).path)
        try check(item.audioBytes == 0 && item.iqBytes == 0 && files.sorted() == ["Sample.json", "Waterfall.json"],
                  "Fine detail alone must never persist audio or raw I/Q")
        if cancel || blocks < 8 {
            try check(item.detail == nil, "Keep ordinary samples without a cancelled or incomplete spectrum")
        } else {
            try checkTrainingPeak(item, hz: hz)
        }
    }
    print("PASS: Off-dial RF spectrum, bounded transient I/Q, cancellation and incomplete capture")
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

        let sampler = SignalHunt(preferences: prefs, store: HuntReportStore(url: folder.appendingPathComponent("sampler.json")), journal: journal)
        await sampler.prepare(using: HuntIndex())
        sampler.watches = []
        let emptyTraining = try await journal.training.list()
        try check(emptyTraining.samples.isEmpty && !sampler.training.enabled && !sampler.training.fineDetail, "Default collection is off")
        sampler.training.enabled = true
        sampler.training.audio = true
        sampler.training.iq = true
        sampler.training.fineDetail = true
        sampler.sampleInteresting = true
        sampler.enabled = true
        var generated = WaterfallDetector()
        let original = radio.snapshot()
        let initial = probe.snapshot().remoteCount
        for i in 0...6 {
            let time = stamp.addingTimeInterval(Double(i))
            generated.receive(snapshot, rows: [snapshot.activitySpectrum], sensitivity: .normal, now: time)
            sampler.update(generated, session: session, now: time)
            if i < 5 { try check(sampler.recording == nil, "Wait for five seconds of signal") }
        }
        try check(sampler.recording != nil, "Strong tuned audio can be sampled without a watch")
        try await waitFor("Remote audio continues while sampling") { probe.snapshot().remoteCount > initial + 3 }
        sampler.finishRecording()
        try await waitFor("Sampled dial saved") { sampler.report.events.first?.discovery != nil }
        let sample = try await journal.media(sampler.report.events.first!.discovery!)
        try check(sample.clip != nil && radio.snapshot().tuneEpoch == original.tuneEpoch, "Sample without retuning")
        sampler.update(generated, session: session, now: stamp.addingTimeInterval(8))
        try check(sampler.recording == nil, "Do not sample the same signal twice")
        print("PASS: Optional strong-signal sample, delay, deduplication and uninterrupted receiver and remote audio")
        try await waitFor("Local training sample") { sampler.training.saved == 1 || !sampler.training.issue.isEmpty }
        let inventory = try await journal.training.list()
        guard let item = inventory.samples.first else { throw CheckFailure.failed("Training capture " + sampler.training.issue) }
        let sampleMedia = try await journal.training.media(item.id)
        try check(item.iqBytes == TrainingTap.iqLimit && item.centerHz == dial + mode.tunerOffset &&
            item.rate == mode.radioRate && item.verdict == .pending && item.entry.frequency == Double(dial), "IQ provenance and pending label")
        try checkTrainingPeak(item, hz: Double(dial))
        try await checkOffDialDetail(folder)
        try check(item.audioBytes > 44 && item.audioBytes <= 44 + 3 * 48000 * 4 && sampleMedia.audio != nil &&
                  !sampleMedia.rows.isEmpty && item.spectrum != nil, "Bounded audio, waterfall and audio print")
        try check(inventory.samples.count == 1 && probe.snapshot().remoteCount > initial + 3, "Sample throttle and receiver continuity")
        var reviewed = item
        reviewed.verdict = .rejected
        reviewed.label = "Noise"
        try await journal.training.review(reviewed)
        let after = try await journal.training.list()
        try check(after.samples.first?.verdict == .rejected, "Human review persists independently")
        reviewed.verdict = .accepted
        reviewed.label = "AM"
        try await journal.training.review(reviewed)
        let approved = try await journal.training.list()
        try check(approved.samples.first?.label == "AM" && approved.samples.first?.verdict == .accepted, "Human-confirmed classification")
        let tiny = TrainingStore(root: folder.appendingPathComponent("tiny"), limit: 10)
        let capture = try await journal.media(sampler.report.events.first!.discovery!)
        do {
            try await tiny.save(item.entry, media: capture, tap: nil, run: nil, center: dial, rate: mode.radioRate, reserveGB: 1)
            throw CheckFailure.failed("Quota should block writes")
        } catch is RadioError {}
        try await journal.training.remove(item.id)
        let remaining = try await journal.training.list()
        try check(remaining.samples.isEmpty && remaining.bytes == 0, "Training deletion")
        print("PASS: opt-in dial audio, bounded raw IQ, fingerprints, metadata, reviews, quota and deletion")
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

/// Drive the real receiver and collector with a station 256 kHz above the
/// listening dial. The Desk and its remote relay must keep their own channel.
@MainActor private func checkCandidateAudio() async throws {
    let suite = "OffDial-" + UUID().uuidString
    let preferences = UserDefaults(suiteName: suite)!
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    let source = ToneConnection(signal: .am, amOffset: 128_000)
    let radio = ReceiverRadio(backend: ToneBackend(connection: source), monitorAudio: false)
    let session = RadioSession(radio: radio, preferences: preferences, pinDatabaseURL: root.appendingPathComponent("pins"),
                               transmissionFolder: root)
    let journal = SignalJournalStore(folder: root.appendingPathComponent("training-fixture"))
    let hunt = SignalHunt(preferences: preferences, store: HuntReportStore(url: root.appendingPathComponent("hunt.json")), journal: journal)
    defer {
        hunt.enabled = false
        radio.stop()
        preferences.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
    let dial: UInt32 = 9_580_000
    let probe = AudioProbe()
    radio.setRemoteAudioTap { probe.relay($0, rate: $1) }
    session.listen(dial, mode: .shortwaveAM)
    try await waitFor("Off-dial RF and relay") { radio.snapshot().activitySpectrum.count == 8192 && probe.snapshot().remoteCount >= 10 }
    session.updateReceiverSelection([RadioDevice(id: session.selectedDevice, name: "Test SDR")])
    await hunt.prepare(using: HuntIndex())
    hunt.training.enabled = true
    hunt.training.candidateAudio = true
    hunt.enabled = true
    let stamp = Date()
    let snapshot = radio.snapshot()
    let count = probe.snapshot().remoteCount
    var detector = WaterfallDetector()
    for i in 0...6 {
        let now = stamp.addingTimeInterval(Double(i))
        detector.receive(snapshot, rows: Array(repeating: snapshot.activitySpectrum, count: 16), sensitivity: .normal, now: now)
        hunt.update(detector, session: session, now: now)
    }
    try await waitFor("Off-dial training audio") { hunt.training.saved == 1 || !hunt.training.issue.isEmpty }
    let inventory = try await journal.training.list()
    guard let clip = inventory.samples.first else { throw CheckFailure.failed("Off-dial capture " + hunt.training.issue) }
    try check(clip.previewFrequency == dial + 256_000 && clip.entry.dial == dial, "Off-dial RF provenance")
    try check(clip.audioBytes > 44 && clip.audioBytes <= 576_044 && clip.spectrum != nil && clip.iqBytes == 0,
              "Separate off-dial audio without raw I/Q storage")
    try check(clip.label.isEmpty && clip.verdict == .pending, "A listening mode cannot label a training candidate")
    try check(snapshot.tuneEpoch == radio.snapshot().tuneEpoch && source.counts().configurations == 1 &&
              probe.snapshot().remoteCount > count + 3, "Off-dial sampling disrupted tuning or the phone relay")
    print("PASS: off-dial training capture through the live radio pipeline, unchanged dial and remote relay")
}

private struct PairBackend: IQReceiverBackend {
    let devices: [RadioDevice]
    let connections: [UInt32: ToneConnection]
    func discover() throws -> [RadioDevice] { devices }
    func open(device: UInt32, antenna: ReceiverAntenna) throws -> any IQReceiverConnection {
        guard let connection = connections[device] else { throw CheckFailure.failed("Missing receiver") }
        connection.markOpened()
        return connection
    }
}

@MainActor private func checkGMRSPatrol(_ scout: SignalHunt, radio: ReceiverRadio, session: RadioSession) async throws {
    func receiving(_ hz: UInt32) -> Bool {
        let state = radio.snapshot()
        return state.receiving && state.mode == .gmrsFM && state.tunedFrequency == hz
    }
    radio.tune(462_675_000, mode: .gmrsFM)
    try await waitFor("GMRS channel 20") { receiving(462_675_000) }
    scout.hunting = false
    scout.profile = .automatic
    scout.range = SpectrumRange("462.65", "462.70")
    scout.options.patrolShortwave = false
    scout.options.patrolBands = [
        PatrolBand(low: "462.540", high: "462.735", minutes: 1),
        PatrolBand(low: "467.540", high: "467.735", minutes: 1)
    ]
    scout.overnight.patrolEnabled = true
    scout.overnight.start(session: session, hunt: scout, deadline: Date().addingTimeInterval(120))
    guard scout.overnight.running, let run = scout.overnight.report else {
        throw CheckFailure.failed("Start GMRS patrol " + scout.overnight.issue)
    }
    try check(run.mode == .gmrsFM && !scout.hunting && run.patrol?.map(\.dial) == [462_637_500, 467_637_500],
              "Auto-center both GMRS ranges without switching to Shortwave AM")
    try await waitFor("462 MHz GMRS patrol") { receiving(462_637_500) }
    try check(scout.range == SpectrumRange("462.540", "462.735"), "Monitor the 462 MHz group")
    scout.overnight.advancePatrol(at: run.start.addingTimeInterval(61), hunt: scout, session: session)
    try await waitFor("467 MHz GMRS patrol") { receiving(467_637_500) }
    try check(scout.range == SpectrumRange("467.540", "467.735") && scout.overnight.report?.patrol?.map(\.visits) == [1, 1],
              "Visit both GMRS groups once")
    scout.endOvernight(reason: "Timer finished")
    try await waitFor("Restore GMRS channel 20") { receiving(462_675_000) }
    try check(scout.range == SpectrumRange("462.65", "462.70") && !scout.overnight.patrolEnabled,
              "Restore the original GMRS range and disarm patrol")
    print("PASS: GMRS FM patrol, automatic centering, group visits and restoration")
}

@MainActor private func checkSimultaneousDiscovery() async throws {
    let suite = "SignalPair-" + UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    let a = RadioDevice(id: 0, name: "Demo RTL", identity: "first")
    let b = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "Demo RSP", family: .sdrplay, identity: "second")
    let ia = ToneConnection(signal: .am), ib = ToneConnection(signal: .am)
    let backend = PairBackend(devices: [a, b], connections: [a.id: ia, b.id: ib])
    let first = ReceiverRadio(backend: backend, monitorAudio: false)
    let second = ReceiverRadio(backend: backend, monitorAudio: false)
    let session = RadioSession(radio: first, preferences: prefs, pinDatabaseURL: root.appendingPathComponent("pins"),
        transmissionFolder: root, independentRadioFactory: { _ in second })
    let journal = SignalJournalStore(folder: root.appendingPathComponent("journal"))
    let fleet = DiscoveryFleet(root: root, preferences: prefs, journal: journal)
    defer {
        first.stop(); second.stop()
        fleet.stopAll("Done")
        fleet.reports.waitForWrites()
        fleet.notebook.waitForWrites()
        prefs.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
    first.discover()
    try await waitFor("Pair inventory") { first.snapshot().devices.count == 2 }
    session.updateReceiverSelection(backend.devices)
    session.listen(5_850_000, mode: .shortwaveAM)
    try await waitFor("RTL signal") { first.snapshot().receiving }
    let left = fleet.hunt(for: a)
    try check(session.selectDeskReceiver(b.id), "Select RSP while RTL runs")
    second.setMonitoringAudio(false)
    session.listen(9_580_000, mode: .shortwaveAM)
    try await waitFor("RSP signal") { second.snapshot().receiving }
    let right = fleet.hunt(for: b)
    await left.prepare(using: HuntIndex())
    await right.prepare(using: HuntIndex())
    let loop = DiscoverySetup(site: "Test site", antenna: "Loop")
    let wire = DiscoverySetup(site: "Test site", antenna: "Wire")
    left.options.saved.append(loop)
    right.options.saved.append(wire)
    left.use(loop)
    right.use(wire)
    left.profile = .shortwave
    left.range = SpectrumRange("5.8", "5.9")
    right.range = SpectrumRange("9.5", "9.6")
    left.watch(5_850_000, name: "Left")
    right.watch(9_580_000, name: "Right")
    // Exercise production tune requests on the background RTL while the RSP remains selected.
    let patrolRoot = root.appendingPathComponent("patrol-test")
    let scout = SignalHunt(preferences: prefs, store: HuntReportStore(url: patrolRoot.appendingPathComponent("test.json")),
                           journal: journal, device: a)
    await scout.prepare(using: HuntIndex())
    scout.hunting = true
    scout.range = SpectrumRange("5.8","5.9")
    scout.overnight.keepAwake = false
    scout.overnight.patrolEnabled = true
    let defaultPlan = try DiscoveryPatrol(bands: PatrolBand.shortwave, hunt: scout, session: session,
                                           at: Date(), deadline: Date().addingTimeInterval(300))
    try check(defaultPlan.coverage.map(\.dial) == [9_395_000, 7_490_000, 6_090_000, 5_085_000, 3_950_000],
              "Preflight all default dials before tuning")
    for bad in [PatrolBand(low: "4", high: "10"), PatrolBand(low: "9", high: "9.5", listen: "4"),
                PatrolBand(low: "7", high: "7.5", scheduled: true, from: "22:15", until: "22:15")] {
        do {
            _ = try DiscoveryPatrol(bands: [PatrolBand.shortwave[0], bad], hunt: scout, session: session,
                                    at: Date(), deadline: Date().addingTimeInterval(300))
            throw CheckFailure.failed("An invalid patrol row must block the whole plan")
        } catch is RadioError {}
    }
    try check(first.settings().frequency == 5_850_000, "Preflight must not move either dial")
    first.tune(9_395_000, mode: .broadcastAM)
    try await waitFor("Original Broadcast AM") { first.snapshot().mode == .broadcastAM && first.snapshot().receiving }
    scout.hunting = false
    scout.profile = .general
    scout.options.patrolBands = PatrolBand.shortwave
    scout.overnight.start(session: session, hunt: scout, deadline: Date().addingTimeInterval(300))
    try check(scout.overnight.report?.mode == .shortwaveAM && scout.hunting && scout.shortwaveEnabled(.shortwaveAM),
              "Five bands select Shortwave AM and hunting")
    try await waitFor("Mode-only hop") { first.snapshot().mode == .shortwaveAM && first.snapshot().receiving }
    scout.endOvernight(reason: "Ended manually")
    try await waitFor("Restore mode even on same dial") { first.snapshot().mode == .broadcastAM && first.snapshot().receiving }
    try check(first.settings().frequency == 9_395_000 && scout.profile == .general, "Restore prior profile and dial")
    scout.options.patrolBands = PatrolBand.test
    scout.options.patrolShortwave = false
    scout.overnight.patrolEnabled = true
    scout.overnight.start(session: session, hunt: scout, deadline: Date().addingTimeInterval(120))
    try check(scout.overnight.running && scout.overnight.report?.mode == .broadcastAM && !scout.hunting, "Custom mode preserved")
    scout.endOvernight(reason: "Ended manually")
    scout.options.patrolShortwave = true
    scout.overnight.patrolEnabled = true
    first.tune(5_850_000, mode: .broadcastAM)
    try await waitFor("Start test on Broadcast AM") { first.snapshot().tunedFrequency == 5_850_000 && first.snapshot().receiving }
    print("PASS: five-band mode-only hop, hunting, mode and profile restoration, custom opt-out")
    if ProcessInfo.processInfo.environment["SKYWAVE_LONG_PATROL"] == "1" {
        scout.training.enabled = true
        scout.training.audio = true
        scout.training.iq = true
        scout.overnight.start(session: session, hunt: scout, deadline: Date().addingTimeInterval(120))
        let timeout = Date().addingTimeInterval(125)
        while scout.overnight.running && Date() < timeout {
            scout.stream.pump(scout, session: session, now: Date())
            try await Task.sleep(for: .milliseconds(65))
        }
        guard let report = scout.overnight.report, let bands = report.patrol else { throw CheckFailure.failed("Missing patrol report") }
        try check(report.completion == "Timer finished" && report.coverage > 90 && bands.count == 2 &&
                  bands.allSatisfy { $0.visits == 1 && $0.seconds >= 50 && $0.busy >= 30 }, "Timed coverage " + report.summary.prefix(850))
        let data = try await journal.training.list()
        try check(data.samples.count == 2 && report.trainingCount == 2 && !scout.training.enabled, "Training data associated with the run")
        try check(Set(data.samples.map(\.centerHz)) == [9_523_000, 6_178_000] && data.samples.allSatisfy {
            $0.runID == report.id && $0.iqBytes > 0 && $0.audioBytes > 0
        }, "Separate clips for each dial")
        try await waitFor("Return after timer") { first.snapshot().tunedFrequency == 5_850_000 && first.snapshot().mode == .broadcastAM && first.snapshot().receiving }
        try check(ib.counts().configurations == 1 && second.snapshot().receiving, "Fixed receiver stayed live")
        print("PASS: two real minutes of generated RF, coverage \(report.coverage)%, both ranges, two training captures and automatic return")
        scout.hunting = true
        scout.overnight.patrolEnabled = true
    }
    scout.overnight.start(session: session, hunt: scout, deadline: Date().addingTimeInterval(240))
    try check(scout.overnight.running, "Start patrol " + scout.overnight.issue)
    try await waitFor("Background RTL patrol") { first.snapshot().tunedFrequency == 9_395_000 && first.snapshot().receiving }
    let start = scout.overnight.report!.start
    scout.overnight.advancePatrol(at: start.addingTimeInterval(1), hunt: scout, session: session)
    scout.stream.pump(scout, session: session, now: Date())
    scout.overnight.advancePatrol(at: start.addingTimeInterval(61), hunt: scout, session: session)
    try await waitFor("Patrol hop") { first.snapshot().tunedFrequency == 6_050_000 && first.snapshot().receiving }
    try check(scout.overnight.report?.patrol?.map(\.visits) == [1,1] && scout.signals.isEmpty &&
              second.snapshot().tunedFrequency == 9_580_000 && session.listeningReceiver == b, "Independent tuning and cleared old rows")
    scout.endOvernight(reason: "Timer finished")
    try await waitFor("Restore original dial") { first.snapshot().tunedFrequency == 5_850_000 && first.snapshot().mode == .broadcastAM && first.snapshot().receiving }
    try check(scout.range == SpectrumRange("5.8", "5.9") && !scout.overnight.patrolEnabled, "Restore Explorer setup and disarm")
    scout.overnight.patrolEnabled = true
    scout.overnight.start(session: session, hunt: scout, deadline: Date().addingTimeInterval(180))
    try await waitFor("Restart patrol") { first.snapshot().tunedFrequency == 9_395_000 }
    first.tune(7_250_000, mode: .shortwaveAM)
    scout.overnight.advancePatrol(at: Date(), hunt: scout, session: session)
    try check(!scout.overnight.running && first.settings().frequency == 7_250_000, "Manual takeover stops patrol")
    try await checkGMRSPatrol(scout, radio: first, session: session)
    first.tune(5_850_000, mode: .shortwaveAM)
    try await waitFor("RTL playback") { first.snapshot().tunedFrequency == 5_850_000 && first.snapshot().receiving }
    scout.notebook.waitForWrites()
    print("PASS: background patrol hops, isolated RSP, restored dial, stop on manual control")
    left.autoRecord = true
    right.autoRecord = true
    right.overnight.keepAwake = false
    let until = Date().addingTimeInterval(6.5)
    try check(fleet.startAll(backend.devices, in: session, deadline: until) == 2, "Start two sessions")
    try check(fleet.startAll(backend.devices, in: session, deadline: until) == 0, "Do not restart existing timers")
    try check(left.overnight.holdingAwake && !right.overnight.holdingAwake, "Separate sleep settings")
    left.use(wire)
    try check(left.options.setup == loop, "Setup cannot change during monitoring")
    try check(left.tuneIssue(SignalDial(frequency: 7_000_000, mode: .shortwaveAM), session) != nil, "Block cross-receiver tune")
    func drive(_ interval: TimeInterval) async throws {
        let end = Date().addingTimeInterval(interval)
        while Date() < end {
            fleet.pump(session)
            try await Task.sleep(for: .milliseconds(48))
        }
    }
    try await drive(1.9)
    try check(left.recording != nil && right.recording != nil, "Simultaneous real capture taps")
    try check(session.selectDeskReceiver(a.id), "Switch while both recording")
    try await drive(0.45)
    try check(left.recording != nil && right.recording != nil, "Desk change cannot end either recording")
    left.finishRecording(); right.finishRecording()
    try await waitFor("Per-radio clip association") { left.overnight.report?.clips == 1 && right.overnight.report?.clips == 1 }
    try check(left.signals.allSatisfy { $0.source.tunedFrequency == 5_850_000 } &&
        right.signals.allSatisfy { $0.source.tunedFrequency == 9_580_000 }, "No crossed detections")
    try check(!left.signals.isEmpty && !right.signals.isEmpty && left.report.events.first?.discovery != right.report.events.first?.discovery,
              "Distinct detections and saves")
    let before = right.stream.detector.row
    session.stopDeskReceiver(a)
    try await drive(1.6)
    try check(right.stream.detector.row > before && right.overnight.report?.gapCount == 0 &&
        left.overnight.report?.gapCount == 1, "Only the stopped SDR has a gap")
    left.stopDiscovery("Test stop")
    try check(!left.overnight.holdingAwake && right.overnight.running, "Stop independently")
    try await drive(3.1)
    try check(!right.overnight.running && second.snapshot().receiving && right.overnight.report?.completion == "Timer finished",
              "Second timer expires without stopping reception")
    let history = try await fleet.reports.history()
    try check(history.count == 2 && history.allSatisfy { $0.completion != nil }, "Both reports persisted")
    let summary = DiscoverySummary(history, morning: history[0].morning)
    let captures = try await journal.list().records
    try check(captures.count == 2 && summary.clips == 2 && summary.receivers == 2, "Combined capture totals")
    for run in history {
        let entries = run.discoveries(in: captures)
        try check(entries.count == 1 && entries[0].dial == run.dial && entries[0].receiver == run.receiver, "Correct receiver provenance")
        let expected = run.receiverKey == a.discoveryKey ? loop : wire
        try check(run.setup == expected && entries[0].setup == expected, "Correct antenna in report and clip")
        try check(fleet.notebook.windows.contains { $0.band.source.setup == expected && $0.band.session == run.id },
                  "Samples associated with the correct session and setup")
        let file = try await journal.media(entries[0].id)
        try check(file.clip?.starts(with: Data("RIFF".utf8)) == true && !file.rows.isEmpty, "Per-radio WAV and trace")
    }
    let copy = DiscoveryFleet(root: root, preferences: prefs, journal: journal)
    let reopened = copy.hunt(for: b)
    reopened.overnight.load()
    try check(reopened.watches.map(\.name) == ["Right"] && copy.hunt(for: a).watches.map(\.name) == ["Left"] &&
              reopened.overnight.report?.id == right.overnight.report?.id, "Scoped history and watches survive reverse-order reopening")
    let filtered = DiscoverySummary(history, morning: history[0].morning, receiver: b.discoveryKey)
    try check(filtered.receivers == 1 && filtered.clips == 1 && filtered.coverage > 99.9 && summary.coverage < 99,
              "Combined coverage and per-radio filtering")
    let text = try String(contentsOf: fleet.reports.folder.appendingPathComponent(history[0].morning + ".txt"), encoding: .utf8)
    try check(text.contains(loop.label) && text.contains(wire.label), "Antenna labels in combined report")
    try check(text.contains("Demo RTL") && text.contains("Demo RSP") && !text.contains("In progress"), "Saved combined morning report")
    try check(ia.counts().opens == 1 && ib.counts().opens == 1 && ib.counts().configurations == 1, "No duplicate USB opens or retunes")
    second.stop()
    await first.waitUntilStopped()
    await second.waitUntilStopped()
    print("PASS: simultaneous RTL and RSP streams, independent watches, two WAVs, Desk switching, isolated gap, deadlines, combined report and reload")
}

/// Exercise the production FFT with a small amount of deterministic receiver noise.
/// Use both positive and negative audio offsets around a suppressed carrier for SSB.
private func checkExploreIQ() throws {
    let tau = 2 * Double.pi
    func verify(_ audio: ExploreAudio, dial: UInt32 = 9_650_000, mode: ReceiverMode = .shortwaveAM,
                wideDeviation: Double = 67_000) throws {
        var analyzer = ExploreAnalyzer()
        var seed: UInt64 = 0x123abc
        func noise() -> Double {
            seed = seed &* 6364136223846793005 &+ 1
            return (Double(seed >> 32) / 4294967296.0 - 0.5) * 12
        }
        var state = RadioSnapshot(running: true, tunedFrequency: dial, mode: mode, tunerOffset: mode.tunerOffset)
        let deviation = audio == .wideFM ? wideDeviation : audio == .narrowFM ? 4_200.0 : 0
        let carrier = -Double(mode.tunerOffset)
        for block in 1...16 {
            var iq = [UInt8]()
            var phase = 0.0
            for j in 0..<8192 {
                let t = Double((block - 1) * 8192 + j) / 2_048_000
                let tone = 0.65 * sin(tau * 1030 * t) + 0.35 * sin(tau * 1900 * t)
                phase += tau * (carrier + deviation * tone) / 2_048_000
                let amplitude = audio == .am ? 0.45 * (1 + tone * 0.6) : 0.45
                var x = amplitude * cos(phase), y = amplitude * sin(phase)
                if audio == .usb || audio == .lsb {
                    x = 0
                    y = 0
                    for hz in [680.0, 1030, 1550, 2010, 2350] {
                        let side = phase + (audio == .usb ? 1 : -1) * tau * hz * t
                        x += 0.11 * cos(side)
                        y += 0.11 * sin(side)
                    }
                }
                iq.append(UInt8(128 + x * 128 + noise()))
                iq.append(UInt8(128 + y * 128 + noise()))
            }
            state.frame += 1
            state.spectrum = ReceiverRadio.spectrum(iq)
            state.activitySpectrum = ReceiverRadio.spectrum(iq, fftSize: 8192, binCount: 8192)
            analyzer.update(state, now: Date())
        }
        try check(analyzer.advice.audio == audio, "Expected \(audio) at \(dial) Hz in \(mode.rawValue), got \(analyzer.advice)")
    }
    for audio in ExploreAudio.allCases { try verify(audio) }
    // A quieter FM broadcast must be recognizable before switching decoders or receiving RDS.
    try verify(.wideFM, dial: 105_300_000, mode: .amateurAM, wideDeviation: 23_000)
    print("PASS: AM, NFM, WFM, USB and LSB from noisy I/Q, including moderate WFM at 105.3 MHz in Amateur AM")
}

@_cdecl("song_audio_native_main")
func songAudioNativeMain() -> Int32 {
    MainActor.assumeIsolated {
        var result: Int32 = 1
        var finished = false
        Task { @MainActor in
            defer { finished = true }
            do {
                try checkExploreIQ()
                try checkShortwaveFilter()
                try checkSquelchSpectra()
                try await checkShortwave()
                try await checkCandidateAudio()
                try await checkSimultaneousDiscovery()
                try await checkListeningSquelch(.shortwaveAM)
                try await checkListeningSquelch(.broadcastFM)
                try await checkWeatherSquelch()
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
