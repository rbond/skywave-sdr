import SwiftUI
@testable import SkywaveSDR

@MainActor func checkActivityCalendar(_ session: RadioSession, fleet: DiscoveryFleet, root: URL) async throws {
    typealias Browser = ActivityCalendarBrowser
    let now = Date.now
    let pin = PinnedStation(frequency: 146_760_000, mode: .amateurFM, name: "Hilltop")
    let missing = PinnedStation(frequency: 7_275_000, mode: .amateurLSB, name: "Evening net")
    func entry(_ source: ActivityHistorySource, _ id: String, _ mode: ReceiverMode = .amateurFM,
               last: Double? = 0) -> ActivityHistoryEntry {
        .init(channel: .init(frequency: pin.frequency, mode: mode, source: source, receiverID: id,
                            receiverName: "Receiver \(id)"), lastChecked: now,
              lastActive: last.map { now.addingTimeInterval($0) })
    }
    let entries = [entry(.desk, "one"), entry(.discovery, "one|setup"), entry(.pins, "two", last: -90_000),
                   entry(.band, "two", .amateurAM, last: nil)]
    func browser(_ filter: Browser.Filter = .init()) -> Browser {
        Browser(entries: entries, pins: [pin, missing], filter: filter, now: now)
    }
    precondition(browser().rows.count == 2 && browser().receivers.count == 2)
    precondition(browser(.init(scope: .pinned)).rows.last?.id == missing.id)
    precondition(browser(.init(scope: .recent)).rows.first?.entries.count == 2)
    precondition(browser(.init(scope: .discovered)).rows.first?.entries.first?.channel.source == .discovery)
    precondition(browser(.init(band: .hf)).rows.isEmpty)
    precondition(browser(.init(band: .twoMeters, receiver: "one")).rows.first?.entries.count == 2)
    precondition(browser(.init(query: "hill")).rows.count == 1)
    for query in ["146.76", "146.760 MHz", "146760 kHz", "146760000", "146760000 Hz"] {
        precondition(browser(.init(query: query)).rows.count == 2)
    }
    precondition(Browser(entries: entries, pins: []).rows.count == 2)
    precondition(Browser(entries: entries, pins: [], filter: .init(scope: .pinned)).rows.isEmpty)
    print("PASS  Calendar unpinned browsing, setup and source isolation, recent, band, name and numeric search")

    let fm = ActivityHistoryChannel(frequency: 94_900_000, mode: .broadcastFM, source: .desk,
                                    receiverID: "rsp", receiverName: "SDRplay")
    let desk = ActivityHistoryEntry(channel: fm, lastChecked: now.addingTimeInterval(-300), lastActive: now)
    let others = [ReceiverMode.broadcastFM, .hdRadio].map { mode in
        ActivityHistoryEntry(channel: .init(frequency: fm.frequency, mode: mode, source: .discovery,
            receiverID: "rsp|profile", receiverName: "SDRplay"), lastChecked: now, lastActive: now)
    }
    let ranked = Browser(entries: others + [desk], live: [fm])
    precondition(ranked.rows.count == 2 && ranked.rows.first?.entries.first?.channel == fm)
    let filtered = Browser(entries: others + [desk], filter: .init(scope: .discovered), live: [fm])
    precondition(filtered.rows.count == 2 && filtered.liveDesk == [fm])
    precondition(filtered.rows.allSatisfy { $0.entries.allSatisfy { $0.channel.source == .discovery } })
    precondition(Browser(entries: others, live: [fm]).liveDesk.isEmpty)
    print("PASS  Live FM precedes HD and Discovery at 94.9 MHz and remains reachable through filters")

    let radio = session.radio as! ToolRadio
    let device = session.listeningReceiver!
    precondition(session.discoveryFleet === fleet)
    let hunt = fleet.hunt(for: device)
    let setup = hunt.options.setup
    let setupID = ActivityHistoryChannel.profiledReceiverID(device.discoveryKey, setup: setup)
    try await render(DeskReceptionProfileSheet(session: session, hunt: hunt),
                     "desk-profiles", width: 760, height: 500, compare: true)
    let previous = radio.rds
    radio.rfOverload = true
    radio.rds = RDSInfo(pi: 0x199D, receiving: true)
    let clock = ContinuousClock.now
    session.sampleDeskActivity(at: now.addingTimeInterval(-0.1), instant: clock.advanced(by: .milliseconds(-100)))
    session.sampleDeskActivity(at: now, instant: clock)
    guard let live = session.channelActivity.liveDeskChannels.first,
          live.frequency == fm.frequency, live.receiverID == setupID, live.setup == setup else {
        throw RadioError.message("Live Receiver Desk profile diverged from Signal Discovery")
    }
    try await render(ChannelActivityCalendarView(session: session),
                     "calendar", width: 960, height: 610, compare: true, rootWindow: true)
    let observed = try await session.channelActivity.entries()
    let discoveries = try await fleet.notebook.calendarEntries(frequency: fm.frequency)
    let selected = Browser(entries: observed + discoveries + [desk], filter: .init(receiver: setupID), live: [live])
    precondition(selected.hasReceiverFilter(setupID) && selected.hasReceiverFilter(device.discoveryKey))
    let receiver = selected.receivers.first { $0.id == device.discoveryKey }
    precondition(receiver?.name == device.discoveryLabel && receiver?.profiles.count == 1 &&
                 receiver?.profiles.first?.label == setup.label)
    let selectedFM = selected.rows.first { $0.id.mode == .broadcastFM && $0.id.frequency == fm.frequency }
    precondition(selectedFM?.entries.first?.channel == live && selectedFM?.entries.count == 2 &&
                 selectedFM?.entries.last?.channel.source == .discovery)
    print("PASS  One SDR profile filter includes live Desk and Discovery with separate measures")
    radio.rds = previous
    radio.rfOverload = false
    session.sampleDeskActivity()
    precondition(session.channelActivity.liveDeskChannels.isEmpty)

    // A separate empty profile, with no connection to the user's history or hardware.
    let directory = root.appendingPathComponent("activity")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let empty = RadioSession(radio: ToolRadio([]), preferences: Fixtures.prefs,
        pinDatabaseURL: directory.appendingPathComponent("pins.sqlite"),
        transmissionFolder: directory.appendingPathComponent("clips"))
    let notebook = DiscoveryNotebook(root: directory, preferences: Fixtures.prefs)
    await notebook.load()
    try await render(ChannelActivityCalendarView(session: empty, notebook: notebook),
                     "calendar-empty", width: 960, height: 610, rootWindow: true)
    let source = DiscoverySource(key: "sim", receiver: "RTL-SDR · Example", setup: .init(site: "Home", antenna: "Vertical"))
    let band = DiscoveryBand(source: source, mode: .amateurFM, lower: 145_000_000, upper: 147_000_000,
                             settings: "Example", session: UUID())
    // End discovery early enough to present measured time in the next
    // fixture, even when this check runs right after an hour boundary.
    for n in stride(from: 144, through: 3, by: -1) {
        let date = now.addingTimeInterval(-Double(n) * 3600)
        let hour = Calendar.current.component(.hour, from: date)
        let strength = hour == 8 || hour == 19 ? 8 : hour == 12 ? 4 : n % 3 == 1 ? 2 : 0
        for i in 0..<10 {
            let sample = DiscoveryReading(margin: 24, narrow: true, visible: true)
            notebook.sample(i < strength ? [pin.frequency: sample] : [:], band: band, at: date.addingTimeInterval(Double(i)))
        }
    }
    notebook.finish(source.key)
    try await render(ChannelActivityCalendarView(session: empty, notebook: notebook),
                     "calendar-discovery", width: 960, height: 610, compare: true, rootWindow: true)
    for n in 0...144 {
        let time = now.addingTimeInterval(-Double(n) * 3600 - 240)
        let hour = Calendar.current.component(.hour, from: time)
        let duration = hour == 8 || hour == 19 ? 146.0 : hour == 12 ? 65.0 : n % 3 == 1 ? 22.0 : 0
        if n > 0 && n % 8 == 0 { continue }
        for (i, hz) in [UInt32(7_275_000), 27_185_000, 146_760_000, 156_800_000, 462_562_500, 467_550_000].enumerated() {
            if n <= 1 && hz != pin.frequency { continue }
            let mode = [ReceiverMode.amateurLSB, .cbAM, .amateurFM, .marineFM, .gmrsFM, .gmrsFM][i]
            let channel = PinnedStation.ID(frequency: hz, mode: mode)
            let source: ActivityHistorySource = i == 0 || i == 2 ? .desk : .band
            let log = empty.channelActivity
            log.note(channel, period: .init(start: time, duration: duration), active: true, source: source,
                     receiverID: "sim", receiverName: "RTL-SDR · Example")
            log.note(channel, period: .init(start: time.addingTimeInterval(duration), duration: 180-duration),
                     active: false, source: source, receiverID: "sim", receiverName: "RTL-SDR · Example")
        }
    }
    await empty.channelActivity.drain()
    try await render(ChannelActivityCalendarView(session: empty, notebook: notebook),
                     "calendar-unpinned", width: 1030, height: 710, compare: true, rootWindow: true)
    for (index, hz) in [UInt32(145_430_000), 145_490_000, 146_475_000, 146_520_000, 146_820_000, 147_060_000].enumerated() {
        let profile = DiscoverySetup(site: "Home", antenna: "2 m vertical")
        let id = ActivityHistoryChannel.profiledReceiverID("spare", setup: profile)
        for n in stride(from: 307, through: 1, by: -1) {
            let start = now.addingTimeInterval(-Double(n) * 3600)
            let hour = Calendar.current.component(.hour, from: start)
            guard (hour + index) % 9 != 0 else { continue }
            let peak = [8, 12, 16, 18, 20, 21][index]
            let quiet = (index == 1 && n <= 168) || (index == 4 && n > 168)
            let percent = quiet ? 0 : max(0, 72 - 22 * abs(peak - hour) + (hour + index * 7) % 25)
            let active = Double(percent) * 1.8
            for (offset, duration, signal) in [(0.0, active, true), (active, 180 - active, false)] where duration > 0 {
                empty.channelActivity.note(.init(frequency: hz, mode: .amateurFM),
                    period: .init(start: start.addingTimeInterval(offset), duration: duration), active: signal,
                    source: .background, receiverID: id, receiverName: "RTL-SDR · " + profile.label)
            }
        }
    }
    await empty.channelActivity.drain()
    for (tab, name) in [(ActivityCalendarTab.band, "band"), (.active, "active"), (.insights, "insights")] {
        try await render(ChannelActivityCalendarView(session: empty, notebook: notebook, tab: tab),
                         "calendar-" + name, width: 1030, height: 710, compare: true, rootWindow: true)
    }
    try await render(ChannelActivityCalendarView(session: empty, notebook: notebook, period: .init(preset: .quarter)),
                     "calendar-quarter", width: 960, height: 610, rootWindow: true)
    try await render(ChannelActivityCalendarView(session: empty, notebook: notebook, period: .init(preset: .today)),
                     "calendar-today", width: 960, height: 610, rootWindow: true)
    let start = Calendar.current.date(byAdding: .day, value: -3, to: now)!
    let custom = ActivityCalendarPeriod(preset: .custom, custom: start...now)
    try await render(ChannelActivityCalendarView(session: empty, notebook: notebook, period: custom),
                     "calendar-custom", width: 960, height: 610, rootWindow: true)
    try await render(ActivityHistorySettings().padding(18).frame(width: 395),
                     "calendar-settings", width: 395, height: 264)
    precondition(empty.pinnedStations.isEmpty && empty.transmissionInbox.clips.isEmpty)
    notebook.waitForWrites()
}
