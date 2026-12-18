import AppKit
import SwiftUI
@testable import SkywaveSDR

/// Exercise the live receiver and a completed report at the same time. The
/// report and schedule are synthetic, and only the scratch archive is written.
@MainActor func checkDiscovery(_ session: RadioSession, fleet: DiscoveryFleet, prefs: UserDefaults) async throws {
    guard prefs !== UserDefaults.standard, let device = session.listeningReceiver,
          !fleet.root.path.hasPrefix(URL.applicationSupportDirectory.path),
          !fleet.journal.training.root.path.hasPrefix(URL.applicationSupportDirectory.path) else {
        throw RadioError.message("Discovery checks require a simulated radio and an isolated fleet.")
    }
    let hunt = fleet.hunt(for: device)
    let training = DiscoveryTrainingPresentation()
    let playback = session.radio.snapshot()
    let owner = session.selectedDevice
    let watched = hunt.watches.map(\.id)
    let detected = hunt.signals.map(\.id)
    let enabled = hunt.enabled
    let now = Date()
    let start = now.addingTimeInterval(-3600)
    let dial: UInt32 = 6_050_000
    let station = ShortwaveBroadcast(id: 1, frequency: dial, startMinute: 0, endMinute: 1440,
        firstDay: now.addingTimeInterval(-172_800), lastDay: now.addingTimeInterval(86_400),
        weekdays: "1234567", broadcaster: "Example Radio", site: "Test station",
        languages: ["English"], target: "", zones: [], modulation: "D",
        transmitter: SpectrumLocation(latitude: 33.75, longitude: -84.39), country: "United States")
    let schedule = ShortwaveSchedule(season: ShortwaveSchedule.season(at: now), downloaded: now,
                                     broadcasts: [station])
    let index = HuntIndex(schedule: schedule)
    let setup = DiscoverySetup(site: "Home", antenna: "20 m dipole")
    var run = OvernightSession(start: start, deadline: now, device: device.id, receiver: device.discoveryLabel,
                               dial: dial, mode: .shortwaveAM, keepAwake: false)
    run.through = now
    run.receiverKey = device.discoveryKey
    run.setup = setup
    run.completion = "Timer finished"
    run.buckets = (0..<12).map { i in
        OvernightBucket(start: start.addingTimeInterval(300 * Double(i)), covered: 300,
                        busy: i.isMultiple(of: 2) ? 154 : 208, noiseTotal: -24_000)
    }
    let signal = OvernightSignal(frequency: dial, duration: 120, appearances: 4, peak: 23,
                                 lastDetection: now, station: station.broadcaster)
    run.signals[dial] = signal
    run.signals[6_070_000] = OvernightSignal(frequency: 6_070_000, duration: 21, appearances: 2, peak: 14)
    try hunt.overnight.archive.save(run)
    let file = hunt.overnight.archive.folder.appendingPathComponent(run.id.uuidString + ".json")
    let original = try Data(contentsOf: file)

    let discovery = DiscoveryWorkspace(session: session, fleet: fleet).environment(\.discoveryIndex, index)
    try await render(discovery, "discovery", width: 1100, height: 740, compare: true, rootWindow: true)
    try await render(discovery, "discovery-compact", width: 900, height: 600, rootWindow: true)
    try await render(SavedDiscoveryView(fleet: fleet) { _ in }.environmentObject(training),
                     "discovery-saved", width: 960, height: 600, compare: true)
    try await render(SpectrumExplorerView(session: session, hunt: hunt, monitor: hunt.overnight) {},
                     "discovery-explorer", width: 960, height: 620, compare: true)
    let pages: [(SignalHuntView.Page, String)] = [
        (.watch, "watch"), (.report, "activity"), (.events, "alerts"), (.overnight, "overnight")
    ]
    for (page, name) in pages {
        let view = SignalHuntView(session: session, hunt: hunt, page: .constant(page))
            .environment(\.discoveryIndex, index).environmentObject(training)
        try await render(view, "discovery-" + name, width: 980, height: 680)
    }
    for section in DiscoveryInsightsView.Section.allCases {
        try await render(DiscoveryInsightsView(session: session, hunt: hunt, section: .constant(section)),
                         "discovery-" + section.rawValue.lowercased(), width: 900, height: 490)
    }
    let shortwave: [(ShortwaveIntelligenceView.Section, String)] = [
        (.bets, "bets"), (.carriers, "carriers"), (.upcoming, "upcoming"),
        (.map, "map"), (.history, "history"), (.log, "dx")
    ]
    for (section, name) in shortwave {
        try await render(ShortwaveIntelligenceView(session: session, hunt: hunt, section: .constant(section)),
                         "discovery-shortwave-" + name, width: 960, height: 490)
    }
    try await render(SavedActivityView(fleet: fleet, section: .watch),
                     "discovery-saved-watches", width: 900, height: 470)
    try await render(SavedReceptionView(fleet: fleet, section: .compare),
                     "discovery-saved-compare", width: 900, height: 470)
    try await render(CombinedMorningView(session: session, fleet: fleet, morning: run.morning)
        .environmentObject(training), "discovery-combined", width: 960, height: 620)
    try await render(DiscoveryPatrolEditor(hunt: hunt, bands: PatrolBand.shortwave),
                     "discovery-patrol", width: 724, height: 646)
    try await render(ReportFrequency(run: run, row: signal, records: [], session: session, hunt: hunt),
                     "discovery-frequency", width: 560, height: 480)
    try await render(ReceptionReviewView(run: run, notebook: fleet.notebook, training: fleet.journal.training,
        selection: dial, loadSchedule: { schedule }), "discovery-reception", width: 784, height: 570)
    try await render(HistoricalProfileView(run: run, notebook: fleet.notebook, journal: fleet.journal, setups: [setup],
        pending: { _ in false }, onSave: { _ in preconditionFailure("Unexpected profile change") }),
        "discovery-correction", width: 588, height: 470)
    let after = session.radio.snapshot()
    guard session.selectedDevice == owner, playback.tunedFrequency == after.tunedFrequency,
          playback.mode == after.mode, playback.running == after.running, hunt.enabled == enabled,
          hunt.signals.map(\.id) == detected, hunt.watches.map(\.id) == watched, !hunt.overnight.running,
          !hunt.overnight.patrolEnabled, hunt.recording == nil, training.request == nil,
          try Data(contentsOf: file) == original else {
        throw RadioError.message("Discovery presentation changed the receiver, detection, patrol or saved report.")
    }
    print("PASS  Discovery preserved receiver, detections, watches, timer state and report contents.")
    // Begin with a synthetic deadline. The test never asks macOS to stay
    // awake or starts a hardware patrol.
    let startTime = Date()
    let timed = OvernightSession(start: startTime, deadline: startTime.addingTimeInterval(3_600),
        device: device.id, receiver: device.discoveryLabel, dial: playback.tunedFrequency,
        mode: playback.mode, keepAwake: false)
    guard hunt.overnight.begin(timed) else { throw RadioError.message("Could not stage timed observation") }
    defer { hunt.overnight.end(at: .now, reason: "End of UI check") }
    try await render(OvernightView(session: session, hunt: hunt, monitor: hunt.overnight).environmentObject(training),
                     "discovery-timed", width: 960, height: 605, compare: true)
    guard hunt.overnight.running, !hunt.overnight.holdingAwake, hunt.overnight.report?.id == timed.id,
          hunt.overnight.report?.deadline == timed.deadline else {
        throw RadioError.message("Switching layouts changed the timed observation.")
    }
}
