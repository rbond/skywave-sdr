import AppKit
import SwiftUI
@testable import SkywaveSDR

// The test drives RadioSession on the main actor. Snapshots supply new samples, but
// only explicit commands can change tuning, playback, audio or receiver assignment.
private final class LayoutRadio: ScanRadio, @unchecked Sendable {
    let devices: [RadioDevice]
    var deviceID: UInt32?
    var frequency: UInt32 = 94_900_000
    var mode = ReceiverMode.broadcastFM
    var running = false
    var replaying = false
    var frame = 0
    var epoch = 0
    var starts = 0
    var stops = 0
    var commands = 0
    init(_ devices: [RadioDevice]) { self.devices = devices }
    func discover() { commands += 1 }
    func start(device: UInt32, frequency: UInt32) {
        commands += 1; starts += 1; deviceID = device; self.frequency = frequency; running = true
    }
    func stop() { commands += 1; stops += 1; running = false; replaying = false }
    func tune(_ frequency: UInt32) { tune(frequency, mode: nil) }
    func tune(_ frequency: UInt32, mode: ReceiverMode?) {
        commands += 1; epoch += 1; self.frequency = frequency
        if let mode { self.mode = mode }
    }
    func scanTune(_ frequency: UInt32, mode: ReceiverMode) -> Int { tune(frequency, mode: mode); return epoch }
    func settings() -> (frequency: UInt32, mode: ReceiverMode, program: UInt32, running: Bool) {
        (frequency, mode, 0, running)
    }
    func setMode(_ mode: ReceiverMode) { commands += 1; self.mode = mode }
    func selectHDProgram(_ value: UInt32) { commands += 1 }
    func setScanMuted(_ value: Bool) { commands += 1 }
    func setForceMono(_ value: Bool) { commands += 1 }
    func setAudio(volume: Float, muted: Bool) { commands += 1 }
    func setMonitoringAudio(_ enabled: Bool) { commands += 1 }
    func startReplay() { commands += 1; replaying = true }
    func goLive() { commands += 1; replaying = false }

    func snapshot() -> RadioSnapshot {
        frame += 1
        let bins: [Float] = running ? (0..<256).map { bin in
            let floor = -94 + (bin * 23 + frame * 11) % 9
            let signal = -38 - 7 * abs(bin - 128)
            return Float(max(floor, signal))
        } : []
        return RadioSnapshot(devices: devices, status: running ? "Receiving" : "Stopped", running: running,
            spectrum: bins, frame: frame, replaySeconds: 15, replaying: replaying,
            tunedFrequency: frequency, tuneEpoch: epoch, mode: mode, deskGainDevice: deviceID)
    }
}

private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

@MainActor private func check(_ condition: Bool, _ message: String) throws {
    if !condition { throw Failure(message) }
}

private struct SelectorMarker: NSViewRepresentable {
    final class Marker: NSView {}
    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ nsView: Marker, context: Context) {}
}

@MainActor private func find(_ view: NSView, matching test: (NSView) -> Bool) -> NSView? {
    if test(view) { return view }
    for child in view.subviews {
        if let match = find(child, matching: test) { return match }
    }
    return nil
}

@MainActor private func bitmap(_ host: NSView, area: NSRect? = nil) throws -> NSBitmapImageRep {
    host.layoutSubtreeIfNeeded()
    let rect = area ?? host.bounds
    guard let image = host.bitmapImageRepForCachingDisplay(in: rect) else { throw Failure("No offscreen bitmap") }
    host.cacheDisplay(in: rect, to: image)
    return image
}

@MainActor private func capture(_ host: NSView, _ output: URL, _ name: String) throws {
    guard let png = try bitmap(host).representation(using: .png, properties: [:]) else { throw Failure("PNG encoding failed") }
    try png.write(to: output.appendingPathComponent(name + ".png"))
}

