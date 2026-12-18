import Foundation
@testable import SkywaveSDR

func checkDataset(_ folder: URL) async throws {
    func trace(_ column: Int) -> [[Float]] {
        (0..<16).map { y in
            var row = [Float](repeating: -85, count: 512)
            row[column + (y < 8 ? 0 : 32)] = -55
            return row
        }
    }
    var scale = SignalMeasurements()
    scale.lower = -128_000
    scale.upper = 128_000
    scale.waterfallBinHz = 250
    let rows = trace(239)
    let image = try TrainingWaterfall.prepare(rows, measurements: scale)
    precondition(image.originalRows == 16 && image.originalColumns == 512 && image.effectiveBinHz == 500)
    precondition(image.pixels.count == 1024 && image.pixels[14] == 255 && image.pixels[16] == 0)
    precondition(image.pixels[31 * 32 + 16] == 255)
    var shifted = rows.map { $0.map { $0 + 17 } }
    shifted[2][239] = 100
    let adjusted = try TrainingWaterfall.prepare(shifted, measurements: scale)
    precondition(adjusted.pixels == image.pixels, "Gain and one saturated peak must not wash out the trace")
    func invalid(_ input: [[Float]], _ issue: TrainingWaterfall.Issue) throws {
        do {
            _ = try TrainingWaterfall.prepare(input, measurements: scale)
            preconditionFailure("Accepted \(issue.rawValue)")
        } catch let error as TrainingWaterfall.Issue { precondition(error == issue) }
    }
    try invalid(rows + [[0]], .dimensions)
    try invalid(rows.map { $0.map { _ in -85 } }, .flat)
    try invalid(rows.map { $0.map { min(-84, $0) } }, .lowContrast)
    shifted[0][0] = .nan
    try invalid(shifted, .nonFinite)
    scale.clipped = true
    try invalid(rows, .clipped)
    scale.clipped = false
    scale.width = .infinity
    try invalid(rows, .measurements)
    scale.width = nil

    let store = TrainingStore(root: folder.appendingPathComponent("dataset"))
    let run = UUID()
    let dial: UInt32 = 9_580_000
    let tap = TrainingTap(audioRate: 48_000, includeIQ: true)
    tap.append([127, 128, 129, 130], [0.1, -0.1, 0.2, -0.2])
    func save(_ hz: UInt32, _ column: Int, _ verdict: TrainingSample.Verdict, resolved: Bool = true,
              media: TrainingTap? = nil, session: UUID? = nil) async throws -> TrainingSample {
        let state = RadioSnapshot(tunedFrequency: dial, mode: .shortwaveAM)
        let target = SignalObservation(snapshot: state, rows: [], frequency: Double(hz) + Double(column),
            frozen: true, device: 0, generation: nil, capturedAt: Date(timeIntervalSince1970: 100),
            receiverName: "PRIVATE receiver", antenna: "PRIVATE antenna")
        var m = scale
        m.rows = trace(column)
        if resolved { m.width = 1_500; m.margin = 15 }
        var entry = SignalDiscovery(target: target, measurements: m, filter: nil, suggestions: ["PRIVATE suggestion"])
        entry.setup = DiscoverySetup(site: "PRIVATE location", antenna: "PRIVATE profile")
        entry.status = .confirmed
        entry.bookmark = DiscoveryBookmark(trail: DiscoveryTrail(), strengths: [], group: hz)
        let crop = SignalDiscoveryMedia(target: target, measurements: m, clip: nil)
        try await store.save(entry, media: crop, tap: media, run: session, center: dial + 128_000, rate: 2_048_000, reserveGB: 0)
        var item = try await store.list().samples.first { $0.id == entry.id }!
        item.verdict = verdict
        item.label = resolved ? "  narrow   FM " : "NARROW FM"
        item.notes = "PRIVATE notes"
        try await store.review(item)
        return item
    }
    var best = try await save(dial, 239, .accepted, media: tap, session: run)
    var sameChannel = try await save(dial, 207, .accepted, resolved: false, session: run)
    let sameImage = try await save(9_600_000, 239, .accepted, resolved: false)
    let pending = try await save(9_610_000, 191, .pending)
    let alternate = try await save(9_610_000, 175, .pending, resolved: false)
    _ = try await save(9_610_000, 159, .rejected)
    _ = try await save(dial, 143, .pending, session: run)
    var audit = try await store.assess()
    precondition(audit.items.filter(\.eligible).map(\.id) == [best.id])
    precondition(audit.items.filter { $0.exclusion != nil }.count == 2)
    precondition(audit.items.contains { $0.id == best.id && $0.iq && $0.audio })
    precondition(TrainingDataset.reviewQueue(audit.items).map(\.id) == [pending.id])

    sameChannel.label = "AM"
    try await store.review(sameChannel)
    audit = try await store.assess(reusing: audit)
    precondition(audit.items.filter(\.eligible).map(\.id) == [sameImage.id], "Hold out both conflicting channel labels")
    precondition(audit.items.contains { $0.eligible && !$0.resolved && !$0.mediaIssue })
    try await store.remove(sameChannel.id)
    try await store.remove(sameImage.id)
    audit = try await store.assess(reusing: audit)
    precondition(audit.items.filter(\.eligible).map(\.id) == [best.id], "Unchanged items must lose obsolete exclusions")
    try FileManager.default.removeItem(at: store.folder(best.id).appendingPathComponent("Capture.cu8"))
    try Data(repeating: 0, count: best.audioBytes).write(to: store.folder(best.id).appendingPathComponent("Audio.wav"))
    try FileManager.default.removeItem(at: store.folder(pending.id).appendingPathComponent("Waterfall.json"))
    try Data("invalid".utf8).write(to: store.folder(alternate.id).appendingPathComponent("Waterfall.json"))
    audit = try await store.assess(reusing: audit)
    precondition(audit.items.contains { $0.eligible && $0.mediaIssue && !$0.audio && !$0.iq })
    precondition(audit.items.filter { $0.problem != nil }.count == 2 && TrainingDataset.reviewQueue(audit.items).isEmpty)

    let url = folder.appendingPathComponent("export.json")
    let count = try await store.exportDataset(to: url)
    let data = try Data(contentsOf: url)
    let packet = try JSONDecoder().decode(TrainingDataset.Package.self, from: data)
    precondition(count == 1 && packet.examples.count == 1 && packet.rows == 32 && packet.columns == 32)
    let example = packet.examples[0]
    precondition(example.id == best.id && example.label == "NARROW FM" && example.pixels == image.pixels)
    precondition(example.widthHz == 1_500 && example.binHz == 500 && example.originalColumns == 512)
    precondition(example.frequencyGroupHz == dial && example.sessionGroup == run.uuidString)
    precondition(!String(decoding: data, as: UTF8.self).contains("PRIVATE"))

    func expectNoExport(only ids: Set<UUID>? = nil) async throws {
        do {
            _ = try await store.exportDataset(to: url, only: ids)
            preconditionFailure("Export included stale or unselected labels")
        } catch is RadioError {}
    }
    try await expectNoExport(only: [pending.id])
    best.verdict = .rejected
    try await store.review(best)
    try await expectNoExport()
    best.verdict = .accepted
    try await store.review(best)
    let restored = try await store.assess()
    precondition(restored.items.contains(where: \.eligible))
    try await store.remove(best.id)
    try await expectNoExport()
    print("PASS: Training waterfall quality, review queue, conflicts, duplicate suppression and fresh export")

    var control = try await save(9_620_000, 191, .pending)
    control.label = SignalModelEvaluation.controlLabel
    try await store.review(control)
    let controlFile = store.folder(control.id).appendingPathComponent("Waterfall.json")
    let weak = trace(191).map { $0.map { min(-84, $0) } }
    let weakData = try JSONEncoder().encode(weak)
    try weakData.write(to: controlFile)
    var checked = try await store.assess()
    precondition(checked.items.contains { $0.id == control.id && $0.waterfall == nil &&
        $0.warning?.contains(SignalModelEvaluation.controlLabel) == true })
    try await expectNoExport(only: [control.id])
    control.verdict = .accepted
    try await store.review(control)
    checked = try await store.assess(reusing: checked)
    let exported = try checked.package(only: [control.id]).examples
    precondition(exported.count == 1 && exported[0].label == "NOISE / INTERFERENCE")
    precondition(exported[0].pixels.max() == 64, "A 1 dB trace must retain the 4 dB normalization floor")
    let unchanged = try Data(contentsOf: controlFile)
    precondition(weakData == unchanged)

    var duplicate = try await save(9_630_000, 175, .accepted)
    duplicate.label = "noise"
    try await store.review(duplicate)
    try weakData.write(to: store.folder(duplicate.id).appendingPathComponent("Waterfall.json"))
    checked = try await store.assess(reusing: checked)
    precondition(checked.items.filter(\.eligible).count == 1, "Control aliases must deduplicate without conflicting")
    try await store.remove(duplicate.id)
    control.verdict = .rejected
    try await store.review(control)
    try await expectNoExport(only: [control.id])
    control.verdict = .accepted
    control.label = "AM"
    try await store.review(control)
    try await expectNoExport(only: [control.id])
    control.label = "Interference"
    try await store.review(control)
    try JSONEncoder().encode(weak.map { $0.map { _ in -85 } }).write(to: controlFile)
    try await expectNoExport(only: [control.id])
    print("PASS: only explicitly confirmed controls allow low contrast, flat data excluded, review changes rechecked")
    try await checkTrainingCapacity(folder.appendingPathComponent("capacity"))
}

