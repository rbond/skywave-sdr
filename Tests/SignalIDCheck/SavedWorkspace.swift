import SwiftUI
@testable import SkywaveSDR

@MainActor func checkSavedWorkspace(_ folder: URL) async throws {
    typealias Mode = DiscoveryWorkspace.ViewMode
    precondition(Mode.receiver.available(hasRadios: false) == .saved)
    precondition(Mode.all.available(hasRadios: false) == .saved)
    precondition(Mode.all.available(hasRadios: false, retainedSessions: true) == .all)
    precondition(Mode.receiver.available(hasRadios: false, retainedSessions: true) == .saved)
    precondition(Mode.monitoring.available(hasRadios: false) == .monitoring)
    precondition(Mode.report.available(hasRadios: false) == .report)
    precondition(Mode.saved.available(hasRadios: true) == .saved)
    precondition(Mode.receiver.available(hasRadios: true) == .receiver)

    let suite = UUID().uuidString
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let root = folder.appendingPathComponent("offline-workspace")
    let journal = SignalJournalStore(folder: root.appendingPathComponent("Discoveries"))
    let fleet = DiscoveryFleet(root: root, preferences: prefs, journal: journal)
    let receiver = TestReceiver()
    receiver.connected = false
    let session = RadioSession(radio: receiver, preferences: prefs, pinDatabaseURL: root.appendingPathComponent("pins"),
                               transmissionFolder: root.appendingPathComponent("recordings"))
    let presentation = DiscoveryTrainingPresentation()
    let device = receiver.device
    let now = Date()
    let dial: UInt32 = 6_050_000
    var run = OvernightSession(start: now.addingTimeInterval(-3600), deadline: now, device: device.id,
        receiver: device.discoveryLabel, dial: dial, mode: .shortwaveAM, keepAwake: false)
    run.receiverKey = device.discoveryKey
    run.setup = DiscoverySetup(site: "Test site", antenna: "20 Meter Dipole")
    run.completion = "Timer finished"
    run.through = now
    let reports = root.appendingPathComponent("Overnight")
    try FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
    try JSONEncoder().encode(run).write(to: reports.appendingPathComponent(run.id.uuidString + ".json"))
    let target = SignalObservation(snapshot: RadioSnapshot(tunedFrequency: dial, mode: .shortwaveAM),
        rows: [], frequency: Double(dial), frozen: true, device: device.id, generation: nil,
        receiverName: device.discoveryLabel)
    var m = SignalMeasurements()
    m.lower = -8_000
    m.upper = 8_000
    m.rows = Array(repeating: (0..<32).map { $0 == 16 ? Float(-41) : Float(-85) }, count: 16)
    let entry = SignalDiscovery(target: target, measurements: m, filter: nil, suggestions: [])
    let media = SignalDiscoveryMedia(target: target, measurements: m, clip: nil)
    try await journal.training.save(entry, media: media, tap: nil, run: run.id, center: dial, rate: 2_048_000, reserveGB: 0)
    var manual = SignalDiscovery(target: target, measurements: m, filter: nil, suggestions: [])
    manual.title = "Manual recording"
    try await journal.training.save(manual, media: media, tap: nil, run: nil, center: dial, rate: 2_048_000, reserveGB: 0)
    let counts = try await journal.training.savedCounts()
    precondition(counts.total == 2 && counts.unreviewed == 2 && counts.sessions == [run.id: 1])
    let file = journal.training.folder(entry.id).appendingPathComponent("Sample.json")
    let original = try Data(contentsOf: file)
    let tuning = GuidedTuning(session: session, fleet: fleet)
    let saved = DiscoveryTrainingPresentation.Request()
    let fromReport = DiscoveryTrainingPresentation.Request(run: run.id)
    precondition(!saved.canCollect([device]) && !fromReport.canCollect([device]))
    precondition(!tuning.tune(entry, mode: .shortwaveAM) && !receiver.running)
    precondition(session.listeningReceiver == nil && fleet.receivers(in: session).isEmpty)
    let layout = ProcessInfo.processInfo.environment["SIGNAL_ID_LIVE_LAYOUT"] == "1"
    if layout {
        let host = NSHostingView(rootView: DiscoveryWorkspace(session: session, fleet: fleet)
            .background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(500))
        host.layoutSubtreeIfNeeded()
        precondition(host.bounds.width <= 900 && host.bounds.height <= 600)
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { preconditionFailure() }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: ".build/discovery-saved.png"))
    }
    precondition(fleet.hunts.isEmpty && prefs.string(forKey: "DiscoveryOriginalReceiver") == nil)
    receiver.connected = true
    session.updateReceiverSelection([device])
    let hunt = fleet.hunt(for: device)
    presentation.request = .init(hunt: hunt)
    let active = presentation.request!
    precondition(active.canCollect(session.receiverDevices) && active.collector === hunt.training)
    precondition(!active.canCollect([RadioDevice(id: device.id, name: "Different SDR")]))
    let host = layout ? NSHostingView(rootView: DiscoveryTrainingSheet(session: session, fleet: fleet, request: active)) : nil
    if let host {
        host.setFrameSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
    }
    receiver.connected = false
    session.updateReceiverSelection([])
    precondition(!active.canCollect(session.receiverDevices) && presentation.request?.id == active.id)
    precondition(!tuning.tune(entry, mode: .shortwaveAM) && !receiver.running)
    if let host {
        try await Task.sleep(for: .milliseconds(200))
        host.layoutSubtreeIfNeeded()
        precondition(host.bounds.width <= 960 && host.bounds.height <= 700)
    }
    receiver.connected = true
    session.updateReceiverSelection([device])
    precondition(active.canCollect(session.receiverDevices) && !saved.canCollect(session.receiverDevices))
    precondition(presentation.request?.id == active.id && active.collector === hunt.training)
    let after = try Data(contentsOf: file)
    precondition(after == original && !receiver.running && !hunt.enabled && !hunt.training.enabled)
    print("PASS: saved startup, manual and session captures, review across USB changes, unavailable tuning and collector isolation")
}