// Compare painted sidebar pixels, independently of the selected preference.
// This strip contains no text, live data, controls, or scrolling indicators.
@MainActor private func sidebar(_ host: NSView) throws -> [Int] {
    let area = NSRect(x: 4, y: 135, width: 4, height: 10)
    let strip = try bitmap(host, area: area)
    var channels = [CGFloat](repeating: 0, count: 4)
    for i in 1...5 {
        guard let color = strip.colorAt(x: strip.pixelsWide / 2, y: i * strip.pixelsHigh / 6)?.usingColorSpace(.sRGB)
        else { throw Failure("No sidebar color") }
        channels[0] += color.redComponent; channels[1] += color.greenComponent
        channels[2] += color.blueComponent; channels[3] += color.alphaComponent
    }
    return channels.map { Int(($0 * 255 / 5).rounded()) }
}

private func matches(_ lhs: [Int], _ rhs: [Int]) -> Bool {
    zip(lhs, rhs).allSatisfy { abs($0 - $1) <= 3 }
}

@MainActor private func measure(_ name: String) async throws {
    let start = ProcessCPUSample.current(at: ProcessInfo.processInfo.systemUptime)
    try await Task.sleep(for: .seconds(5))
    var usage = rusage()
    guard let start, let end = ProcessCPUSample.current(at: ProcessInfo.processInfo.systemUptime),
          let cores = end.cores(since: start), getrusage(RUSAGE_SELF, &usage) == 0 else {
        throw Failure("Cannot measure process usage")
    }
    print(String(format: "%@  %.2fs  CPU %.1f%% of one core  process peak RSS %.1f MiB",
                 name, end.uptime - start.uptime, 100 * cores, Double(usage.ru_maxrss) / 1_048_576))
}

