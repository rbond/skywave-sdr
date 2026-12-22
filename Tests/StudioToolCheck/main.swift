import AppKit
import SwiftUI
@testable import SkywaveSDR

@MainActor private func exercise(_ root: URL) async throws {
    let prefs = Fixtures.prefs
    defer { prefs.removePersistentDomain(forName: Fixtures.suite); Fixtures.checkFrame = {} }
    let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay RSP2pro · Simulated",
                          family: .sdrplay, identity: "tools-rsp")
    let spare = RadioDevice(id: 1, name: "RTL-SDR · Simulated", identity: "tools-rtl")
    let devices = [rsp, spare]
    let desk = ToolRadio(devices), scanner = ToolRadio(devices)
    let clips = root.appendingPathComponent("clips")
    let serial = APRSSerialInput(discover: { [] }, connect: { _,_,_ in
        throw RadioError.message("Unexpected serial request")
    })
    let fleet = DiscoveryFleet(root: root.appendingPathComponent("discovery"), preferences: prefs,
                               journal: SignalJournalStore(folder: root.appendingPathComponent("journal")))
    let session = RadioSession(radio: desk, preferences: prefs, pinDatabaseURL: root.appendingPathComponent("pins.sqlite"),
        transmissionFolder: clips, backgroundRadio: scanner,
        kenwoodRemoteAPRS: KenwoodRemoteAPRS(serial: serial,
            inbox: APRSMessageInbox(historyURL: nil, preferences: prefs, preferenceKey: "tools.usb"), preferences: prefs),
        discoveryFleet: fleet)
    session.updateReceiverSelection(devices)
    session.selectReceiver(rsp.id)
    session.listen(94_900_000, mode: .broadcastFM)
    let hunt = fleet.hunt(for: rsp)
    let home = DiscoverySetup(site: "Home", antenna: "FM loop")
    hunt.options.saved += [home, DiscoverySetup(site: "Home", antenna: "20 m dipole")]
    hunt.use(home)
    await hunt.prepare(using: HuntIndex())
    hunt.enabled = true
    hunt.watch(94_900_000, name: "Local FM")
    let end = Date()
    for offset in -28...0 { fleet.pump(session, now: end.addingTimeInterval(Double(offset) / 5)) }
    guard !hunt.signals.isEmpty else { throw RadioError.message("No simulated FM detection") }
    let stations = [
        PinnedStation(frequency: 94_900_000, mode: .broadcastFM, name: "The Bull"),
        PinnedStation(frequency: 99_700_000, mode: .broadcastFM, name: "Local FM"),
        PinnedStation(frequency: 146_520_000, mode: .amateurFM, name: "2 m simplex"),
        PinnedStation(frequency: 162_550_000, mode: .weather, name: "Weather Radio")
    ]
    for station in stations { session.togglePin(station) }
    let pins = session.pinnedStations.map(\.id)
    guard pins.count == stations.count else { throw RadioError.message("Missing fixture pins") }
    let now = Date()
    let archive = TransmissionArchive(folder: clips)
    let audio = TransmissionAudio(samples: Array(repeating: 0, count: 48_000), sampleRate: 12_000)
    for (i, pin) in stations.enumerated() {
        let clip = TransmissionClip(id: UUID(), stationName: pin.name, frequency: pin.frequency, mode: pin.mode,
            capturedAt: now.addingTimeInterval(Double(-90 * (1 + i))), duration: audio.duration,
            audioBytes: audio.samples.count * 2)
        try await archive.save(clip, audio: audio)
        for n in 0..<150 where n % 7 != 2 {
            let block = DateInterval(start: now.addingTimeInterval(-3600 * Double(n) - 120), duration: 60)
            session.channelActivity.note(pin.id, period: block, active: (n * n + n * 5) % 13 < 5)
        }
    }
    await session.channelActivity.flush()
    let baseline = (desk.starts, desk.stops, desk.epoch)
    Fixtures.checkFrame = {
        guard desk.running, desk.frequency == 94_900_000, session.selectedDevice == rsp.id,
              (desk.starts, desk.stops, desk.epoch) == baseline, !serial.isRunning,
              session.pinnedStations.map(\.id) == pins, fleet.hunt(for: rsp) === hunt, hunt.enabled else {
            throw RadioError.message("Live radio, receiver selection, Discovery or pins changed")
        }
    }
    try await checkDiscovery(session, fleet: fleet, prefs: prefs)
    try await checkSignalID(session, root: root, prefs: prefs)
    try await checkTraining(session, fleet: fleet, prefs: prefs)
    try await checkScanning(session, scanner: scanner, spare: spare)
    try await render(TransmissionInboxView(inbox: session.transmissionInbox), "inbox", width: 870, height: 590, compare: true, rootWindow: true)
    let filter = TransmissionInboxFilter(station: stations[0].id,
        intervals: [DateInterval(start: now.addingTimeInterval(-3600), end: now)], title: "The Bull · Past hour")
    try await render(TransmissionInboxView(inbox: session.transmissionInbox, filter: filter),
                     "inbox-hour", width: 730, height: 510)
    try await checkActivityAnalysis()
    try await checkActivityMonitoring(session)
    try await checkActivityCalendar(session, fleet: fleet, root: root)
    try await render(NetScheduleView(session: session, reader: FixtureCalendar(status: .notDetermined)),
                     "net-permission", width: 880, height: 540, compare: true, rootWindow: true)
    try await render(NetScheduleView(session: session, reader: FixtureCalendar(status: .fullAccess)),
                     "net-schedule", width: 880, height: 540, compare: true, rootWindow: true)
    let schedule = ShortwaveSchedule(season: ShortwaveSchedule.season(at: now), downloaded: now, broadcasts: [
        ShortwaveBroadcast(id: 1, frequency: 6_050_000, startMinute: 0, endMinute: 1440,
            firstDay: now.addingTimeInterval(-172_800), lastDay: now.addingTimeInterval(86_400),
            weekdays: "1234567", broadcaster: "Example Radio", site: "Simulated", languages: ["English"],
            target: "North America", zones: [8], modulation: "D")
    ])
    try await render(ShortwaveGuideView(session: session, loadSchedule: { schedule }),
                     "shortwave", width: 990, height: 585, compare: true, rootWindow: true)
    try await render(SpectrumChartView(chart: .allocations), "allocations", width: 1020, height: 700, compare: true, rootWindow: true)
    try await render(RFBandGuideView(), "bands", width: 900, height: 580, compare: true, rootWindow: true)
    try await render(CellularExplorerView(session: session, directory: CellularLicenseDirectory(folder: root.appendingPathComponent("licenses"))),
                     "cellular", width: 980, height: 780, compare: true, rootWindow: true)
    try await render(WaterfallDetectionList(enabled: true, sensitivity: .constant(.normal),
        detector: .constant(hunt.stream.detector)) { _ in }, "detections", width: 415, height: 398, compare: true)
    try Fixtures.checkFrame()
    guard try await archive.list().count == stations.count else { throw RadioError.message("Clip archive changed") }
    print("PASS  Stable Desk playback, discovery, pinned stations and clips through all switches")
}