private func checkTrainingCapacity(_ root: URL) async throws {
    precondition(TrainingStore.maximumSamples == 10_000 && TrainingStore.maximumBytes == 4_294_967_296)
    let dial: UInt32 = 9_395_000
    let target = SignalObservation(snapshot: RadioSnapshot(tunedFrequency: dial, mode: .shortwaveAM),
        rows: [], frequency: Double(dial), frozen: true, device: 0, generation: nil, capturedAt: Date(),
        receiverName: "Test SDR", antenna: "Test dipole")
    var measured = SignalMeasurements()
    measured.lower = -1_000
    measured.upper = 1_000
    measured.rows = Array(repeating: [-80, -80, -80, -70, -50, -65, -80, -80], count: 8)
    let media = SignalDiscoveryMedia(target: target, measurements: measured, clip: nil)
    func entry() -> SignalDiscovery {
        SignalDiscovery(target: target, measurements: measured, filter: nil, suggestions: [])
    }
    @Sendable func capture(_ store: TrainingStore, _ item: SignalDiscovery, reserveGB: Int = 0) async throws -> Bool {
        do {
            try await store.save(item, media: media, tap: nil, run: nil, center: dial + 128_000,
                                 rate: 2_048_000, reserveGB: reserveGB)
            return true
        } catch is RadioError { return false }
    }

    // Reopen the old, full library in place. Reviewed data must survive the
    // change, and quota checks have to keep working between UI refreshes.
    let old = TrainingStore(root: root, sampleLimit: 500)
    for _ in 0..<500 {
        let saved = try await capture(old, entry())
        precondition(saved)
    }
    let oldFull = try await capture(old, entry())
    precondition(!oldFull)
    var reviewed = try await old.list().samples.first!
    reviewed.verdict = .accepted
    reviewed.label = "AM"
    try await old.review(reviewed)

    let upgraded = TrainingStore(root: root)
    let blocked = try await capture(upgraded, entry(), reserveGB: 1_000_000_000)
    precondition(!blocked, "Disk reserve must take precedence over library capacity")
    let another = try await capture(upgraded, entry())
    let reopened = try await upgraded.list()
    precondition(another && reopened.samples.count == 501 && reopened.unreadable == 0)
    precondition(reopened.samples.contains { $0.id == reviewed.id && $0.verdict == .accepted && $0.label == "AM" })

    let shared = TrainingStore(root: root, sampleLimit: 502)
    let a = entry(), b = entry()
    async let rtl = capture(shared, a)
    async let rsp = capture(shared, b)
    let pair = try await (rtl, rsp)
    let full = try await shared.list()
    precondition(pair.0 != pair.1 && full.samples.count == 502, "Only one receiver can take the last slot")

    let bytes = TrainingStore(root: root, limit: full.bytes)
    let tooLarge = try await capture(bytes, entry())
    precondition(!tooLarge)
    reviewed.notes = "A larger review exceeds the byte quota"
    do {
        try await bytes.review(reviewed)
        preconditionFailure("Review exceeded byte quota")
    } catch is RadioError {}
    try await bytes.remove(pair.0 ? a.id : b.id)
    let replaced = try await capture(bytes, entry())
    let final = try await TrainingStore(root: root).list()
    precondition(replaced && final.samples.count == 502 && final.bytes == full.bytes)
    precondition(final.samples.first { $0.id == reviewed.id }?.notes == "")
    print("PASS: Training library upgrade beyond 500, shared last slot, byte quota, disk reserve and review persistence")
}
