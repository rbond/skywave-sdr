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

@_cdecl("song_audio_native_main")
func songAudioNativeMain() -> Int32 {
    MainActor.assumeIsolated {
        var result: Int32 = 1
        var finished = false
        Task { @MainActor in
            defer { finished = true }
            do {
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