@MainActor private func run() async throws {
    let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let folder = URL.applicationSupportDirectory.resolvingSymlinksInPath()
    try check(folder.path.hasPrefix(output.resolvingSymlinksInPath().path + "/"),
              "Application Support must be inside the isolated test directory")
    _ = NSApplication.shared
    NSApp.appearance = NSAppearance(named: .darkAqua)
    NSApp.setActivationPolicy(.prohibited); NSApp.finishLaunching()
    let suite = "ReceiverDeskLayoutCheck-\(UUID())"
    let prefs = UserDefaults(suiteName: suite)!
    defer { prefs.removePersistentDomain(forName: suite) }
    let key = "ReceiverDeskLayout"
    prefs.set(true, forKey: "HasOpenedReceiverSetup")

    let rsp = RadioDevice(id: SDRplayReceiver.firstDeviceID, name: "SDRplay RSP2pro", family: .sdrplay, identity: "layout-rsp")
    let rtl = RadioDevice(id: 0, name: "RTL-SDR Blog V4", identity: "layout-rtl")
    let spare = RadioDevice(id: 1, name: "RTL-SDR", identity: "layout-scan")
    let devices = [rtl, rsp, spare]
    let desk = LayoutRadio(devices), phone = LayoutRadio(devices), scanner = LayoutRadio(devices)
    let inbox = APRSMessageInbox(historyURL: nil, preferences: prefs, preferenceKey: "studio.test.kenwood")
    let session = RadioSession(radio: desk, preferences: prefs, pinDatabaseURL: folder.appendingPathComponent("pins.sqlite"),
        transmissionFolder: folder.appendingPathComponent("clips"), backgroundRadio: scanner,
        independentRadioFactory: { _ in phone }, kenwoodRemoteAPRS: KenwoodRemoteAPRS(inbox: inbox, preferences: prefs))
    session.updateReceiverSelection(devices); session.selectReceiver(rsp.id)
    session.listen(146_520_000, mode: .amateurFM)
    let pin = PinnedStation(frequency: 146_520_000, mode: .amateurFM, name: "2 m simplex")
    session.togglePin(pin)
    var signal = ReceiverSignalSettings()
    signal.audio.noiseReduction = .low
    session.setDeskSignalSettings(signal)
    let owner = UUID()
    let route = try session.acquirePhoneReceiver(rtl, owner: owner)
    route.radio.tune(101_100_000, mode: .broadcastFM); route.radio.start(device: rtl.id, frequency: 101_100_000)
    session.phoneReceiverAudiences = ["sdr:\(rtl.physicalIdentity)": [
        .init(id: owner, name: "Test iPhone", streaming: true, bytesPerSecond: 128_000)
    ]]
    let aprs = APRSSerialActivity(receiverName: "TH-D74", source: .kiss, isConnected: true,
                                  status: "Receiving APRS packets over USB.", packetCount: 7)
    session.updateUSBAPRSActivity(aprs)
    session.startScan(threshold: 12, rdsSeconds: 0, receiverID: spare.id)
    defer { session.cancelScan(); session.releasePhoneReceiver(owner: owner) }
    let kenwood = KenwoodDeskModel(discover: { [] }, audioDevices: { [] })
    let hub = FerriteRadioHub(defaults: prefs)
    let radtel = RadtelAPRSManager(hub: hub, preferences: prefs)
    let selector = AnyView(Text("SDRplay RSP2pro").background(SelectorMarker()))
    #if LAYOUT_BASELINE
    let fleet = DiscoveryFleet.shared
    let view = ReceiverView(session: session, spaceWeatherAlerts: SpaceWeatherAlerts(), kenwood: kenwood,
        usesKenwood: false, receiverSelector: selector, radtelAPRS: radtel, ferrite: hub)
    let name = "baseline"
    #else
    let fleet = DiscoveryFleet(root: folder.appendingPathComponent("discovery"), preferences: prefs,
                               journal: SignalJournalStore(folder: folder.appendingPathComponent("journal")))
    let view = ReceiverView(session: session, spaceWeatherAlerts: SpaceWeatherAlerts(), kenwood: kenwood,
        usesKenwood: false, receiverSelector: selector, radtelAPRS: radtel, ferrite: hub, fleet: fleet)
    let name = "classic"
    #endif
    let hunt = fleet.hunt(for: rsp)
    await hunt.prepare(using: HuntIndex())
    hunt.enabled = true
    let host = NSHostingView(rootView: view.defaultAppStorage(prefs)
        .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .dark))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1320, height: 940),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.appearance = NSApp.appearance
    window.isReleasedWhenClosed = false; window.contentView = host
    try await Task.sleep(for: .milliseconds(500))
    let initial = try sidebar(host)
    prefs.set("unknown-layout", forKey: key)
    try await Task.sleep(for: .milliseconds(150))
    let fallback = try sidebar(host)
    prefs.set("classic", forKey: key)
    try await measure(name)
    let classic = try sidebar(host)
    try capture(host, output, name)
    print("\(name) sidebar RGBA \(classic), invalid preference \(fallback)")
    try check(matches(classic, initial) && matches(classic, fallback), "Missing and unknown layouts must use Classic")
    let phoneCommands = phone.commands
    let deskRoute = session.deskSession(for: rsp)
    func verify(_ label: String, studio: Bool = false) throws {
        guard let marker = find(host, matching: { $0 is SelectorMarker.Marker }) else {
            throw Failure("\(label) lost the receiver selector")
        }
        let y = marker.convert(marker.bounds, to: host).midY
        let fromTop = host.isFlipped ? y : host.bounds.height - y
        try check(studio ? fromTop > host.bounds.height - 120 : fromTop < 120,
                  "\(label) misplaced the receiver selector (\(fromTop) pt from the top)")
        try check(find(host, matching: { ($0 as? NSTextField)?.stringValue == "146.520" }) != nil,
                  "\(label) lost the Mac tuning readout")
        try check(session.selectedDevice == rsp.id && session.keepsDeskPlayback && session.deskSession(for: rsp) === deskRoute
                  && deskRoute?.isUsing(desk) == true && session.deskReceiverActivity?.frequency == 146_520_000
                  && desk.mode == .amateurFM && desk.starts == 1 && desk.stops == 0, "\(label) changed Mac reception")
        try check(session.phoneSession(for: rtl) === route && route.owners == [owner] && !route.closing
                  && phone.commands == phoneCommands && phone.running && phone.frequency == 101_100_000
                  && session.phoneReceiverActivities.first?.phones.first?.id == owner, "\(label) changed phone reception")
        try check(session.usbAPRSActivity == aprs && session.isPinned(pin) && session.deskSignalSettings == signal,
                  "\(label) lost APRS activity, pin or filters")
        try check(session.activeBand == .fm && session.backgroundScanReceiver == spare && scanner.running
                  && scanner.starts == 1 && scanner.stops == 0, "\(label) interrupted the background scan")
        try check(hunt.enabled && fleet.hunt(for: rsp) === hunt, "\(label) stopped or replaced discovery")
    }
    try verify(name)
    try check(!hunt.stream.rows.isEmpty, "No live discovery samples")
    #if !LAYOUT_BASELINE
    // AppKit can cache the view in generic RGB or in the display profile. Verify
    // the navy tint once, then compare subsequent renders to the measured sample.
    var studio: [Int]?
    // Exercise the real Settings control in a separate hosting tree. It should both
    // update the desk and follow changes written by another control such as View.
    let settings = NSHostingView(rootView: ReceiverDeskLayoutPicker().pickerStyle(.segmented).defaultAppStorage(prefs))
    let preferences = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 450, height: 80),
                               styleMask: .titled, backing: .buffered, defer: false)
    preferences.isReleasedWhenClosed = false
    preferences.contentView = settings
    defer { preferences.contentView = nil; preferences.close() }
    try await Task.sleep(for: .milliseconds(200))
    settings.layoutSubtreeIfNeeded()
    guard let picker = find(settings, matching: { $0 is NSSegmentedControl }) as? NSSegmentedControl,
          picker.selectedSegment == 0 else { throw Failure("Classic must be selected in Settings") }
    let firstEpoch = scanner.epoch
    for step in 1...100 {
        if step == 41 { desk.startReplay() }
        if step == 61 { desk.goLive() }
        let replay = (41...60).contains(step)
        let commands = desk.commands
        let toStudio = !step.isMultiple(of: 2)
        let layout = toStudio ? "studio" : "classic"
        func painted(_ rgba: [Int]) -> Bool {
            guard toStudio else { return matches(rgba, classic) }
            if let studio { return matches(rgba, studio) }
            let blueShift = rgba[2] - rgba[0]
            return !matches(rgba, classic) && blueShift >= 15 && blueShift > classic[2] - classic[0] + 10
        }
        let segment = toStudio ? 1 : 0
        if step <= 2 {
            picker.selectedSegment = segment
            _ = picker.sendAction(picker.action, to: picker.target)
        } else {
            prefs.set(layout, forKey: key)
        }
        let deadline = ContinuousClock.now + .seconds(2)
        var paint: [Int]
        repeat {
            try await Task.sleep(for: .milliseconds(35))
            paint = try sidebar(host)
            if painted(paint), picker.selectedSegment == segment { break }
        } while ContinuousClock.now < deadline
        if step == 1 {
            try capture(host, output, "studio")
            print("studio sidebar RGBA \(paint)")
            try check(painted(paint), "Studio sidebar did not repaint")
            studio = paint
            try await measure("studio")
        }
        try check(painted(paint), "Wrong \(layout) sidebar on switch \(step): \(paint)")
        try check(prefs.string(forKey: key) == layout && picker.selectedSegment == segment,
                  "Settings and desk disagree on switch \(step)")
        try check(desk.commands == commands && desk.replaying == replay, "Unexpected radio command on switch \(step)")
        try verify("Switch \(step)", studio: toStudio)
    }
    try check(scanner.epoch > firstEpoch && !hunt.stream.rows.isEmpty, "Scan or discovery failed to advance")
    try capture(host, output, "classic-return")
    print("PASS  100 visible layout changes during Mac and phone playback, APRS activity, replay, FM scan and discovery")
    #endif

    window.contentView = nil; window.close()
    try await Task.sleep(for: .milliseconds(300))
    try check(desk.stops == 1 && !desk.running && session.deskReceiverSessions.isEmpty && !hunt.enabled,
              "Closing the desk failed to stop local playback and discovery exactly once")
    try check(phone.running && phone.commands == phoneCommands && route.owners == [owner] && scanner.running
              && session.usbAPRSActivity == aprs, "Closing the desk disrupted an independent receiver")
    print("PASS  Desk closure stopped Mac playback and discovery, preserving phone, APRS and scan")
}

@_cdecl("receiver_desk_layout_check_main")
func receiverDeskLayoutCheckMain() -> Int32 {
    MainActor.assumeIsolated {
        var result: Int32?
        Task { @MainActor in
            do { try await run(); result = 0 }
            catch { print("FAIL  \(error)"); result = 1 }
        }
        while result == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        return result!
    }
}
