import Foundation
@testable import SkywaveSDR

private final class TestReceiver: ScanRadio, @unchecked Sendable {
    let device = RadioDevice(id: 1, name: "Test SDR")
    var frequency: UInt32 = 99_500_000
    var mode = ReceiverMode.broadcastFM
    var running = false
    func snapshot() -> RadioSnapshot { RadioSnapshot(devices: [device], running: running, tunedFrequency: frequency, mode: mode) }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) { (frequency, mode, 0, running) }
    func start(device: UInt32, frequency: UInt32) { running = true; self.frequency = frequency }
    func stop() { running = false }
    func tune(_ value: UInt32) { frequency = value }
    func tune(_ value: UInt32, mode: ReceiverMode?) { frequency = value; if let mode { self.mode = mode } }
    func setMode(_ mode: ReceiverMode) { self.mode = mode }
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int { tune(frequency, mode: mode); return 1 }
    func discover() {}
    func setScanMuted(_ value: Bool) {}
    func selectHDProgram(_ value: UInt32) {}
    func setForceMono(_ value: Bool) {}
    func setAudio(volume: Float, muted: Bool) {}
}

@MainActor func checkDiscoveries(_ folder: URL) async throws {
    let suite = UUID().uuidString
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    let receiver = TestReceiver()
    let session = RadioSession(radio: receiver, preferences: preferences, pinDatabaseURL: folder.appendingPathComponent("pins"),
                               transmissionFolder: folder)
    session.updateReceiverSelection([receiver.device])
    try checkWaterfallDetection(session)
    try checkOvernight(folder)
    try await checkHunting(session, folder: folder, preferences: preferences)
    let dial: UInt32 = 9_580_000
    let start = try Date.ISO8601FormatStyle().parse("2026-12-13T00:00:00Z")
    let time = start.addingTimeInterval(86_400 + 600)
    let broadcast = ShortwaveBroadcast(id: 3, frequency: dial, startMinute: 1380, endMinute: 40, firstDay: start,
        lastDay: start, weekdays: "1", broadcaster: "Station", site: "South", languages: ["English"], target: "", zones: [], modulation: "D")
    let schedule = ShortwaveSchedule(season: "B26", downloaded: start, broadcasts: [broadcast])
    precondition(schedule.matches(hz: 9_580_201, time: time, query: "engl").first?.site == "South")
    precondition(schedule.matches(hz: 9_580_000, time: time, query: "South").count == 1)
    precondition(schedule.matches(hz: 9_581_001, time: time).isEmpty)
    precondition(schedule.matches(hz: 9_580_000, time: time.addingTimeInterval(1800)).isEmpty)
    let recommendation = SignalRecommendation(frequency: dial, mode: .shortwaveAM, widths: [50, 10_000, 75_000])!
    precondition(recommendation.width == 10_000 && !receiver.running)
    precondition(SignalRecommendation(frequency: 14_074_000, mode: .amateurUSB, widths: [50])?.width == 2700)
    precondition(SignalRecommendation(frequency: 100_000_000, mode: .shortwaveAM) == nil)
    recommendation.apply(session)
    precondition(receiver.running && receiver.frequency == dial && receiver.mode == .shortwaveAM)
    precondition(session.deskBandwidth(for: .shortwaveAM) == 10_000 && session.deskBandwidth(for: .broadcastAM) == nil)
    let bounds = 9_500_000.0...9_800_000.0
    precondition(SignalDial.parseMHz("9.575", within: bounds) == 9_575_000)
    for bad in ["9.9", "nan", "-1", "infinity", "4295", ""] {
        precondition(SignalDial.parseMHz(bad, within: bounds) == nil)
    }
    SignalDial(frequency: 9_575_000, mode: .shortwaveAM).tune(session)
    precondition(receiver.frequency == 9_575_000 && session.deskBandwidth(for: .shortwaveAM) == 10_000)
    SignalDial(frequency: 2_000_000_001, mode: .broadcastFM).tune(session)
    precondition(receiver.frequency == 9_575_000)
    SignalDial(frequency: dial, mode: .shortwaveAM).tune(session)

    let wav = folder.appendingPathComponent("tones.wav")
    var pcm = [Int16]()
    for i in 0..<(8000 * 46) {
        let tone: Double = (i / 4096).isMultiple(of: 2) ? 1000 : 1171.875
        let sample = Int16(18000 * sin(2 * Double.pi * tone * Double(i) / 8000))
        pcm.append(sample)
        pcm.append(sample)
    }
    try TransmissionArchive.wav(TransmissionAudio(samples: pcm, sampleRate: 8000)).write(to: wav)
    let desk = SignalIDDesk()
    let info = SignalRecordingInfo(name: "Test audio", mode: "USB", recordedAt: time)
    await desk.load(wav, info: info, frequency: Double(dial))
    guard let observation = desk.observation, let clip = desk.clip else { fatalError(desk.notice) }
    let m = desk.measurements
    precondition(m.seconds == 45 && m.rows.count <= 100 && !m.rows.isEmpty && m.centerOffset == nil)
    precondition(abs((m.toneSpacing ?? 0) - 171.875) < 10 && m.lowEdge != nil && m.highEdge != nil)
    precondition(m.focusedRange?.contains(1000) == true && m.focusedRange?.contains(1172) == true)
    precondition(clip.count == 8000 * 10 * 4 + 44 && observation.scheduleTime == time && !observation.live)
    let exact = folder.appendingPathComponent("exact.wav")
    try TransmissionArchive.wav(TransmissionAudio(samples: Array(pcm.prefix(4096 * 2)), sampleRate: 8000)).write(to: exact)
    let block = try SignalRecording.read(exact)
    precondition(block.measurements.seconds == 0.512 && !block.limited)
    let bad = folder.appendingPathComponent("broken.wav")
    try Data("invalid".utf8).write(to: bad)
    await desk.load(bad, info: info, frequency: 0)
    precondition(desk.observation?.id == observation.id && desk.clip == clip && !desk.notice.isEmpty)
    let store = SignalJournalStore(folder: folder.appendingPathComponent("journal"))
    var record = SignalDiscovery(target: observation, measurements: m, filter: nil, suggestions: ["Station"])
    let media = SignalDiscoveryMedia(target: observation, measurements: m, clip: clip)
    try await store.save(record, media: media)
    record.notes = "Recheck this one"
    record.status = .confirmed
    try await store.save(record, media: nil)
    let entries = try await store.list()
    let saved = entries.records[0]
    precondition(saved.status == .confirmed && saved.notes == record.notes && saved.suggestions == ["Station"])
    precondition(saved.measurements.rows.isEmpty && saved.resembles(observation, m))
    desk.reopen(saved, media: try await store.media(saved.id))
    precondition(desk.observation?.savedID == saved.id && desk.observation?.scheduleTime == time)
    precondition(desk.measurements.rows == m.rows && desk.clip == clip && desk.observation?.live == false)
    precondition(receiver.frequency == dial && receiver.mode == .shortwaveAM)
    let output = try await store.export(saved, into: folder)
    let exported = try Data(contentsOf: output.appendingPathComponent("Audio.wav"))
    let notes = try String(contentsOf: output.appendingPathComponent("Discovery.txt"), encoding: .utf8)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let json = try Data(contentsOf: output.appendingPathComponent("Discovery.json"))
    let copy = try decoder.decode(SignalDiscovery.self, from: json)
    precondition(exported == clip && notes.contains(record.notes) && copy.id == saved.id)
    try await checkFingerprints(folder, output: output, media: media, target: observation, wav: wav)
    try await store.remove(saved.id)
    let remaining = try await store.list()
    precondition(remaining.records.isEmpty)

    var snapshot = receiver.snapshot()
    snapshot.tunerOffset = receiver.mode.tunerOffset
    let bins = [Float](repeating: -50, count: 8192)
    desk.inspect(session, snapshot: snapshot, rows: [bins], frequency: Double(dial), frozen: true, capturedAt: time)
    let frozen = desk.observation!
    let crop = SignalDiscoveryMedia(target: frozen, measurements: desk.measurements, clip: nil)
    precondition(crop.rows.first?.count == 100 && frozen.scheduleTime == time && frozen.receiverName == receiver.device.name)
    var measurement = SignalMeasurements()
    measurement.centerOffset = 123
    precondition(frozen.matchingFrequency(measurement) == Double(dial) + 123)
    snapshot.mode = .amateurUSB
    desk.inspect(session, snapshot: snapshot, rows: [], frequency: Double(dial), frozen: false)
    precondition(desk.observation!.matchingFrequency(measurement) == Double(dial))
    if let file = ProcessInfo.processInfo.environment["SIGNAL_ID_SAMPLE"] {
        let sample = try SignalRecording.read(URL(fileURLWithPath: file))
        precondition(sample.measurements.seconds > 0 && !sample.measurements.rows.isEmpty)
        print("Decoded local reference audio", sample.measurements.seconds, "seconds, spacing", sample.measurements.toneSpacing ?? 0)
    }
    print("PASS: HFCC overnight matches, receiver suggestions, filter isolation, WAV import, malformed audio, journal round trip, frozen slice and SSB dial")
}
