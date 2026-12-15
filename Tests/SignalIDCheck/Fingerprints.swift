import Foundation
@testable import SkywaveSDR

@MainActor func checkFingerprints(_ folder: URL, output: URL, media: SignalDiscoveryMedia,
                       target: SignalObservation, wav: URL) async throws {
    let png = output.appendingPathComponent("Waterfall.png")
    let cache = folder.appendingPathComponent("Index")
    let other = folder.appendingPathComponent("other.wav")
    let silent = folder.appendingPathComponent("silent.wav")
    func tone(_ hz: Double, gain: Double = 0.25) -> Data {
        var samples = [Int16]()
        for i in 0..<32_000 {
            let sample = Int16(32767 * gain * sin(2 * Double.pi * hz * Double(i) / 16000))
            samples += [sample, sample]
        }
        return TransmissionArchive.wav(TransmissionAudio(samples: samples, sampleRate: 16000))
    }
    try tone(2600).write(to: other)
    try tone(0).write(to: silent)
    let files = ["expected": wav, "different": other, "silence": silent, "plot": png]
    let index = try await SignalPrintIndex.build(files: files, pictures: ["plot"], cache: cache) { _ in }
    precondition(index.skipped == 1 && index.audio.count == 2 && index.images.count == 1)
    let scores = try await index.compare(media)
    print("Fingerprint checks", scores)
    precondition(scores["expected"]! > 0.9 && scores["different"]! < 0.3 && scores["plot"]! >= 0.84)
    precondition(SignalAudioPrint.preview(tone(2600, gain: 0.08))!.similarity(index.audio["different"]!) > 0.95)
    precondition(SignalWaterfallPrint(rows: Array(repeating: [Float](repeating: -50, count: 60), count: 45)) == nil)
    var slope = [[Float]]()
    for row in 0..<48 {
        var line = [Float](repeating: -85, count: 64)
        line[row + 4] = -25
        slope.append(line)
    }
    let different = SignalWaterfallPrint(rows: slope)!
    precondition(different.similarity(index.images["plot"]!) < 0.84)
    precondition(different.similarity(SignalWaterfallPrint(rows: slope.reversed())!) > 0.99)
    let cached = try await SignalPrintIndex.build(files: files, pictures: ["plot"], cache: cache) { _ in }
    precondition(cached.reused == 3)
    try tone(1800).write(to: other)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: other.path)
    let cachedOnly = try await SignalPrintIndex.build(files: files, pictures: ["plot"], cache: cache, cachedOnly: true) { _ in }
    precondition(cachedOnly.images.count == 1 && cachedOnly.audio["different"] == nil && cachedOnly.reused == 2)
    let refreshed = try await SignalPrintIndex.build(files: files, pictures: ["plot"], cache: cache) { _ in }
    precondition(refreshed.reused == 2)
    precondition(index.audio["different"]!.similarity(refreshed.audio["different"]!) < 0.3)
    let entry = SignalReference(name: "Demo", source: wav, details: "", frequencies: [4e6, 6e6],
        widths: [], modes: ["USB"], modulations: [], categories: ["Active"], location: "", acf: "",
        picture: "plot", audio: "expected")
    let ranked = SignalCandidate.ranked([entry], target: target, measurements: SignalMeasurements(), similarities: scores)
    precondition(ranked.count == 1 && ranked[0].reasons.count == 2 && ranked[0].score >= 70)
    let noScores = SignalCandidate.ranked([entry], target: target, measurements: SignalMeasurements(), similarities: [:])
    precondition(noScores.isEmpty && entry.activityLabel == "Active" && !entry.knownRange)
    let offline = folder.appendingPathComponent("local-only")
    let storage = SignalLibrary(folder: offline, fetch: { _, _ in throw URLError(.notConnectedToInternet) })
    let item = SignalReference(name: "Offline sample", source: wav, details: "", frequencies: [],
        widths: [], modes: ["Other"], modulations: [], categories: ["Inactive"], location: "", acf: "",
        picture: "Demo.png", audio: "Demo.wav")
    precondition(!item.supportedAudioMode && item.activityLabel == "Inactive")
    _ = try await storage.install(SignalCatalog(updated: .now, signals: [item], includesUnidentified: true))
    try FileManager.default.copyItem(at: wav, to: try await storage.fileURL("Demo.wav"))
    try FileManager.default.copyItem(at: png, to: try await storage.fileURL("Demo.png"))
    let browser = SignalIDBrowser(storage: storage)
    await browser.refresh(initial: true)
    let matcher = SignalMatcher(cache: folder.appendingPathComponent("test-cache"))
    matcher.update(browser)
    matcher.stop()
    precondition(matcher.paused)
    matcher.update(browser)
    let deadline = Date().addingTimeInterval(8)
    while matcher.indexing && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
    precondition(matcher.index.audio.count == 1 && matcher.index.images.count == 1)
    let desk = SignalIDDesk()
    await desk.load(wav, info: SignalRecordingInfo(name: "Unknown"), frequency: 0)
    await matcher.compare(desk)
    let query = desk.observation!
    let results = SignalCandidate.ranked(browser.signals, target: query, measurements: desk.measurements,
                                         similarities: matcher.scores(for: query))
    precondition(results.first?.entry.name == item.name && matcher.scores(for: target).isEmpty)
    desk.clear()
    await matcher.compare(desk)
    precondition(matcher.scores(for: query).isEmpty)
    if let file = ProcessInfo.processInfo.environment["SIGNAL_ID_SAMPLE"] {
        let url = URL(fileURLWithPath: file)
        let actual = try SignalRecording.read(url)
        let reference = try SignalAudioPrint.reference(url)!
        let score = SignalAudioPrint.preview(actual.clip)!.similarity(reference)
        precondition(score > 0.9)
        print("Local sample audio similarity", score)
    }
    print("PASS: export, spectral and waterfall comparison, mismatches, cache reuse, invalidation and combined ranking")
}