@MainActor private func checkScanning(_ session: RadioSession, scanner: ToolRadio, spare: RadioDevice) async throws {
    session.results = [(94_900_000, "The Bull", "Country"), (97_100_000, "Example", "Morning show"),
                       (99_700_000, "Local FM", "Pop"), (101_500_000, "Jazz", "Now playing")].enumerated().map { i, row in
        FMScanResult(id: UInt32(row.0), margin: Float(28 - i * 4), pilot: i != 2,
                     rds: RDSInfo(station: row.1, text: row.2))
    }
    session.scanStatus = "Scan complete · 4 stations"
    session.progress = 1
    session.amResults = [590_000, 750_000, 920_000, 1_010_000].map {
        FMScanResult(id: $0, margin: 23, pilot: false, rds: RDSInfo())
    }
    session.amStatus = "Scan complete · 4 stations"
    session.amProgress = 1
    try await render(FMScanView(session: session), "fm", width: 1030, height: 590, compare: true, rootWindow: true)
    try await render(AMScanView(session: session), "am", width: 825, height: 590, compare: true, rootWindow: true)
    try await render(PinnedScanView(session: session), "pins", width: 660, height: 540, compare: true, rootWindow: true)
    try await render(AntennaTestView(session: session), "antenna", width: 920, height: 710, compare: true, rootWindow: true)

    // Switch the layout while a second radio is really advancing through
    // the scan loop. Only explicitly closing this window may cancel its work.
    let original = Fixtures.checkFrame
    defer { Fixtures.checkFrame = original; session.cancelScan() }
    session.startScan(threshold: 12, rdsSeconds: 0, receiverID: spare.id)
    let start = scanner.epoch
    Fixtures.checkFrame = {
        try original()
        guard session.activeBand == .fm, session.assignedReceiver?.id == spare.id, scanner.running else {
            throw RadioError.message("Layout change stopped or reassigned the FM scan")
        }
    }
    try await render(FMScanView(session: session), "fm-active", width: 1000, height: 530, compare: true, rootWindow: true)
    Fixtures.checkFrame = original
    for _ in 0..<30 where session.scanning { try await Task.sleep(for: .milliseconds(50)) }
    guard scanner.epoch > start, !session.scanning else {
        throw RadioError.message("Scan failed to advance or did not stop on close")
    }
    print("PASS  Second receiver kept scanning until its own window closed")
}

@_cdecl("studio_tool_check_main")
func studioToolCheckMain() -> Int32 {
    runToolChecks(identifier: "com.skywave.check.studio-tools", exercise: exercise)
}
