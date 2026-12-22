import Foundation
@testable import SkywaveSDR

@MainActor func checkHistoricalProfiles(_ folder: URL) async throws {
    let root = folder.appendingPathComponent("historical-profiles")
    let suite = UUID().uuidString
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    let journal = SignalJournalStore(folder: root.appendingPathComponent("Discoveries"))
    let fleet = DiscoveryFleet(root: root, preferences: preferences, journal: journal)
    let rtl = fleet.hunt(for: RadioDevice(id: 1, name: "RTL", identity: "test-rtl"))
    let rsp = fleet.hunt(for: RadioDevice(id: 2, name: "RSP", identity: "test-rsp"))
    let activeSetup = rtl.options.setup
    let service = HistoricalProfiles(root: root, journal: journal)
    let notebook = fleet.notebook
    await notebook.load()
    let dial: UInt32 = 9_580_000
    let start = Calendar.current.startOfDay(for: Date()).addingTimeInterval(-7_200)
    let original = DiscoverySetup(site: "Original site", antenna: "Original antenna")

    func session(_ hunt: SignalHunt, _ date: Date) -> OvernightSession {
        let source = hunt.discoverySource
        var run = OvernightSession(start: date, deadline: date.addingTimeInterval(3_600), device: hunt.device!.id,
            receiver: source.receiver, dial: dial, mode: .shortwaveAM, keepAwake: false)
        run.receiverKey = source.key
        run.setup = original
        run.completion = "Timer finished"
        run.through = run.deadline
        run.signals[dial] = OvernightSignal(frequency: dial, duration: 42, appearances: 2, peak: 18)
        return run
    }

    // All records use the same dial and original setup. Even a manual record
    // from the same receiver and instant must be left alone.
    struct Linked {
        let sample, entry, window: UUID
        var metadata: [String] {
            ["Discoveries/Training/\(sample)/Sample.json", "Discoveries/\(entry)/entry.json",
             "ReceptionHistory/\(window).plist"]
        }
        var media: [String] {
            ["Discoveries/\(entry)/capture.plist"] + ["Audio.wav", "Capture.cu8", "Waterfall.json"]
                .map { "Discoveries/Training/\(sample)/" + $0 }
        }
    }

    func capture(_ run: OvernightSession, _ bin: Int, manual: Bool = false) async throws -> Linked {
        let id = manual ? nil : run.id
        let date = run.start.addingTimeInterval(10)
        let target = SignalObservation(snapshot: RadioSnapshot(tunedFrequency: dial, mode: run.mode),
            rows: [], frequency: Double(dial), frozen: true, device: run.device, generation: nil,
            capturedAt: date, receiverName: run.receiver, antenna: "Hardware port A")
        var m = SignalMeasurements()
        m.lower = -8_000
        m.upper = 8_000
        var row = [Float](repeating: -80, count: 32)
        row[bin] = -50
        m.rows = Array(repeating: row, count: 12)
        let media = SignalDiscoveryMedia(target: target, measurements: m, clip: Data([1, 2, 3]))
        var entry = SignalDiscovery(target: target, measurements: m, filter: nil, suggestions: [])
        entry.setup = original
        entry.setup?.site = "Site on journal entry"
        entry.notes = "Keep these notes"
        try await journal.save(entry, media: media)
        var sample = SignalDiscovery(target: target, measurements: m, filter: nil, suggestions: [])
        sample.setup = original
        let tap = TrainingTap(audioRate: 48_000, includeIQ: true)
        tap.append([127, 128, 129, 130], [0.1, -0.1, 0.2, -0.2])
        try await journal.training.save(sample, media: media, tap: tap, run: id, center: dial,
                                        rate: 2_048_000, reserveGB: 0)
        let source = DiscoverySource(key: run.receiverKey!, receiver: run.receiver, setup: original)
        let band = DiscoveryBand(source: source, mode: run.mode, lower: dial - 10_000, upper: dial + 10_000,
                                 settings: "Session test", session: id)
        notebook.sample([dial: DiscoveryReading(margin: 18, narrow: true, visible: true)], band: band, at: date)
        notebook.finish(source.key)
        return Linked(sample: sample.id, entry: entry.id, window: notebook.windows.first { $0.band.session == id }!.id)
    }

    var a = session(rtl, start), b = session(rsp, start.addingTimeInterval(1))
    var older = session(rtl, start.addingTimeInterval(-86_400))
    let first = try await capture(a, 1), second = try await capture(b, 2)
    let old = try await capture(older, 3), manual = try await capture(a, 4, manual: true)
    notebook.waitForWrites()
    a.discoveryIDs = [first.entry]
    b.discoveryIDs = [second.entry]
    older.discoveryIDs = [old.entry]
    a.trainingCount = 1
    try rtl.overnight.archive.save(older)
    try FileManager.default.setAttributes([.modificationDate: older.through],
        ofItemAtPath: root.appendingPathComponent("Overnight/\(older.id).json").path)
    try rtl.overnight.archive.save(a)
    try rsp.overnight.archive.save(b)
    rtl.overnight.load()
    rsp.overnight.load()
    fleet.reports.finished(a) { preconditionFailure($0) }
    fleet.reports.waitForWrites()
    let combined = "Overnight/Combined/\(a.morning).txt"
    func snapshot(_ paths: [String], under directory: URL = root) throws -> [Data] {
        try paths.map { try Data(contentsOf: directory.appendingPathComponent($0)) }
    }
    let unchanged = first.media + second.metadata + old.metadata + manual.metadata +
        ["Overnight/\(older.id).json", "Receivers/\(b.receiverKey!)/Overnight/\(b.id).json"]
    let otherFiles = try snapshot(unchanged)
    let edit = HistoricalProfileEdit(antenna: "Attic VHF/UHF", site: nil)
    let stale = try await service.preview(run: a, edit: edit)
    precondition(stale.entries == 1 && stale.samples == 1 && stale.windows == 1)
    var staleEntry = try await journal.list().records.first { $0.id == first.entry }!
    var review = try await journal.training.list().samples.first { $0.id == first.sample }!
    review.verdict = .accepted
    review.label = "AM"
    review.notes = "New review since preview"
    try await journal.training.review(review)

    let files = first.metadata + ["Overnight/\(a.id).json", "Overnight/\(a.id).txt", combined]
    let baseline = try snapshot(files)
    do {
        _ = try await service.apply(stale)
        preconditionFailure("A stale preview overwrote a later review")
    } catch {}
    let preview = try await service.preview(run: a, edit: edit)
    let before = try snapshot(files)
    precondition(before == baseline)
    let result = try await service.apply(preview)
    let restored = try snapshot(files, under: result.backup)
    let unaffected = try snapshot(unchanged)
    precondition(restored == baseline && unaffected == otherFiles)
    let expected = DiscoverySetup(site: original.site, antenna: "Attic VHF/UHF")
    precondition(result.run.setup == expected && result.run.trainingCount == 1)
    func refresh(_ result: HistoricalProfileResult) {
        notebook.updateHistoricalProfile(result)
        for hunt in fleet.hunts.values { hunt.overnight.updateHistoricalProfile(result) }
        precondition(rtl.overnight.report?.setup == result.run.setup && rsp.overnight.report?.setup == original)
        precondition(notebook.windows.first { $0.id == first.window }?.band.source.setup == result.run.setup)
        precondition(notebook.windows.filter { $0.id != first.window }.allSatisfy { $0.band.source.setup == original })
    }
    refresh(result)
    let saved = try await journal.training.list().samples.first { $0.id == first.sample }!
    precondition(saved.entry.setup == expected && saved.entry.antenna == "Hardware port A")
    precondition(saved.verdict == .accepted && saved.label == "AM" && saved.notes == review.notes)
    let record = try await journal.list().records.first { $0.id == first.entry }!
    precondition(record.setup == DiscoverySetup(site: "Site on journal entry", antenna: expected.antenna))
    precondition(record.antenna == "Hardware port A" && record.notes == "Keep these notes")
    let reopened = DiscoveryNotebook(root: root)
    await reopened.load()
    let block = reopened.windows.first { $0.id == first.window }!
    precondition(block.band.source.setup == expected && block.signals[dial]?.peak == 18)
    let history = try await fleet.reports.history()
    precondition(history.first { $0.id == a.id }?.setup == expected)
    let reports = try snapshot(["Overnight/\(a.id).txt", combined]).map { String(decoding: $0, as: UTF8.self) }
    precondition(reports[0] == result.run.summary && reports[0].contains(expected.label))
    precondition(reports[1] == DiscoverySummary(history, morning: a.morning).text && reports[1].contains(original.label))

    let location = HistoricalProfileEdit(antenna: nil, site: "Corrected site")
    let next = try await service.preview(run: result.run, edit: location)
    let moved = try await service.apply(next)
    refresh(moved)
    let corrected = DiscoverySetup(site: "Corrected site", antenna: expected.antenna)
    // Editors opened before either correction can still save their own fields
    // without reverting the corrected antenna or location.
    review.notes = "Updated by an older review sheet"
    staleEntry.notes = "Updated by an older journal editor"
    try await journal.training.review(review)
    try await journal.save(staleEntry, media: nil)
    let updated = try await journal.training.list().samples.first { $0.id == first.sample }!
    let changed = try await journal.list().records.first { $0.id == first.entry }!
    precondition(moved.run.setup == corrected && updated.entry.setup == corrected && changed.setup == corrected)
    precondition(updated.notes == review.notes && changed.notes == staleEntry.notes)
    precondition(rtl.options.setup == activeSetup)

    // The second receiver uses a nested archive. Its correction must rebuild
    // the same combined report while keeping the first receiver's edit.
    let other = HistoricalProfileEdit(antenna: "20 m dipole", site: nil)
    let otherPreview = try await service.preview(run: b, edit: other)
    let otherResult = try await service.apply(otherPreview)
    let otherSample = try await journal.training.list().samples.first { $0.id == second.sample }!
    let combinedText = try String(contentsOf: root.appendingPathComponent(combined), encoding: .utf8)
    precondition(otherResult.run.setup?.antenna == "20 m dipole" && otherSample.entry.setup == otherResult.run.setup)
    precondition(combinedText.contains(corrected.label) && combinedText.contains("Original site · 20 m dipole"))

    // Correcting an older report must not promote it over a newer session.
    // A calendar day can hold windows from multiple runs. A profile change
    // must update only the linked summary and back up that day atomically.
    let archive = DiscoveryCalendarArchive(root: root)
    let startOfVisit = older.start.addingTimeInterval(60)
    let oldSource = DiscoverySource(key: rtl.discoverySource.key, receiver: older.receiver, setup: original)
    func archivedVisit(_ session: UUID) -> DiscoveryWindow {
        let band = DiscoveryBand(source: oldSource, mode: older.mode, lower: dial - 10_000, upper: dial + 10_000,
                                 settings: "Calendar", session: session)
        var window = DiscoveryWindow(start: startOfVisit, band: band)
        window.observe([dial: DiscoveryReading(margin: 20, narrow: true, visible: true)], at: startOfVisit)
        return window
    }
    let linked = archivedVisit(older.id), unrelated = archivedVisit(UUID())
    try archive.archive([linked, unrelated], since: ChannelActivityLog.retentionStart())
    let archivedPath = ["CalendarHistory/\(linked.day).plist"]
    let priorDay = try snapshot(archivedPath)
    let prior = try await service.preview(run: older, edit: edit)
    precondition(prior.windows == 2)
    let priorResult = try await service.apply(prior)
    let backupDay = try snapshot(archivedPath, under: priorResult.backup)
    let updatedDay = try archive.load(since: ChannelActivityLog.retentionStart())
    precondition(backupDay == priorDay && updatedDay.first { $0.id == linked.id }?.band.source.setup == expected)
    precondition(updatedDay.first { $0.id == unrelated.id }?.band.source.setup == original)
    notebook.updateHistoricalProfile(priorResult)
    rtl.overnight.updateHistoricalProfile(priorResult)
    let latest = try rtl.overnight.archive.latest()
    precondition(latest?.id == a.id && rtl.overnight.report?.id == a.id)
    if let noOp = try? await service.preview(run: moved.run, edit: location) {
        precondition(noOp.changes == 0)
        do {
            _ = try await service.apply(noOp)
            preconditionFailure("Applied an edit without any changes")
        } catch {}
    }
    var active = session(rsp, start.addingTimeInterval(4_000))
    active.completion = nil
    try rsp.overnight.archive.save(active)
    for (run, invalid) in [(active, edit), (session(rtl, start), edit),
                           (moved.run, HistoricalProfileEdit(antenna: String(repeating: "A", count: 61), site: nil))] {
        do {
            _ = try await service.preview(run: run, edit: invalid)
            preconditionFailure("Preview accepted an unfinished session, missing run or invalid edit")
        } catch {}
    }
    print("PASS: historical antenna and location changes by session, isolated receivers, media, reviews, backups and stale previews")
}
