import SwiftUI
@testable import SkywaveSDR

@MainActor func checkChannels(_ session: RadioSession, _ root: URL) async throws {
    try await checkListeningWindows(root)
    try await checkNearby(session, root)
    try await checkMeshAndHotspot(session)
}

@MainActor private func checkListeningWindows(_ root: URL) async throws {
    // The personal radio screens start a sweep when a receiver is idle. Give
    // them a single simulated, already-playing receiver for the first pass.
    let prefs = Fixtures.prefs
    let radio = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay RSP2pro · Simulated",
                            family: .sdrplay, identity: "channel-rsp")
    let desk = ToolRadio([radio])
    let serial = APRSSerialInput(discover: { [] }, connect: { _,_,_ in
        throw RadioError.message("Channel window unexpectedly requested serial access")
    })
    let session = RadioSession(radio: desk, preferences: prefs,
        pinDatabaseURL: root.appendingPathComponent("channels.sqlite"),
        transmissionFolder: root.appendingPathComponent("channel-clips"),
        channelActivityURL: root.appendingPathComponent("channel-activity.sqlite"),
        kenwoodRemoteAPRS: KenwoodRemoteAPRS(serial: serial,
            inbox: APRSMessageInbox(historyURL: nil, preferences: prefs, preferenceKey: "channels.usb"),
            preferences: prefs))
    session.updateReceiverSelection([radio])
    session.selectReceiver(radio.id)
    let checkMain = Fixtures.checkFrame
    let mainDiscoveries = Fixtures.discoveryCount
    defer {
        Fixtures.checkFrame = checkMain
        Fixtures.discoveryCount = mainDiscoveries
    }
    Fixtures.discoveryCount = { desk.discoveries }
    @MainActor func listen(_ frequency: UInt32, _ mode: ReceiverMode) {
        session.listen(frequency, mode: mode)
        let commands = desk.commands
        Fixtures.checkFrame = {
            try checkMain()
            guard desk.running, desk.frequency == frequency, desk.mode == mode, !session.scanning,
                  desk.commands == commands, session.selectedDevice == radio.id, !serial.isRunning else {
                throw RadioError.message("Layout switch interrupted \(mode.rawValue) on \(frequency)")
            }
        }
    }
    for service in PersonalRadioService.allCases {
        listen(service.channels[0].frequency, service.mode)
        let name = service == .marine ? "marine" : service.rawValue.lowercased()
        try await render(PersonalRadioView(session: session, service: service),
                         name, width: 940, height: 1000, compare: true, rootWindow: true)
        try Fixtures.checkFrame()
    }
    listen(CBChannel.all[18].frequency, .cbAM)
    try await render(CBRadioView(session: session), "cb", width: 900, height: 1040, compare: true, rootWindow: true)
    try Fixtures.checkFrame()
    listen(AmateurPreset.maritimeMobile.frequency + 25, .amateurUSB)
    try await render(AmateurRadioView(session: session), "amateur", width: 790, height: 800,
                     compare: true, rootWindow: true)
    try await render(AntennaGuideView(topic: .gmrs, expanded: true).padding(), "channel-antenna",
                     width: 600, height: 420, compare: true)
    try Fixtures.checkFrame()

    // Exercise the real monitor loop. Only closing its window should stop it.
    desk.stop()
    session.monitorActivity(.murs, receiverID: radio.id, antenna: .a)
    defer { session.stopActivity(.murs) }
    for _ in 0..<50 where !desk.running { try await Task.sleep(for: .milliseconds(40)) }
    let starts = desk.starts, stops = desk.stops
    Fixtures.checkFrame = {
        try checkMain()
        guard session.activeBand == .activity(.murs), desk.running, desk.mode == .mursFM,
              desk.starts == starts, desk.stops == stops, session.selectedDevice == radio.id else {
            throw RadioError.message("MURS sweep restarted or lost its receiver")
        }
    }
    try await render(PersonalRadioView(session: session, service: .murs),
                     "murs-monitor", width: 900, height: 940, compare: true, rootWindow: true)
    for _ in 0..<50 where session.scanning { try await Task.sleep(for: .milliseconds(40)) }
    guard !session.scanning, !desk.running else {
        throw RadioError.message("MURS monitor did not release the simulated receiver on close")
    }

    let frequency: UInt32 = 906_875_000
    session.startMeshtasticMonitor(frequency: frequency, receiverID: radio.id, antenna: .a)
    defer { session.stopMeshtasticMonitor() }
    for _ in 0..<50 where !desk.running || desk.frequency != frequency {
        try await Task.sleep(for: .milliseconds(40))
    }
    let baseline = (desk.starts, desk.stops, desk.epoch)
    Fixtures.checkFrame = {
        try checkMain()
        guard session.receiverActivities.contains(.meshtastic), desk.running, desk.frequency == frequency,
              (desk.starts, desk.stops, desk.epoch) == baseline else {
            throw RadioError.message("Mesh RF monitor stopped or retuned during a layout change")
        }
    }
    try await render(MeshtasticExplorerView(session: session, tab: .rf, discoverPorts: { _ in }),
                     "mesh-live", width: 900, height: 720, compare: true, rootWindow: true)
    for _ in 0..<50 where session.scanning { try await Task.sleep(for: .milliseconds(40)) }
    guard !session.scanning, !desk.running else {
        throw RadioError.message("Mesh RF monitor did not release the simulated receiver on close")
    }
}

@MainActor private func checkNearby(_ session: RadioSession, _ root: URL) async throws {
    let location = NearbyLocation()
    let fix = RadioLocation(latitude: 33.75, longitude: -84.39, label: "Sample City, GA")
    location.fix = fix
    location.status = "Location ready"
    let file = root.appendingPathComponent("channel-repeaters.json")
    let feed = """
    [
      {"id":1,"callsign":"DEMO1","frequency":146940000,"latitude":33.8,"longitude":-84.38,"city":"Sample City","mode":"FM","offset":-600000,"encode":"100.0","operational":1},
      {"id":2,"callsign":"DEMO2","frequency":444500000,"latitude":33.85,"longitude":-84.5,"city":"Hilltop","mode":"D-STAR","offset":5000000,"encode":"","operational":1}
    ]
    """
    try Data(feed.utf8).write(to: file)
    let snapshot = try AmateurRepeaterSnapshot.install(from: file, at: root.appendingPathComponent("repeaters.sqlite"))
    let directory = AmateurRepeaterDirectory(snapshot: snapshot)
    for (id, name) in [(1, "repeaters"), (2, "repeaters-digital")] {
        try await render(NearbyRepeatersView(session: session, directory: directory, location: location, selection: id),
                         name, width: 940, height: 675, compare: true, rootWindow: true)
    }
    guard let publication = FCCIndexPublication("File Creation Date: Sun Oct 4 10:00:00 UTC 2026") else {
        throw RadioError.message("Could not prepare sample FCC publication")
    }
    let rows = [
        NearbyFrequency(id: 1, callsign: "DEMO1", licensee: "Sample City Public Works", service: "PW",
            city: "Sample City", county: "Example County", state: "GA", frequency: 155_175_000,
            emissions: "11K2F3E", stationClass: "FB", support: "Analog FM licensed — unverified",
            expires: "", updated: "", licenseID: "0", miles: 4.6)
    ]
    let info = FCCIndexInfo(url: root.appendingPathComponent("sample-fcc.sqlite"), publication: publication,
                            count: rows.count, etag: nil, lastModified: nil)
    let results = NearbySearch(rows: rows, total: rows.count, published: "Example FCC license data")
    try await render(NearbyRadioView(session: session, refresh: FCCIndexRefreshController(info: info),
                                     location: location, initialSearch: results),
                     "public-safety", width: 1100, height: 780, compare: true, rootWindow: true)
}

@MainActor private func checkMeshAndHotspot(_ session: RadioSession) async throws {
    let checkMain = Fixtures.checkFrame
    defer { Fixtures.checkFrame = checkMain }
    for (tab, name) in [(MeshtasticExplorerView.Tab.overview, "mesh"), (.rf, "mesh-rf"), (.packets, "mesh-packets")] {
        let node = MeshtasticNodeMonitor()
        if tab == .packets { node.loadExample() }
        let ids = node.packets.map(\.id)
        var discoveries = 0
        Fixtures.checkFrame = {
            try checkMain()
            guard discoveries == 1, node.ports.isEmpty, !node.busy, node.packets.map(\.id) == ids else {
                throw RadioError.message("Mesh node was reset or rediscovered")
            }
        }
        try await render(MeshtasticExplorerView(session: session, tab: tab, node: node, selection: ids.first,
                                                discoverPorts: { _ in discoveries += 1 }),
                         name, width: 900, height: tab == .overview ? 930 : 660, compare: true, rootWindow: true)
    }

    let calls = (0..<8).map { index in
        PiStarCall(time_utc: "2026-10-04 1\(index):09:00", mode: "D-Star", callsign: "DEMO\(index + 1)",
                   target: index < 5 ? "Sample A" : "Sample B", src: index == 2 ? "Net" : "RF",
                   duration: "\(index + 2) s", loss: "0%", bit_error_rate: "0.\(index + 1)%",
                   rssi: "-\(87 + index) dBm")
    }
    let status = PiStarStatus(html: """
        <table><th>Modes Enabled</th><td style="background: green;">D-Star</td></table>
        <table><th>Network Status</th><td style="background: green;">D-Star</td></table>
        <table><th>D-Star Network</th><td colspan="2">Sample A</td></table>
        """)
    let host = "192.168.1.78"
    Fixtures.prefs.set(host, forKey: "PiStarAddress")
    for (page, name) in [(PiStarMonitorView.Page.lastHeard, "hotspot"), (.handheld, "hotspot-signal"),
                          (.activity, "hotspot-activity"), (.connection, "hotspot-timeline")] {
        var polls = 0
        Fixtures.checkFrame = {
            try checkMain()
            guard polls >= 1 else { throw RadioError.message("Missing simulated hotspot reading") }
        }
        let view = PiStarMonitorView(page: page, host: host, read: { address in
            precondition(address == host)
            polls += 1
            return (calls, status, true)
        })
        try await render(view, name, width: 1020, height: 650, compare: true, rootWindow: true)
    }
}
